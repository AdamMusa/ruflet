# frozen_string_literal: true

module Ruflet
  class WebSocketConnection
    TASK_IO_POLL_INTERVAL = 0.01
    PING_POLL_INTERVAL = 0.01
    # Ruflet control messages are small; anything much larger is invalid or hostile.
    MAX_FRAME_PAYLOAD_BYTES = 16 * 1024 * 1024

    def initialize(socket)
      @socket = socket
      @write_mutex = Mutex.new
      @pong_mutex = Mutex.new
      @awaited_pongs = {}
    end

    def session_key
      @socket.object_id
    end

    def closed?
      @socket.closed?
    rescue IOError
      true
    end

    def send_binary(payload)
      bytes = payload.to_s.b
      Ruflet::WireCodec.trace("ruby->client conn=#{session_key}", bytes)
      send_frame(0x2, bytes)
    end

    def send_text(payload)
      send_frame(0x1, payload.to_s.b)
    end

    # Sends a ping and waits up to +timeout+ seconds for its pong. The pong
    # is read by whichever thread is in read_message on this connection (the
    # connection's own loop), so call this from another thread. Browsers and
    # dart:io answer pings themselves, so a live client answers even while
    # its app is idle. False on timeout, on a closed socket, or when the
    # ping cannot be written.
    #
    # The whole call, the write included, is bounded by +timeout+. Writing
    # the ping can block with no limit: another writer may hold the write
    # lock while it is stuck on a dead peer's full send buffer, or the
    # buffer is full and this write blocks by itself. So the frame is
    # written from a short-lived thread. If that write is still blocked at
    # the deadline, the peer is not reading and ping returns false. The
    # thread ends when its write completes or fails (the socket closes),
    # and a late pong for the dropped token is ignored.
    def ping(timeout: 1.0)
      return false if closed?

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f
      token = Array.new(8) { rand(256) }.pack("C*")
      @pong_mutex.synchronize { @awaited_pongs[token] = false }
      writer = Thread.new do
        Thread.current.report_on_exception = false if Thread.current.respond_to?(:report_on_exception=)
        send_frame(0x9, token)
        true
      rescue StandardError
        false
      end
      loop do
        return true if @pong_mutex.synchronize { @awaited_pongs[token] }
        return false if closed? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        return false if !writer.alive? && writer.value == false

        sleep PING_POLL_INTERVAL
      end
    rescue StandardError
      false
    ensure
      @pong_mutex.synchronize { @awaited_pongs.delete(token) } if token
    end

    def read_message
      frame = read_frame
      return nil if frame.nil?

      opcode = frame[:opcode]
      payload = frame[:payload]

      case opcode
      when 0x8
        close
        nil
      when 0x9
        send_frame(0xA, payload)
        read_message
      when 0xA
        pong_received(payload)
        read_message
      when 0x1, 0x2
        return traced_incoming(payload) if frame[:fin]

        message = payload.dup
        loop do
          continuation = read_frame
          return nil if continuation.nil?

          case continuation[:opcode]
          when 0x9
            send_frame(0xA, continuation[:payload])
            next
          when 0xA
            pong_received(continuation[:payload])
            next
          when 0x0
            message << continuation[:payload]
            return traced_incoming(message) if continuation[:fin]
            return nil if message.bytesize > MAX_FRAME_PAYLOAD_BYTES
          else
            return nil
          end
        end
      else
        read_message
      end
    end

    def close
      return if closed?

      begin
        @socket.close
      rescue IOError
        nil
      end
    end

    private

    def pong_received(payload)
      @pong_mutex.synchronize do
        @awaited_pongs[payload] = true if @awaited_pongs.key?(payload)
      end
    end

    def traced_incoming(payload)
      Ruflet::WireCodec.trace("client->ruby conn=#{session_key}", payload)
      payload
    end

    def read_frame
      header = read_exact(2)
      return nil if header.nil?

      b1 = header.getbyte(0)
      b2 = header.getbyte(1)

      fin = (b1 & 0x80) != 0
      masked = (b2 & 0x80) != 0
      payload_len = b2 & 0x7f

      if payload_len == 126
        ext = read_exact(2)
        return nil if ext.nil?
        payload_len = ext.unpack1("n")
      elsif payload_len == 127
        ext = read_exact(8)
        return nil if ext.nil?
        payload_len = ext.unpack1("Q>")
      end

      return nil if payload_len.negative? || payload_len > MAX_FRAME_PAYLOAD_BYTES

      masking_key = masked ? read_exact(4) : nil
      return nil if masked && masking_key.nil?
      payload = payload_len.zero? ? "".b : read_exact(payload_len)
      return nil if payload.nil?

      payload = unmask(payload, masking_key) if masked

      { fin: fin, opcode: b1 & 0x0f, payload: payload }
    end

    def send_frame(opcode, payload)
      bytes = payload.to_s.b
      len = bytes.bytesize
      header = [0x80 | (opcode & 0x0f)].pack("C")

      header <<
        if len <= 125
          [len].pack("C")
        elsif len <= 0xffff
          [126].pack("C") + [len].pack("n")
        else
          [127].pack("C") + [len].pack("Q>")
        end

      @write_mutex.synchronize do
        @socket.write(header + bytes)
        @socket.flush if @socket.respond_to?(:flush)
      end
    end

    def unmask(payload, mask)
      out = +""
      out.force_encoding(Encoding::BINARY)
      payload.bytes.each_with_index do |byte, idx|
        out << (byte ^ mask.getbyte(idx % 4))
      end
      out
    end

    def read_exact(length)
      return nil unless length.is_a?(Integer)
      return nil if length.negative? || length > MAX_FRAME_PAYLOAD_BYTES

      chunk = +""
      chunk.force_encoding(Encoding::BINARY)

      while chunk.bytesize < length
        part = if task_scheduler?
          @socket.recv_nonblock(length - chunk.bytesize)
        else
          @socket.read(length - chunk.bytesize)
        end
        return nil if part.nil? || part.empty?

        chunk << part
      end

      chunk
    rescue StandardError => error
      if task_scheduler? && would_block_error?(error)
        sleep TASK_IO_POLL_INTERVAL
        retry
      end

      nil
    end

    def task_scheduler?
      concurrent = Object.const_defined?(:Task) || (Thread.respond_to?(:cooperative?) && Thread.cooperative?)
      concurrent && @socket.respond_to?(:recv_nonblock)
    end

    def would_block_error?(error)
      %w[Errno::EAGAIN Errno::EWOULDBLOCK IO::EAGAINWaitReadable IO::WaitReadable].include?(error.class.to_s)
    end
  end
end
