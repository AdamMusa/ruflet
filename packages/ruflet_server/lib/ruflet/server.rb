# frozen_string_literal: true

require "digest/sha1"
require "socket"
require "thread"

require "ruflet_core"
require_relative "server/limits"
require_relative "server/connection_deadlines"
require_relative "server/in_process_connection"
require_relative "server/wire_codec"
require_relative "server/web_socket_connection"
require_relative "server/origin_policy"

module Ruflet
  class Server
    attr_reader :port

    WEBSOCKET_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    TASK_IO_POLL_INTERVAL = 0.01

    # Limits on an HTTP request before it is served or upgraded. Browsers
    # send a few KB; the byte budget is above Puma's 112 KB, so a request
    # Rails would accept is accepted here too.
    HTTP_REQUEST_HEAD_MAX_BYTES = 128 * 1024
    HTTP_MAX_HEADER_LINES = 100
    HTTP_LINE_CHUNK_BYTES = 4096
    HANDSHAKE_TIMEOUT_SECONDS = ConnectionDeadlines::HANDSHAKE_TIMEOUT_SECONDS
    REGISTER_TIMEOUT_SECONDS = ConnectionDeadlines::REGISTER_TIMEOUT_SECONDS
    # A socket refused under RUFLET_MAX_CONNECTIONS stays open this long
    # after its 503, at most this many at once, so the request the client
    # sent can be read and dropped before the socket closes.
    REFUSED_LINGER_SECONDS = 0.5
    MAX_LINGERING_REFUSALS = 64

    # The request line or headers ran past the limits above.
    class RequestHeadTooLarge < StandardError
      attr_reader :status

      def initialize(status, message)
        @status = status
        super(message)
      end
    end

    # allowed_origins: browser origins, besides this server's own host and
    # localhost, that may open the WebSocket (an Array or a comma-separated
    # String; "*" allows every origin). RUFLET_ALLOWED_ORIGINS adds to it.
    # See Ruflet::OriginPolicy and #websocket_origin_allowed?.
    def initialize(host: "0.0.0.0", port: 8550, in_process_bridge: nil, allowed_origins: nil, &app_block)
      @host = host
      @port = port
      @in_process_bridge = in_process_bridge
      @allowed_origins = allowed_origins
      @app_block = app_block
      @sessions = {}
      @sessions_mutex = Mutex.new
      @connections = {}
      @connections_mutex = Mutex.new
      # Sessions whose first render raised, by session key (see
      # rerun_first_render). Guarded by @sessions_mutex.
      @crashed_sessions = {}
      @running = false
      @server_socket = nil
      @max_connections = ServerLimits.max_connections
      @open_connections = 0
      @open_connections_mutex = Mutex.new
      @connection_limit_reported = false
      @lingering_refusals = 0

      at_exit do
        begin
          stop
        rescue StandardError
          nil
        end
      end
    end

    def start
      if Object.const_defined?(:Task) && Task.current.name == "main"
        server = self
        task = Task.new(name: "ruflet-server") { server.start }
        Task.run
        return task
      end

      previous_signals = trap_stop_signals
      if in_process_transport_requested?
        start_in_process_transport
      else
        bind_server_socket!
        @running = true
        print_server_banner
        accept_loop
      end
    rescue Interrupt
      nil
    ensure
      stop
      restore_stop_signals(previous_signals)
    end

    # For Rack-hosted mode: caller already performed the HTTP upgrade.
    def handle_upgraded_socket(io)
      ws = Ruflet::WebSocketConnection.new(io)
      watch_registration(ws)
      run_connection(ws)
    end

    def bind_server_socket!(max_attempts: 100)
      requested = @port.to_i
      candidate = requested
      attempts = ENV["RUFLET_STRICT_PORT"] == "1" ? 1 : max_attempts

      attempts.times do
        begin
          @server_socket = TCPServer.new(@host, candidate)
          @port = @server_socket.addr[1]
          publish_runtime_port
          if requested > 0 && @port != requested && ENV["RUFLET_SUPPRESS_SERVER_BANNER"] != "1"
            warn "Requested port #{requested} is busy; bound to #{@port}"
          end
          return
        rescue Errno::EADDRINUSE
          candidate += 1
        end
      end

      raise Errno::EADDRINUSE, "Unable to bind port #{requested}" if attempts == 1

      raise Errno::EADDRINUSE, "Unable to bind starting at #{requested} after #{max_attempts} attempts"
    end

    def stop
      return unless @running || @server_socket

      @running = false

      server = @server_socket
      @server_socket = nil
      begin
        server&.close
      rescue IOError
        nil
      end

      live_connections = @connections_mutex.synchronize { @connections.values.dup }
      live_connections.each do |conn|
        begin
          conn.close
        rescue StandardError
          nil
        end
      end
    end

    def publish_runtime_port
      path = ENV["RUFLET_RUNTIME_PORT_FILE"].to_s
      return if path.empty?

      File.open(path, "w") { |file| file.write(@port.to_s) }
    rescue StandardError => error
      warn "Unable to publish Ruflet runtime port: #{error.message}"
    end

    # Re-renders every live session with the current app block (hot reload).
    # Each session's reload is all or nothing: if the block raises, the
    # session keeps its previous state and the client keeps showing it (see
    # Page#reload_transaction). A session whose first render raised gets its
    # first render again, and the client leaves its error screen once that
    # succeeds. Returns false when the block raised for a session (each error
    # is logged), true otherwise.
    def reload_app!
      snapshots = @sessions_mutex.synchronize { @sessions.to_a }

      reloaded = true
      snapshots.each do |session_key, current_page|
        ws = @connections_mutex.synchronize { @connections[session_key] }
        next unless ws

        crashed = @sessions_mutex.synchronize { @crashed_sessions.key?(session_key) }
        session_reloaded = crashed ? rerun_first_render(ws, current_page) : reload_session(ws, current_page)
        reloaded = false unless session_reloaded
      end
      reloaded
    end

    private

    def reload_session(ws, current_page)
      # Open dialogs, sheets, and snack bars are Navigator routes on the
      # client; replacing the control tree does not pop them. Close them
      # first, otherwise a reload while an overlay is open leaves it on
      # screen wired to control ids the reloaded page cannot resolve.
      begin
        nil while current_page.respond_to?(:close_dialog) && current_page.close_dialog
      rescue StandardError
        nil
      end

      if current_page.respond_to?(:reset_for_reload!)
        # Re-render on the live page. The client's overlay/service/dialogs
        # containers stay mounted; a recreated Page would re-send them,
        # replacing their client-side instances and detaching them — after
        # which dialog and service patches are silently ignored.
        if current_page.respond_to?(:reload_transaction)
          current_page.reload_transaction { rerender_page(current_page) }
        else
          rerender_page(current_page)
        end
      else
        # Older ruflet_core without reset_for_reload!: fall back to a fresh
        # page (loses client-side container bindings until reconnect).
        refreshed_page = Page.new(
          session_id: current_page.session_id,
          client_details: current_page.client_details,
          sender: lambda do |action, payload|
            send_message(ws, action, payload)
          end
        )
        refreshed_page.title = "Ruflet App"

        @sessions_mutex.synchronize do
          @sessions[ws.session_key] = refreshed_page
        end

        @app_block.call(refreshed_page)
        refreshed_page.update
      end
      true
    rescue StandardError => e
      report_reload_error(e)
      false
    end

    def rerender_page(current_page)
      current_page.reset_for_reload!
      @app_block.call(current_page)
      # Clear page-level chrome the reloaded block dropped and flush the
      # overlay (appbar/drawer/FAB live in the view and rebuild wholesale;
      # page props and the mounted overlay need explicit updates).
      current_page.finalize_reload! if current_page.respond_to?(:finalize_reload!)
      # Keeps route-driven apps on their current route: replays the
      # route_change event when the block did not route itself.
      current_page.replay_route_after_reload! if current_page.respond_to?(:replay_route_after_reload!)
      current_page.update
    end

    # The client of a session whose first render raised shows the error and
    # waits for a register_client response; patches do not reach it. Render
    # the session from scratch again, as when it registered: on success the
    # client gets that response and leaves its error screen; on failure it
    # gets the new error.
    def rerun_first_render(ws, crashed_page)
      register_session(ws, crashed_page.session_id, crashed_page.client_details)
      true
    rescue StandardError => e
      report_reload_error(e)
      false
    end

    def report_reload_error(error)
      warn "reload error: #{error.class}: #{error.message}"
      if ENV["RUFLET_DEBUG"] == "1"
        warn error.backtrace.join("\n") if error.backtrace
      else
        warn_app_location(error)
      end
    end

    # Points at the app's own code an error came from: "  at main.rb:7:in
    # ...", the first frame in the app's directory. Nothing when the
    # backtrace has no such frame. RUFLET_DEBUG=1 prints whole backtraces.
    def warn_app_location(error)
      frame = app_frame(error)
      warn "  at #{frame}" if frame
    rescue StandardError
      nil
    end

    def app_frame(error)
      return nil if RUBY_ENGINE == "mruby"

      prefixes = app_source_prefixes
      return nil if prefixes.empty?

      # Locations know the absolute path of a frame Ruby prints relative to
      # where it started (`ruby main.rb` prints "main.rb:7").
      locations = error.respond_to?(:backtrace_locations) ? error.backtrace_locations : nil
      if locations
        location = locations.find do |candidate|
          path = candidate.absolute_path || candidate.path.to_s
          !path.start_with?("<") && app_source_path?(File.expand_path(path), prefixes)
        end
        return location&.to_s
      end

      Array(error.backtrace).find { |frame| app_source_path?(frame, prefixes) }
    end

    def app_source_path?(path, prefixes)
      prefix = prefixes.find { |candidate| path.start_with?(candidate) }
      return false unless prefix

      # Gems the app bundles in its directory (vendor/bundle, .bundle) are
      # not its own code.
      relative = path[prefix.length..-1]
      !relative.start_with?("vendor/") && !relative.start_with?(".bundle/")
    end

    # The app's directory, as "dir/" (and its real path, which frames of
    # files loaded through require_relative show): what `ruflet run` watches
    # for reloads, else the directory of the script Ruby runs (`ruby
    # main.rb`, `ruflet run --no-reload`).
    def app_source_prefixes
      return @app_source_prefixes if @app_source_prefixes

      @app_source_prefixes =
        begin
          watch_root = ENV["RUFLET_WATCH_ROOT"].to_s
          script = ENV["RUFLET_APP_SCRIPT"].to_s
          script = $PROGRAM_NAME.to_s if script.empty?
          root =
            if !watch_root.empty?
              File.expand_path(watch_root)
            elsif !script.empty? && !script.start_with?("-")
              File.dirname(File.expand_path(script))
            end
          roots = root ? [root] : []
          begin
            roots << File.realpath(root) if root
          rescue StandardError
            nil
          end
          roots.uniq.map { |dir| dir.end_with?("/") ? dir : "#{dir}/" }
        rescue StandardError
          []
        end
    end

    def in_process_transport_requested?
      ENV["RUFLET_RUNTIME_TRANSPORT"] == "in_process"
    end

    def start_in_process_transport
      connection = Ruflet::InProcessConnection.new(bridge: @in_process_bridge)
      @running = true
      run_connection(connection)
    end

    def trap_stop_signals
      {
        "INT" => trap_signal("INT"),
        "TERM" => trap_signal("TERM")
      }
    end

    def trap_signal(signal_name)
      Signal.trap(signal_name) do
        # Trap context restricts Mutex use, so calling stop here raises
        # ThreadError and the signal is silently swallowed. Only unwind the
        # main thread; start's ensure performs the actual stop outside the
        # trap context.
        Thread.main.raise(Interrupt)
      rescue StandardError
        nil
      end
    end

    def restore_stop_signals(previous_signals)
      return unless previous_signals

      previous_signals.each do |signal_name, handler|
        Signal.trap(signal_name, handler) if handler
      end
    end

    def print_server_banner
      return if ENV["RUFLET_SUPPRESS_SERVER_BANNER"] == "1"

      warn "Ruflet server listening on ws://#{@host}:#{@port}/ws"
    end

    def accept_loop
      while @running
        socket = accept_client_socket
        break unless socket

        start_client_thread(socket)
      end
    end

    def accept_client_socket
      accepted = task_scheduler? ? @server_socket.accept_nonblock : @server_socket.accept
      accepted.is_a?(Array) ? accepted.first : accepted
    rescue IOError, Errno::EBADF
      nil
    rescue StandardError => e
      return nil unless @running && @server_socket

      if task_scheduler? && would_block_error?(e)
        sleep TASK_IO_POLL_INTERVAL
        Thread.pass if Thread.respond_to?(:cooperative?)
        retry
      end

      warn "accept error: #{e.class}: #{e.message}"
      warn e.backtrace.join("\n") if e.backtrace
      nil
    end

    def task_scheduler?
      Object.const_defined?(:Task) || (Thread.respond_to?(:cooperative?) && Thread.cooperative?)
    end

    def would_block_error?(error)
      %w[Errno::EAGAIN Errno::EWOULDBLOCK IO::EAGAINWaitReadable IO::WaitReadable].include?(error.class.to_s)
    end

    def start_client_thread(socket)
      return refuse_connection(socket) unless reserve_connection_slot

      begin
        thread = Thread.new(socket) do |client|
          Thread.current.report_on_exception = false if Thread.current.respond_to?(:report_on_exception=)
          begin
            handle_socket(client)
          ensure
            release_connection_slot
          end
        end
      rescue StandardError => e
        release_connection_slot
        raise e
      end
      Thread.pass if task_scheduler?
      thread
    end

    # RUFLET_MAX_CONNECTIONS (unset: unlimited) caps the sockets handled at
    # once, HTTP and WebSocket alike, since each holds a thread.
    def reserve_connection_slot
      return true if @max_connections.nil?

      @open_connections_mutex.synchronize do
        return false if @open_connections >= @max_connections

        @open_connections += 1
        @connection_limit_reported = false
        true
      end
    end

    def release_connection_slot
      return if @max_connections.nil?

      @open_connections_mutex.synchronize { @open_connections -= 1 if @open_connections > 0 }
    end

    def refuse_connection(socket)
      report = @open_connections_mutex.synchronize do
        first = !@connection_limit_reported
        @connection_limit_reported = true
        first
      end
      if report
        warn "Ruflet server: refusing new connections while #{@max_connections} are open " \
             "(#{ServerLimits::MAX_CONNECTIONS_ENV}=#{@max_connections})"
      end

      begin
        socket.write("HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        socket.close_write
      rescue StandardError
        nil
      end
      linger_then_close(socket)
      nil
    end

    # Closing a socket whose input is still unread sends a reset instead of
    # a normal close, and a client that gets the reset can lose the 503 it
    # has not read yet. So the request is read and dropped first. The
    # shared deadline thread does that after REFUSED_LINGER_SECONDS, which
    # gives a request still in flight time to arrive without holding the
    # accept loop; past MAX_LINGERING_REFUSALS, or where deadlines are not
    # enforced, it happens at once.
    def linger_then_close(socket)
      deadlines = ConnectionDeadlines.shared
      lingering = deadlines && @open_connections_mutex.synchronize do
        if @lingering_refusals < MAX_LINGERING_REFUSALS
          @lingering_refusals += 1
          true
        else
          false
        end
      end
      return discard_input_and_close(socket) unless lingering

      deadlines.watch(socket, REFUSED_LINGER_SECONDS) do
        begin
          discard_input_and_close(socket)
        ensure
          @open_connections_mutex.synchronize { @lingering_refusals -= 1 }
        end
      end
    end

    def discard_input_and_close(socket)
      16.times do
        chunk = socket.read_nonblock(65_536)
        break if chunk.nil? || chunk.empty?
      end
    rescue StandardError
      nil
    ensure
      close_socket(socket)
    end

    def handle_socket(socket)
      ws = nil
      deadlines = ConnectionDeadlines.shared
      deadline_key = socket.object_id
      begin
        deadlines&.watch(deadline_key, handshake_timeout_seconds) { close_socket(socket) }
        path, headers = read_http_upgrade_request(socket)
        deadlines&.cancel(deadline_key)
        return if path.nil?

        if websocket_upgrade_request?(path, headers)
          return refuse_websocket_origin(socket) unless websocket_origin_allowed?(headers)

          send_handshake_response(socket, headers["sec-websocket-key"])
          ws = Ruflet::WebSocketConnection.new(socket)
          watch_registration(ws)
          run_connection(ws)
        else
          handle_http_request(socket, path)
        end
      rescue RequestHeadTooLarge => e
        begin
          write_http_response(socket, e.status, "text/plain", e.message)
        rescue StandardError
          nil
        end
      rescue StandardError => e
        return if disconnect_error?(e)

        warn "server error: #{e.class}: #{e.message}"
        warn e.backtrace.join("\n") if e.backtrace
        send_message(ws, Protocol::ACTIONS[:session_crashed], { "message" => e.message.to_s.dup.force_encoding("UTF-8") }) if ws
      ensure
        deadlines&.cancel(deadline_key)
        close_connection(ws)
        # HTTP responses say Connection: close; the socket was never closed,
        # so every request leaked a descriptor until garbage collection.
        close_socket(socket)
      end
    end

    def run_connection(ws)
      register_connection(ws)

      awaiting_first_message = true
      while (raw = ws.read_message)
        if awaiting_first_message
          awaiting_first_message = false
          ConnectionDeadlines.shared&.cancel(ws.session_key)
        end
        handle_message(ws, raw)
      end
    rescue StandardError => e
      return if disconnect_error?(e)

      logged_error = e
      warn "server error: #{e.class}: #{e.message}"
      warn e.backtrace.join("\n") if e.backtrace
      send_message(ws, Protocol::ACTIONS[:session_crashed], { "message" => e.message.to_s.dup.force_encoding("UTF-8") })
    ensure
      ConnectionDeadlines.shared&.cancel(ws.session_key) if awaiting_first_message
      end_pending_invokes_after_message_limit(ws, logged_error)
      close_connection(ws)
    end

    # A connection closed because the client sent more than
    # RUFLET_MAX_MESSAGE_BYTES used to vanish without a word, and every
    # invoke waiting on that client (often the oversized reply itself, such
    # as pick_files(with_data: true)) waited forever.
    def end_pending_invokes_after_message_limit(ws, already_logged)
      error = ws.respond_to?(:message_limit_error) ? ws.message_limit_error : nil
      return unless error

      warn "server error: #{error.class}: #{error.message}" unless error.equal?(already_logged)
      page = @sessions_mutex.synchronize { @sessions[ws.session_key] }
      page.fail_pending_invokes!(error.message) if page.respond_to?(:fail_pending_invokes!)
    rescue StandardError => e
      warn "server error: #{e.class}: #{e.message}"
    end

    # A WebSocket that sends nothing within REGISTER_TIMEOUT_SECONDS of the
    # upgrade is closed; run_connection cancels this on the first message.
    def watch_registration(ws)
      ConnectionDeadlines.shared&.watch(ws.session_key, register_timeout_seconds) do
        warn "Ruflet server: closed a WebSocket that sent nothing for #{register_timeout_seconds}s" if ENV["RUFLET_DEBUG"] == "1"
        ws.close
      end
    end

    def handshake_timeout_seconds
      HANDSHAKE_TIMEOUT_SECONDS
    end

    def register_timeout_seconds
      REGISTER_TIMEOUT_SECONDS
    end

    def close_socket(socket)
      socket.close unless socket.closed?
    rescue StandardError
      nil
    end

    def close_connection(ws)
      remove_session(ws)
      unregister_connection(ws)
      ws&.close
    end

    def read_http_upgrade_request(socket)
      budget = HTTP_REQUEST_HEAD_MAX_BYTES
      request_line = read_http_line(socket, budget, 414, "request line too long")
      return [nil, {}] if request_line.nil?
      return [nil, {}] unless request_line.include?(" ")

      budget -= request_line.bytesize
      method, path, _version = request_line.strip.split(" ", 3)
      return [nil, {}] unless method == "GET"
      return [nil, {}] if path.to_s.empty?

      headers = {}
      header_lines = 0
      loop do
        line = read_http_line(socket, budget, 431, "request header fields too large")
        break if line.nil? || line == "\r\n"

        budget -= line.bytesize
        header_lines += 1
        raise RequestHeadTooLarge.new(431, "too many request header fields") if header_lines > HTTP_MAX_HEADER_LINES

        key, value = line.split(":", 2)
        next if key.nil? || value.nil?

        headers[key.strip.downcase] = value.strip
      end

      [path, headers]
    ensure
      @http_read_buffers&.delete(socket.object_id) if task_scheduler?
    end

    # Reads one CRLF-terminated line, as socket.gets("\r\n") does, but
    # raises RequestHeadTooLarge (status, message) once it runs past budget
    # bytes instead of buffering whatever the client sends.
    def read_http_line(socket, budget, status, message)
      return read_bounded_http_line(socket, budget, status, message) unless task_scheduler? && socket.respond_to?(:recv_nonblock)

      @http_read_buffers ||= {}
      buffer = (@http_read_buffers[socket.object_id] ||= +"")
      loop do
        newline = buffer.index("\r\n")
        if newline
          raise RequestHeadTooLarge.new(status, message) if newline + 2 > budget

          return buffer.slice!(0, newline + 2)
        end
        raise RequestHeadTooLarge.new(status, message) if buffer.bytesize >= budget

        begin
          part = socket.recv_nonblock(4096)
          return nil if part.nil? || part.empty?

          buffer << part
        rescue StandardError => error
          raise unless would_block_error?(error)

          sleep TASK_IO_POLL_INTERVAL
        end
      end
    end

    # Reads up to the next "\n" in chunks and stops only after "\r\n", so
    # a bare "\n" stays inside the line exactly as with gets("\r\n").
    # Searching for "\n" (not "\r\n") keeps a CRLF split across two chunks
    # from being missed. At end of stream it returns what it read, or nil.
    def read_bounded_http_line(socket, budget, status, message)
      line = nil
      loop do
        room = budget - (line ? line.bytesize : 0)
        raise RequestHeadTooLarge.new(status, message) if room <= 0

        chunk = socket.gets("\n", room < HTTP_LINE_CHUNK_BYTES ? room : HTTP_LINE_CHUNK_BYTES)
        return line if chunk.nil?

        line = line ? line << chunk : chunk
        return line if line.end_with?("\r\n")
      end
    end

    def websocket_upgrade_request?(path, headers)
      return false unless path == "/ws"
      return false unless headers["upgrade"]&.downcase == "websocket"
      return false unless headers["connection"]&.downcase&.include?("upgrade")
      return false if headers["sec-websocket-key"].to_s.empty?

      true
    end

    # A browser sends Origin with every WebSocket handshake; native Flutter
    # clients send none. Under `ruflet run` a foreign Origin is refused: its
    # native clients send no Origin, and the web client it serves (or a web
    # build served from another port of that machine) is on the host the
    # socket was opened to, so only a page on another host is turned away.
    # Everywhere else (Ruflet.run in production, the embedded runtime, custom
    # hosts) a foreign Origin is still accepted, with a warning, until
    # allowed_origins or RUFLET_ALLOWED_ORIGINS is set.
    def websocket_origin_allowed?(headers)
      origin_policy.allow?(headers["origin"], [headers["host"], headers["x-forwarded-host"]])
    end

    def origin_policy
      @origin_policy ||= Ruflet::OriginPolicy.new(
        allowed_origins: Ruflet::OriginPolicy.entries(@allowed_origins, ENV["RUFLET_ALLOWED_ORIGINS"]),
        enforce: started_by_ruflet_run?
      )
    end

    # Every published `ruflet run` passes RUFLET_TARGET to the app it starts.
    def started_by_ruflet_run?
      !ENV["RUFLET_TARGET"].to_s.strip.empty?
    end

    def refuse_websocket_origin(socket)
      write_http_response(socket, 403, "text/plain", "origin not allowed")
    ensure
      begin
        socket.close
      rescue StandardError
        nil
      end
    end

    def handle_http_request(socket, path)
      request_path = path.to_s.split("?", 2).first.to_s
      return if serve_web_client(socket, request_path)

      case request_path
      when "/health"
        write_http_response(socket, 200, "text/plain", "ok")
      when "/"
        write_http_response(socket, 200, "text/plain", "ruflet server")
      else
        if request_path.start_with?("/assets/")
          serve_asset(socket, request_path)
        else
          write_http_response(socket, 404, "text/plain", "not found")
        end
      end
    rescue StandardError => e
      # A client that hung up mid-response (the `ruflet run` boot probe, a
      # browser cancelling a request) is not a server error, and has no
      # socket left to send a 500 on.
      return if disconnect_error?(e)

      warn "http error: #{e.class}: #{e.message}"
      write_http_response(socket, 500, "text/plain", "server error")
    end

    # The Flutter web client is served from this same port so that it loads and
    # opens its websocket on one origin. Without that the client cannot reach
    # /ws at all.
    def web_client_root
      # Memoized with a separate flag rather than defined?(@web_client_root):
      # the embedded mruby VM has no defined? keyword, so it parses as a method
      # call and every request raises NoMethodError. The resolved value is
      # legitimately nil when no web client is configured, so nil cannot double
      # as "not resolved yet".
      return @web_client_root if @web_client_root_resolved

      configured = ENV["RUFLET_WEB_CLIENT_DIR"].to_s.strip
      @web_client_root =
        if configured.empty? || !File.directory?(configured)
          nil
        else
          File.expand_path(configured)
        end
      @web_client_root_resolved = true
      @web_client_root
    end

    def serve_web_client(socket, request_path)
      root = web_client_root
      return false unless root

      relative = request_path
      relative = "/index.html" if relative.empty? || relative == "/"
      candidate = File.expand_path(File.join(root, relative))
      # Never serve outside the client bundle.
      return false unless candidate == root || candidate.start_with?("#{root}#{File::SEPARATOR}")
      return false unless File.file?(candidate)

      content = read_binary_file(candidate)
      write_http_response(socket, 200, content_type_for(candidate), content, binary: true)
      true
    end

    def serve_asset(socket, path)
      asset_path = resolve_asset_path(path)
      unless asset_path
        write_http_response(socket, 404, "text/plain", "not found")
        return
      end

      content = read_binary_file(asset_path)
      write_http_response(socket, 200, content_type_for(asset_path), content, binary: true)
    end

    def read_binary_file(path)
      File.open(path, "rb") { |file| file.read }
    end

    def resolve_asset_path(path)
      root = assets_root
      return nil unless root

      root = File.expand_path(root)
      prefix = "/assets/"
      return nil unless path.start_with?(prefix)

      relative = path[prefix.length..-1].to_s
      full = File.expand_path(File.join(root, relative))
      return nil unless full.start_with?(root + File::SEPARATOR) || full == root
      return nil unless File.file?(full)

      full
    end

    def assets_root
      root = ENV["RUFLET_ASSETS_DIR"].to_s
      return root unless root.empty?

      default_root = File.join(Dir.pwd, "assets")
      File.directory?(default_root) ? default_root : nil
    end

    def content_type_for(path)
      case File.extname(path).downcase
      when ".png"
        "image/png"
      when ".jpg", ".jpeg"
        "image/jpeg"
      when ".gif"
        "image/gif"
      when ".webp"
        "image/webp"
      when ".svg"
        "image/svg+xml"
      when ".html", ".htm"
        "text/html; charset=utf-8"
      when ".js", ".mjs"
        "text/javascript; charset=utf-8"
      when ".css"
        "text/css; charset=utf-8"
      when ".json", ".map"
        "application/json; charset=utf-8"
      when ".wasm"
        "application/wasm"
      when ".ttf"
        "font/ttf"
      when ".otf"
        "font/otf"
      when ".woff"
        "font/woff"
      when ".woff2"
        "font/woff2"
      when ".ico"
        "image/x-icon"
      when ".txt", ".symbols"
        "text/plain; charset=utf-8"
      else
        "application/octet-stream"
      end
    end

    def write_http_response(socket, status, content_type, body, binary: false)
      reason = {
        200 => "OK",
        403 => "Forbidden",
        404 => "Not Found",
        414 => "URI Too Long",
        431 => "Request Header Fields Too Large",
        500 => "Internal Server Error"
      }[status] || "OK"

      body_str = binary ? body : body.to_s
      length = body_str.bytesize

      socket.write("HTTP/1.1 #{status} #{reason}\r\n")
      socket.write("Content-Type: #{content_type}\r\n")
      socket.write("Content-Length: #{length}\r\n")
      socket.write("Connection: close\r\n")
      socket.write("\r\n")
      socket.write(body_str)
    end

    def send_handshake_response(socket, key)
      accept = [Digest::SHA1.digest("#{key}#{WEBSOCKET_GUID}")].pack("m0")

      socket.write("HTTP/1.1 101 Switching Protocols\r\n")
      socket.write("Upgrade: websocket\r\n")
      socket.write("Connection: Upgrade\r\n")
      socket.write("Sec-WebSocket-Accept: #{accept}\r\n")
      socket.write("\r\n")
    end

    def remove_session(ws)
      return unless ws

      @sessions_mutex.synchronize do
        @sessions.delete(ws.session_key)
        @crashed_sessions.delete(ws.session_key)
      end
    end

    def register_connection(ws)
      return unless ws

      @connections_mutex.synchronize do
        @connections[ws.session_key] = ws
      end
    end

    def unregister_connection(ws)
      return unless ws

      @connections_mutex.synchronize do
        @connections.delete(ws.session_key)
      end
    end

    def handle_message(ws, raw)
      action, payload = decode_incoming(raw)
      payload ||= {}

      warn "incoming action=#{action.inspect}" if ENV["RUFLET_DEBUG"] == "1"

      case action
      when Protocol::ACTIONS[:register_client], Protocol::ACTIONS[:register_web_client]
        on_register_client(ws, payload)
      when Protocol::ACTIONS[:control_event], Protocol::ACTIONS[:page_event_from_web]
        on_control_event(ws, payload)
      when Protocol::ACTIONS[:update_control], Protocol::ACTIONS[:update_control_props]
        on_update_control(ws, payload)
      when Protocol::ACTIONS[:invoke_control_method]
        on_invoke_control_method(ws, payload)
      when Protocol::ACTIONS[:python_output]
        nil
      else
        raise "Unknown action: #{action.inspect}"
      end
    rescue StandardError => e
      # A per-message handler error (e.g. an event callback that renders a
      # control the runtime does not implement) must not tear down the whole
      # WebSocket connection — that would disconnect the client on every
      # navigation. Log it and keep the session alive.
      warn "[embedded server] handle_message error: #{e.class}: #{e.message}"
      if ENV["RUFLET_DEBUG"] == "1"
        warn e.backtrace.join("\n") if e.backtrace
      else
        warn_app_location(e)
      end
      report_runtime_error(e, "handle_message")
    end

    def report_runtime_error(error, context)
      path = ENV["RUFLET_RUNTIME_ERROR_FILE"].to_s
      return if path.empty?

      lines = ["#{context}: #{error.class}: #{error.message}"]
      lines.concat(error.backtrace) if error.backtrace
      File.open(path, "w") { |file| file.write(lines.join("\n")) }
    rescue StandardError => report_error
      warn "runtime error reporting failed: #{report_error.class}: #{report_error.message}"
    end

    def decode_incoming(raw)
      parsed = normalize_incoming(Ruflet::WireCodec.unpack(raw.to_s.b))

      if parsed.is_a?(Array) && parsed.length >= 2
        return [parsed[0], parsed[1]]
      end

      if parsed.is_a?(Hash)
        action = parsed["action"] || parsed[:action]
        payload = parsed["payload"] || parsed[:payload]
        return [action, payload] unless action.nil?

        if (parsed.key?("target") || parsed.key?(:target)) && (parsed.key?("name") || parsed.key?(:name))
          return [Protocol::ACTIONS[:control_event], parsed]
        end
      end

      raise "Unsupported payload format"
    end

    # This and normalize_event_data loop with while, not map or
    # each_with_object, so each level of nesting costs one call. The embedded
    # mruby VM allows 512 nested calls, and the block forms overflowed at
    # 102 levels, below WireCodec::MAX_NESTING_DEPTH.
    def normalize_incoming(value)
      case value
      when String
        value.dup.force_encoding("UTF-8")
      when Integer, Float, TrueClass, FalseClass, NilClass
        value
      when Symbol
        value.to_s
      when Array
        out = []
        index = 0
        while index < value.length
          out << normalize_incoming(value[index])
          index += 1
        end
        out
      when Hash
        out = {}
        pairs = value.to_a
        index = 0
        while index < pairs.length
          key, entry = pairs[index]
          out[key.to_s] = normalize_incoming(entry)
          index += 1
        end
        out
      else
        value.to_s
      end
    end

    def on_register_client(ws, payload)
      normalized = Protocol.normalize_register_payload(payload)
      session_id = normalized["session_id"].to_s.empty? ? pseudo_uuid : normalized["session_id"]

      register_session(ws, session_id, normalized)
    end

    # Renders a new Page for the session and answers its register_client.
    def register_session(ws, session_id, client_details)
      # Run the app block BEFORE responding and ship the complete state in the
      # register response (page_patch), like Flet. The client merges that map
      # by control id, keeping existing instances alive — required for
      # reconnecting clients (backend restarts) whose control store persists.
      # Incremental op patches sent during the block are superseded by the
      # full state and dropped; everything else is flushed afterwards. Once
      # the render has raised, nothing is held: its page never registers
      # (rerun_first_render gives the session a new one).
      registered = false
      crashed = false
      buffered = []
      page = Page.new(
        session_id: session_id,
        client_details: client_details,
        sender: lambda do |action, msg_payload|
          if registered
            send_message(ws, action, msg_payload)
          elsif !crashed
            buffered << [action, msg_payload]
          end
        end
      )

      page.title = "Ruflet App"

      @sessions_mutex.synchronize do
        @sessions[ws.session_key] = page
      end

      @app_block.call(page)

      page_patch = page.respond_to?(:register_page_patch) ? page.register_page_patch : {}
      response = begin
        Protocol.register_response(session_id: session_id, page_patch: page_patch)
      rescue ArgumentError
        # Older ruflet_core without the page_patch parameter.
        page_patch = {}
        Protocol.register_response(session_id: session_id)
      end
      initial_response = [
        Protocol::ACTIONS[:register_client],
        response
      ]
      ws.send_binary(Ruflet::WireCodec.pack(initial_response))
      registered = true
      @sessions_mutex.synchronize { @crashed_sessions.delete(ws.session_key) }

      buffered.each do |action, msg_payload|
        next if action == Protocol::ACTIONS[:patch_control]

        send_message(ws, action, msg_payload)
      end
      page.update if page_patch.empty?
    rescue StandardError => e
      crashed = true
      buffered.clear
      @sessions_mutex.synchronize do
        @crashed_sessions[ws.session_key] = true if page && @sessions[ws.session_key].equal?(page)
      end
      send_message(ws, Protocol::ACTIONS[:session_crashed], { "message" => session_crashed_message(e) })
      raise e
    end

    # The error a client whose session crashed shows. Under `ruflet run`
    # (RUFLET_TARGET is set) it also says where: the engine shows the lines
    # after the first as the error's details.
    def session_crashed_message(error)
      message = error.message
      return message if ENV["RUFLET_TARGET"].to_s.empty?

      frame = begin
        app_frame(error)
      rescue StandardError
        nil
      end
      frame ? "#{message}\n#{error.class} at #{frame}" : "#{message}\n#{error.class}"
    end

    # Normalized like Ruflet::ConnectionProtocol does, so both receivers treat
    # a reply the same way. Shipped clients send call_id/result/error, which
    # this passes through unchanged. The normalizer also takes callId for a
    # missing call_id and value for a missing result; no shipped client sends
    # either.
    def on_invoke_control_method(ws, payload)
      page = fetch_page(ws)
      page.handle_invoke_method_result(Protocol.normalize_invoke_method_result_payload(payload))
    end

    def on_control_event(ws, payload)
      event = Protocol.normalize_control_event_payload(payload)
      page = fetch_page(ws)
      return if event["target"].nil? || event["name"].to_s.empty?

      page.dispatch_event(
        target: event["target"],
        name: event["name"],
        data: normalize_event_data(event["data"])
      )
    end

    def on_update_control(ws, payload)
      update = Protocol.normalize_update_control_payload(payload)
      page = fetch_page(ws)
      return if update["id"].nil?

      page.apply_client_update(update["id"], update["props"] || {})
    end

    def fetch_page(ws)
      page = @sessions_mutex.synchronize { @sessions[ws.session_key] }
      raise "Session not found" unless page

      page
    end

    def normalize_event_data(value)
      case value
      when Hash
        out = {}
        pairs = value.to_a
        index = 0
        while index < pairs.length
          key, entry = pairs[index]
          out[key.to_sym] = normalize_event_data(entry)
          index += 1
        end
        out
      when Array
        out = []
        index = 0
        while index < value.length
          out << normalize_event_data(value[index])
          index += 1
        end
        out
      else
        value
      end
    end

    def send_message(ws, action, payload)
      return if ws.nil? || ws.closed?

      message = [action, payload]
      packed = Ruflet::WireCodec.pack(message)
      ws.send_binary(packed)
    rescue StandardError => e
      unless disconnect_error?(e)
        warn "send error: #{e.class}: #{e.message}"
      end
      remove_session(ws)
      unregister_connection(ws)
      ws&.close
    end

    def disconnect_error?(error)
      return true if error.is_a?(IOError)
      return true if error.is_a?(Errno::EPIPE)
      return true if error.is_a?(Errno::ECONNRESET)
      return true if error.is_a?(Errno::ECONNABORTED)
      return true if error.is_a?(Errno::ENOTCONN)
      return true if error.is_a?(Errno::ESHUTDOWN)
      return true if error.is_a?(Errno::EBADF)
      return true if error.is_a?(Errno::EINVAL)

      false
    end

    def pseudo_uuid
      rnd = (rand(0..0xffff) << 16) | rand(0..0xffff)
      "%08x-%04x-%04x-%04x-%012x" % [
        rnd,
        rand(0..0xffff),
        rand(0..0xffff),
        rand(0..0xffff),
        (rand(0..0xffff) << 32) | (rand(0..0xffff) << 16) | rand(0..0xffff)
      ]
    end
  end
end
