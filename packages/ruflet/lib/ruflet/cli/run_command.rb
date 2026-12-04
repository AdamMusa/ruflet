# frozen_string_literal: true

require "optparse"
require "rbconfig"
require "socket"
require "timeout"
require "tmpdir"
require "fileutils"
require "json"
require "net/http"
require "uri"
require "thread"
require "io/console"
require "open3"
require "time"
require_relative "verified_install"

module Ruflet
  module CLI
    module RunCommand
      # Release assets were published as ruflet_client-* before the preview
      # client became Ruflet Explorer. Ask for the current names, but keep
      # recognising the old ones so an existing release still resolves.
      ASSET_PREFIX = "ruflet_explorer"
      LEGACY_ASSET_PREFIX = "ruflet_client"
      CLIENT_CHANNEL_MANIFEST = "#{ASSET_PREFIX}-manifest.json"
      LEGACY_CLIENT_CHANNEL_MANIFEST = "#{LEGACY_ASSET_PREFIX}-manifest.json"
      DEFAULT_CLIENT_UPDATE_INTERVAL = 6 * 60 * 60
      # Child fd on which the hot-reload harness reports its boot progress
      # (see Ruflet::HotReload::Runner#report): READY_TRAP_ARMED once its USR1
      # trap is installed, then READY_UP once the app is captured and watched.
      READY_FD = 3
      READY_TRAP_ARMED = "t"
      READY_UP = "."
      # An app that has trapped USR1 but has not reported READY_UP by then
      # gets queued reloads anyway. It may never report: it can start its
      # server some way the harness does not capture.
      READY_FALLBACK_SECONDS = 5
      # Addresses another local server may hold the chosen port on while the
      # 0.0.0.0 bind still succeeds (see loopback_port_taken?).
      LOOPBACK_PROBE_HOSTS = %w[127.0.0.1 ::1].freeze
      # What the boot probe meets while the app's server is not up: nothing
      # listening, or a listener that went away during the connect or the
      # write (an app stopped by "R", or one that crashed). EINVAL is macOS
      # refusing a probe whose own port is the target port (it connected to
      # itself). Each means "not up yet" (see wait_for_server_boot).
      BOOT_PROBE_NOT_UP_ERRORS = [
        Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ECONNRESET,
        Errno::ECONNABORTED, Errno::EPIPE, Errno::EINVAL
      ].freeze

      def command_run(args)
        options = parse_run_options(args)
        return report_run_device_unsupported(options[:device]) if options[:device]

        script_token = args.shift || "main"
        script_path = resolve_script(script_token)
        unless script_path
          warn "Script not found: #{script_token}"
          warn "Expected: ./#{script_token}.rb, ./#{script_token}, or explicit file path."
          return 1
        end
        template_root = TemplateSurfaceCheck.run_root(self)
        if template_root && !TemplateSurfaceCheck.check(self, template_root, strict: options[:strict], files: [script_path])
          return 1
        end

        selected_port = resolve_backend_port(options[:target], requested_port: options[:requested_port])
        return 1 unless selected_port
        env = {
          "RUFLET_TARGET" => options[:target],
          "RUFLET_SUPPRESS_SERVER_BANNER" => "1",
          "RUFLET_PORT" => selected_port.to_s
        }
        apply_local_ruflet_dev_overrides(env)
        assets_dir = File.join(File.dirname(script_path), "assets")
        env["RUFLET_ASSETS_DIR"] = assets_dir if File.directory?(assets_dir)

        # The backend serves the web client itself so both share one origin.
        if options[:target] == "web"
          web_client_dir = detect_web_client_dir
          if web_client_dir
            env["RUFLET_WEB_CLIENT_DIR"] = web_client_dir
          else
            warn "Web client build not found and prebuilt download failed."
            warn "Build one with `ruflet build web`, or set RUFLET_CLIENT_DIR."
            return 1
          end
        end

        print_run_banner(target: options[:target], requested_port: options[:requested_port], port: selected_port)
        print_mobile_qr_hint(port: selected_port) if options[:target] == "mobile"
        print_hot_reload_banner if options[:reload]

        gemfile_path = find_nearest_gemfile(Dir.pwd)
        cmd = build_runtime_command(script_path, gemfile_path: gemfile_path, env: env, reload: options[:reload])
        return 1 unless cmd

        run_state = new_run_state(track_ready: options[:reload] && manual_reload_supported?)
        spawn_app_child(env, cmd, run_state)
        reload_input_thread = options[:reload] ? start_reload_input_thread(run_state) : nil
        launched_client_pids = launch_target_client(options[:target], selected_port, run_state)
        forward_signal = lambda do |signal|
          begin
            signal_app_child(signal, run_state)
          rescue Errno::ESRCH
            nil
          end
        end

        previous_int = Signal.trap("INT") { forward_signal.call("INT") }
        previous_term = Signal.trap("TERM") { forward_signal.call("TERM") }

        loop do
          # An app that exited while its server was starting has been reaped
          # by wait_for_server_boot already; its status is kept for here.
          status = run_state.delete(:boot_exit_status) || wait_app_child(run_state)
          return status.success? ? 0 : (status.exitstatus || 1) unless run_state[:restart]

          # Full restart requested ("R"): respawn the backend; connected
          # clients reconnect and re-register on their own (Ruflet-style).
          run_state[:restart] = false
          puts "Restarting app..."
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          spawn_app_child(env, cmd, run_state)
          next unless wait_for_server_boot(selected_port, run_state)

          elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
          puts "Restarted in #{elapsed_ms}ms"
        end
      rescue Commands::HelpRequested => e
        Commands.report_stop("run", e)
      ensure
        reload_input_thread&.kill if defined?(reload_input_thread)
        Signal.trap("INT", previous_int) if defined?(previous_int) && previous_int
        Signal.trap("TERM", previous_term) if defined?(previous_term) && previous_term

        if defined?(run_state) && run_state && run_state[:child_pid]
          begin
            signal_app_child("TERM", run_state)
          rescue Errno::ESRCH, Errno::EPERM
            # EPERM: on macOS a group whose only member is the exited app,
            # not reaped yet (an error is on its way out), cannot be
            # signalled. Nothing is left to stop.
            nil
          end
        end

        Array(defined?(launched_client_pids) ? launched_client_pids : nil).compact.each do |pid|
          if windows_native_ruby?
            stop_launched_process_on_windows(pid)
            next
          end

          begin
            Process.kill("TERM", -pid)
          rescue Errno::ESRCH
            begin
              Process.kill("TERM", pid)
            rescue Errno::ESRCH
              nil
            end
          end
        end

      end

      private

      def parse_run_options(args)
        options = { target: "mobile", requested_port: 8550, reload: true }
        # --strict is read only as written, before OptionParser, so that no
        # abbreviation of it (-s, --st, ...) comes to mean it: those stay
        # unknown flags, as before it existed. Arguments after `--` are left.
        terminator = args.index("--") || args.length
        if args.first(terminator).include?("--strict")
          options[:strict] = true
          args.replace(args.first(terminator).reject { |arg| arg == "--strict" } + args.drop(terminator))
        end
        parser = OptionParser.new do |o|
          o.on("--web") { options[:target] = "web" }
          # -d reached --desktop as its only abbreviation before --device
          # existed, and must keep doing so (as must --d and --de).
          o.on("-d", "--desktop", "--de", "--d") { options[:target] = "desktop" }
          o.on("--port PORT", Integer) { |v| options[:requested_port] = v }
          o.on("--no-reload") { options[:reload] = false }
          o.on("--device ID") { |v| options[:device] = v }
          o.on("-h", "--help") { raise Commands::HelpRequested }
        end
        parser.parse!(args)
        options
      end

      # `--device` is reserved for running the app's own Flutter client on a
      # device; until that exists, say how to get the app onto one.
      def report_run_device_unsupported(device)
        warn "ruflet run: --device is not supported yet."
        warn "To open the app on a phone or emulator, run `ruflet run` and scan the QR code with Ruflet Explorer,"
        warn "or build and install it: `ruflet build apk --self`, then `ruflet install --device #{device}`."
        1
      end

      def build_runtime_command(script_path, gemfile_path:, env:, reload: false)
        entry_script = script_path
        if reload
          env["RUFLET_APP_SCRIPT"] = script_path
          env["RUFLET_WATCH_ROOT"] = File.dirname(script_path)
          env["RUFLET_BOOTSNAP_DIR"] = bootsnap_cache_dir(script_path)
          entry_script = hot_reload_harness_path
        end

        if gemfile_path
          env["BUNDLE_GEMFILE"] = gemfile_path
          bundle_ready = system(env, RbConfig.ruby, "-S", "bundle", "check", out: File::NULL, err: File::NULL)
          return nil unless bundle_ready || system(env, RbConfig.ruby, "-S", "bundle", "install")

          return [RbConfig.ruby, "-rbundler/setup", entry_script]
        end

        [RbConfig.ruby, entry_script]
      end

      def hot_reload_harness_path
        File.expand_path("../hot_reload/harness.rb", __dir__)
      end

      # Persistent, per-app bootsnap cache so it stays warm across restarts.
      # Kept under ~/.ruflet (not the project, so nothing to gitignore) and
      # keyed by app path + Ruby version so bytecode never crosses apps or
      # incompatible VMs.
      def bootsnap_cache_dir(script_path)
        app_key = File.dirname(File.expand_path(script_path)).gsub(/[^a-zA-Z0-9]+/, "-").delete_prefix("-")
        File.join(Dir.home, ".ruflet", "bootsnap", RUBY_VERSION, app_key)
      end

      def manual_reload_supported?
        $stdin.tty? && Signal.list.key?("USR1")
      end

      def print_hot_reload_banner
        hint = manual_reload_supported? ? "; press \"r\" to reload, \"R\" to restart" : ""
        puts "Hot reload: watching *.rb#{hint} (disable with --no-reload)"
      end

      def start_reload_input_thread(run_state)
        return nil unless manual_reload_supported?

        Thread.new do
          loop do
            key = read_reload_key
            break if key.nil?
            break unless handle_reload_command(key, run_state)
          end
        rescue StandardError
          nil
        end
      end

      # Single keypress, no Enter required. getch puts the terminal in raw
      # mode only for the duration of the read; intr keeps Ctrl-C working.
      def read_reload_key
        $stdin.getch(intr: true)
      rescue ArgumentError
        # Older Rubies without the intr keyword.
        $stdin.getch
      rescue StandardError
        nil
      end

      # With manual reload, the app child reports through a pipe once its USR1
      # trap is installed and again once it is up. Until then "r" is queued:
      # USR1 delivered before the trap meets Ruby's default action and kills
      # the booting app, which ends the whole session. Once the trap is
      # reported, a queued reload is sent after ready_fallback_seconds even if
      # the app never reports it is up (nil: wait for that report).
      def new_run_state(track_ready:, ready_fallback_seconds: READY_FALLBACK_SECONDS)
        state = { child_pid: nil, restart: false }
        if track_ready
          state.merge!(lock: Mutex.new, ready: false, reload_pending: false, retired_pid: nil,
                       ready_fallback_seconds: ready_fallback_seconds)
        end
        state
      end

      # Ruby built for Windows itself (mswin, MinGW/RubyInstaller). Cygwin's
      # Ruby is POSIX: it has process groups and keeps the POSIX paths.
      def windows_native_ruby?
        RbConfig::CONFIG["host_os"].to_s.match?(/mswin|mingw/i)
      end

      # The app child leads its own process group, so the terminal's Ctrl-C
      # reaches `ruflet run`, which then stops the app. CRuby has `pgroup:`
      # only where setpgid exists; Windows builds reject it (ArgumentError:
      # wrong exec option symbol) and take `new_pgroup:` instead.
      def app_child_group_options
        windows_native_ruby? ? { new_pgroup: true } : { pgroup: true }
      end

      # Sends `signal` to the app child's process group. Raises Errno::ESRCH
      # once the app is gone.
      #
      # On Windows, Process.kill cannot address a negative pid (EINVAL). To
      # another process, INT arrives only as a CTRL_BREAK event and TERM
      # raises EINVAL. So the app's whole process tree is ended instead
      # (taskkill /T /F). Only an app child that has not been reaped yet:
      # Ruby holds its handle until then, so its pid cannot name another
      # process.
      def signal_app_child(signal, run_state)
        pid = run_state[:child_pid]
        return Process.kill(signal, -pid) unless windows_native_ruby?
        raise Errno::ESRCH, "app child #{pid} has exited" if run_state[:reaped_pid] == pid

        end_windows_process_tree(pid)
      end

      def wait_app_child(run_state)
        pid = run_state[:child_pid]
        _pid, status = Process.wait2(pid)
        run_state[:reaped_pid] = pid
        status
      end

      # The app child's exit status if it has exited (reaping it), else nil.
      def reap_exited_app_child(run_state)
        pid = run_state[:child_pid]
        return nil unless pid

        _pid, status = Process.waitpid2(pid, Process::WNOHANG)
        return nil unless status

        run_state[:reaped_pid] = pid
        status
      rescue Errno::ECHILD
        nil
      end

      # taskkill /T ends the process and what it started, as a group signal
      # does on POSIX; KILL (TerminateProcess) covers a host without it.
      def end_windows_process_tree(pid)
        return if system("taskkill", "/T", "/F", "/PID", pid.to_s, out: File::NULL, err: File::NULL)

        Process.kill("KILL", pid)
      end

      # The desktop client is ended only while its Process.detach waiter
      # still runs: once that has reaped the client, the pid may belong to
      # another process. (No browser is launched by pid on Windows.)
      def stop_launched_process_on_windows(pid)
        waiter = launched_process_waiters[pid]
        return unless waiter&.alive?

        end_windows_process_tree(pid)
      rescue Errno::ESRCH
        nil
      end

      def detach_launched_process(pid)
        launched_process_waiters[pid] = Process.detach(pid)
      end

      def launched_process_waiters
        @launched_process_waiters ||= {}
      end

      def spawn_app_child(env, cmd, run_state, **spawn_options)
        unless run_state[:lock]
          return run_state[:child_pid] = Process.spawn(env, *cmd, **app_child_group_options, **spawn_options)
        end

        reader, writer = IO.pipe
        child_env = env.merge("RUFLET_READY_FD" => READY_FD.to_s)
        pid = run_state[:lock].synchronize do
          # A fresh process loads the current code, so a reload queued for
          # the previous one is moot.
          run_state[:ready] = false
          run_state[:reload_pending] = false
          run_state[:retired_pid] = nil
          run_state[:child_pid] = Process.spawn(child_env, *cmd, **app_child_group_options, READY_FD => writer, **spawn_options)
        end
        writer.close
        run_state[:ready_thread] = watch_child_ready(reader, pid, run_state)
        pid
      end

      def watch_child_ready(reader, pid, run_state)
        fallback = run_state[:ready_fallback_seconds]
        Thread.new do
          begin
            mark_child_ready(pid, run_state) if await_child_ready(reader, fallback)
            # Hold the pipe until the app closes it: one that reports after
            # the fallback must not write into a closed pipe (SIGPIPE kills an
            # app that restored its default action).
            nil while reader.read(1)
          ensure
            reader.close
          end
        rescue Errno::ESRCH, IOError
          nil
        end
      end

      # True once the app reports it is up, or once it has reported its USR1
      # trap and `fallback` seconds pass without that; false if it goes away
      # first. Only the trap report starts the clock: before it, USR1 kills.
      def await_child_ready(reader, fallback)
        deadline = nil
        loop do
          remaining = deadline && [deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max
          return true unless IO.select([reader], nil, nil, remaining)

          case reader.read(1)
          when nil then return false
          when READY_UP then return true
          when READY_TRAP_ARMED
            deadline ||= Process.clock_gettime(Process::CLOCK_MONOTONIC) + fallback if fallback
          end
        end
      end

      # Marks the app up and sends the reload queued while it booted, unless
      # the app has been replaced since, or is being replaced: after "R" the
      # old app's late report or its fallback (both come from this watcher)
      # must not mark the session up before the respawn, or "r" would signal
      # the reaped app.
      def mark_child_ready(pid, run_state)
        deliver = run_state[:lock].synchronize do
          next false unless run_state[:child_pid] == pid && run_state[:retired_pid] != pid

          run_state[:ready] = true
          pending = run_state[:reload_pending]
          run_state[:reload_pending] = false
          pending
        end
        send_reload_signal(pid) if deliver
      end

      # "R" kills the app, so until the respawned one reports ready it must not
      # be treated as up: "r" in that gap would signal a reaped pid, get ESRCH
      # and end the key reader for the rest of the session. Only the respawn
      # (spawn_app_child) clears :retired_pid.
      def mark_restarting(run_state)
        return unless run_state[:lock]

        run_state[:lock].synchronize do
          run_state[:ready] = false
          run_state[:reload_pending] = false
          run_state[:retired_pid] = run_state[:child_pid]
        end
      end

      def send_reload_signal(pid)
        Process.kill("USR1", pid)
      end

      # True when "r" was queued because the app has not finished booting.
      def queue_reload_until_ready(run_state)
        return false unless run_state[:lock]

        run_state[:lock].synchronize do
          next false if run_state[:ready]

          run_state[:reload_pending] = true
        end
      end

      # Returns false when the child process is gone and the thread should end.
      def handle_reload_command(command, run_state)
        case command
        when "r"
          if run_state[:restart]
            puts "Restart in progress: the restarted app loads the current code"
          elsif queue_reload_until_ready(run_state)
            puts "Reload queued: the app is still starting and will reload once it is up"
          else
            send_reload_signal(run_state[:child_pid])
          end
        when "R"
          mark_restarting(run_state)
          run_state[:restart] = true
          Process.kill("TERM", -run_state[:child_pid])
          escalate_child_shutdown(run_state[:child_pid])
        end
        true
      rescue Errno::ESRCH
        run_state[:restart] = false
        false
      end

      # An app can block TERM (bad traps, stuck threads); force the restart
      # through with KILL if the child is still running after the grace period.
      def escalate_child_shutdown(child_pid, grace_seconds: 3)
        Thread.new do
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + grace_seconds
          loop do
            sleep 0.1
            begin
              Process.kill(0, child_pid)
            rescue Errno::ESRCH
              break
            end
            next unless Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

            begin
              Process.kill("KILL", -child_pid)
            rescue Errno::ESRCH
              nil
            end
            break
          end
        end
      end

      def apply_local_ruflet_dev_overrides(env)
        lib_paths = local_ruflet_dev_lib_paths
        return if lib_paths.empty?

        existing = env["RUBYLIB"].to_s
        segments = lib_paths + existing.split(File::PATH_SEPARATOR).reject(&:empty?)
        env["RUBYLIB"] = segments.uniq.join(File::PATH_SEPARATOR)
        puts "Ruflet dev source: #{lib_paths.join(", ")}"
      end

      def local_ruflet_dev_lib_paths
        repo_root = File.expand_path("../../../../../", __dir__)
        package_roots = %w[ruflet_core ruflet_server].map { |name| File.join(repo_root, "packages", name, "lib") }
        return [] unless package_roots.all? { |path| Dir.exist?(path) }

        package_roots
      end

      def resolve_script(token)
        path = File.expand_path(token, Dir.pwd)
        return path if File.file?(path)

        candidate = File.expand_path("#{token}.rb", Dir.pwd)
        return candidate if File.file?(candidate)

        nil
      end

      def find_nearest_gemfile(start_dir)
        current = File.expand_path(start_dir)
        loop do
          candidate = File.join(current, "Gemfile")
          return candidate if File.file?(candidate)

          parent = File.expand_path("..", current)
          return nil if parent == current

          current = parent
        end
      end

      def print_run_banner(target:, requested_port:, port:)
        if port != requested_port.to_i
          puts "Requested port #{requested_port} is busy; bound to #{port}"
        end
        if target == "desktop"
          puts "Ruflet desktop URL: http://localhost:#{port}"
        elsif target == "mobile"
          puts "Ruflet target: #{target}"
        else
          puts "Ruflet target: #{target}"
          puts "Ruflet URL: http://localhost:#{port}"
        end
      end

      def launch_target_client(target, port, run_state = nil)
        # An app that exited before its server came up leaves nothing for a
        # client to open; command_run then returns its status. An app that
        # "R" stopped is respawned right after, so its client still opens.
        return [] unless wait_for_server_boot(port, run_state) || run_state[:restart]

        case target
        when "web"
          launch_web_client(port)
        when "desktop"
          launch_desktop_client("http://localhost:#{port}")
        else
          []
        end
      end

      # The backend serves the web client on its own port, so the client reads
      # the origin it was loaded from and opens its websocket there. No URL is
      # passed in the query string: nothing in the client parses one.
      def launch_web_client(port)
        backend_url = "http://localhost:#{port}"
        web_url = "#{backend_url}/"
        browser_pid = open_in_browser_app_mode(web_url)
        open_in_browser(web_url) if browser_pid.nil?
        puts "Ruflet web client: #{web_url}"
        puts "Ruflet backend ws: ws://localhost:#{port}/ws"
        [browser_pid].compact
      rescue StandardError => e
        warn "Failed to launch web client: #{e.class}: #{e.message}"
        []
      end

      # Waits until the app's server accepts connections on `port`, for at
      # most timeout_seconds (then says so and carries on). Given the run
      # state, it also watches the app child: an app that exits first (a
      # startup error, which it has printed) ends the wait at once. Its status
      # is kept in run_state[:boot_exit_status] and the result is false.
      def wait_for_server_boot(port, run_state = nil, timeout_seconds: 10, poll_interval: 0.01)
        Timeout.timeout(timeout_seconds) do
          loop do
            begin
              sock = TCPSocket.new("127.0.0.1", port)
              sock.write("GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
              sock.close
              break
            rescue *BOOT_PROBE_NOT_UP_ERRORS
              sock&.close
              status = run_state && reap_exited_app_child(run_state)
              if status
                run_state[:boot_exit_status] = status
                # "R" stopped it on purpose; the respawn follows.
                report_app_exit_during_boot(status) unless run_state[:restart]
                return false
              end
              sleep poll_interval
            end
          end
        end
        true
      rescue Timeout::Error
        warn "Server did not become reachable at http://localhost:#{port} yet."
        true
      end

      def report_app_exit_during_boot(status)
        detail = status.exitstatus ? "status #{status.exitstatus}" : "signal #{status.termsig}"
        warn "The app exited during startup (#{detail})#{status.success? ? "" : "; see the error above"}."
      end

      def open_in_browser(url)
        cmd =
          case RbConfig::CONFIG["host_os"]
          when /darwin/i
            ["open", url]
          when /mswin|mingw|cygwin/i
            ["cmd", "/c", "start", "", url]
          else
            ["xdg-open", url]
          end
        if system(*cmd, out: File::NULL, err: File::NULL)
          puts "Opened browser at #{url}"
        else
          warn "Could not auto-open browser. Open manually: #{url}"
        end
      end

      def open_in_browser_app_mode(url)
        host_os = RbConfig::CONFIG["host_os"]
        if host_os.match?(/darwin/i)
          chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
          chromium = "/Applications/Chromium.app/Contents/MacOS/Chromium"
          browser = [chrome, chromium].find { |p| File.file?(p) && File.executable?(p) }
          return nil unless browser

          profile_dir = Dir.mktmpdir("ruflet-webapp-")
          pid = Process.spawn(
            browser,
            "--new-window",
            "--no-first-run",
            "--no-default-browser-check",
            "--user-data-dir=#{profile_dir}",
            "--app=#{url}",
            pgroup: true,
            out: File::NULL,
            err: File::NULL
          )
          Process.detach(pid)
          return pid
        end

        if host_os.match?(/linux/i)
          browser = %w[google-chrome chromium chromium-browser].find { |cmd| system("which", cmd, out: File::NULL, err: File::NULL) }
          return nil unless browser

          profile_dir = Dir.mktmpdir("ruflet-webapp-")
          pid = Process.spawn(
            browser,
            "--new-window",
            "--no-first-run",
            "--no-default-browser-check",
            "--user-data-dir=#{profile_dir}",
            "--app=#{url}",
            pgroup: true,
            out: File::NULL,
            err: File::NULL
          )
          Process.detach(pid)
          return pid
        end

        nil
      rescue StandardError
        nil
      end

      def launch_desktop_client(url, root: nil)
        cmd = detect_desktop_client_command(url, root: root)
        unless cmd
          warn "Desktop client executable not found."
          warn "Set RUFLET_CLIENT_DIR to your client path."
          warn "Example: export RUFLET_CLIENT_DIR=/path/to/ruflet_client"
          return
        end

        # The Flutter client took the URL as argv; a Ruflet app used as the
        # client reads RUFLET_URL, so it connects instead of showing its own
        # launcher. Pass both so either client auto-connects.
        pid = Process.spawn({ "RUFLET_URL" => url }, *cmd, out: File::NULL, err: File::NULL)
        detach_launched_process(pid)
        if !pid
          warn "Failed to launch desktop client: #{cmd.first}"
          warn "Start it manually with URL: #{url}"
        end
        [pid]
      rescue StandardError => e
        warn "Failed to launch desktop client: #{e.class}: #{e.message}"
        warn "Start it manually with URL: #{url}"
        []
      end

      # A Ruflet app used as the preview client builds its native project into
      # build/client, so its Flutter output is one level deeper than a bare
      # Flutter client's. Search both, and never assume the app is named
      # ruflet_client: the bundle takes the app's own display name.
      def client_build_roots(root)
        [File.join(root, "build", "client"), root].select { |dir| Dir.exist?(dir) }
      end

      def executable_file?(path)
        File.file?(path) && File.executable?(path)
      end

      # A Flutter project's own web/ folder holds a source index.html, so
      # index.html alone would match an unbuilt project. Require a compiled
      # entrypoint as well.
      WEB_BUILD_MARKERS = %w[flutter_bootstrap.js main.dart.js flutter.js].freeze

      def built_web_client_dir?(dir)
        return false unless Dir.exist?(dir) && File.file?(File.join(dir, "index.html"))

        WEB_BUILD_MARKERS.any? { |marker| File.file?(File.join(dir, marker)) }
      end

      def macos_app_executable(app_bundle)
        macos_dir = File.join(app_bundle, "Contents", "MacOS")
        return nil unless Dir.exist?(macos_dir)

        Dir.children(macos_dir)
          .map { |entry| File.join(macos_dir, entry) }
          .find { |path| executable_file?(path) }
      end

      def detect_desktop_client_command(url, root: nil)
        unless root
          root = ENV["RUFLET_CLIENT_DIR"]
          root = File.expand_path("ruflet_client", Dir.pwd) if root.to_s.strip.empty?
          root = nil unless Dir.exist?(root)
          root ||= ensure_prebuilt_client(desktop: true, use_cache_if_check_fails: true)
        end
        return nil unless root && Dir.exist?(root)

        host_os = RbConfig::CONFIG["host_os"]
        client_build_roots(root).each do |base|
          if host_os.match?(/darwin/i)
            search = %w[Release Debug].map { |config| File.join(base, "build", "macos", "Build", "Products", config) }
            search << File.join(base, "desktop")
            search.each do |dir|
              next unless Dir.exist?(dir)

              Dir.glob("*.app", base: dir).map { |name| File.join(dir, name) }.sort.each do |app_bundle|
                executable = macos_app_executable(app_bundle)
                return [executable, url] if executable
              end
            end
          elsif host_os.match?(/mswin|mingw|cygwin/i)
            search = [
              File.join(base, "build", "windows", "x64", "runner", "Release"),
              File.join(base, "desktop")
            ]
            search.each do |dir|
              next unless Dir.exist?(dir)

              exe = Dir.glob("*.exe", base: dir).map { |name| File.join(dir, name) }.sort
                       .find { |path| File.file?(path) }
              return [exe, url] if exe
            end
          else
            search = [
              File.join(base, "build", "linux", "x64", "release", "bundle"),
              File.join(base, "desktop")
            ]
            search.each do |dir|
              next unless Dir.exist?(dir)

              candidate = Dir.children(dir).sort
                .map { |entry| File.join(dir, entry) }
                .find { |path| executable_file?(path) }
              return [candidate, url] if candidate
            end
          end
        end

        nil
      end

      def detect_web_client_dir
        root = ENV["RUFLET_CLIENT_DIR"]
        root = File.expand_path("ruflet_client", Dir.pwd) if root.to_s.strip.empty?
        root = nil unless Dir.exist?(root)
        root ||= ensure_prebuilt_client(web: true, use_cache_if_check_fails: true)
        return nil unless root && Dir.exist?(root)

        client_build_roots(root).each do |base|
          [File.join(base, "build", "web"), File.join(base, "web")].each do |dir|
            return dir if built_web_client_dir?(dir)
          end
        end

        nil
      end

      # use_cache_if_check_fails: the run path passes true, so a complete cache
      # is still used when the optional periodic update check cannot reach
      # GitHub (offline, DNS failure, 5xx, rate limit). `ruflet update` leaves
      # it false: there the check is the point, so failing to run it fails.
      def ensure_prebuilt_client(web: false, desktop: false, platform: nil, force: false, use_cache_if_check_fails: false)
        platform ||= host_platform_name
        return nil if platform.nil?

        cache_root = client_cache_root_for(platform)
        FileUtils.mkdir_p(cache_root)

        wanted_assets = []
        wanted_assets << { kind: :web, name: "#{ASSET_PREFIX}-web.tar.gz" } if web
        if desktop
          desktop_asset = desktop_asset_name_for(platform)
          return nil if desktop_asset.nil?
          wanted_assets << { kind: :desktop, name: desktop_asset, platform: platform }
        end
        cache_ready = wanted_assets.empty? || prebuilt_assets_present?(
          cache_root, web: web, desktop: desktop, platform: platform
        )
        release = nil
        if !force && cache_ready
          ensure_client_manifest(cache_root, platform: platform)
          manifest = read_client_manifest(cache_root)
          return cache_root unless client_update_due?(manifest)

          begin
            release = fetch_release_for_version(wanted_assets: wanted_assets)
          rescue StandardError => e
            raise unless use_cache_if_check_fails

            # Not marked as checked, so the next run tries again.
            warn "Could not check for a newer client (#{e.message}); using the cached one"
            return cache_root
          end
          if release.nil? || client_release_current?(manifest, release, wanted_assets)
            mark_client_update_checked(cache_root)
            return cache_root
          end
        end

        release ||= fetch_release_for_version(wanted_assets: wanted_assets)
        return nil unless release

        # On the run path a complete cache outlives a failed refresh, as it
        # outlives a failed check: the cached client is still usable.
        keep_cache = use_cache_if_check_fails && cache_ready
        begin
          installed_assets = install_prebuilt_assets(cache_root, release, wanted_assets, platform)
        rescue StandardError => e
          raise unless keep_cache

          # Not marked as checked, so the next run tries again.
          warn "Could not install the newer client (#{e.message}); using the cached one"
          return cache_root
        end
        unless installed_assets
          return nil unless keep_cache

          # The release itself was refused (a digest mismatch, an archive
          # that does not extract or holds no client, a missing asset), so
          # downloading it again on every run cannot help: try again at the
          # next periodic check. A download that raised is retried next run.
          mark_client_update_checked(cache_root)
          warn "Could not install the newer client; using the cached one"
          return cache_root
        end

        if prebuilt_assets_present?(
          cache_root, web: web, desktop: desktop, platform: platform
        )
          write_client_manifest(cache_root, platform: platform, release: release, assets: installed_assets)
          return cache_root
        end

        nil
      rescue StandardError => e
        warn "Prebuilt client bootstrap failed: #{e.class}: #{e.message}"
        nil
      end

      # Downloads every wanted asset, checks it against the SHA-256 GitHub
      # lists for it, and unpacks it beside its target before any target is
      # replaced. A failed download, a digest mismatch or a failed extraction
      # leaves the cached client exactly as it was. Returns the manifest
      # entries for the installed targets, or nil after warning why.
      def install_prebuilt_assets(cache_root, release, wanted_assets, platform)
        assets = release.fetch("assets", [])
        asset_names = assets.map { |a| a["name"].to_s }
        installed_assets = []
        staged = []
        release_revision = client_release_revision(release)
        Dir.mktmpdir("ruflet-prebuilt-") do |tmpdir|
          wanted_assets.each do |wanted|
            asset_name = wanted.fetch(:name)
            asset = assets.find { |a| a["name"] == asset_name }
            asset ||= fallback_release_asset(assets, wanted)
            unless asset
              warn "Missing release asset: #{asset_name}"
              warn "Available assets: #{asset_names.join(', ')}" unless asset_names.empty?
              return nil
            end
            resolved_name = asset.fetch("name")
            puts "Downloading prebuilt client asset: #{resolved_name}"
            archive_path = File.join(tmpdir, resolved_name)
            download_file(asset.fetch("browser_download_url"), archive_path)
            return nil unless VerifiedInstall.verified?(archive_path, asset["digest"], label: resolved_name)

            subdir = case wanted[:kind]
            when :web then "web"
            when :desktop then "desktop"
            end
            target = File.join(cache_root, subdir)
            staging = VerifiedInstall.stage(self, archive_path, target)
            unless staging
              warn "Failed to extract asset: #{resolved_name}"
              return nil
            end
            staged << [staging, target]
            unless staged_client_complete?(staging, wanted, platform)
              warn "#{resolved_name} does not contain a complete #{wanted[:kind]} client; not installing it"
              return nil
            end
            installed_assets << {
              "kind" => wanted[:kind].to_s,
              "platform" => wanted[:platform] || platform,
              "asset_name" => resolved_name,
              "download_url" => asset.fetch("browser_download_url"),
              "release_revision" => release_revision
            }
          end
        end

        staged.each { |staging, target| VerifiedInstall.promote(staging, target) }
        installed_assets
      ensure
        staged&.each { |staging, _target| VerifiedInstall.discard(staging) }
      end

      def staged_client_complete?(dir, wanted, platform)
        case wanted[:kind]
        when :web then built_web_client_dir?(dir)
        when :desktop then desktop_client_in?(dir, wanted[:platform] || platform)
        else false
        end
      end

      # This decides both "the download installed correctly" and "the cache is
      # still usable, skip the network". It has to agree with what `ruflet run`
      # will actually accept later, or a half-extracted cache reports success
      # here and then fails to launch -- and, because a present cache short
      # circuits the download, never repairs itself without --force.
      def prebuilt_assets_present?(root, web:, desktop:, platform: nil)
        ok_web = !web || built_web_client_dir?(File.join(root, "web"))
        ok_desktop = !desktop || prebuilt_desktop_present?(root, platform: platform)
        ok_web && ok_desktop
      end

      # The prebuilt client is whatever `ruflet build` produced from Ruflet
      # Explorer, so its bundle and binary carry that project's app name --
      # "Ruflet Explorer.app", not the old "ruflet_client.app". Match on shape
      # the way detect_desktop_client_command does rather than on a fixed name.
      def prebuilt_desktop_present?(root, platform: nil)
        platform ||= host_platform_name
        return false if platform.nil?

        desktop_client_in?(File.join(root, "desktop"), platform)
      end

      def desktop_client_in?(desktop, platform)
        return false unless Dir.exist?(desktop)

        case platform
        when "macos"
          Dir.glob(File.join(desktop, "*.app")).any? { |app_bundle| macos_app_executable(app_bundle) }
        when "linux"
          Dir.children(desktop).any? { |entry| executable_file?(File.join(desktop, entry)) }
        when "windows"
          Dir.glob(File.join(desktop, "*.exe")).any? { |path| File.file?(path) }
        else
          false
        end
      end

      def host_platform_name
        host_os = RbConfig::CONFIG["host_os"]
        return "macos" if host_os.match?(/darwin/i)
        return "linux" if host_os.match?(/linux/i)
        return "windows" if host_os.match?(/mswin|mingw|cygwin/i)

        nil
      end

      def desktop_asset_name_for(platform)
        case platform
        when "macos" then "#{ASSET_PREFIX}-macos-universal.zip"
        when "linux" then "#{ASSET_PREFIX}-linux-x64.tar.gz"
        when "windows" then "#{ASSET_PREFIX}-windows-x64.zip"
        end
      end

      def client_cache_root_for(platform)
        File.join(Dir.home, ".ruflet", "client", ruflet_version, platform.to_s)
      end

      def fetch_release_for_version(wanted_assets: [])
        releases = []
        channel = client_release_channel(wanted_assets: wanted_assets)
        if channel != "stable"
          rolling = release_by_tag(channel)
          releases << rolling if rolling && rolling_release_complete?(rolling)
        end
        releases << release_by_tag("v#{ruflet_version}")
        releases << release_by_tag(ruflet_version)
        releases << release_latest
        releases.compact.find { |release| release_has_wanted_assets?(release, wanted_assets) }
      end

      def client_release_channel(wanted_assets: [])
        default_channel = "prebuild-main"
        value = ENV.fetch("RUFLET_CLIENT_CHANNEL", default_channel).to_s.strip
        value.empty? ? default_channel : value
      end

      def rolling_release_complete?(release)
        !channel_manifest_asset(release).nil?
      end

      # The manifest is written last, so its presence means the run finished
      # uploading every platform, and its id and timestamp are the channel's
      # revision. Prefer the current name and fall back to the legacy one only
      # for releases published before the assets were renamed: prebuild-main
      # still carries a stale ruflet_client-manifest.json from before the
      # rename, which the API lists first (assets come sorted by name), and
      # taking it pinned the revision so a cached client never saw a new build.
      def channel_manifest_asset(release)
        assets = release.fetch("assets", [])
        assets.find { |asset| asset["name"] == CLIENT_CHANNEL_MANIFEST } ||
          assets.find { |asset| asset["name"] == LEGACY_CLIENT_CHANNEL_MANIFEST }
      end

      def release_has_wanted_assets?(release, wanted_assets)
        assets = release.fetch("assets", [])
        wanted_assets.all? do |wanted|
          assets.any? { |asset| asset["name"] == wanted[:name] } || fallback_release_asset(assets, wanted)
        end
      end

      def client_release_revision(release)
        source = channel_manifest_asset(release) || release
        [source["id"], source["updated_at"] || source["published_at"], source["size"]].compact.join(":")
      end

      def client_release_current?(manifest, release, wanted_assets)
        return false unless manifest

        revision = client_release_revision(release)
        targets = Array(manifest["targets"])
        wanted_assets.all? do |wanted|
          targets.any? do |target|
            target["kind"] == wanted[:kind].to_s &&
              (wanted[:platform].nil? || target["platform"] == wanted[:platform]) &&
              target["release_revision"] == revision
          end
        end
      end

      def client_update_due?(manifest)
        return false if ENV["RUFLET_CLIENT_AUTO_UPDATE"].to_s.match?(/\A(?:0|false|no|off)\z/i)
        return true unless manifest

        checked_at = manifest["checked_at"] || manifest["installed_at"]
        return true if checked_at.to_s.empty?

        Time.now.utc - Time.iso8601(checked_at) >= client_update_interval
      rescue ArgumentError
        true
      end

      def client_update_interval
        Integer(ENV.fetch("RUFLET_CLIENT_UPDATE_INTERVAL", DEFAULT_CLIENT_UPDATE_INTERVAL.to_s), 10).clamp(0, 7 * 24 * 60 * 60)
      rescue ArgumentError
        DEFAULT_CLIENT_UPDATE_INTERVAL
      end

      def ruflet_version
        return Ruflet::VERSION if Ruflet.const_defined?(:VERSION)

        require_relative "../version"
        Ruflet::VERSION
      end

      def release_latest
        github_get_json("https://api.github.com/repos/AdamMusa/Ruflet/releases/latest")
      end

      def release_by_tag(tag)
        github_get_json("https://api.github.com/repos/AdamMusa/Ruflet/releases/tags/#{tag}")
      rescue StandardError
        nil
      end

      def fallback_release_asset(assets, wanted)
        kind = wanted[:kind]
        platform = wanted[:platform]
        candidates = assets.select { |asset| release_asset_matches?(asset.fetch("name", ""), kind, platform) }
        candidates.first
      end

      def release_asset_matches?(name, kind, platform)
        n = name.to_s.downcase
        return false unless n.include?(ASSET_PREFIX) || n.include?(LEGACY_ASSET_PREFIX)

        if kind == :web
          return n.include?("web") && (n.end_with?(".tar.gz") || n.end_with?(".zip"))
        end

        case platform
        when "macos"
          # Releases cut before the experimental channel was retired still carry
          # ruflet_explorer-macos-experimental-universal.zip. Installing that as
          # the desktop client would hand back the wrong app, so skip it.
          n.include?("macos") && !n.include?("experimental") && n.end_with?(".zip")
        when "linux"
          n.include?("linux") && (n.end_with?(".tar.gz") || n.end_with?(".tgz"))
        when "windows"
          n.include?("windows") && n.end_with?(".zip")
        else
          false
        end
      end

      def github_get_json(url)
        uri = URI(url)
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
          req = Net::HTTP::Get.new(uri)
          req["Accept"] = "application/vnd.github+json"
          req["User-Agent"] = "ruflet-cli"
          http.request(req)
        end
        return JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)

        raise "GitHub API failed (#{response.code})"
      end

      def download_file(url, destination, limit: 5)
        raise "Too many redirects while downloading #{url}" if limit <= 0

        uri = URI(url)
        Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
          req = Net::HTTP::Get.new(uri)
          req["User-Agent"] = "ruflet-cli"
          http.request(req) do |res|
            case res
            when Net::HTTPSuccess
              File.open(destination, "wb") { |f| res.read_body { |chunk| f.write(chunk) } }
              return destination
            when Net::HTTPRedirection
              return download_file(res["location"], destination, limit: limit - 1)
            else
              raise "Download failed (#{res.code})"
            end
          end
        end
      end

      def extract_archive(archive, destination)
        if archive.end_with?(".tar.gz")
          return system("tar", "-xzf", archive, "-C", destination, out: File::NULL, err: File::NULL)
        end
        if archive.end_with?(".zip")
          host_os = RbConfig::CONFIG["host_os"]
          if host_os.match?(/darwin/i)
            return system("ditto", "-x", "-k", archive, destination, out: File::NULL, err: File::NULL)
          end
          return system("unzip", "-oq", archive, "-d", destination, out: File::NULL, err: File::NULL)
        end

        false
      end

      def client_manifest_path(root)
        File.join(root, "manifest.json")
      end

      def read_client_manifest(root)
        path = client_manifest_path(root)
        return nil unless File.file?(path)

        JSON.parse(File.read(path))
      rescue StandardError
        nil
      end

      def ensure_client_manifest(root, platform:)
        return if read_client_manifest(root)

        assets = []
        assets << { "kind" => "web", "platform" => platform, "asset_name" => nil } if built_web_client_dir?(File.join(root, "web"))
        if prebuilt_desktop_present?(root, platform: platform)
          assets << { "kind" => "desktop", "platform" => platform, "asset_name" => nil }
        end
        return if assets.empty?

        write_client_manifest(root, platform: platform, release: nil, assets: assets)
      end

      def write_client_manifest(root, platform:, release:, assets:)
        FileUtils.mkdir_p(root)
        existing = read_client_manifest(root) || {}
        installed_targets = Array(existing["targets"])
        assets.each do |asset|
          installed_targets.reject! do |target|
            target["kind"] == asset["kind"] && target["platform"] == asset["platform"]
          end
          installed_targets << asset
        end
        payload = {
          "schema" => 2,
          "ruflet_version" => ruflet_version,
          "platform" => platform,
          "release_tag" => release && release["tag_name"] || existing["release_tag"],
          "release_revision" => release && client_release_revision(release) || existing["release_revision"],
          "released_at" => release && release["published_at"] || existing["released_at"],
          "checked_at" => Time.now.utc.iso8601,
          "installed_at" => Time.now.utc.iso8601,
          "targets" => installed_targets
        }
        File.write(client_manifest_path(root), JSON.pretty_generate(payload))
      end

      def mark_client_update_checked(root)
        manifest = read_client_manifest(root)
        return unless manifest

        manifest["checked_at"] = Time.now.utc.iso8601
        File.write(client_manifest_path(root), JSON.pretty_generate(manifest))
      end

      def print_mobile_qr_hint(port: 8550)
        host = best_lan_host
        payload = "http://#{host}:#{port}"

        puts
        puts "Ruflet mobile connect URL:"
        puts "  #{payload}"
        puts "Scan this QR from ruflet_client (Connect -> Scan QR):"
        print_ascii_qr(payload)
        puts
      rescue StandardError => e
        warn "QR setup failed: #{e.class}: #{e.message}"
      end

      def find_available_port(start_port, max_attempts: 100)
        port = start_port.to_i

        max_attempts.times do
          begin
            begin
              probe = TCPServer.new("0.0.0.0", port)
            rescue Errno::EACCES, Errno::EPERM
              probe = TCPServer.new("127.0.0.1", port)
            end
            probe.close
            return port unless loopback_port_taken?(port)

            port += 1
          rescue Errno::EADDRINUSE, Errno::EACCES, Errno::EPERM
            port += 1
          end
        end

        start_port
      end

      # The server binds 0.0.0.0. That bind can succeed while another process
      # listens on a loopback address at the same port: on macOS and the
      # BSDs (Ruby sets SO_REUSEADDR) for 127.0.0.1 or [::1], on Linux for
      # [::1] (an IPv6 socket bound to ::1 does not conflict with 0.0.0.0;
      # Linux refuses the bind for 127.0.0.1 already). http://localhost:<port>,
      # which the web and desktop clients open, then reaches that process.
      # A bind on each loopback address finds such a listener. Only "in use"
      # counts: a host without IPv6 has no [::1] to hold, and any other
      # refusal leaves the result as it was.
      def loopback_port_taken?(port)
        LOOPBACK_PROBE_HOSTS.any? do |host|
          TCPServer.new(host, port).close
          false
        rescue Errno::EADDRINUSE
          true
        rescue SystemCallError, SocketError
          false
        end
      end

      def resolve_backend_port(_target, requested_port: 8550)
        base = requested_port.to_i
        base = 8550 if base <= 0
        find_available_port(base)
      end

      def port_available?(port)
        probe = nil
        begin
          begin
            probe = TCPServer.new("0.0.0.0", port)
          rescue Errno::EACCES, Errno::EPERM
            probe = TCPServer.new("127.0.0.1", port)
          end
          true
        rescue Errno::EADDRINUSE
          false
        ensure
          probe&.close
        end
      end

      def best_lan_host
        ips = Socket.ip_address_list
        addr = ips.find { |ip| ip.ipv4_private? && !ip.ipv4_loopback? }
        return addr.ip_address if addr

        "127.0.0.1"
      end

      def print_ascii_qr(payload)
        begin
          require "rqrcode"
        rescue LoadError
          puts "(Install 'rqrcode' gem in CLI package for terminal QR rendering.)"
          return
        end

        q = RQRCode::QRCode.new(payload)
        border = 1
        core = q.modules
        size = core.length + (2 * border)

        matrix = Array.new(size) do |y|
          Array.new(size) do |x|
            cy = y - border
            cx = x - border
            cy >= 0 && cx >= 0 && cy < core.length && cx < core.length && core[cy][cx]
          end
        end

        y = 0
        while y < size
          line = +""
          (0...size).each do |x|
            top = matrix[y][x]
            bottom = (y + 1 < size) ? matrix[y + 1][x] : false
            line << if top && bottom
              "\u2588"
            elsif top
              "\u2580"
            elsif bottom
              "\u2584"
            else
              " "
            end
          end
          puts line
          y += 2
        end
      end
    end
  end
end
