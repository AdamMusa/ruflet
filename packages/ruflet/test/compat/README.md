# Compatibility goldens (WP-00 H1)

These goldens pin what a Ruflet developer gets today, so a refactor can prove
it changes nothing and a feature can prove it only adds. They are compared on
every run of `test/compat_goldens_test.rb`, which is part of the normal
per-file test loop.

```sh
cd packages/ruflet
ruby -Ilib -Itest test/compat_goldens_test.rb      # the test (compares)
ruby test/compat/compat.rb                          # same check, prints diffs
ruby test/compat/compat.rb --only build-ios         # a subset (substring of the golden path)
ruby test/compat/compat.rb --regenerate             # rewrite goldens from this checkout
ruby test/compat/compat.rb --list
ruby test/compat/compat.rb docs-check --docs ../ruflet_site/app/content/docs   # docs vs docs_coverage.rb
RUFLET_COMPAT_KEEP=1 ruby test/compat/compat.rb --only run.txt   # keep the sandboxes to inspect
```

A golden diff is a behavior change. Regenerate only when the change is
intended, review the diff, and list it under "Behavior changes" in the PR.

## What is pinned

* `goldens/cli/<fixture>/<invocation>.txt`, one per entry in `corpus.rb`:
  * every `flutter`, `dart`, `pod`, `git`, `fvm`, `mrbc`, `codesign`,
    PlistBuddy, `tar` and `unzip` command the CLI runs, in order, with its
    working directory and the environment it passes;
  * every HTTP request it makes, with the status it got when the entry uses
    the release fixture (below);
  * its exit status and its stdout/stderr, in order;
  * every file it creates, changes or deletes: `build/client` (shown relative
    to the frozen template: identical copies are counted, edits are diffed,
    pruned template files are listed), exported outputs under `build/`, the
    template and prebuilt-client caches under `~/.ruflet`, a
    `RUFLET_CLIENT_DIR` outside the project, and anything else in the sandbox.
* `goldens/page/<fixture>.json`: the messages a client receives in reply to
  `register_client` for each fixture app from `Ruflet::Server` (what `ruflet
  run` serves): the register reply with the whole page as its page patch.
* `goldens/page/<fixture>--rails-endpoint.json`, for the Rails apps: what a
  client receives from the endpoint `config/routes.rb` mounts
  (`Ruflet::Rails.native`), which a Rails server runs instead. That path
  replies to `register_client` with only the page's overlay, services and
  dialogs containers as its page patch and then sends the page as
  `page.update` op patches; the golden also holds the Rack response and the
  WebSocket handshake.

### What the corpus covers

* Every invocation the published docs show. `docs_coverage.rb` maps each of
  the 84 forms in AdamMusa/ruflet_site `content/docs` at 05dde18 (fenced shell
  blocks and inline code: `ruflet ...`, `rake ruflet:...`, `rails generate
  ruflet:install ...`) to the goldens that pin it. The test checks that each
  listed golden exists; `compat.rb docs-check --docs <dir>` checks that every
  form a docs checkout shows is listed, so it is the command to run when the
  docs change.
