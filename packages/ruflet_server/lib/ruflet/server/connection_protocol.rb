# frozen_string_literal: true

require_relative "limits"
require_relative "connection_deadlines"
require_relative "web_socket_connection"
require_relative "session_id"

module Ruflet
  # Transport-agnostic implementation of the Ruflet wire protocol: one
  # connection loop shared by every server that speaks to Flutter clients.
  #
  # The standalone TCP server (Ruflet::Server) and host-server adapters such
  # as ruflet_rails' Rack-hijack endpoint include this module and provide
  # only their transport plus the integration hooks below — the protocol
  # itself is never reimplemented.
  #
  # Includers must initialize:
  #   @app_block       — proc invoked with the Page on first registration
  #   @sessions        — Hash mapping connection key => Page
  #   @sessions_mutex  — Mutex guarding @sessions
  module ConnectionProtocol
    # ------------------------------------------------------------------
    # Integration hooks (override in the including server as needed).
    # ------------------------------------------------------------------

    # Called when a connection enters the protocol loop.
    def connection_opened(ws); end

    # Called when a connection leaves the protocol loop.
    def connection_closed(ws); end

    # Return an existing Page to resume for this session id, or nil to
    # create a fresh one (hosts with a session registry override this).
    def resume_session(_session_id)
      nil
    end

    # Return false to refuse a client's request to resume the session it
    # names: the connection then gets a fresh Page under a new session id,
    # as if it had sent no id. ruflet_rails refuses while the socket that
    # owns the session still answers, so a second live client (a duplicated
    # browser tab copies the id) neither shares nor takes over that Page.
    def allow_resume?(_session_id, _ws)
      true
    end

    # Called after a Page is stored for a connection.
    def session_stored(page, ws); end

    # Called after a Page is removed for a connection.
    def session_removed(page, ws); end

    # Called before a control event is dispatched to the Page.
    def before_dispatch_event(ws, event); end

    # Called when application code raises while an event is dispatched (an
    # on_click, a validator, a page.on_route_change ...). The error is logged
    # and the connection stays open, as in Ruflet::Server: one failing
    # handler must not send session_crashed, close the socket and make the
    # client re-register into a fresh session.
    def handler_error(_ws, error)
      log_connection_error(error)
    end

    def log_connection_error(error)
      warn "server error: #{error.class}: #{error.message}"
      warn error.backtrace.join("\n") if error.backtrace
    end

    # Seconds an upgraded WebSocket may stay silent before it is closed;
    # real clients register at once. nil or 0 disables the deadline.
    def registration_timeout_seconds
      ConnectionDeadlines::REGISTER_TIMEOUT_SECONDS
    end

    # ------------------------------------------------------------------
    # Transport entry points.
    # ------------------------------------------------------------------

    # For hosts that already performed the HTTP upgrade (Rack hijack, the
    # embedded runtime, tests with socket pairs).
    def handle_upgraded_socket(io)
      ws = Ruflet::WebSocketConnection.new(io)
      ConnectionDeadlines.shared&.watch(ws.session_key, registration_timeout_seconds) { ws.close }
      run_connection(ws)
    end

    def run_connection(ws)
      connection_opened(ws)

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

      # close_connection logs a message-limit error itself.
      log_connection_error(e) unless e.equal?(message_limit_error_of(ws))
      send_message(ws, Protocol::ACTIONS[:session_crashed], { "message" => e.message.to_s.dup.force_encoding("UTF-8") })
    ensure
      ConnectionDeadlines.shared&.cancel(ws.session_key) if awaiting_first_message && ws
      close_connection(ws)
    end

    def close_connection(ws)
      return unless ws

      end_pending_invokes_after_message_limit(ws)
      remove_session(ws)
      connection_closed(ws)
      ws.close
    end

    # When the client sent more than RUFLET_MAX_MESSAGE_BYTES, say so and
    # end the invokes waiting on that client instead of leaving them
    # waiting for a reply that cannot arrive. Runs inside close_connection,
    # so a host that wraps it (ruflet_rails runs it in the Rails executor)
    # runs the on_result callbacks the same way.
    def end_pending_invokes_after_message_limit(ws)
      error = message_limit_error_of(ws)
      return unless error

      log_connection_error(error)
      page = @sessions_mutex.synchronize { @sessions[ws.session_key] }
      page.fail_pending_invokes!(error.message) if page.respond_to?(:fail_pending_invokes!)
    rescue StandardError => e
      log_connection_error(e)
    end

    def message_limit_error_of(ws)
      ws.respond_to?(:message_limit_error) ? ws.message_limit_error : nil
    end

    # ------------------------------------------------------------------
    # Protocol core.
    # ------------------------------------------------------------------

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
        # Flet clients can emit this legacy diagnostic action. It carries no
        # server-side state, but it is a valid wire message and must not be
        # treated as a protocol error or tear down host-adapter connections.
        nil
      else
        raise "Unknown action: #{action.inspect}"
      end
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
      session_id = normalized["session_id"]
      if session_id.to_s.empty?
        session_id = pseudo_uuid
      elsif !allow_resume?(session_id, ws)
        normalized = normalized.merge("session_id" => nil)
        session_id = pseudo_uuid
      end

      page = resume_session(session_id)
      first_registration = page.nil?

      if page
        attach_sender(page, ws)
        page.prepare_for_reconnect!
      else
        page = Page.new(
          session_id: session_id,
          client_details: normalized,
          sender: sender_for(ws)
        )
        page.title = "Ruflet App"
      end

      @sessions_mutex.synchronize { @sessions[ws.session_key] = page }
      session_stored(page, ws)

      initial_response = [
        Protocol::ACTIONS[:register_client],
        register_response_for(page, session_id)
      ]
      ws.send_binary(Ruflet::WireCodec.pack(initial_response))

      @app_block.call(page) if first_registration
      page.update
    rescue StandardError => e
      send_message(ws, Protocol::ACTIONS[:session_crashed], { "message" => e.message.to_s })
      raise
    end

    # The register reply carries the page's overlay, services and dialogs
    # containers as its page_patch (Page#register_containers_patch). The
    # client merges a page_patch by control id, so a client that reconnects
    # with its old control tree keeps its container instances, which its View
    # looks up only once. Sent in the first op patch instead, as before, they
    # replaced those instances, and no dialog, snack bar or bottom sheet
    # showed again on that client. The rest of the page still follows as op
    # patches while the app block renders it, so first paint stays
    # progressive.
    def register_response_for(page, session_id)
      return Protocol.register_response(session_id: session_id) unless page.respond_to?(:register_containers_patch)

      Protocol.register_response(session_id: session_id, page_patch: page.register_containers_patch)
    end

    def on_control_event(ws, payload)
      event = Protocol.normalize_control_event_payload(payload)
      page = fetch_page(ws)
      return if event["target"].nil? || event["name"].to_s.empty?

      attach_sender(page, ws)
      before_dispatch_event(ws, event)
      begin
        page.dispatch_event(
          target: event["target"],
          name: event["name"],
          data: normalize_event_data(event["data"])
        )
      rescue StandardError => e
        handler_error(ws, e)
        nil
      end
    end

    def on_update_control(ws, payload)
      update = Protocol.normalize_update_control_payload(payload)
      page = fetch_page(ws)
      return if update["id"].nil?

      attach_sender(page, ws)
      page.apply_client_update(update["id"], update["props"] || {})
    end

    def on_invoke_control_method(ws, payload)
      page = fetch_page(ws)
      attach_sender(page, ws)
      page.handle_invoke_method_result(Protocol.normalize_invoke_method_result_payload(payload))
    end

    def fetch_page(ws)
      page = @sessions_mutex.synchronize { @sessions[ws.session_key] }
      raise "Session not found" unless page

      page
    end

    def remove_session(ws)
      return unless ws

      page = @sessions_mutex.synchronize { @sessions.delete(ws.session_key) }
      session_removed(page, ws) if page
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

      ws.send_binary(Ruflet::WireCodec.pack([action, payload]))
    rescue StandardError => e
      log_connection_error(e) unless disconnect_error?(e)
      remove_session(ws)
      connection_closed(ws)
      nil
    end

    def sender_for(ws)
      lambda do |action, msg_payload|
        send_message(ws, action, msg_payload)
      end
    end

    def attach_sender(page, ws)
      page.instance_variable_set(:@sender, sender_for(ws))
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
      Ruflet::SessionId.generate
    end
  end
end
