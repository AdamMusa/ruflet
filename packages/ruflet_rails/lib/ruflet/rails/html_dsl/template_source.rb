# frozen_string_literal: true

require "uri"

module Ruflet
  module Rails
    module HtmlDsl
      # The ERB file as the app.
      #
      # A normal Ruflet app is a Ruby file: handlers run in the session, mutate
      # state, and the page diffs and patches over the WebSocket. This puts an
      # ERB file in that slot. Templates under app/views describe the screen,
      # and a tap calls a method on the developer's own controller — directly,
      # in the session — after which the template re-renders and only the
      # changed controls are patched.
      #
      # There is no request: no routing, no middleware, no Rack env, and so no
      # "Started POST … Completed 200 OK" per tap. What that costs is the parts
      # of Rails that only exist because of a request — `flash`, `cookies`,
      # CSRF, and the controller's callbacks (`before_action`, `after_action`,
      # `around_action`), because the action is called directly rather than
      # through `process_action`. State lives where a Ruflet app keeps it
      # instead: in the controller instance, which is held for the life of the
      # session, so an ordinary `@count` survives from one tap to the next, and
      # in a `session` hash the connection holds. A controller whose callbacks
      # are skipped this way is named once in the log (see SkippedCallbacks).
      #
      class TemplateSource
        Response = Struct.new(:body, :url, keyword_init: true)

        def initialize
          @controllers = {}
          @session = indifferent({})
          @templates = {}
          @lookups = {}
        end

        # A redirect is followed by rendering the screen it names, so a chain
        # cannot run away.
        MAX_REDIRECTS = 5

        def fetch(url, params: nil, redirects: 0)
          path = URI.parse(url.to_s).path.to_s
          screen = NativeScreens.resolve(path)
          return missing(url, path) unless screen

          controller = controller_for(screen[:controller])
          assign_params(controller, params, screen[:params])
          invoke(controller, screen[:action])

          # `redirect_to` means "this is not the screen to show". Follow it and
          # render the one it names, which is what a browser would arrive at.
          if (target = controller.ruflet_redirect_target)
            controller.ruflet_redirect_target = nil
            raise "Too many redirects from #{path}" if redirects >= MAX_REDIRECTS

            return fetch(target, redirects: redirects + 1)
          end

          # An action like #counter_increment changes state and then re-renders
          # counter.html.erb, whose ivars only #counter assigns. Without running
          # the screen's own action the template redraws from whatever the last
          # visit left behind — the tap works and the screen never moves.
          own = template_action(screen)
          invoke(controller, own) if own && own != screen[:action].to_s && controller.ruflet_render_target.nil?

          Response.new(body: render(screen, controller), url: url)
        rescue StandardError => e
          Response.new(body: failure_markup(path, e), url: url)
        end

        private

        # One instance per controller class, for the life of the session. This
        # is what makes `@count` behave the way a local in a Ruflet Ruby app
        # does: it is simply still there on the next tap.
        def controller_for(klass)
          @controllers[klass] ||= build_controller(klass)
        end

        def build_controller(klass)
          SkippedCallbacks.report(klass)
          instance = klass.new
          instance.singleton_class.include(ScreenContext)
          # One session for the connection, shared by every screen in it. A
          # controller keeps `session[:count]` working with no request behind
          # it, and screens can hand state to each other as they always have.
          instance.ruflet_screen_session = @session
          instance
        end

        def invoke(controller, action)
          return unless controller.respond_to?(action, true)

          controller.send(action)
        end

        # Params arrive from a form's fields and from trailing path segments
        # (/native/device_feature/camera -> id "camera"), not from a Rack env.
        def assign_params(controller, form_params, path_params)
          values = {}
          Array(path_params).each_with_index { |value, index| values[index.zero? ? "id" : "param#{index}"] = value }
          (form_params || {}).each { |key, value| values[key.to_s] = value }
          controller.ruflet_screen_params = indifferent(values)
        end

        def indifferent(values)
          return values unless defined?(::ActiveSupport::HashWithIndifferentAccess)

          ::ActiveSupport::HashWithIndifferentAccess.new(values)
        end

        # The screen a method belongs to. `counter_increment` has no template of
        # its own, so it re-renders `counter` — the screen the button was on.
        # Rendering the compiled template directly, rather than through
        # `view.render(template:)`, measures about four times faster: the long
        # way re-resolves the template and fires the render instrumentation on
        # every tap, and a screen re-renders on every tap.
        def render(screen, controller)
          prefix = controller_path(screen[:controller])
          # A controller that asked for a particular template gets it. This is
          # how `render :form_result` reaches the screen the action means to
          # show, rather than the one its own name implies.
          action = controller.ruflet_render_target || template_action(screen)
          controller.ruflet_render_target = nil
          raise "No template for #{screen[:controller]}##{screen[:action]}" unless action

          view = view_class.new(lookup_for(prefix), assigns_for(controller), nil)
          # The app's own helpers (ApplicationHelper and any controller-specific
          # ones) are what a screen reaches for as readily as the DSL's tags.
          helpers = screen[:controller].try(:_helpers)
          view.extend(helpers) if helpers
          bridge_helper_methods(view, screen[:controller], controller)

          # Partials still go through view.render (that is how a template asks
          # for one), and each announces itself to the log subscriber. A screen
          # re-renders on every tap, so a partial-backed screen would narrate
          # every tap into the log. Nothing here is a request; there is nothing
          # for that line to tell anyone.
          silence_view_logging { template_for_render(prefix, action).render(view, {}) }
        end

        # `helper_method :current_user` puts a `current_user` into the
        # controller's helpers module that calls `controller.current_user`.
        # The view here has no controller (nothing here is a request), so that
        # call raised NoMethodError on nil. Each helper method the app's own
        # controllers declare is sent to the screen's controller instead, the
        # instance that ran the action, and the view's `controller` stays nil.
        #
        # The ones declared on ActionController::Base itself (Rails' cookies,
        # flash, CSRF and CSP helpers, and any a gem adds there) are left out:
        # they read the request, which a screen does not have, and they stay
        # exactly as they were.
        def bridge_helper_methods(view, klass, controller)
          names = klass.respond_to?(:_helper_methods) ? Array(klass._helper_methods) : []
          framework = framework_helper_methods(klass)
          names = names.reject { |name| framework.include?(name.to_s) }
          return if names.empty?

          view.instance_variable_set(:@_ruflet_screen_controller, controller)
          view.extend(self.class.helper_method_bridge(names))
        end

        def framework_helper_methods(klass)
          return [] unless defined?(::ActionController::Base) && klass.is_a?(Class) && klass < ::ActionController::Base

          Array(::ActionController::Base._helper_methods).map(&:to_s)
        end

        # One module per list of names, for the life of the process: a screen
        # re-renders on every tap, and the module only reads the ivar above.
        def self.helper_method_bridge(names)
          key = names.map(&:to_s).uniq.freeze
          @helper_method_bridges ||= {}
          @helper_method_bridges[key] ||= Module.new do
            key.each do |name|
              define_method(name) do |*args, **kwargs, &block|
                @_ruflet_screen_controller.send(name, *args, **kwargs, &block)
              end
            end
          end
        end

        # Per-thread, so a concurrent web request keeps its own logging.
        def silence_view_logging(&block)
          logger = defined?(ActionView::Base.logger) ? ActionView::Base.logger : nil
          return yield unless logger.respond_to?(:silence)

          logger.silence(::Logger::ERROR, &block)
        rescue StandardError
          yield
        end

        # Holding the compiled template would otherwise defeat template
        # reloading, so re-resolve when the file changes. A stat costs a
        # fraction of what resolving again does.
        def template_for_render(prefix, action)
          key = "#{prefix}/#{action}"
          cached, stamp = @templates[key]
          return cached if cached && (current = template_mtime(cached)) && current == stamp

          # Only once the file has actually changed. Nothing here runs inside
          # Rails' reloader, so an edited template is never invalidated for us,
          # and the resolver caches process-wide — but discarding the view class
          # on a first resolve would strand the partials already compiled into
          # it, so this must not fire on the way in.
          invalidate_templates! if cached

          template = lookup_for(prefix).find_template(action, [prefix], false, [])
          @templates[key] = [template, template_mtime(template)]
          template
        end

        def invalidate_templates!
          ActionView::LookupContext::DetailsKey.clear
          @templates = {}
          @lookups = {}
          @template_actions = {}
          self.class.reset_view_class!
        end

        def template_mtime(template)
          return nil unless template

          File.mtime(template.identifier)
        rescue SystemCallError
          nil
        end

        # Partials in a screen ("render \"nav\"") resolve relative to the
        # controller's own view folder, so each prefix gets its own context.
        # Never mutated after creation.
        def lookup_for(prefix)
          @lookups[prefix] ||= build_lookup_context([prefix])
        end

        def template_action(screen)
          prefix = controller_path(screen[:controller])
          @template_actions ||= {}
          @template_actions[[prefix, screen[:action]]] ||=
            candidates_for(screen[:action]).find { |action| lookup_for(prefix).exists?(action, [prefix]) }
        end

        # counter_increment -> counter_increment, counter
        def candidates_for(action)
          parts = action.to_s.split("_")
          parts.length.downto(1).map { |take| parts.first(take).join("_") }
        end

        def controller_path(klass)
          klass.respond_to?(:controller_path) ? klass.controller_path : klass.name.sub(/Controller\z/, "").downcase
        end

        def assigns_for(controller)
          controller.instance_variables.each_with_object({}) do |name, out|
            key = name.to_s.delete_prefix("@")
            next if key.start_with?("ruflet_screen")

            out[key] = controller.instance_variable_get(name)
          end
        end

        # One view class for the whole process, not per session. ActionView
        # caches compiled templates process-wide, and a template compiles its
        # render method into the class that first rendered it — so a class per
        # session hands the second connection a template that believes it is
        # already compiled, and every screen it shares raises NoMethodError.
        class << self
          def view_class
            @view_class ||= ActionView::Base.with_empty_template_cache
          end

          def reset_view_class!
            @view_class = nil
          end
        end

        def view_class = self.class.view_class

        def build_lookup_context(prefixes = [])
          ActionView::LookupContext.new(::ActionController::Base.view_paths, {}, prefixes)
        end


        def missing(url, path)
          Response.new(body: <<~HTML, url: url)
            <column class="p-6 gap-2">
              <h3>No screen for #{ERB::Util.html_escape(path)}</h3>
              <text class="text-slate-500">No controller action matches this path.</text>
            </column>
          HTML
        end

        def failure_markup(path, error)
          <<~HTML
            <column class="p-6 gap-2">
              <h3>Screen failed</h3>
              <text class="text-slate-500">#{ERB::Util.html_escape(path)}</text>
              <text class="text-red-600">#{ERB::Util.html_escape("#{error.class}: #{error.message}")}</text>
            </column>
          HTML
        end

        # A screen calls its action directly, so the controller's callbacks
        # never run: a `before_action :authenticate_user!` does not guard an
        # erb_to_native screen. That is by design (there is no request for a
        # filter to inspect), but a filter that silently stops applying is
        # easy to miss. So the first time a controller class with callbacks of
        # the app's own serves a screen, this names them in one log line.
        #
        # Not listed: callbacks every controller inherits from
        # ActionController::Base (CSRF verification, and whatever gems install
        # there), and blocks Rails' own macros declare (allow_browser,
        # rate_limit, content_security_policy). They guard parts of a request
        # that do not exist here. The exception is an access guard the app
        # declares with a Rails macro (http_basic_authenticate_with): it is
        # listed by the macro's name, since it no longer guards the screen.
        # Set RUFLET_RAILS_QUIET_CALLBACKS=1 to silence the line.
        module SkippedCallbacks
          QUIET_ENV = "RUFLET_RAILS_QUIET_CALLBACKS"
          FRAMEWORK_GEMS = %w[actionpack actionview activesupport railties].freeze
          # Framework files whose callback blocks are access guards an app
          # declares, keyed to the macro that declares them.
          GUARD_MACROS = {
            "action_controller/metal/http_authentication.rb" => "http_basic_authenticate_with"
          }.freeze

          @reported = {}
          @mutex = Mutex.new

          class << self
            def report(klass)
              return if quiet?

              names = skipped(klass)
              # Once per class and callback list, so a development reload
              # repeats it only when the callbacks changed.
              return if names.empty? || !first_report?([klass.name || klass, names])

              log("[ruflet_rails] #{klass.name || klass.inspect}: #{names.join(', ')} " \
                  "#{names.one? ? 'does' : 'do'} not run for erb_to_native screens, which call the " \
                  "action directly, without a request. Set #{QUIET_ENV}=1 to silence this.")
            rescue StandardError
              # Reporting must never be the reason a screen fails to render.
              nil
            end

            # ["before_action :require_admin!", "after_action (block at app/controllers/x.rb:4)"]
            def skipped(klass)
              return [] unless klass.respond_to?(:_process_action_callbacks)

              inherited = framework_chain
              klass._process_action_callbacks.filter_map do |callback|
                next if inherited.include?([callback.kind, callback.filter])

                if (macro = guard_macro(callback.filter))
                  next "#{callback.kind}_action (#{macro})"
                end
                next if framework_code?(klass, callback.filter)

                "#{callback.kind}_action #{describe(callback.filter)}"
              end.uniq
            end

            # For tests.
            def reset!
              @mutex.synchronize { @reported = {} }
            end

            private

            def quiet?
              %w[1 true yes].include?(ENV[QUIET_ENV].to_s.strip.downcase)
            end

            def first_report?(key)
              @mutex.synchronize do
                next false if @reported[key]

                @reported[key] = true
              end
            end

            def framework_chain
              return [] unless defined?(::ActionController)

              %w[Base API].flat_map do |name|
                # A base that is not loaded yet has no subclasses, so nothing
                # inherits from it. Asking for it would autoload it and run its
                # load hooks, as ActionController::API would be in a
                # development app that never uses it.
                next [] if !::ActionController.const_defined?(name, false) || ::ActionController.autoload?(name)

                base = ::ActionController.const_get(name, false)
                next [] unless base.respond_to?(:_process_action_callbacks)

                base._process_action_callbacks.map { |callback| [callback.kind, callback.filter] }
              end
            end

            # A symbol names a method and a block is its own code; where that
            # code lives says whose callback it is.
            def framework_code?(klass, filter)
              file =
                case filter
                when Symbol then klass.instance_method(filter).source_location&.first
                when Proc then filter.source_location&.first
                end
              file && framework_roots.any? { |root| file.start_with?(root) }
            rescue NameError
              false
            end

            # The macro behind a framework block that guards access, if any.
            def guard_macro(filter)
              return unless filter.is_a?(Proc)

              file = filter.source_location&.first
              return unless file && framework_roots.any? { |root| file.start_with?(root) }

              GUARD_MACROS.find { |suffix, _| file.end_with?("/#{suffix}") }&.last
            end

            def framework_roots
              @framework_roots ||= FRAMEWORK_GEMS.filter_map do |name|
                spec = Gem.loaded_specs[name]
                File.join(spec.full_gem_path, "") if spec
              end
            end

            def describe(filter)
              case filter
              when Symbol then filter.inspect
              when Proc
                file, line = filter.source_location
                file ? "(block at #{relative(file)}:#{line})" : "(block)"
              when Module then filter.name.to_s
              else filter.class.name.to_s
              end
            end

            def relative(file)
              root = defined?(::Rails.root) && ::Rails.root ? File.join(::Rails.root.to_s, "") : nil
              root && file.start_with?(root) ? file.delete_prefix(root) : file
            end

            def log(message)
              logger = defined?(::Rails.logger) ? ::Rails.logger : nil
              logger ? logger.warn(message) : Kernel.warn(message)
            end
          end
        end

        # Gives a plain controller instance the few things a screen needs
        # without a request behind it.
        module ScreenContext
          attr_writer :ruflet_screen_params, :ruflet_screen_session
          attr_accessor :ruflet_render_target, :ruflet_redirect_target

          # `render :form_result` and `redirect_to "/whatsapp"` are how a Rails
          # action says which screen it means. Neither can do its usual job with
          # no response to write to, so each records the intent and the session
          # acts on it.
          def render(*args, **options)
            target = args.first || options[:template] || options[:action] || options[:partial]
            self.ruflet_render_target = target.to_s.sub(%r{\A.*/}, "") if target
            nil
          end

          def redirect_to(target, **_options)
            self.ruflet_redirect_target = target.to_s
            nil
          end

          # Outlives the tap, like a Rails session, but held by the connection
          # rather than a cookie.
          def session
            @ruflet_screen_session ||= {}
          end

          def params
            @ruflet_screen_params ||= {}
          end

        end
      end
    end
  end
end