* Every documented environment variable that affects the CLI
  (`RUFLET_CONFIG` and the `ruflet.yml` fallback, `RUFLET_PORT`,
  `RUFLET_CLIENT_DIR`, `RUFLET_FLUTTER_VERSION` with and without FVM, and the
  project `.fvmrc`), plus `RUFLET_IOS_TEAM_ID`, the Android signing variables,
  `RUFLET_RUBY_RUNTIME_PATH`, `RUFLET_TEMPLATE_ROOT`, `RUFLET_CLIENT_CHANNEL`
  and `RUFLET_CLIENT_UPDATE_INTERVAL`. `RUFLET_CONFIG` is pinned for the file
  it selects and for the directory it moves: assets the config names and the
  `services.yaml` beside it resolve against the config's directory.
  `RUFLET_IOS_TEAM_ID` is pinned on an app that names no team (`build ios
  --self`, where it becomes `DEVELOPMENT_TEAM`, and `build macos --self`,
  where today it sets the iOS project's team), and on an app whose
  `ios.team_id` wins over it. `RUFLET_HOST` is read only by the app's own
  server, never by the CLI, so no CLI golden can pin it.
* Each build target server-driven and `--self`, the build profiles, the
  undocumented `appbundle` alias, upper-case targets and commands, short and
  long verbose flags (`-v`/`--verbose` on build, install, debug, doctor and
  emulators), `--flag=value` forms, pass-through flags, and rebuilds.
* Flags that later work packages will change (`run -d`, `--device`, unknown
  flags, `--release apk`, path flags).
* The Rails rake tasks: every `ruflet:build` target the docs list, an
  initializer without build metadata, `ruflet:install` with a device,
  without one (after an Android build and after an iOS build) and with
  nothing built, `ruflet:update` with each target, `ruflet:update` and
  `ruflet:build` given a help flag (the tasks call the command handlers
  directly, not through `Ruflet::CLI.run`), `rake --tasks`, and the
  documented `ruflet:web`, which does not exist (its golden pins rake's
  "Don't know how to build task").
* `rails generate ruflet:install` with the documented `--web`/`--desktop`,
  and `--client`.

## Fixtures

* `default_app`: generated by `ruflet new default_app` in every run, so `new`
  and the builds of its output always agree.
* `services_app`: every bundled extension the pinned template ships, a git and
  a path extension, all services with usage descriptions, per-platform assets
  and platform keys (team id, local network, adaptive icons, ...), plus
  credential-looking files that must stay out of the embedded project.
* `rails_app`: a Rails app as `rails g ruflet:install` leaves it
  (`app/views/ruflet/main.rb`, `config/initializers/ruflet.rb`), with a
  `ruflet.yaml` of its own. The `rake ruflet:*` goldens run the real Railtie
  task bodies against a minimal Rails stub (`lib/rails_stub.rb`); no Rails gem
  is needed. `ruflet_rails_demo` is not used.
* `rails_new_app`: the files of a fresh `rails new` app (railties 8.1
  templates) that the install generator reads and edits.
* `icons_app`: one control per way an app names an icon (strings, symbols,
  `MaterialIcons`, `CupertinoIcons`, `Icons`, `IconData`), including names
  both icon sets define, so its page golden pins the codepoint each one sends.
* `path_chars_app`: generated by `ruflet new "Bob's Café & Co"` and run from
  `Apps [2026]/Bob's Café & Co`, so its project name has a space, an `é`, an
  apostrophe and an `&`, and its path has brackets (#139). A fixture's
  `project_dir` names the sandbox folder the project is copied to.
* `docs/<id>.rb`: whole-app examples copied verbatim from the published docs
  (AdamMusa/ruflet_site), each the `main.rb` of a default app.
* `ruby_runtime`: a stand-in local runtime checkout for `RUFLET_RUBY_RUNTIME_PATH`.
* `template/`: ruflet-template frozen at the commit in `SOURCE.json`, as an
  uncompressed tar so its nested `.gitignore` files cannot hide anything.
  `SOURCE.json` lists every file's hash and the three documented reductions
  (package sources trimmed to pubspecs and library files, the integrity
  manifest restricted to them, binaries replaced by placeholders). Refresh it
  from a ruflet-template clone, then regenerate and review:

  ```sh
  ruby test/compat/compat.rb vendor-template --repo ../ruflet-template --ref <commit>
  ruby test/compat/compat.rb --regenerate
  ```

  The template is vendored so that pushing ruflet-template never breaks this
  repository's CI; template drift is reviewed when the archive is refreshed.

## How an invocation runs

`lib/harness.rb` installs the `ruflet`, `ruflet_core`, `ruflet_server` and
`ruflet_rails` gems from this checkout into a temporary GEM_HOME, using each
gemspec's file list, so the code under test is what ships and nothing resolves
to a sibling checkout. Each invocation gets its own project copy, HOME and
TMPDIR, and runs in a fresh Ruby process (`lib/cli_child.rb`) with a clean
environment: the installed `bin/ruflet`, a Railtie task body (`rake`), or a
Rails generator class (`rails generate`).

Inside that process only the process and network boundaries are replaced:

* `system`, `spawn`, `Open3`, backticks and `exec` are recorded. Tools are
  emulated, never executed: `flutter pub get` writes the
  `.dart_tool/package_config.json` the CLI verifies, `flutter build` writes a
  placeholder output the CLI exports, the icon/splash generators write the
  Android resources the CLI checks for, `git clone` checks out the frozen
  template, `git ls-remote`/`rev-parse` answer a fixed commit, `fvm use`
  (only where an entry puts fvm on PATH) links the project's
  `.fvm/flutter_sdk`, and `pod`, `codesign`, `bundle` and `open` succeed.
  Files the stubs write are listed by name and are not counted as CLI output,
  unless the CLI then changes or removes them: that is reported as an `M`
  line with a diff from what the stub wrote, or a `D` line, including for a
  file the stub created during the step. Long-running children (the
  app backend, browsers, desktop clients) are recorded and replaced by a
  process that exits at once. The CLI's signals to those stand-ins reach
  the real kernel, except that macOS sometimes answers EPERM instead of
  ESRCH for a process group whose leader has just exited; for a stand-in
  that EPERM is answered as ESRCH, so the goldens do not depend on timing
  (`test_signals_to_exited_stand_ins_do_not_change_goldens`).
* Some host tools really run, because their output is what users get:
  `/usr/libexec/PlistBuddy` rewrites Info.plist, and `/usr/bin/tar`,
  `/usr/bin/unzip` and `/usr/bin/ditto` extract downloaded prebuilt clients.
  What they print reaches the golden unless the CLI redirected it.
* The network is offline by default: every HTTP request is recorded and
  answered 503, so nothing is downloaded and each `ruflet update` form pins
  its failure. Entries with `network: "release"` instead talk to a fake
  GitHub release (`lib/release_fixture.rb`): the rolling `prebuild-main`
  release with its completion manifest, `latest`, 404 for the version tags,
  and download redirects to a CDN, serving small web, macOS, Linux and
  Windows client archives in the layout the release workflow publishes. Those
  goldens pin the download, extract, manifest and cache-reuse paths of
  `ruflet update`, an uncached `ruflet run --web/--desktop`, `rake
  ruflet:update` and the generator's `--desktop`. The archives are built
  once, when `release_fixture.rb` loads and before the CLI runs, in plain
  Ruby (gzip with stored deflate blocks, stored zip entries, a table
  CRC-32), so their bytes never depend on zlib, the host or timing. Local TCP
  probes succeed; the LAN address is fixed.
* An exception in the harness's own code is a harness fault: the child
  writes it to its result and exits 70 at once, before any CLI or app
  `rescue` can turn it into output, and the golden fails with the fault
  instead of being rendered. In a CLI child that covers the recording and
  tool emulation behind `system`, `spawn` and the `Open3` captures, the fake
  network, and loading the release fixture. In a page child it covers only
  the `--rails-endpoint` driver: the socket I/O on its end of the socket
  pair, and its handshake and frame checks. The `Ruflet::Server`-mode
  `FakeWS` is not wrapped; its methods only append to the message list.
  `test_harness_faults_fail_loudly` injects two faults and checks that each
  fails the golden: the `Zlib::BufError` the release fixture once raised,
  inside the request `release_by_tag` rescues, and a closed client socket in
  the `--rails-endpoint` page driver.
* The host is a fixed profile: an Apple-silicon Mac with Homebrew CocoaPods,
  no Chrome and no FVM. The clock is frozen at 2026-01-01T12:00:00Z.
* `rqrcode` is replaced by `lib/stub_lib/rqrcode.rb`, so the QR banner does not
  depend on the installed rqrcode version.

Rake goldens use `lib/rails_stub.rb`: the Railtie's own task bodies run, and
only rake's command line is stood in for (`name[args]` parsing, `rake
--tasks`, and the unknown-task error, worded as rake 13 words them).

Generator goldens use `lib/generator_stub/rails/generators.rb`, a small
stand-in for railties' `Rails::Generators::Base` and the Thor parts it needs
(option parsing, steps in definition order, `create_file`,
`insert_into_file`, `route`, and the status lines). The app is not booted;
the generator class runs the way `Rails::Generators.invoke` runs it. CI has no
rails gem, so where railties 8.1 or later (the line the stub follows) is
installed, `compat_goldens_test.rb` also runs every generator golden against
the real railties and requires identical output; it skips otherwise.

Page goldens (`lib/page_child.rb`) run the fixture app with the real
`Ruflet::Server` against a fake WebSocket, through the public
`Ruflet.with_run_interceptor` hook and the server's private
`on_register_client` (there is no public entry point that takes a socket; if
it is renamed, every page golden fails with a message saying so). The
`--rails-endpoint` page goldens call the Rack endpoint
`Ruflet::Rails.native(<app file>)` returns, as `config/routes.rb` mounts it,
with a WebSocket upgrade env and `rack.hijack` handing over one end of a
socket pair; the other end does the handshake and speaks masked WebSocket
frames, as a client does. That runs `Ruflet::Rails::Protocol::LocalServer`
and `Ruflet::ConnectionProtocol` unmodified, including the per-session load
of the app file. Generated ids are counters and wire ids are renumbered in
order of appearance.

Goldens are normalized: sandbox paths become `<PROJECT>`, `<HOME>`, `<TMP>`,
`<GEM_HOME>`, `<FLUTTER_SDK>`, `<FVM_BIN>`; the Ruby executable becomes
`<RUBY>`; the Ruby and Ruflet versions become `<RUBY_VERSION>` and
`<RUFLET_VERSION>`, in file contents and in file paths (so a release bump
alone changes nothing); temp-dir suffixes are masked. They are identical on
Ruby 3.4 and 4.0. The tests need macOS (the CI host) because of the real host
tools, and skip elsewhere. Golden names are compared case-insensitively, as
macOS file systems are.
