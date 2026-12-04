# frozen_string_literal: true

require_relative "event"
require "ruflet_protocol"
require_relative "control"
require_relative "page_registry"
require_relative "ui/widget_builder"
require_relative "ui/control_factory"
require_relative "ui/service_types"
require_relative "types/device_info"
require_relative "icons/material_icon_lookup"
require_relative "icons/cupertino_icon_lookup"
require "set"
require "cgi"
require "uri"
require "thread"
require "timeout"

module Ruflet
  class Page
    # Older and embedded clients may omit this capability from registration.
    # Ruflet applications should still be able to branch on `page.web` just as
    # they do with a full desktop client.
    def web
      !!(@client_details && @client_details["web"])
    end

    alias web? web

    class SharedPreferencesService
      def initialize(page)
        @page = page
      end

      def set(key, value, timeout: 10, on_result: nil)
        invoke("set", { "key" => key, "value" => value }, timeout: timeout, on_result: on_result)
      end

      def get(key, timeout: 10, on_result: nil)
        invoke("get", { "key" => key }, timeout: timeout, on_result: on_result)
      end

      def contains_key(key, timeout: 10, on_result: nil)
        invoke("contains_key", { "key" => key }, timeout: timeout, on_result: on_result)
      end

      def get_keys(key_prefix, timeout: 10, on_result: nil)
        invoke("get_keys", { "key_prefix" => key_prefix }, timeout: timeout, on_result: on_result)
      end

      def remove(key, timeout: 10, on_result: nil)
        invoke("remove", { "key" => key }, timeout: timeout, on_result: on_result)
      end

      def clear(timeout: 10, on_result: nil)
        invoke("clear", nil, timeout: timeout, on_result: on_result)
      end

      private

      def invoke(method_name, args, timeout:, on_result:)
        @page.__send__(:invoke_shared_preferences, method_name, args: args, timeout: timeout, on_result: on_result)
      end
    end

    class WakelockService
      def initialize(page)
        @page = page
      end

      def enable(timeout: 10, on_result: nil)
        invoke("enable", timeout: timeout, on_result: on_result)
      end

      def disable(timeout: 10, on_result: nil)
        invoke("disable", timeout: timeout, on_result: on_result)
      end

      def is_enabled(timeout: 10, on_result: nil)
        invoke("is_enabled", timeout: timeout, on_result: on_result)
      end

      private

      def invoke(method_name, timeout:, on_result:)
        @page.__send__(:invoke_wakelock, method_name, timeout: timeout, on_result: on_result)
      end
    end

    class FlashlightService
      def initialize(page)
        @page = page
      end

      def on(timeout: 10, on_result: nil)
        invoke("on", timeout: timeout, on_result: on_result)
      end

      def off(timeout: 10, on_result: nil)
        invoke("off", timeout: timeout, on_result: on_result)
      end

      def is_available(timeout: 10, on_result: nil)
        invoke("is_available", timeout: timeout, on_result: on_result)
      end

      private

      def invoke(method_name, timeout:, on_result:)
        @page.__send__(:invoke_flashlight, method_name, timeout: timeout, on_result: on_result)
      end
    end

    class ScreenBrightnessService
      def initialize(page)
        @page = page
      end

      %w[
        can_change_system_screen_brightness
        get_application_screen_brightness
        get_system_screen_brightness
        is_animate
        is_auto_reset
        reset_application_screen_brightness
      ].each do |method_name|
        define_method(method_name) do |timeout: 10, on_result: nil|
          invoke(method_name, nil, timeout: timeout, on_result: on_result)
        end
      end

      def set_animate(animate, timeout: 10, on_result: nil)
        invoke("set_animate", { "value" => animate }, timeout: timeout, on_result: on_result)
      end

      def set_auto_reset(auto_reset, timeout: 10, on_result: nil)
        invoke("set_auto_reset", { "value" => auto_reset }, timeout: timeout, on_result: on_result)
      end

      def set_application_screen_brightness(brightness, timeout: 10, on_result: nil)
        invoke("set_application_screen_brightness", { "value" => brightness }, timeout: timeout, on_result: on_result)
      end

      def set_system_screen_brightness(brightness, timeout: 10, on_result: nil)
        invoke("set_system_screen_brightness", { "value" => brightness }, timeout: timeout, on_result: on_result)
      end

      private

      def invoke(method_name, args, timeout:, on_result:)
        @page.__send__(:invoke_screen_brightness, method_name, args: args, timeout: timeout, on_result: on_result)
      end
    end

    # The built-in page props that travel on the Page control's patch.
    # Features register theirs (Registry.register_prop); Registry.prop_keys
    # lists the built-in and the registered ones.
    PAGE_PROP_KEYS = %w[dark_theme fonts route rtl show_semantics_debugger theme theme_mode theme_animation_style title vertical_alignment horizontal_alignment scroll].freeze
    DIALOG_PROP_KEYS = %w[dialog snack_bar bottom_sheet].freeze

    # Wire ids of the page's internal overlay, services and dialogs
    # containers. They are fixed, like the page (1), its window (2) and the
    # implicit view (20), and below the first id the allocator hands out
    # (100). A client that reconnects keeps its control tree and merges the
    # new Page's containers into it by id. Taken from the allocator, these
    # ids moved with the content registered before them (a route that renders
    # more rows), so the new containers replaced the client's instances, and
    # the client's View, which looks them up once, never showed a dialog,
    # snack bar or bottom sheet again.
    OVERLAY_WIRE_ID = 3
    SERVICES_WIRE_ID = 4
    DIALOGS_WIRE_ID = 5
    INTERNAL_CONTAINER_KEYS = %w[_overlay _services _dialogs].freeze

    # Seed the registries (page_registry.rb) with the built-in entries.
    # vertical_alignment, horizontal_alignment and scroll lay out the page
    # View's body, so the View mirrors them.
    PAGE_PROP_KEYS.each do |key|
      Registry.register_prop(key, view: key == "vertical_alignment" || key == "horizontal_alignment" || key == "scroll")
    end
    # No built-in event: Page#on flags View events only (the client sends
    # route_change and view_pop without a flag).
    # The client methods Page's own methods invoke, and who answers them.
    Registry.register_method("get_device_info", target: :page)
    Registry.register_method("set_allowed_device_orientations", target: :page)
    Registry.register_method("show_drawer", target: :top_view)
    Registry.register_method("close_drawer", target: :top_view)
    Registry.register_method("show_end_drawer", target: :top_view)
    Registry.register_method("close_end_drawer", target: :top_view)
    Registry.register_method("scroll_to", target: :root_view)

    # RufletServices entries that render in the layout (compact DSL names).
    # The engine registers Camera with createWidget, not createService.
    VISUAL_SERVICE_TYPES = %w[camera].freeze
    # Overlays the page presents with page.open / show_dialog / dialog= /
    # snack_bar= / bottom_sheet= rather than laying them out. Picker,
    # TimerPicker and ActionSheet are not here: the engine renders them inline,
    # as it does a DatePicker sent with inline: true (see presented_control?).
    PRESENTED_OVERLAY_TYPES = %w[
      AboutDialog AlertDialog Banner BottomSheet DatePicker DateRangePicker SnackBar TimePicker
    ].freeze
    # Wire types that are never laid out as children: the overlays above plus
    # every wire type the engine registers as a service
    # (Ruflet::UI::ServiceTypes::ENGINE_SERVICE_TYPES, generated from the
    # engine's createService registrations, extensions included). DSL blocks do
    # not capture these implicitly (see Ruflet::UI::PropControls.attach).
    # Explicit children (controls:/children:) and a block's return value still
    # place one in a layout. Keyed on wire type, so Cupertino aliases such as
    # cupertino_alert_dialog (wire "AlertDialog") are covered.
    PRESENTED_TYPES = (PRESENTED_OVERLAY_TYPES + Ruflet::UI::ServiceTypes::ENGINE_SERVICE_TYPES.keys)
      .each_with_object({}) { |wire, types| types[wire] = true }.freeze

    # A DatePicker sent with inline: true (cupertino_date_picker, which
    # defaults to it, or date_picker(inline: true)) is drawn in place by the
    # engine, so it is laid out like any other control, not presented.
    def self.presented_control?(control)
      return false unless PRESENTED_TYPES.key?(control.wire_type)

      !inline_overlay?(control)
    end

    # An overlay built with inline: true renders in place instead of being
    # presented, so it is laid out like any other control. Today that is the
    # DatePicker: cupertino_date_picker sends inline: true by default and
    # date_picker(inline: true) opts in; a plain date_picker stays the dialog.
    def self.inline_overlay?(control)
      control.props["inline"] == true && PRESENTED_OVERLAY_TYPES.include?(control.wire_type)
    end
    PAGE_ADD_RESERVED_KEYS = %i[appbar bottom_appbar floating_action_button navigation_bar dialog snack_bar bottom_sheet].freeze
    WIDGET_HELPER_METHODS = (
      Ruflet::UI::MaterialControlMethods.instance_methods(false) +
      Ruflet::UI::CupertinoControlMethods.instance_methods(false) +
      %i[control widget]
    ).map(&:to_s).uniq.freeze

    attr_reader :session_id, :client_details, :views, :window

    def initialize(session_id:, client_details:, sender:)
      @session_id = session_id
      @client_details = client_details
      @sender = sender
      @control_index = {}
      @wire_index = {}
      @mounted_forms = []
      @next_wire_id = 100
      @view_id = 20
      @root_controls = []
      @views = []
      @dialogs = []
      # The client's _dialogs.controls as last published, and the dialogs in
      # it the client reported closed (see #dialogs_list_changes).
      @published_dialogs = nil
      @client_closed_dialogs = []
      @overlay_container_mounted = false
      @dialogs_container_mounted = false
      @services_container_mounted = false
      @containers_await_view_patch = false
      @visual_service_controls = {}
      @page_event_handlers = {}
      @view_props = {}
      @page_props = { "route" => (client_details["route"] || "/") }
      @published_control_states = {}
      @published_shell_state = nil
      @window = build_client_window(client_details["window"])
      @page_props["window"] = @window
      @overlay_container = Ruflet::Control.new(
        type: "overlay",
        id: "_overlay",
        controls: []
      )
      @services_container = Ruflet::Control.new(
        type: "service_registry",
        id: "_services",
        "_services": [],
        "_internals": { "uid" => Ruflet::Control.generate_id }
      )
      @dialogs_container = Ruflet::Control.new(
        type: "dialogs",
        id: "_dialogs",
        controls: []
      )
      @overlay_container.wire_id = OVERLAY_WIRE_ID
      @services_container.wire_id = SERVICES_WIRE_ID
      @dialogs_container.wire_id = DIALOGS_WIRE_ID
      @invoke_waiters = {}
      @invoke_callbacks = {}
      @invoke_waiters_mutex = Mutex.new
      # Messages a hot reload holds back (see reload_transaction); nil while
      # nothing is held.
      @held_messages = nil
      @held_messages_mutex = Mutex.new
      @reload_transaction = nil
      @shared_preferences_proxy = SharedPreferencesService.new(self)
      @wakelock_proxy = WakelockService.new(self)
      @flashlight_proxy = FlashlightService.new(self)
      @screen_brightness_proxy = ScreenBrightnessService.new(self)
      refresh_overlay_container!
      refresh_services_container!
      refresh_dialogs_container!
    end

    def set_view_props(props)
      split_props(normalize_props(props || {}))
      self
    end

    def title
      @page_props["title"]
    end

    def title=(value)
      @page_props["title"] = value
    end

    def route
      @page_props["route"]
    end

    def route=(value)
      @page_props["route"] = value
    end

    # A resumed Page keeps its Ruby controls and event handlers, but a newly
    # connected client has not mounted any of that state yet. Invalidate only
    # the client-side publication snapshot so the next update sends the full
    # page shell, including the internal overlay, dialog, and service roots
    # (unless register_containers_patch sends those roots first, as
    # Ruflet::ConnectionProtocol does).
    def prepare_for_reconnect!
      @overlay_container_mounted = false
      @dialogs_container_mounted = false
      @services_container_mounted = false
      @containers_await_view_patch = false
      @published_shell_state = nil
      forget_published_dialogs!
      self
    end

    def vertical_alignment
      @page_props["vertical_alignment"] || @view_props["vertical_alignment"]
    end

    def vertical_alignment=(value)
      v = normalize_value("vertical_alignment", value)
      @page_props["vertical_alignment"] = v
      @view_props["vertical_alignment"] = v
    end

    def horizontal_alignment
      @page_props["horizontal_alignment"] || @view_props["horizontal_alignment"]
    end

    def horizontal_alignment=(value)
      v = normalize_value("horizontal_alignment", value)
      @page_props["horizontal_alignment"] = v
      @view_props["horizontal_alignment"] = v
    end

    def bgcolor
      @view_props["bgcolor"]
    end

    def bgcolor=(value)
      @view_props["bgcolor"] = normalize_value("bgcolor", value)
    end

    def add(control)
      if control.is_a?(Hash) && (control.keys.map(&:to_sym) & PAGE_ADD_RESERVED_KEYS).any?
        raise ArgumentError, "Page#add accepts only controls; assign page.appbar, page.floating_action_button, dialogs, or other page properties before calling add"
      end

      raise ArgumentError, "Page#add accepts exactly one control" unless control.is_a?(Control)

      replace_root_controls(@root_controls + [control])
      self
    end

    def controls
      @root_controls
    end

    def controls=(value)
      replace_root_controls(Array(value).flatten.compact)
      self
    end

    def insert(at, *controls)
      @root_controls.insert(at.to_i, *controls.flatten.compact)
      send_view_patch
      self
    end

    def remove(*controls)
      controls.flatten.each { |control| @root_controls.delete(control) }
      send_view_patch
      self
    end

    def remove_at(index)
      @root_controls.delete_at(index.to_i)
      send_view_patch
      self
    end

    def clean
      replace_root_controls([])
      self
    end

    # Complete page state as a property map for the register_client response
    # (Flet's page_patch). The client applies this through Control.update,
    # which merges by control id and keeps existing instances alive — the only
    # patch path that survives a re-register on a client with prior state
    # (reconnect after a backend restart). The op-based view patch replaces
    # control instances and detaches containers on such clients.
    def register_page_patch
      refresh_control_indexes!
      patch = { "views" => build_view_patches }
      @page_props.each { |key, value| patch[key] = serialize_patch_value(value) }
      @overlay_container_mounted = true if @overlay_container.wire_id
      @dialogs_container_mounted = true if @dialogs_container.wire_id
      @services_container_mounted = true if @services_container.wire_id
      record_published_dialogs! if patch.key?("_dialogs")
      capture_published_wire_state!
      patch
    end

    # Only the internal overlay, services and dialogs containers, as a
    # property map for a register_client reply that op patches follow
    # (Ruflet::ConnectionProtocol, which ruflet_rails runs, sends the rest of
    # the page as the app block renders it). Like register_page_patch, the
    # client merges this map by control id, so a client that reconnects with
    # its old tree keeps its container instances; sent in an op patch
    # instead, each container replaces its client-side instance and detaches
    # it. Marks the containers mounted, so later view patches leave them out,
    # and records what they hold for page.update; the first view patch after
    # it also sends what changed in them meanwhile without being sent
    # (unsent_container_change?). The page shell is not published here: the
    # next page.update still sends the views.
    def register_containers_patch
      refresh_control_indexes!
      patch = {}
      @page_props.each do |key, value|
        patch[key] = serialize_patch_value(value) if INTERNAL_CONTAINER_KEYS.include?(key)
      end
      @overlay_container_mounted = true
      @dialogs_container_mounted = true
      @services_container_mounted = true
      @containers_await_view_patch = true
      # The client's dialogs list is now the one sent here, so later dialog
      # changes go out as list operations (see dialogs_list_changes).
      record_published_dialogs!
      capture_published_control_tree!(@overlay_container)
      capture_published_control_tree!(@services_container)
      capture_published_control_tree!(@dialogs_container)
      patch
    end

    # Page props that must survive a hot reload: the route (kept on purpose),
    # the client-reported window, and the internal overlay/services/dialogs
    # containers (kept mounted so the client keeps their bindings).
    RELOAD_PRESERVED_PAGE_PROPS = %w[route window _overlay _dialogs _services].freeze

    # Quietly clears session content and page chrome so a reloaded app block
    # can re-render on this same Page without recreating it. The page object
    # must survive a hot reload: a new Page re-sends the internal
    # overlay/service/dialogs containers, which replaces their client-side
    # instances and detaches them (see build_page_patch_ops) — after that,
    # dialog and service patches are silently ignored by the client.
    #
    # Chrome (appbar, drawer, FAB, bgcolor, title, ...) lives in @view_props
    # and @page_props. If the reloaded block no longer sets a piece of chrome,
    # the previous run's value would linger, so both are cleared here. The
    # view is fully rebuilt on the next patch, which drops any @view_props not
    # re-set; page-level props merge on the client, so finalize_reload! sends
    # explicit nils for the ones that disappeared. Sends nothing itself.
    def reset_for_reload!
      @root_controls = []
      @views = []
      @dialogs = []
      @dialog = nil
      @snack_bar = nil
      @bottom_sheet = nil
      @route_change_seen_since_reset = false
      # The reloaded app block registers its page handlers again; one it no
      # longer sets must stop running, like the chrome it no longer sets.
      @page_event_handlers.clear

      @reload_prior_page_prop_keys = @page_props.keys - RELOAD_PRESERVED_PAGE_PROPS
      @view_props = {}
      @page_props = @page_props.select { |key, _| RELOAD_PRESERVED_PAGE_PROPS.include?(key) }
      @page_props["route"] ||= (@client_details["route"] || "/")
      @page_props["window"] ||= @window
      @overlay_container.children.clear
      refresh_overlay_container!
      refresh_services_container!
      refresh_dialogs_container!
      self
    end

    # Called after the reloaded app block ran, before the reload view patch.
    # Page-level props merge on the client (the Page control is not recreated),
    # so chrome the reloaded block dropped must be sent as an explicit nil or
    # it lingers. View props need no such treatment: the View is rebuilt
    # wholesale from @view_props. Also flushes the overlay container, which
    # stays mounted and is skipped by a plain view patch.
    def finalize_reload!
      keys = @reload_prior_page_prop_keys
      if keys
        (keys - @page_props.keys).each { |key| @page_props[key] = nil }
        @reload_prior_page_prop_keys = nil
      end
      push_overlay_update!
      self
    end

    # Called after the reloaded app block ran. The route survives a reload
    # (page props are kept), but the client only sends its route_change event
    # at connect time — apps that render routes exclusively inside
    # on_route_change would be stuck on stale content after a reload. Replay
    # the event for them, unless the block already routed itself (page.go).
    def replay_route_after_reload!
      return self if @route_change_seen_since_reset
      return self unless @page_event_handlers["route_change"].respond_to?(:call)

      dispatch_page_event(name: "route_change", data: @page_props["route"])
      self
    end

    # Page state a failed hot reload does not put back: the transport and
    # what it holds, pending invoke waits and callbacks (other threads may be
    # waiting on them), and the wire id counter, so ids stay unique even for
    # controls the failed render built.
    RELOAD_UNRESTORED_STATE = %i[
      @sender @held_messages @held_messages_mutex @reload_transaction
      @next_wire_id @invoke_waiters @invoke_callbacks @invoke_waiters_mutex
    ].freeze

    # Runs a hot reload of this page (the block: reset_for_reload!, the app
    # block, finalize_reload!, ...) as one unit. What the page sends while it
    # runs is held back and goes out, in the same order, once the block
    # returns. If the block raises, the held messages are dropped and the
    # page is put back as it was before, so the client keeps the last working
    # UI and the page still matches what the client shows; the error is
    # raised again.
    #
    # A synchronous invoke (invoke_sync and the *_sync helpers) waits for the
    # client's reply, so it sends what is held first and the rest of the
    # reload goes out as it runs, as without a transaction. A reload that
    # raises after that leaves the page as the failed render left it.
    def reload_transaction
      if @reload_transaction
        yield self
        return self
      end

      transaction = @reload_transaction = { state: capture_reload_state, committed: false }
      @held_messages_mutex.synchronize { @held_messages = [] }
      completed = false
      begin
        yield self
        completed = true
      ensure
        @reload_transaction = nil
        if completed || transaction[:committed]
          release_held_messages!
        else
          @held_messages_mutex.synchronize { @held_messages = nil }
          restore_reload_state!(transaction[:state])
        end
      end
      self
    end

    def overlay
      @overlay_container.children
    end

    def overlay=(value)
      @overlay_container.children.replace(Array(value).flatten.compact)
      push_overlay_update!
      self
    end

    def get_control(id)
      refresh_control_indexes!
      resolve_control(id)
    end

    def views=(value)
      @views = Array(value).compact
      self
    end

    def services
      @services_container.props["_services"] ||= []
    end

    def services=(value)
      @services_container.props["_services"] = Array(value).compact
      refresh_services_container!
      push_services_update!
      self
    end

    def shared_preferences(**props)
      return service(:shared_preferences, **props) unless props.empty?

      @shared_preferences_proxy
    end

    def wakelock(**props)
      return service(:wakelock, **props) unless props.empty?

      @wakelock_proxy
    end

    def flashlight(**props)
      return service(:flashlight, **props) unless props.empty?

      @flashlight_proxy
    end

    def screen_brightness(**props)
      return service(:screen_brightness, **props) unless props.empty?

      @screen_brightness_proxy
    end

    def audio(**props)
      service(:audio, **props)
    end

    def audio_recorder(**props)
      service(:audio_recorder, **props)
    end

    def add_service(*value)
      @services_container.props["_services"] = services + value.flatten.compact
      refresh_services_container!
      push_services_update!
      self
    end

    def remove_service(*value)
      targets = value.flatten.compact
      return self if targets.empty?

      @services_container.props["_services"] = services.reject do |service|
        targets.any? do |target|
          case target
          when Control
            service.equal?(target) || (!target.id.nil? && service.id.to_s == target.id.to_s)
          else
            needle = target.to_s
            service.id.to_s == needle || service.type.to_s.downcase == needle.downcase
          end
        end
      end

      refresh_services_container!
      push_services_update!
      self
    end

    def service(type, **props)
      mapped_props = normalize_props(props || {})
      id = mapped_props.delete("id")
      normalized_type = type.to_s.downcase
      compact_type = normalized_type.delete("_")

      if visual_service_type?(normalized_type)
        key = id ? "id:#{id}" : normalized_type
        existing = @visual_service_controls[key]
        return existing if existing

        svc = Ruflet::UI::ControlFactory.build(type.to_s, id: id&.to_s, **mapped_props)
        @visual_service_controls[key] = svc
        return svc
      end

      unless service_control_type?(normalized_type)
        raise ArgumentError, "#{type} is a visual control, not a page service"
      end

      existing =
        if id
          services.find { |s| s.is_a?(Control) && s.id.to_s == id.to_s }
        else
          services.find do |s|
            s.is_a?(Control) && s.type.to_s.downcase.delete("_") == compact_type
          end
        end
      if existing
        unless mapped_props.empty?
          existing.merge_props(mapped_props)
          refresh_services_container!
          push_services_update!
        end
        return existing
      end

      svc = Ruflet::UI::ControlFactory.build(type.to_s, id: id&.to_s, **mapped_props)
      add_service(svc) unless services.include?(svc)
      svc
    end

    def go(route, **query_params)
      @page_props["route"] = build_route(route, query_params)
      dispatch_page_event(name: "route_change", data: @page_props["route"])
      send_view_patch
      self
    end

    def navigate(route, **query_params)
      go(route, **query_params)
    end

    def push_route(route, **query_params)
      go(route, **query_params)
    end

    def query
      parse_query(route)
    end

    def on_route_change=(handler)
      @page_event_handlers["route_change"] = handler
    end

    def on_view_pop=(handler)
      @page_event_handlers["view_pop"] = handler
    end

    def on_views_pop_until=(handler)
      @page_event_handlers["views_pop_until"] = handler
    end

    # Pops every view above the first view whose route is +route+, makes that
    # route current and calls on_views_pop_until with the route, +result+ and
    # the destination view (Flet's Page.pop_views_until). route_change follows
    # when the route changed, then one view patch updates the client.
    # Raises ArgumentError, leaving the stack alone, when no view matches.
    def pop_views_until(route, result: nil)
      route = route.to_s
      target_index = nil
      @views.each_with_index do |view, index|
        next unless view.props["route"].to_s == route

        target_index = index
        break
      end
      raise ArgumentError, "No view found with route '#{route}' in page.views" if target_index.nil?

      target_view = @views[target_index]
      @views.pop while @views.length > target_index + 1
      route_changed = @page_props["route"] != route
      @page_props["route"] = route
      dispatch_page_event(name: "views_pop_until", data: { "route" => route, "result" => result, "view" => target_view })
      dispatch_page_event(name: "route_change", data: route) if route_changed
      send_view_patch
      self
    end

    def on(event_name, &block)
      name = event_name.to_s
      name = name[3..-1] if name.start_with?("on_")
      @page_event_handlers[name] = block
      if view_event?(name)
        # View events are only sent by the client when the default page View
        # has the flag; page events (route_change, ...) need none, unless
        # registered (Registry.register_event).
        @view_props["on_#{name}"] = true if block
      elsif Registry.event?(name)
        flag = "on_#{name}"
        if block
          @page_props[flag] = true
        elsif @page_props.key?(flag)
          # Page props merge on the client: clear with an explicit nil.
          @page_props[flag] = nil
        end
      end
      self
    end

    def mount(&block)
      mounted_services = []
      builder = WidgetBuilder.new(services: mounted_services)
      UI::BuildScope.within(builder) { builder.instance_eval(&block) }
      new_services = mounted_services.reject { |service| services.include?(service) }
      add_service(*new_services) if new_services.any?
      builder.children.each { |control| add(control) }
    end

    def appbar
      @view_props["appbar"]
    end

    def appbar=(value)
      @view_props["appbar"] = claim_prop_control(value)
    end

    def bottom_appbar
      @view_props["bottom_appbar"]
    end

    def bottom_appbar=(value)
      @view_props["bottom_appbar"] = claim_prop_control(value)
    end

    def bottomappbar=(value)
      self.bottom_appbar = value
    end

    def floating_action_button
      @view_props["floating_action_button"]
    end

    def floating_action_button=(value)
      @view_props["floating_action_button"] = claim_prop_control(value)
    end

    def navigation_bar
      @view_props["navigation_bar"]
    end

    def navigation_bar=(value)
      @view_props["navigation_bar"] = claim_prop_control(value)
    end

    def auto_scroll
      @view_props["auto_scroll"]
    end

    def auto_scroll=(value)
      @view_props["auto_scroll"] = value
    end

    def browser_context_menu
      @view_props["browser_context_menu"]
    end

    def browser_context_menu=(value)
      @view_props["browser_context_menu"] = value
    end

    def decoration
      @view_props["decoration"]
    end

    def decoration=(value)
      @view_props["decoration"] = value
    end

    def floating_action_button_location
      @view_props["floating_action_button_location"]
    end

    def floating_action_button_location=(value)
      @view_props["floating_action_button_location"] = value
    end

    def foreground_decoration
      @view_props["foreground_decoration"]
    end

    def foreground_decoration=(value)
      @view_props["foreground_decoration"] = value
    end

    def padding
      @view_props["padding"]
    end

    def padding=(value)
      @view_props["padding"] = value
    end

    def spacing
      @view_props["spacing"]
    end

    def spacing=(value)
      @view_props["spacing"] = value
    end

    def drawer
      @view_props["drawer"]
    end

    def drawer=(value)
      @view_props["drawer"] = claim_prop_control(value)
    end

    def end_drawer
      @view_props["end_drawer"]
    end

    def end_drawer=(value)
      @view_props["end_drawer"] = claim_prop_control(value)
    end

    def dialog = @dialog

    def dialog=(value)
      @dialog = value
      refresh_dialogs_container!
      push_dialogs_update! if @dialogs_container_mounted
    end

    def snack_bar=(value)
      @snack_bar = value
      refresh_dialogs_container!
      push_dialogs_update! if @dialogs_container_mounted
    end

    def snack_bar
      @snack_bar
    end

    def snackbar=(value)
      self.snack_bar = value
    end

    def bottom_sheet=(value)
      @bottom_sheet = value
      refresh_dialogs_container!
      push_dialogs_update! if @dialogs_container_mounted
    end

    def bottom_sheet
      @bottom_sheet
    end

    def bottomsheet=(value)
      self.bottom_sheet = value
    end

    def show_dialog(dialog_control)
      return self unless dialog_control

      return self if dialog_open?(dialog_control)

      dialog_control.props["open"] = true
      @dialogs << dialog_control unless @dialogs.include?(dialog_control)
      refresh_dialogs_container!
      # The container's wire id is fixed (DIALOGS_WIRE_ID), so it no longer
      # tells whether the client has the container; being mounted does.
      send_view_patch unless @dialogs_container_mounted
      push_dialogs_update!
      self
    end

    def show_snack_bar(snack_bar_control)
      show_dialog(snack_bar_control)
    end

    def show_snackbar(snack_bar_control)
      show_dialog(snack_bar_control)
    end

    def show_bottom_sheet(bottom_sheet_control)
      @bottom_sheet = bottom_sheet_control
      show_dialog(bottom_sheet_control)
    end

    def show_bottomsheet(bottom_sheet_control)
      show_bottom_sheet(bottom_sheet_control)
    end

    def close_bottom_sheet(bottom_sheet_control = nil)
      close_dialog(bottom_sheet_control || @bottom_sheet)
    end

    def close_bottomsheet(bottom_sheet_control = nil)
      close_bottom_sheet(bottom_sheet_control)
    end

    def show_banner(banner_control)
      show_dialog(banner_control)
    end

    def close_banner(banner_control = nil)
      close_dialog(banner_control)
    end

    # Flet-compatible generic overlay API. Prefer close_bottom_sheet for sheets
    # so the page's current bottom-sheet slot is handled explicitly.
    def open(dialog_control)
      show_dialog(dialog_control)
    end

    def close(dialog_control = nil)
      close_dialog(dialog_control)
    end

    def close_dialog(dialog_control = nil)
      target = dialog_control || latest_open_dialog
      return nil unless target

      clear_dialog_slots(target)
      # The client pops a dialog's route only when the mounted control sees
      # its `open` prop flip to false (alert_dialog.dart tracks open/_open).
      # Replacing the dialogs container recreates the control client-side and
      # the transition is lost, so patch the open prop on the control itself.
      target.props["open"] = false
      update(target, open: false)
      target
    end

    # Drawers and scrolling belong to a View on the client (the Page control
    # does not answer these methods). Like Flet, drawers target the top view
    # and scroll_to the root view; without explicit views that is the
    # implicit page view.
    def show_drawer(timeout: 10, on_result: nil)
      raise ArgumentError, "No drawer defined" unless top_view_prop("drawer")

      invoke_page_method("show_drawer", timeout: timeout, on_result: on_result)
    end

    def close_drawer(timeout: 10, on_result: nil)
      invoke_page_method("close_drawer", timeout: timeout, on_result: on_result)
    end

    def show_end_drawer(timeout: 10, on_result: nil)
      raise ArgumentError, "No end_drawer defined" unless top_view_prop("end_drawer")

      invoke_page_method("show_end_drawer", timeout: timeout, on_result: on_result)
    end

    def close_end_drawer(timeout: 10, on_result: nil)
      invoke_page_method("close_end_drawer", timeout: timeout, on_result: on_result)
    end

    def scroll_to(offset: nil, delta: nil, scroll_key: nil, duration: nil, curve: nil, timeout: 10, on_result: nil)
      invoke_page_method(
        "scroll_to",
        args: {
          "offset" => offset,
          "delta" => delta,
          "scroll_key" => scroll_key,
          "duration" => duration,
          "curve" => curve
        },
        timeout: timeout,
        on_result: on_result
      )
    end

    def invoke(control_or_id, method_name, args: nil, timeout: 10, on_result: nil)
      control_id =
        if page_control_target?(control_or_id)
          1
        elsif control_or_id == :root_view || control_or_id == :top_view
          view_wire_id(control_or_id)
        else
          control = resolve_control(control_or_id)
          return nil unless control
          control.wire_id
        end

      call_id = "call_#{Ruflet::Control.generate_id}"
      if on_result.respond_to?(:call)
        @invoke_waiters_mutex.synchronize { @invoke_callbacks[call_id] = on_result }
        unless timeout.nil?
          Thread.new(call_id, timeout.to_f) do |pending_call_id, invoke_timeout|
            sleep([invoke_timeout, 0.0].max + 0.1)
            callback = @invoke_waiters_mutex.synchronize { @invoke_callbacks.delete(pending_call_id) }
            callback&.call(nil, "execution expired")
          rescue StandardError => e
            Kernel.warn("invoke timeout callback error: #{e.class}: #{e.message}")
          end
        end
      end
      payload = {
        "control_id" => control_id,
        "call_id" => call_id,
        "name" => method_name.to_s,
        "args" => args
      }
      payload["timeout"] = timeout unless timeout.nil?
      send_message(Protocol::ACTIONS[:invoke_control_method], payload)

      call_id
    end

    # Synchronous invoke for controls/services that must return a value
    # before continuing (e.g. picker selection, camera discovery/init).
    def invoke_sync(control_or_id, method_name, args: nil, timeout: 10)
      invoke_and_wait(control_or_id, method_name, args: args, timeout: timeout)
    end

    # Flet's page.get_device_info(): asks the client for its device record
    # (device_info_plus) and calls on_result with a Ruflet::DeviceInfo, or nil
    # on a platform the client has no record for, and the error (nil on
    # success). Returns the call id; see get_device_info_sync to wait instead.
    #
    #   page.get_device_info(on_result: ->(info, error) { puts info&.model })
    def get_device_info(on_result: nil, timeout: 10)
      callback =
        if on_result.respond_to?(:call)
          ->(result, error) { on_result.call(device_info_from(result), error) }
        end
      invoke_page_method("get_device_info", timeout: timeout, on_result: callback)
    end

    # get_device_info that waits for the answer (like invoke_sync): returns
    # the Ruflet::DeviceInfo (nil when the platform has none), raises the
    # client's error as a RuntimeError and Timeout::Error after `timeout`.
    def get_device_info_sync(timeout: 10)
      device_info_from(invoke_page_method_sync("get_device_info", timeout: timeout))
    end

    # Flet's page.set_allowed_device_orientations(): the orientations a mobile
    # app may rotate to, as Ruflet::DeviceOrientation values or their names
    # (:portrait_up, :portrait_down, :landscape_left, :landscape_right); []
    # restores the system default. An unknown name raises ArgumentError, and
    # a client known not to be a native iOS/Android app (web, desktop, or
    # android_tv) raises Ruflet::UnsupportedPlatformError, both before
    # anything is sent. Returns the call id.
    #
    #   page.set_allowed_device_orientations(%i[portrait_up landscape_left])
    def set_allowed_device_orientations(orientations, timeout: 10, on_result: nil)
      values = Array(orientations).map { |orientation| DeviceOrientation.wire_value(orientation) }.uniq
      unless orientation_lock_supported?
        raise UnsupportedPlatformError, "set_allowed_device_orientations is only supported on mobile platforms"
      end

      invoke_page_method(
        "set_allowed_device_orientations",
        args: { "orientations" => values },
        timeout: timeout,
        on_result: on_result
      )
    end

    def launch_url(url, mode: nil, web_view_configuration: nil, browser_configuration: nil, web_only_window_name: nil, timeout: 10, on_result: nil)
      url_launcher = ensure_url_launcher_service
      args = { "url" => url }
      args["mode"] = mode unless mode.nil?
      args["web_view_configuration"] = web_view_configuration unless web_view_configuration.nil?
      args["browser_configuration"] = browser_configuration unless browser_configuration.nil?
      args["web_only_window_name"] = web_only_window_name unless web_only_window_name.nil?
      invoke(
        url_launcher,
        "launch_url",
        args: args,
        timeout: timeout,
        on_result: on_result
      )
    end

    def can_launch_url(url, timeout: 10)
      url_launcher = ensure_url_launcher_service
      invoke(url_launcher, "can_launch_url", args: { "url" => url }, timeout: timeout)
    end

    def close_in_app_web_view(timeout: 10, on_result: nil)
      url_launcher = ensure_url_launcher_service
      invoke(url_launcher, "close_in_app_web_view", timeout: timeout, on_result: on_result)
    end

    def open_window(url, title: nil, width: nil, height: nil, timeout: 10, on_result: nil)
      url_launcher = ensure_url_launcher_service
      args = { "url" => url }
      args["title"] = title unless title.nil?
      args["width"] = width unless width.nil?
      args["height"] = height unless height.nil?
      invoke(url_launcher, "open_window", args: args, timeout: timeout, on_result: on_result)
    end

    def supports_launch_mode(mode, timeout: 10, on_result: nil)
      url_launcher = ensure_url_launcher_service
      invoke(url_launcher, "supports_launch_mode", args: { "mode" => mode }, timeout: timeout, on_result: on_result)
    end

    def supports_close_for_launch_mode(mode, timeout: 10, on_result: nil)
      url_launcher = ensure_url_launcher_service
      invoke(url_launcher, "supports_close_for_launch_mode", args: { "mode" => mode }, timeout: timeout, on_result: on_result)
    end

    # File picker helpers: create an ephemeral service, invoke method, and dispose it.
    def pick_files(
      dialog_title: nil,
      initial_directory: nil,
      file_type: "any",
      allowed_extensions: nil,
      allow_multiple: false,
      with_data: false,
      timeout: nil,
      on_result: nil
    )
      invoke_file_picker(
        "pick_files",
        compact_service_args(
          "dialog_title" => dialog_title,
          "initial_directory" => initial_directory,
          "file_type" => file_type,
          "allowed_extensions" => allowed_extensions,
          "allow_multiple" => allow_multiple,
          "with_data" => with_data
        ),
        timeout: timeout,
        on_result: on_result
      )
    end

    def save_file(
      dialog_title: nil,
      file_name: nil,
      initial_directory: nil,
      file_type: "any",
      allowed_extensions: nil,
      src_bytes: nil,
      timeout: nil,
      on_result: nil
    )
      invoke_file_picker(
        "save_file",
        compact_service_args(
          "dialog_title" => dialog_title,
          "file_name" => file_name,
          "initial_directory" => initial_directory,
          "file_type" => file_type,
          "allowed_extensions" => allowed_extensions,
          "src_bytes" => src_bytes
        ),
        timeout: timeout,
        on_result: on_result
      )
    end

    def get_directory_path(dialog_title: nil, initial_directory: nil, timeout: nil, on_result: nil)
      invoke_file_picker(
        "get_directory_path",
        compact_service_args(
          "dialog_title" => dialog_title,
          "initial_directory" => initial_directory
        ),
        timeout: timeout,
        on_result: on_result
      )
    end

    def upload(files, timeout: nil, on_result: nil)
      invoke_file_picker(
        "upload",
        { "files" => Array(files).map { |file| normalize_service_value(file) } },
        timeout: timeout,
        on_result: on_result
      )
    end

    def upload_files(files, timeout: nil, on_result: nil)
      upload(files, timeout: timeout, on_result: on_result)
    end

    def heavy_impact(timeout: 10, on_result: nil)
      invoke_haptic_feedback("heavy_impact", timeout: timeout, on_result: on_result)
    end

    def medium_impact(timeout: 10, on_result: nil)
      invoke_haptic_feedback("medium_impact", timeout: timeout, on_result: on_result)
    end

    def light_impact(timeout: 10, on_result: nil)
      invoke_haptic_feedback("light_impact", timeout: timeout, on_result: on_result)
    end

    def selection_click(timeout: 10, on_result: nil)
      invoke_haptic_feedback("selection_click", timeout: timeout, on_result: on_result)
    end

    def vibrate(timeout: 10, on_result: nil)
      invoke_haptic_feedback("vibrate", timeout: timeout, on_result: on_result)
    end

    def set_clipboard(value, timeout: nil, on_result: nil)
      invoke_clipboard_method(
        "set",
        args: { "data" => value.to_s },
        timeout: timeout,
        on_result: on_result
      )
    end

    def get_clipboard(timeout: nil, on_result: nil)
      invoke_clipboard_method("get", timeout: timeout, on_result: on_result)
    end

    def set_clipboard_files(files, timeout: nil, on_result: nil)
      invoke_clipboard_method(
        "set_files",
        args: { "files" => Array(files).map(&:to_s) },
        timeout: timeout,
        on_result: on_result
      )
    end

    def get_clipboard_files(timeout: nil, on_result: nil)
      invoke_clipboard_method("get_files", timeout: timeout, on_result: on_result)
    end

    def set_clipboard_image(value, timeout: nil, on_result: nil)
      invoke_clipboard_method(
        "set_image",
        args: { "data" => value },
        timeout: timeout,
        on_result: on_result
      )
    end

    def get_clipboard_image(timeout: nil, on_result: nil)
      invoke_clipboard_method("get_image", timeout: timeout, on_result: on_result)
    end

    def get_connectivity(timeout: nil, on_result: nil)
      invoke_connectivity_method("get_connectivity", timeout: timeout, on_result: on_result)
    end

    def get_battery_level(timeout: nil, on_result: nil)
      invoke_battery_method("get_battery_level", timeout: timeout, on_result: on_result)
    end

    def get_battery_state(timeout: nil, on_result: nil)
      invoke_battery_method("get_battery_state", timeout: timeout, on_result: on_result)
    end

    def is_in_battery_save_mode(timeout: nil, on_result: nil)
      invoke_battery_method("is_in_battery_save_mode", timeout: timeout, on_result: on_result)
    end

    def battery_save_mode?(timeout: nil, on_result: nil)
      is_in_battery_save_mode(timeout: timeout, on_result: on_result)
    end

    def accelerometer(**props)
      service(:accelerometer, **props)
    end

    def gyroscope(**props)
      service(:gyroscope, **props)
    end

    def user_accelerometer(**props)
      service(:user_accelerometer, **props)
    end

    def magnetometer(**props)
      service(:magnetometer, **props)
    end

    def barometer(**props)
      service(:barometer, **props)
    end

    def geolocator(**props)
      service(:geolocator, **props)
    end

    def permission_handler(**props)
      service(:permission_handler, **props)
    end

    def secure_storage(**props)
      service(:secure_storage, **props)
    end

    # Biometric / device-credential authentication (the local_auth extension).
    def local_authentication(**props)
      service(:local_authentication, **props)
    end

    def local_auth(**props)
      local_authentication(**props)
    end

    def shake_detector(**props)
      service(:shake_detector, **props)
    end

    def semantics_service(**props)
      service(:semantics_service, **props)
    end

    def screenshot(**props)
      Ruflet::UI::ControlFactory.build(:screenshot, **props)
    end

    def battery(**props)
      service(:battery, **props)
    end

    def connectivity(**props)
      service(:connectivity, **props)
    end

    def clipboard(**props)
      service(:clipboard, **props)
    end

    def file_picker(**props)
      service(:file_picker, **props)
    end

    def url_launcher(**props)
      service(:url_launcher, **props)
    end

    def storage_paths(**props)
      service(:storage_paths, **props)
    end

    def share(**props)
      service(:share, **props)
    end

    def camera(**props)
      service(:camera, **props)
    end

    def haptic_feedback(**props)
      service(:haptic_feedback, **props)
    end

    def get_application_cache_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_application_cache_directory", timeout: timeout, on_result: on_result)
    end

    def get_application_documents_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_application_documents_directory", timeout: timeout, on_result: on_result)
    end

    def get_application_support_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_application_support_directory", timeout: timeout, on_result: on_result)
    end

    def get_downloads_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_downloads_directory", timeout: timeout, on_result: on_result)
    end

    def get_external_cache_directories(timeout: nil, on_result: nil)
      invoke_storage_paths("get_external_cache_directories", timeout: timeout, on_result: on_result)
    end

    def get_external_storage_directories(timeout: nil, on_result: nil)
      invoke_storage_paths("get_external_storage_directories", timeout: timeout, on_result: on_result)
    end

    def get_library_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_library_directory", timeout: timeout, on_result: on_result)
    end

    def get_external_storage_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_external_storage_directory", timeout: timeout, on_result: on_result)
    end

    def get_temporary_directory(timeout: nil, on_result: nil)
      invoke_storage_paths("get_temporary_directory", timeout: timeout, on_result: on_result)
    end

    def get_console_log_filename(timeout: nil, on_result: nil)
      invoke_storage_paths("get_console_log_filename", timeout: timeout, on_result: on_result)
    end

    def share_text(
      text = nil,
      title: nil,
      subject: nil,
      preview_thumbnail: nil,
      share_position_origin: nil,
      download_fallback_enabled: true,
      mail_to_fallback_enabled: true,
      excluded_cupertino_activities: nil,
      timeout: nil,
      on_result: nil
    )
      share = ensure_share_service
      invoke(
        share,
        "share_text",
        args: compact_service_args(
          "text" => text,
          "title" => title,
          "subject" => subject,
          "preview_thumbnail" => preview_thumbnail,
          "share_position_origin" => share_position_origin,
          "download_fallback_enabled" => download_fallback_enabled,
          "mail_to_fallback_enabled" => mail_to_fallback_enabled,
          "excluded_cupertino_activities" => excluded_cupertino_activities
        ),
        timeout: timeout,
        on_result: on_result
      )
    end

    def share_uri(
      uri = nil,
      share_position_origin: nil,
      excluded_cupertino_activities: nil,
      timeout: nil,
      on_result: nil
    )
      share = ensure_share_service
      invoke(
        share,
        "share_uri",
        args: compact_service_args(
          "uri" => uri,
          "share_position_origin" => share_position_origin,
          "excluded_cupertino_activities" => excluded_cupertino_activities
        ),
        timeout: timeout,
        on_result: on_result
      )
    end

    def share_files(
      files = nil,
      text: nil,
      title: nil,
      subject: nil,
      preview_thumbnail: nil,
      share_position_origin: nil,
      download_fallback_enabled: true,
      mail_to_fallback_enabled: true,
      excluded_cupertino_activities: nil,
      timeout: nil,
      on_result: nil
    )
      share = ensure_share_service
      invoke(
        share,
        "share_files",
        args: compact_service_args(
          "files" => normalize_share_files(files),
          "text" => text,
          "title" => title,
          "subject" => subject,
          "preview_thumbnail" => normalize_share_file(preview_thumbnail),
          "share_position_origin" => share_position_origin,
          "download_fallback_enabled" => download_fallback_enabled,
          "mail_to_fallback_enabled" => mail_to_fallback_enabled,
          "excluded_cupertino_activities" => excluded_cupertino_activities
        ),
        timeout: timeout,
        on_result: on_result
      )
    end

    def handle_invoke_method_result(payload)
      call_id = payload["call_id"].to_s
      waiter = @invoke_waiters_mutex.synchronize { @invoke_waiters[call_id] }
      if waiter
        waiter << payload
        return true
      end

      callback = @invoke_waiters_mutex.synchronize { @invoke_callbacks.delete(call_id) }
      return false unless callback

      callback.call(payload["result"], payload["error"])
      true
    rescue StandardError => e
      Kernel.warn("invoke callback error: #{e.class}: #{e.message}")
      false
    end

    # Ends every invoke still waiting for the client's reply with an error.
    # The server calls it when it closes a connection over a message it
    # refused (one larger than its limit, often that very reply): the reply
    # can no longer arrive, so on_result callbacks run with (nil, message)
    # and invoke_and_wait callers raise instead of waiting forever -- calls
    # like pick_files have no timeout by default. Returns how many it ended.
    def fail_pending_invokes!(error_message)
      callbacks, waiters = @invoke_waiters_mutex.synchronize do
        pending = [@invoke_callbacks.to_a, @invoke_waiters.to_a]
        @invoke_callbacks.clear
        pending
      end

      waiters.each do |call_id, waiter|
        waiter << { "call_id" => call_id, "result" => nil, "error" => error_message }
      end
      callbacks.each do |_call_id, callback|
        begin
          callback.call(nil, error_message)
        rescue StandardError => e
          Kernel.warn("invoke callback error: #{e.class}: #{e.message}")
        end
      end
      callbacks.length + waiters.length
    end

    def pop_dialog
      close_dialog
    end

    def update(control_or_id = nil, **props)
      if control_or_id.nil? && props.empty?
        send_changed_control_patches
        return self
      end

      if page_control_target?(control_or_id)
        split_props(normalize_props(props))
        send_view_patch
        return self
      end

      control = resolve_control(control_or_id)
      return self unless control

      # validator:/on_saved:/autovalidate_mode: stay in Ruby. The bare update
      # sends what they change on the wire: the event flags the form asks
      # the client for, and the errors an "always" form shows.
      form_options = FormFields.extract_options!(props)
      unless form_options.empty?
        control.apply_form_options!(form_options)
        update(control, **props) unless props.empty?
        return update
      end

      wire_id = control.wire_id
      if wire_id.nil?
        # Events can race with navigation/disposal; never emit patch_control with nil id.
        refresh_control_indexes!
        wire_id = control.wire_id
      end

      patch = normalize_props(props)
      if patch.key?("action") && control.is_a?(UI::Controls::ClientActionProps)
        patch["action"] = Ruflet::ClientAction.wire(patch["action"])
      end
      if text_maps_to_content?(control, patch)
        patch["content"] = patch.delete("text")
      end

      patch.each { |key, value| control.props[key] = value }

      # Keep runtime control tree aligned with incremental patches.
      if patch.key?("controls")
        replacement_controls = Array(patch["controls"]).dup
        control.children.clear
        replacement_controls.each { |child| control.children << child if child.is_a?(Control) }
        # children is now the only store for these controls, as it is for a
        # DSL-built container. A second copy left in props came back in every
        # later full or parent patch once the app emptied children (to_patch
        # only overrides "controls" from a non-empty children list). A list
        # with no Control in it (nil, [], raw maps) has nothing children can
        # hold, so it stays in props as before.
        control.props.delete("controls") if replacement_controls.any? { |child| child.is_a?(Control) }
        patch["controls"] = replacement_controls
      end

      # A control the client does not have yet (a dialog's title before
      # show_dialog, a view not pushed yet) keeps the new props above and
      # sends nothing: they go out with it when it is mounted.
      return self if wire_id.nil?

      visited = Set.new
      patch.each_value { |value| register_embedded_value(value, visited) }
      # Fields this patch adds (new `controls` of a form or of a container
      # inside one) need their form's event flags before they are sent.
      sync_mounted_forms! if patch.values.any? { |value| value.is_a?(Control) || value.is_a?(Array) || value.is_a?(Hash) }

      patch_ops = patch.map { |k, v| [0, 0, k, serialize_patch_value(v)] }

      send_message(Protocol::ACTIONS[:patch_control], {
        "id" => wire_id,
        "patch" => [[0], *patch_ops]
      })
      capture_published_control_tree!(control)
      forget_reopened_dialog_closes!

      self
    end

    def schedule_update
      update
    end

    def patch_page(control_id, **props)
      update(control_id, **props)
    end

    def apply_client_update(control_or_id, props)
      if page_control_target?(control_or_id)
        patch = normalize_props(props || {})
        @client_details.merge!(patch)
        # These are live client measurements. Keep the page getters current as
        # well, without consuming route changes before their event is dispatched.
        %w[width height platform_brightness media].each do |key|
          @page_props[key] = patch[key] if patch.key?(key)
        end
        capture_published_shell_state!
        return self
      end

      patch = normalize_props(props || {})
      note_dialog_closed_on_client(control_or_id) if patch.key?("open") && patch["open"] == false

      control = resolve_control(control_or_id)
      return self unless control

      patch.each { |k, v| control.props[k] = v }
      capture_published_control_tree!(control)

      remove_dialog_tracking(control) if patch.key?("open") && patch["open"] == false

      self
    end

    def dispatch_event(target:, name:, data:)
      if page_control_target?(target)
        if name.to_s == "route_change"
          route_from_event = extract_route(data)
          return if route_from_event && route_from_event == @page_props["route"]
          @page_props["route"] = route_from_event if route_from_event
          capture_published_shell_state!
        end
        dispatch_page_event(name: name, data: data)
        return
      end

      if @views.empty? && target.to_i == @view_id
        # The implicit page View is not a registered control: its events go
        # to the page handlers (page.on_refresh = ...), acknowledged like A1.
        begin
          dispatch_page_event(name: name, data: data)
        ensure
          invoke(:root_view, "end_refresh") if name.to_s == "refresh"
        end
        return
      end

      note_dialog_closed_on_client(target) if name.to_s == "dismiss"
      control = @wire_index[target.to_i] || @control_index[target.to_s]
      return unless control

      event = Event.new(name: name, target: target, raw_data: data, page: self, control: control)
      if %w[change select select_change].include?(name.to_s)
        apply_event_value_to_control(control, event)
        # The client already owns this value. Treat it as published before the
        # handler runs so a later bare page.update only sends application-side
        # mutations, not the value that originated on the client.
        capture_published_control_tree!(control)
      end
      begin
        control.emit(name, event)
      ensure
        # Ruby handlers are synchronous: once on_refresh returns (or raises),
        # its patches are already sent, so stop the client's refresh spinner.
        invoke(control, "end_refresh") if name.to_s == "refresh"
      end
      # A form field's events then reach its Form: autovalidation after a
      # change or blur, and the form's on_submit/on_change.
      control.form_owner&.handle_field_event(control, name.to_s, event)

      if name.to_s == "dismiss" && remove_dialog_tracking(control)
        push_dialogs_update!
      end
    end

    def method_missing(name, *args, &block)
      method_name = name.to_s
      prop_name = method_name.delete_suffix("=")

      if method_name.end_with?("=")
        if widget_helper_method?(prop_name)
          raise NoMethodError, "Use `#{prop_name}(...)` as a free widget helper, then attach with `page.add(...)`."
        end
        assign_split_prop(prop_name, normalize_value(prop_name, args.first))
        return args.first
      end

      if args.empty? && !block
        return @page_props[method_name] if @page_props.key?(method_name)
        return @view_props[method_name] if @view_props.key?(method_name)
        # Client-reported page properties (width, height, platform,
        # platform_brightness, media) arrive in the register payload.
        return @client_details[method_name] if @client_details.respond_to?(:key?) && @client_details.key?(method_name)
        return instance_variable_get("@#{method_name}") if DIALOG_PROP_KEYS.include?(method_name)
      end

      if widget_helper_method?(name)
        raise NoMethodError, "Use `#{name}(...)` as a free widget helper, then attach with `page.add(...)`."
      end

      super
    end

    def respond_to_missing?(name, include_private = false)
      method_name = name.to_s
      prop_name = method_name.delete_suffix("=")
      widget_helper_method?(name) ||
        widget_helper_method?(prop_name) ||
        method_name.end_with?("=") ||
        @page_props.key?(method_name) ||
        @view_props.key?(method_name) ||
        DIALOG_PROP_KEYS.include?(method_name) ||
        super
    end

    private

    def build_client_window(snapshot)
      properties = snapshot.is_a?(Hash) ? snapshot : {}
      allowed = Ruflet::UI::Controls::RufletComponents::WindowControl::KEYWORDS
      props = properties.each_with_object({}) do |(key, value), result|
        name = key.to_s
        result[name.to_sym] = value if allowed.include?(name.to_sym)
      end
      control = Ruflet::UI::Controls::RufletComponents::WindowControl.new(
        id: "_window",
        **props
      )
      control.wire_id = (properties["_i"] || properties[:_i] || 2).to_i
      control.runtime_page = self
      control
    end

    # Invokes the registered client method +name+ on the control that
    # answers it (Registry.register_method).
    def invoke_page_method(name, args: nil, timeout: 10, on_result: nil)
      invoke(page_method_target(name), name, args: args, timeout: timeout, on_result: on_result)
    end

    def invoke_page_method_sync(name, args: nil, timeout: 10)
      invoke_sync(page_method_target(name), name, args: args, timeout: timeout)
    end

    def page_method_target(name)
      target = Registry.method_target(name)
      raise ArgumentError, "#{name} is not a registered page method" unless target

      target
    end

    def invoke_and_wait(control_or_id, method_name, args: nil, timeout: 10)
      control_id =
        if page_control_target?(control_or_id)
          1
        else
          control = resolve_control(control_or_id)
          return nil unless control
          control.wire_id
        end

      call_id = "call_#{Ruflet::Control.generate_id}"
      waiter = Queue.new
      @invoke_waiters_mutex.synchronize { @invoke_waiters[call_id] = waiter }

      release_reload_transaction_for_wait!
      send_message(Protocol::ACTIONS[:invoke_control_method], {
        "control_id" => control_id,
        "call_id" => call_id,
        "name" => method_name.to_s,
        "args" => args,
        "timeout" => timeout
      })

      response = Timeout.timeout(timeout.to_f) { waiter.pop }
      error = response["error"]
      raise RuntimeError, error if error && !error.to_s.empty?

      response["result"]
    ensure
      @invoke_waiters_mutex.synchronize { @invoke_waiters.delete(call_id) } if call_id
    end

    def build_widget(type, **props, &block) = WidgetBuilder.new.control(type, **props, &block)

    def compact_service_args(hash)
      hash.each_with_object({}) do |(key, value), result|
        result[key] = normalize_service_value(value) unless value.nil?
      end
    end

    def normalize_service_value(value)
      case value
      when Array
        value.map { |item| normalize_service_value(item) }
      when Hash
        value.transform_keys(&:to_s).each_with_object({}) do |(key, item), result|
          next if item.nil?

          result[key] = key == "data" && byte_array?(item) ? item.pack("C*").b : normalize_service_value(item)
        end
      else
        value
      end
    end

    def normalize_share_files(files)
      return nil if files.nil?

      Array(files).map { |file| normalize_share_file(file) }
    end

    def normalize_share_file(file)
      case file
      when nil
        nil
      when String
        { "path" => file }
      else
        normalize_service_value(file)
      end
    end

    def byte_array?(value)
      value.is_a?(Array) && value.all? { |item| item.is_a?(Integer) && item.between?(0, 255) }
    end

    # The helpers added after v0.0.23 (ScopedControlForwarders) are left to
    # Kernel#method_missing, as when they did not exist: a bare `stepper(...)`
    # inside a page block builds, `page.stepper = x` sets a page property and
    # `page.respond_to?(:stepper)` is false, all as on v0.0.23.
    def widget_helper_method?(name)
      WIDGET_HELPER_METHODS.include?(name.to_s) &&
        !Ruflet::UI::ScopedControlForwarders::HELPERS.key?(name.to_sym)
    end

    def visual_service_type?(type)
      VISUAL_SERVICE_TYPES.include?(type.to_s.delete("_"))
    end

    def service_control_type?(type)
      normalized = type.to_s.downcase
      compact = normalized.delete("_")
      Ruflet::UI::Services::RufletServices::CLASS_MAP.key?(normalized) ||
        Ruflet::UI::Services::RufletServices::CLASS_MAP.key?(compact) ||
        Ruflet::UI::ServiceTypes.service_name?(normalized)
    end

    def text_maps_to_content?(control, patch)
      patch.key?("text") && control.type.end_with?("button")
    end

    def split_props(props)
      props.each do |k, v|
        assign_split_prop(k, v)
      end
    end

    def send_message(action, payload)
      if @held_messages
        held = @held_messages_mutex.synchronize { @held_messages&.push([action, payload]) }
        return if held
      end

      @sender.call(action, payload)
    end

    # Sends what a reload transaction holds, in order. Messages sent while it
    # runs (from another thread) are held behind it, so they go out after.
    def release_held_messages!
      loop do
        batch = @held_messages_mutex.synchronize do
          held = @held_messages
          @held_messages = held.nil? || held.empty? ? nil : []
          held
        end
        break if batch.nil? || batch.empty?

        batch.each { |action, payload| @sender.call(action, payload) }
      end
    end

    # A synchronous invoke waits for the client's reply, which a held request
    # would never get: the reload transaction sends what it holds and stops
    # holding (see reload_transaction).
    def release_reload_transaction_for_wait!
      transaction = @reload_transaction
      return unless transaction && !transaction[:committed]

      transaction[:committed] = true
      release_held_messages!
    end

    def capture_reload_state
      ivars = {}
      instance_variables.each do |name|
        next if RELOAD_UNRESTORED_STATE.include?(name)

        ivars[name] = reload_state_copy(instance_variable_get(name))
      end
      # The overlay, dialogs and services containers stay the same objects
      # across a reload; what changes is inside them.
      containers = [@overlay_container, @dialogs_container, @services_container].map do |container|
        props = {}
        container.props.each { |key, value| props[key] = reload_state_copy(value) }
        [container, container.children.dup, props]
      end
      { ivars: ivars, containers: containers }
    end

    def restore_reload_state!(state)
      ivars = state[:ivars]
      instance_variables.each do |name|
        next if RELOAD_UNRESTORED_STATE.include?(name) || ivars.key?(name)

        remove_instance_variable(name)
      end
      ivars.each { |name, value| instance_variable_set(name, value) }
      state[:containers].each do |container, children, props|
        container.children.replace(children)
        container.props.replace(props)
      end
    end

    # A copy of a piece of page state that later in-place changes (<<,
    # clear, []=) do not reach. Controls and other values are kept as is.
    def reload_state_copy(value)
      case value
      when Array, Hash, Set then value.dup
      else value
      end
    end

    # Bare page.update is the public commit point for direct mutations such as
    # `list.children.replace(...)`. Keep a shallow, immutable wire snapshot of
    # every mounted control so the commit can target only controls whose own
    # properties or child references changed. Descendant contents are tracked
    # independently: changing a Text value patches the Text, while replacing a
    # Column's children patches the Column.
    def send_changed_control_patches
      refresh_control_indexes!
      forget_reopened_dialog_closes!
      current = build_wire_state_snapshot

      # Navigation, root controls, and page/view chrome are page-owned rather
      # than regular mounted controls. Retain the complete view patch as the
      # safe fallback whenever that shell changes.
      if @published_shell_state.nil? || current[:shell] != @published_shell_state
        send_view_patch
        return
      end

      send_dirty_control_patches(current[:controls])
      publish_wire_state_snapshot!(current)
    end

    # The state a control was never published with: every prop differs.
    UNPUBLISHED_WIRE_STATE = { "props" => {}, "children" => [] }.freeze

    # Patches every control in `controls` whose wire state changed since it
    # was published. The dialogs container changes by list operations
    # (dialogs_list_changes): passed in by push_dialogs_update!, or worked
    # out here when its list changed.
    def send_dirty_control_patches(controls, dialogs = nil)
      dialogs_id = @dialogs_container.wire_id
      if dialogs.nil? && @published_dialogs && dialogs_id && controls.key?(dialogs_id)
        prior = @published_control_states[dialogs_id]
        dialogs = dialogs_list_changes if prior && prior != controls[dialogs_id][:state]
      end
      unpublished = dialogs ? dialogs[:unpublished] : []

      dirty_ids = controls.each_with_object(Set.new) do |(wire_id, entry), dirty|
        prior = @published_control_states[wire_id]
        if dialogs && wire_id == dialogs_id
          dirty << wire_id
        elsif prior
          dirty << wire_id if prior != entry[:state]
        elsif unpublished.include?(wire_id)
          dirty << wire_id
        end
      end

      # A changed control's patch re-sends only the props (or children list)
      # that changed, serialized in full. A dirty descendant inside one of
      # those values is already covered, and a second patch for it could race
      # that replacement on the client; any other dirty descendant (its
      # parent only changed `spacing`, say) still needs its own patch.
      patches = {}
      resent = {}
      dirty_ids.each do |wire_id|
        entry = controls[wire_id]
        prior = @published_control_states[wire_id] || UNPUBLISHED_WIRE_STATE
        if dialogs && wire_id == dialogs_id
          ops = changed_control_patch_ops(entry[:control], prior, entry[:state]).reject { |op| op[2] == "controls" }
          ops.concat(dialogs[:ops])
          patches[wire_id] = ops.empty? ? nil : [[0, { "controls" => [1] }], *ops]
          dialogs[:added].each { |control| collect_subtree_wire_ids(control, resent, {}) }
          next
        end

        ops = changed_control_patch_ops(entry[:control], prior, entry[:state])
        patches[wire_id] = ops.empty? ? nil : [[0], *ops]
        changed_control_values(entry[:control], prior, entry[:state]).each do |value|
          collect_subtree_wire_ids(value, resent, {})
        end
      end

      dirty_ids.each do |wire_id|
        next if resent[wire_id]

        if dialogs && wire_id == dialogs_id
          publish_dialogs_list!(patches[wire_id], dialogs)
          next
        end

        patch = patches[wire_id]
        next unless patch

        send_message(Protocol::ACTIONS[:patch_control], {
          "id" => wire_id,
          "patch" => patch
        })
        # A whole-list patch (the client's list was unknown) is the new baseline.
        record_published_dialogs! if wire_id == dialogs_id && patch.any? { |op| op[2] == "controls" }
      end
    end

    # The values a changed_control_patch_ops patch re-sends in full.
    def changed_control_values(control, prior, current)
      prior_props = prior.fetch("props")
      current_props = current.fetch("props")
      values = (prior_props.keys | current_props.keys).filter_map do |key|
        next if prior_props[key] == current_props[key]

        control.props[key]
      end
      values << control.children if prior.fetch("children") != current.fetch("children")
      values
    end

    def collect_subtree_wire_ids(value, ids, visited)
      case value
      when Control
        return if visited[value.object_id]

        visited[value.object_id] = true
        ids[value.wire_id] = true if value.wire_id
        value.children.each { |child| collect_subtree_wire_ids(child, ids, visited) }
        value.props.each_value { |entry| collect_subtree_wire_ids(entry, ids, visited) }
      when Array
        value.each { |entry| collect_subtree_wire_ids(entry, ids, visited) }
      when Hash
        value.each_value { |entry| collect_subtree_wire_ids(entry, ids, visited) }
      end
    end

    def changed_control_patch_ops(control, prior, current)
      operations = []
      prior_props = prior.fetch("props")
      current_props = current.fetch("props")

      (prior_props.keys | current_props.keys).each do |key|
        next if prior_props[key] == current_props[key]

        value = control.props.key?(key) ? control.props[key] : nil
        operations << [0, 0, key, serialize_patch_value(value)]
      end

      if prior.fetch("children") != current.fetch("children")
        operations << [0, 0, "controls", serialize_patch_value(control.children)]
      end
      operations
    end

    def build_wire_state_snapshot
      controls = {}
      parents = {}
      visited = Set.new

      roots = @views.any? ? @views : @root_controls
      roots.each { |control| collect_control_wire_state(control, nil, controls, parents, visited) }
      unless @views.any?
        @view_props.each_value do |value|
          collect_embedded_wire_state(value, nil, controls, parents, visited)
        end
      end
      @page_props.each_value do |value|
        collect_embedded_wire_state(value, nil, controls, parents, visited)
      end

      {
        controls: controls,
        parents: parents,
        shell: current_shell_wire_state
      }
    end

    def collect_control_wire_state(control, parent_id, controls, parents, visited)
      return unless control
      return if visited.include?(control.object_id)

      visited << control.object_id
      wire_id = control.wire_id
      return unless wire_id

      parents[wire_id] = parent_id if parent_id
      controls[wire_id] = {
        control: control,
        state: control_local_wire_state(control)
      }
      control.children.each do |child|
        collect_control_wire_state(child, wire_id, controls, parents, visited)
      end
      control.props.each_value do |value|
        collect_embedded_wire_state(value, wire_id, controls, parents, visited)
      end
    end

    def collect_embedded_wire_state(value, parent_id, controls, parents, visited)
      case value
      when Control
        collect_control_wire_state(value, parent_id, controls, parents, visited)
      when Array
        value.each do |entry|
          collect_embedded_wire_state(entry, parent_id, controls, parents, visited)
        end
      when Hash
        value.each_value do |entry|
          collect_embedded_wire_state(entry, parent_id, controls, parents, visited)
        end
      end
    end

    def control_local_wire_state(control)
      {
        "type" => control.type,
        "props" => comparison_wire_value(control.props),
        "children" => control.children.map(&:wire_id)
      }
    end

    def current_shell_wire_state
      {
        "mode" => (@views.any? ? "views" : "implicit_view"),
        "roots" => (@views.any? ? @views : @root_controls).map(&:wire_id),
        "view_props" => comparison_wire_value(@view_props),
        "page_props" => comparison_wire_value(@page_props)
      }
    end

    # Controls are references in their parent's local state. Their contents
    # are deliberately excluded and tracked under their own wire IDs.
    def comparison_wire_value(value)
      case value
      when Control
        [Control, value.wire_id]
      when Array
        value.map { |entry| comparison_wire_value(entry) }
      when Hash
        value.each_with_object({}) do |(key, entry), result|
          result[key] = comparison_wire_value(entry)
        end
      when String
        value.dup
      else
        # A value object compares by what it sends: a dup of a TextStyle is
        # never == the original, so comparing dups re-sent it on every bare
        # update.
        hash = value_object_wire_hash(value)
        return [value.class, comparison_wire_value(hash)] if hash

        begin
          value.dup
        rescue TypeError
          value
        end
      end
    end

    def capture_published_wire_state!
      publish_wire_state_snapshot!(build_wire_state_snapshot)
    end

    def publish_wire_state_snapshot!(snapshot)
      @published_control_states = snapshot[:controls].transform_values { |entry| entry[:state] }
      @published_shell_state = snapshot[:shell]
    end

    def capture_published_control_tree!(control)
      controls = {}
      parents = {}
      collect_control_wire_state(control, nil, controls, parents, Set.new)
      controls.each do |wire_id, entry|
        @published_control_states[wire_id] = entry[:state]
      end
    end

    def capture_published_shell_state!
      @published_shell_state = current_shell_wire_state if @published_shell_state
    end

    def replace_root_controls(controls)
      visited = Set.new
      controls.each { |control| register_control_tree(control, visited) }
      @root_controls = controls

      refresh_dialogs_container!
      @view_props.each_value { |value| register_embedded_value(value, visited) }
      send_view_patch
    end

    def send_view_patch
      refresh_control_indexes!
      view_patches = build_view_patches
      page_patch_ops = build_page_patch_ops
      dialogs_sent = page_patch_ops.any? { |op| op[2] == "_dialogs" }
      # Until the first view patch after a containers-only register reply,
      # a container change that sent nothing still goes out on its own.
      stale_overlay = unsent_container_change?(@overlay_container)
      stale_services = unsent_container_change?(@services_container)
      stale_dialogs = unsent_container_change?(@dialogs_container)
      @containers_await_view_patch = false

      send_message(Protocol::ACTIONS[:patch_control], {
        "id" => 1,
        "patch" => [
          [0],
          [0, 0, "views", view_patches],
          *page_patch_ops
        ]
      })
      @overlay_container_mounted = true if @overlay_container.wire_id
      @dialogs_container_mounted = true if @dialogs_container.wire_id
      @services_container_mounted = true if @services_container.wire_id
      record_published_dialogs! if dialogs_sent
      # Before the snapshot below: the dialogs flush diffs the container's
      # controls and its list against what the client was last sent.
      push_overlay_update! if stale_overlay
      push_services_update! if stale_services
      push_dialogs_update! if stale_dialogs
      capture_published_wire_state!
    end

    # Whether +container+ went to the client in a register reply's
    # containers-only page patch and has changed since without sending
    # anything: the container itself (page.overlay << control, or a dialog,
    # snack bar or bottom sheet given to set_view_props or
    # page.update(:page, ...)) or any control inside it (a snack bar's
    # props["open"] set after page.snack_bar=, an overlay control's value).
    # Before the containers moved into that reply, the first view patch
    # carried them whole, so such a change still reached the client; the
    # view patch now leaves mounted containers out.
    def unsent_container_change?(container)
      return false unless @containers_await_view_patch
      return false unless @published_control_states.key?(container.wire_id)

      controls = {}
      collect_control_wire_state(container, nil, controls, {}, Set.new)
      controls.any? { |wire_id, entry| @published_control_states[wire_id] != entry[:state] }
    end

    def register_control_tree(control, visited = Set.new)
      return unless control
      return if visited.include?(control.object_id)

      visited << control.object_id
      assign_wire_id(control)
      control.runtime_page = self if control.respond_to?(:runtime_page=)
      @control_index[control.id.to_s] = control
      @wire_index[control.wire_id] = control
      # A Form links its fields before they are registered and serialized:
      # the event flags it needs go out with them, and its autovalidation
      # runs on every page refresh like a Flutter Form on rebuild.
      if control.respond_to?(:sync_form_fields!)
        @mounted_forms << control unless @mounted_forms.any? { |form| form.equal?(control) }
        control.sync_form_fields!
      end
      control.children.each { |child| register_control_tree(child, visited) }
      control.props.each_value { |value| register_embedded_value(value, visited) }
    end

    def implicit_view_patch
      view_patch = {
        "_c" => "View",
        "_i" => @view_id,
        "route" => (@page_props["route"] || @client_details["route"] || "/"),
        # Required by Flet layout engine so children with `expand` inside View
        # are wrapped with Expanded/Flexible on the Flutter side.
        "_internals" => { "host_expanded" => true }
      }
      @view_props.each { |k, v| view_patch[k] = serialize_patch_value(v) }
      view_patch["controls"] = @root_controls.map(&:to_patch)
      view_patch
    end

    def refresh_control_indexes!
      @control_index.clear
      @wire_index.clear
      @mounted_forms.clear
      visited = Set.new

      if @views.any?
        @views.each { |view| register_control_tree(view, visited) }
      else
        @root_controls.each { |control| register_control_tree(control, visited) }
        @view_props.each_value { |value| register_embedded_value(value, visited) }
      end
      @page_props.each_value { |value| register_embedded_value(value, visited) }
    end

    def sync_mounted_forms!
      @mounted_forms.each(&:sync_form_fields!)
    end

    def register_embedded_value(value, visited)
      case value
      when Control
        register_control_tree(value, visited)
      when Array
        value.each { |v| register_embedded_value(v, visited) }
      when Hash
        value.each_value { |v| register_embedded_value(v, visited) }
      end
    end

    def assign_wire_id(control)
      return if control.wire_id

      control.wire_id = @next_wire_id
      @next_wire_id += 1
    end

    def resolve_control(control_or_id)
      if control_or_id.respond_to?(:wire_id)
        control_or_id
      elsif control_or_id.to_s.match?(/^\d+$/)
        @wire_index[control_or_id.to_i]
      else
        @control_index[control_or_id.to_s]
      end
    end

    def normalize_props(hash)
      hash.each_with_object({}) do |(k, v), result|
        key = k.to_s
        key = "controls" if key == "children"
        result[key] = normalize_value(key, v)
      end
    end

    def normalize_value(key, value)
      return normalize_icon_slot_value(value) if icon_slot_key?(key)

      if icon_prop_key?(key)
        return normalize_icon_name(value.value) if value.is_a?(Ruflet::IconData)
        return normalize_icon_name(value.to_s) if value.is_a?(String) || value.is_a?(Symbol)
        return value if value.is_a?(Ruflet::Control)
        return value if value.nil?

        raise ArgumentError, "page #{key} must use an icon name string, not #{value.inspect}"
      end

      return value.value if value.is_a?(Ruflet::IconData)
      value.is_a?(Symbol) ? value.to_s : value
    end

    def normalize_icon_name(value)
      codepoint = Ruflet::MaterialIconLookup.codepoint_for(value)
      codepoint = Ruflet::CupertinoIconLookup.codepoint_for(value) if codepoint.nil?
      return codepoint unless codepoint.nil?

      raise ArgumentError, "page icon must use a known icon name, not #{value.inspect}"
    end

    # `leading:` and `trailing:` take a control or an icon. Construction sends
    # an icon name as its codepoint (Control#icon_prop_key?), and the renderer
    # draws a codepoint or a control but drops a String. Here a known icon
    # name becomes its codepoint too. Any other value (a control, an Integer,
    # nil, an unknown name) is sent as before, so nothing that worked raises.
    def normalize_icon_slot_value(value)
      name = value.is_a?(Ruflet::IconData) ? value.value : value
      if name.is_a?(String) || name.is_a?(Symbol)
        codepoint = Ruflet::MaterialIconLookup.codepoint_for(name.to_s)
        codepoint = Ruflet::CupertinoIconLookup.codepoint_for(name.to_s) if codepoint.nil?
        return codepoint unless codepoint.nil?
      end

      return value.value if value.is_a?(Ruflet::IconData)
      value.is_a?(Symbol) ? value.to_s : value
    end

    def build_route(route, query_params = {})
      base = route.to_s
      return base if query_params.nil? || query_params.empty?

      query = query_params.map { |k, v| "#{CGI.escape(k.to_s)}=#{CGI.escape(v.to_s)}" }.join("&")
      separator = base.include?("?") ? "&" : "?"
      "#{base}#{separator}#{query}"
    end

    def parse_query(route_value)
      query_string = route_value.to_s.split("?", 2)[1].to_s
      return {} if query_string.empty?

      URI.decode_www_form(query_string).group_by(&:first).each_with_object({}) do |(key, pairs), result|
        values = pairs.map(&:last)
        result[key] = values.size == 1 ? values.first : values
      end
    end

    def extract_route(data)
      case data
      when String
        data
      when Hash
        data["route"] || data[:route]
      else
        nil
      end
    end

    def dispatch_page_event(name:, data:)
      event_name = name.to_s
      event_name = event_name[3..-1] if event_name.start_with?("on_")
      @route_change_seen_since_reset = true if event_name == "route_change"
      handler = @page_event_handlers[event_name]
      return unless handler.respond_to?(:call)

      event = Event.new(name: name.to_s, target: 1, raw_data: data, page: self, control: nil)
      Control.call_handler(handler, event)
    end

    def apply_event_value_to_control(control, event)
      return unless event.typed_data && event.typed_data.respond_to?(:value)

      value = event.typed_data.value
      if control.props.key?("start_value") && control.props.key?("end_value")
        raw = event.typed_data.respond_to?(:raw) ? event.typed_data.raw : event.data
        range_value = value.is_a?(Hash) ? value : raw
        if range_value.is_a?(Hash)
          start_value = range_value["start_value"] || range_value[:start_value]
          end_value = range_value["end_value"] || range_value[:end_value]
          control.props["start_value"] = start_value unless start_value.nil?
          control.props["end_value"] = end_value unless end_value.nil?
          return
        end
      end

      return if value.nil?
      return if control.type == "selectionarea"

      prop_name =
        if event.name == "select"
          control.props.key?("value") ? "value" : "selected"
        elsif event.name == "select_change" && control.props.key?("selected")
          "selected"
        elsif control.props.key?("expanded")
          "expanded"
        elsif control.props.key?("selected")
          "selected"
        elsif control.props.key?("selected_index")
          "selected_index"
        else
          "value"
        end
      control.props[prop_name] = value
    end

    # Wire id of the root (first) or top (last) View, or of the implicit page
    # View when the app has no explicit views.
    def view_wire_id(which)
      view = which == :root_view ? @views.first : @views.last
      return @view_id unless view

      refresh_control_indexes! if view.wire_id.nil?
      view.wire_id
    end

    def top_view_prop(name)
      @views.empty? ? public_send(name) : @views.last.props[name]
    end

    def page_control_target?(control_or_id)
      control_or_id == 1 || control_or_id.to_s == "1" || control_or_id.to_s == "page"
    end

    # The client platform a device record describes: "web" in a browser
    # (Flet picks WebDeviceInfo whenever page.web), else the registered one.
    def device_info_platform
      return "web" if web

      platform = @client_details["platform"]
      platform.nil? ? nil : platform.to_s
    end

    def device_info_from(result)
      return nil unless result.is_a?(Hash) && !result.empty?

      DeviceInfo.new(platform: device_info_platform, data: result)
    end

    # Like Flet's PagePlatform.is_mobile (ios, android) and native only: a
    # browser cannot lock orientation. A client that did not report its
    # platform is left to answer for itself.
    def orientation_lock_supported?
      return false if web

      platform = @client_details["platform"]
      platform.nil? || platform.to_s == "ios" || platform.to_s == "android"
    end

    def serialize_patch_value(value)
      case value
      when Control
        value.to_patch
      when Ruflet::IconData
        value.value
      when Array
        value.map { |v| serialize_patch_value(v) }
      when Hash
        value.each_with_object({}) { |(k, v), result| result[k.to_s] = serialize_patch_value(v) }
      else
        hash = value_object_wire_hash(value)
        hash ? serialize_patch_value(hash) : value
      end
    end

    # The map a value object (Ruflet::TextStyle, StrutStyle, Offset,
    # Duration, a Struct) goes on the wire as: its to_h, as
    # Control#serialize_value sends it when the control is built. Without
    # it the codec fell back to to_s and sent "#<Ruflet::...:0x...>", which
    # the renderer cannot read. nil for anything else, which is sent as it
    # is: nil itself (nil.to_h is {}), collections (Range, Set, Enumerator:
    # their to_h raises or means something else), and objects whose to_h
    # raises or does not return a Hash.
    def value_object_wire_hash(value)
      return nil if value.nil? || !value.respond_to?(:to_h)
      return nil if value.is_a?(Enumerable) && !value.is_a?(Struct)

      hash = value.to_h
      hash.is_a?(Hash) ? hash : nil
    rescue StandardError
      nil
    end

    # Matches Control#icon_prop_key?: show_close_icon, show_edit_icon,
    # show_selected_icon and show_trailing_icon are booleans, not icons.
    def icon_prop_key?(key)
      return false if key.start_with?("show_")

      key == "icon" || key.end_with?("_icon")
    end

    def icon_slot_key?(key)
      key == "leading" || key == "trailing"
    end

    def refresh_dialogs_container!
      dialog_controls = (@dialogs + dialog_slots).uniq
      @dialogs_container.props["controls"] = dialog_controls
      @page_props["_dialogs"] = @dialogs_container
    end

    def refresh_overlay_container!
      @page_props["_overlay"] = @overlay_container
    end

    def push_overlay_update!
      refresh_control_indexes!

      if @overlay_container.wire_id
        send_message(Protocol::ACTIONS[:patch_control], {
          "id" => @overlay_container.wire_id,
          "patch" => [[0], [0, 0, "controls", serialize_patch_value(@overlay_container.children)]]
        })
        capture_published_control_tree!(@overlay_container)
      else
        send_view_patch
      end
    end

    def refresh_services_container!
      @page_props["_services"] = @services_container
    end

    def push_services_update!
      refresh_control_indexes!

      if @services_container.wire_id
        send_message(Protocol::ACTIONS[:patch_control], {
          "id" => @services_container.wire_id,
          "patch" => [[0], [0, 0, "_services", serialize_patch_value(@services_container.props["_services"])]]
        })
        capture_published_control_tree!(@services_container)
      else
        send_view_patch
      end
    end

    def push_dialogs_update!
      refresh_control_indexes!

      unless @dialogs_container.wire_id
        send_view_patch
        return
      end

      if @published_dialogs
        controls = {}
        collect_control_wire_state(@dialogs_container, nil, controls, {}, Set.new)
        send_dirty_control_patches(controls, dialogs_list_changes)
      else
        send_message(Protocol::ACTIONS[:patch_control], {
          "id" => @dialogs_container.wire_id,
          "patch" => [[0], [0, 0, "controls", serialize_patch_value(@dialogs_container.props["controls"])]]
        })
        record_published_dialogs!
      end
      capture_published_control_tree!(@dialogs_container)
    end

    # The dialogs layer changes by list operations on the client's copy of
    # `_dialogs.controls`, never by sending the whole list again. A dialog in
    # a re-sent list is a new control on the client: it presents a second
    # copy while the first stays on screen, and that first copy no longer
    # answers `open: false`. So Ruby keeps the list it last published
    # (@published_dialogs) and sends only the dialogs that joined or left it.
    #
    # A dialog that left the list while it is closing (`open: false` sent,
    # dismiss not reported yet) stays on the client until the client reports
    # it closed: removed in the same frame as its `open: false`, its route
    # would never be popped. The client reports a close with `open: false`
    # and a `dismiss` event (@client_closed_dialogs); such a dialog is then
    # removed, and re-added as a new control when it is shown again, as a
    # whole-list send did.
    #
    # Returns the operations, the dialogs they add, the client's list after
    # them, and the wire ids of dialogs the client keeps that have no
    # published state to diff against (their props are sent in full).
    def dialogs_list_changes
      wanted = Array(@dialogs_container.props["controls"])
      client = @published_dialogs.dup
      ops = []

      (client.length - 1).downto(0) do |index|
        control = client[index]
        closed_on_client = includes_control?(@client_closed_dialogs, control)
        next unless closed_on_client || !(includes_control?(wanted, control) || control.props["open"] == false)

        ops << [2, 1, index]
        client.delete_at(index)
      end

      added = []
      position = 0
      wanted.each do |control|
        position += 1 while position < client.length && !includes_control?(wanted, client[position])
        found = control_position(client, control)
        if found.nil?
          ops << [1, 1, position, serialize_patch_value(control)]
          client.insert(position, control)
          added << control
        elsif found != position
          ops << [3, 1, found, 1, position]
          client.insert(position, client.delete_at(found))
        end
        position += 1
      end

      unpublished = client.filter_map do |control|
        next unless control.wire_id && includes_control?(wanted, control) && !includes_control?(added, control)

        control.wire_id unless @published_control_states.key?(control.wire_id)
      end
      { id: @dialogs_container.wire_id, ops: ops, added: added, client: client, unpublished: unpublished }
    end

    # The whole dialogs list reached the client (a view patch that mounted
    # the container, the register reply, or a whole-list patch).
    def record_published_dialogs!
      @published_dialogs = Array(@dialogs_container.props["controls"]).dup
      @client_closed_dialogs = []
    end

    # The client's list is unknown (a new client is about to mount the
    # container): the next dialogs update sends the whole list.
    def forget_published_dialogs!
      @published_dialogs = nil
      @client_closed_dialogs = []
    end

    def publish_dialogs_list!(patch, changes)
      if patch
        # A send that raises leaves the client's list unknown.
        @published_dialogs = nil
        send_message(Protocol::ACTIONS[:patch_control], { "id" => changes[:id], "patch" => patch })
      end
      @published_dialogs = changes[:client]
      @client_closed_dialogs = @client_closed_dialogs.select do |control|
        includes_control?(@published_dialogs, control) && !includes_control?(changes[:added], control)
      end
    end

    # The client reported a dialog in its list closed (`open: false` or
    # `dismiss`), so it can leave the list without cutting its close short.
    # Looked up in the client's list, not the page tree: a dialog that left
    # the page (hot reload, a cleared slot) still reports its dismiss.
    def note_dialog_closed_on_client(target)
      return unless @published_dialogs

      wire_id = (target.respond_to?(:wire_id) ? target.wire_id : target).to_s
      control = @published_dialogs.find { |dialog| dialog.wire_id.to_s == wire_id }
      @client_closed_dialogs << control if control && !includes_control?(@client_closed_dialogs, control)
    end

    # A dialog the client reported closed and the app opened again since is
    # open on the client once that is sent: it must not be removed as closed.
    def forget_reopened_dialog_closes!
      @client_closed_dialogs.reject! { |control| control.props["open"] == true }
    end

    def includes_control?(controls, control)
      controls.any? { |entry| entry.equal?(control) }
    end

    def control_position(controls, control)
      controls.each_with_index { |entry, index| return index if entry.equal?(control) }
      nil
    end

    def dialog_slots
      [@dialog, @snack_bar, @bottom_sheet].compact
    end

    def latest_open_dialog
      @dialogs.reverse.find { |d| d.props["open"] != false }
    end

    def dialog_open?(dialog_control)
      @dialogs.include?(dialog_control) && dialog_control.props["open"] == true
    end

    def remove_dialog_tracking(control)
      return false unless @dialogs.include?(control)

      @dialogs.delete(control)
      clear_dialog_slots(control)
      refresh_dialogs_container!
      true
    end

    def clear_dialog_slots(control)
      @dialog = nil if @dialog.equal?(control)
      @snack_bar = nil if @snack_bar.equal?(control)
      @bottom_sheet = nil if @bottom_sheet.equal?(control)
    end

    def assign_split_prop(key, value)
      # Every page/view prop entry point (page.on_x =, set_view_props, the DSL
      # page(...), update(:page, ...)) lands here, so no handler reaches a patch.
      target = Registry.prop_target(key)
      if key.start_with?("on_") && (value.nil? || value.respond_to?(:call))
        assign_page_handler(key, value)
      elsif target == :page_and_view
        @page_props[key] = value
        @view_props[key] = value
      elsif DIALOG_PROP_KEYS.include?(key)
        instance_variable_set("@#{key}", value)
        refresh_dialogs_container!
      elsif target == :page
        @page_props[key] = value
      else
        @view_props[key] = claim_prop_control(value)
      end
    end

    # A control assigned as page chrome (page.appbar = ..., set_view_props)
    # inside a DSL block was attached to that block when it was built; take
    # it back so it is not also laid out as a body control.
    def claim_prop_control(value)
      # reclaim reads props: a control or a list of controls in a slot.
      UI::PropControls.reclaim("value" => value)
      value
    end

    # page.on_scroll = ->(e) {} keeps the handler on the Ruby side and sends
    # only `on_scroll: true`: on the implicit View for View events, otherwise
    # on the Page. nil removes both.
    def assign_page_handler(prop_name, handler)
      event_name = prop_name.delete_prefix("on_")
      flags = view_event?(event_name) ? @view_props : @page_props
      if handler.nil?
        @page_event_handlers.delete(event_name)
        # Page props merge on the client, so a flag that was on needs an
        # explicit nil there; the View is rebuilt from @view_props each time.
        if flags.equal?(@page_props)
          flags[prop_name] = nil if flags.key?(prop_name)
        else
          flags.delete(prop_name)
        end
      else
        @page_event_handlers[event_name] = handler
        flags[prop_name] = true
      end
    end

    # Events the client fires on a View (the View's on_* keywords).
    def view_event?(event_name)
      Ruflet::UI::Controls::RufletComponents::ViewControl::KEYWORDS.include?("on_#{event_name}".to_sym)
    end

    def build_view_patches
      if @views.any?
        @views.map(&:to_patch)
      else
        [implicit_view_patch]
      end
    end

    def build_page_patch_ops
      @page_props.filter_map do |k, v|
        # Keep internal containers stable after initial mount.
        # Re-sending them as full objects can replace Control instances with
        # same IDs and detach service invoke listeners on the Flutter side.
        next nil if k == "_overlay" && @overlay_container_mounted
        next nil if k == "_dialogs" && @dialogs_container_mounted
        next nil if k == "_services" && @services_container_mounted

        [0, 0, k, serialize_patch_value(v)]
      end
    end

    def service_by_type(type)
      compact_type = type.to_s.downcase.delete("_")
      services.find do |service|
        service.is_a?(Control) && service.type.to_s.downcase.delete("_") == compact_type
      end
    end

    def service_with_created(type)
      existing = service_by_type(type)
      return [existing, false] if existing

      [service(type), true]
    end

    def ensure_clipboard_service
      service_with_created(:clipboard)
    end

    def invoke_clipboard_method(method_name, args: nil, timeout:, on_result:)
      clipboard, = ensure_clipboard_service
      invoke(
        clipboard,
        method_name,
        args: args,
        timeout: timeout,
        on_result: on_result
      )
    rescue StandardError => e
      on_result&.call(nil, e.message)
    end

    def ensure_url_launcher_service
      service(:url_launcher)
    end

    def ensure_haptic_feedback_service
      service(:haptic_feedback)
    end

    def invoke_haptic_feedback(method_name, timeout:, on_result:)
      haptic_feedback = ensure_haptic_feedback_service
      invoke(haptic_feedback, method_name, timeout: timeout, on_result: on_result)
    end

    def ensure_connectivity_service
      service_with_created(:connectivity)
    end

    def invoke_connectivity_method(method_name, timeout:, on_result:)
      connectivity, = ensure_connectivity_service
      invoke(
        connectivity,
        method_name,
        timeout: timeout,
        on_result: on_result
      )
    rescue StandardError => e
      on_result&.call(nil, e.message)
    end

    def ensure_battery_service
      service_with_created(:battery)
    end

    def ensure_share_service
      service(:share)
    end

    def ensure_shared_preferences_service
      service(:shared_preferences)
    end

    def invoke_shared_preferences(method_name, args: nil, timeout:, on_result:)
      shared_preferences = ensure_shared_preferences_service
      invoke(shared_preferences, method_name, args: args, timeout: timeout, on_result: on_result)
    end

    def ensure_wakelock_service
      service(:wakelock)
    end

    def invoke_wakelock(method_name, timeout:, on_result:)
      wakelock = ensure_wakelock_service
      invoke(wakelock, method_name, timeout: timeout, on_result: on_result)
    end

    def ensure_flashlight_service
      service(:flashlight)
    end

    def invoke_flashlight(method_name, timeout:, on_result:)
      flashlight = ensure_flashlight_service
      invoke(flashlight, method_name, timeout: timeout, on_result: on_result)
    end

    def ensure_screen_brightness_service
      service(:screen_brightness)
    end

    def invoke_screen_brightness(method_name, args: nil, timeout:, on_result:)
      screen_brightness = ensure_screen_brightness_service
      invoke(screen_brightness, method_name, args: args, timeout: timeout, on_result: on_result)
    end

    def invoke_battery_method(method_name, timeout:, on_result:)
      battery, = ensure_battery_service
      invoke(
        battery,
        method_name,
        timeout: timeout,
        on_result: on_result
      )
    rescue StandardError => e
      on_result&.call(nil, e.message)
    end

    def ensure_storage_paths_service
      service_with_created(:storage_paths)
    end

    def invoke_storage_paths(method_name, timeout:, on_result:)
      storage_paths, = ensure_storage_paths_service
      invoke(
        storage_paths,
        method_name,
        timeout: timeout,
        on_result: on_result
      )
    rescue StandardError => e
      on_result&.call(nil, e.message)
    end

    def invoke_file_picker(method_name, args, timeout:, on_result:)
      picker = service(:file_picker)
      invoke(
        picker,
        method_name,
        args: args,
        timeout: timeout,
        on_result: on_result
      )
    rescue StandardError => e
      on_result&.call(nil, e.message)
    end
  end
end
