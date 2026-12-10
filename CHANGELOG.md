# Changelog

Release notes for the Ruflet gems: `ruflet` (CLI), `ruflet_core`,
`ruflet_server`, `ruflet_rails` and `ruflet_record`. All five ship together
with the same version. The embedded runtime (`ruby_runtime`) is versioned
and published separately; see Upgrade notes.

## 0.0.24 (unreleased)

Changes since 0.0.23: pull requests #27 to #153. The published 0.0.23 gems
match commit b34072be. That is the commit after tag `v0.0.23` (c9fdca71), and
the only gem file it changes is `ruflet_record`'s `version.rb`.

Nothing changes how apps are written or run. Each item under "Behavior
changes" changes the output of an existing call and is a bug fix. The list
comes from reading every PR and comparing the published 0.0.23 gems with this
release. Each PR's description has its exact before/after.

### Highlights

- **New controls** (`ruflet_core`): `indexed_stack`, `list_section`,
  `custom_scroll_view` with `sliver_app_bar`, `sliver_list`, `sliver_grid`,
  `sliver_padding`, `sliver_to_box_adapter` and `sliver_fill_remaining`,
  `form_row`, `draggable_scrollable_sheet`, `stepper`, `about_dialog`,
  `fitted_box`, `table`, `carousel_view`, plus Form, NestedScrollView, the
  transitions and the layout/clip helpers (#29, #32, #35, #37, #40-#42, #44,
  #46, #47, #51, #72). They render with a template that has them; see Upgrade
  notes.
- **New keywords and methods**: renderer-supported keywords Ruby used to reject
  (#27), `text_input_action` (#30), `scroll_to` (#31), focus/paging/tabs/canvas
  methods (#34), `chevron` on ListTile (#38), pull-to-refresh and
  `on_end_reached` on scrollables and View (#43, #45, #52),
  `keyboard_dismiss_behavior` (#49), animated ListView/Column children (#53),
  client-synced state readers such as `event.control.value` (#71), Flet's
  `confirm_pop`, `confirm_dismiss`, drawer and focus methods (#150), the iOS
  sheet keywords on `cupertino_bottom_sheet` (#33).
- **CLI**: `ruflet help <command>` and usage errors for bad flags (#78), path
  flags resolved against the project (#79), a warning when the template lacks a
  control, service or extension the app uses, with `--strict` to fail instead
  (#80), every command and option covered by tests (#84), verified and staged
  client and Flutter SDK downloads (#136), `ruflet run` on Windows (#146), hot
  reload that survives a raising app block (#147).
- **Security**: the `ruflet run` dev server refuses cross-site WebSocket
  upgrades (#122); `ruflet_server` bounds what it reads before a client
  registers (#130); `ruflet_rails` keeps each live session on its own socket
  with random session ids (#121), only lets trusted origins drive
  `native_shell` (#123), and escapes native-shell helper labels and error
  screens (#129).
- **ruflet_record**: relation scopes in writes, `count`, `last` and
  `find_each` (#118), per-thread connections (#126), transactions that end on
  `return`/`break`/`throw` (#99), open-ended ranges (#107) and six more fixes
  (#90).
- **ruflet_rails**: `form_with` works again in host-app views (#120), one Rails
  executor per WebSocket message (#102), a raising handler no longer ends the
  session (#97), `helper_method` in `erb_to_native` screens (#153).
- **Tests and CI**: CLI and page compatibility goldens (H1, #73), wire-contract
  tests for every control, service and extension (#86-#89), and CI that runs
  every Ruby suite and fails on silent skips (#151).

### Behavior changes

Each item changes the output of an existing call or invocation and fixes a bug
in it.

**ruflet (CLI)**

- Bad flags exit 64 with the command's usage instead of an uncaught
  `OptionParser` error, or instead of being ignored (`new`, `install`,
  `doctor`, `version`). `-d` still means `--desktop`; `ruflet install
  --device=ID` selects a device (`ruflet run --device` is not supported yet)
  (#78).
- Path-valued Flutter flags (`--dart-define-from-file`,
  `--export-options-plist`, `--split-debug-info`, `-o`/`--output`, ...) are
  resolved against the project instead of `build/client` (#79).
- `build`, `run` and `doctor` warn on stderr when the template lacks a control,
  service or extension the app uses. The exit code is unchanged unless
  `--strict` is given; `--strict` is no longer forwarded to Flutter (#80).
- `build appbundle` runs the same identity check, package rename and output
  clearing as `build aab`. A partial Android signing setup now fails the build
  instead of signing with a stale or debug key (#84).
- Bundled extension packages are registered inside the extensions list, not
  the import block (#91).
- `ruflet run --web/--desktop` keeps using the cached client when GitHub cannot
  be reached or a refresh download fails; downloads that do not match their
  published SHA-256 are refused and the previous install is kept (#98, #136).
- `ruflet doctor` and other commands use a Flutter SDK installed under
  `~/.ruflet/flutter` without the network or `--fix` (#111).
- `ruflet.yaml`'s `app.display_name` wins over the `app_name` that `ruflet new`
  writes into `services.yaml` (#112).
- `RUFLET_ANDROID_*` signing values with a backslash, a line break or non-ASCII
  text are escaped in `key.properties` (#132).
- Self-contained builds of projects whose folder has spaces, non-ASCII, `'` or
  `&` start; `[ ] ? { }` in the path no longer break builds (#143).
- `ruflet run`: works on Windows; a port held on a loopback address counts as
  busy and the next free port is used; apps that fail at startup are reported
  (#146). It refuses (403) WebSocket upgrades whose `Origin` is neither
  loopback nor the WebSocket URL's host (#122).
- Hot reload: pressing `r` while the app is still booting is queued until the
  app reports ready, instead of killing it with `SIGUSR1` and ending the
  session (#57, #58). DSL apps (`Ruflet.app { ... }.run`) and scripts that
  start `Ruflet::Server` themselves report readiness too, so the same holds
  for them; an app that combines `Ruflet.run` with its own `Server#start` no
  longer hangs on its first reload (#70). An `r` between `R` and the restart
  no longer stops the key reader (#58, #72).
- Hot reload: a reload whose app block raises keeps the previous UI; a crashed
  first render recovers on the next good reload; errors name the app's
  file:line (#147).

**ruflet_core / ruflet_server**

- Helpers added after 0.0.23 are kept off `Kernel` (#67).
- Client-synced state such as `control.value` can be read instead of raising
  `NoMethodError`. Passing an argument to one of these readers
  (`Ruflet.switch(value: true).value(1)`) now raises `ArgumentError`; 0.0.23
  built an unused generic control and sent nothing. An app that defines its
  own method or `method_missing` of the same name may see a different method
  answer; #71 lists each case (#71).
- DSL blocks collect what they lay out (#48, #50, #64, #68, #72):
  - A control passed as a prop inside a block is no longer also added as a
    child: `page.mount { container(content: text("m")) }` gives the page
    `[Container]`, not `[Text, Container]`. A control the app only references
    in `data:` stays where it was built (#64).
  - `Ruflet.*` helpers called inside a block are collected like the bare
    helpers: `Ruflet.column { Ruflet.text("a"); Ruflet.text("b") }` has
    children `[a, b]`, not `[b]`.
  - Dialogs, sheets, snack bars and other presented overlays built inside a
    block are no longer also laid out in it; open them with `page.open` or
    `page.show_dialog` as before. Inline date pickers are still laid out
    (#68). Services built in an app block or `page.mount` are mounted as page
    services instead of being lost (#72).
- `page.scroll_to`, `show_drawer`, `close_drawer`, `show_end_drawer` and
  `close_end_drawer` invoke the page's View (the implicit View, id 20, or the
  first or last explicit view) instead of control 1, which the client
  rejected with "Unknown Page method". With explicit views, the drawer check
  looks at the top view's drawer (#54).
- Page-level handlers (`page.on_refresh = ...`, `set_view_props(on_scroll:)`,
  the DSL `page(on_scroll: ...)`, `page.update(:page, on_x: ...)`) are
  registered and send `on_x: true` instead of the Proc's `inspect` string;
  `page.on(:end_reached)` sets its flag; events from the implicit View reach
  the page handlers instead of being dropped (#55, #72).
- `Ruflet.animation`, `animation_style` and the `textfield` alias work instead
  of raising (#72).
- `Ruflet.duration` returns milliseconds (#36). Dropdown `on_change` handlers
  get the `"change"` event; both key spellings warn instead of raising (#28,
  #65, #66). `cupertino_sliding_segmented_button` sends `sliding` and
  `cupertino_date_picker` sends `inline` (#61, #62).
- Untyped `Ruflet::Control.new(type:)` sends canonical wire names
  (`WindowDragArea`, `DataRow`, ...) (#86). `nil` method arguments and props
  are sent as `nil`, not `{}` (#87).
- Default alignment, padding and radius are sent in the shapes the renderer
  reads: icon buttons, Cupertino buttons and the timer picker render instead
  of Flutter's error widget (#100).
- Typed or picked values stay Strings in event data (#103).
- `page.update`: `show_*_icon` booleans and `leading`/`trailing` icon names
  encode as construction does (#109); emptied children stay empty (#113);
  value-object props (`TextStyle`, `Offset`, ...) are sent as maps, and props
  given to an unmounted control are kept (#134).
- A builder's block fills its child slot (`list_view { ... }`, `card { ... }`,
  ...); dropped children warn (#137).
- The page's Dialogs layer changes by list operations, so open dialogs are not
  re-sent or duplicated (#141). Overlay containers survive a reconnect and get
  fixed wire ids 3, 4 and 5 (#145).
- Select events carry `e.value`; zero-parameter handlers run (#150).
- `view.confirm_pop`, `dismissible.confirm_dismiss`, `view.show_drawer`,
  `pagelet.show_drawer` (and the close and end variants) and
  `keyboard_listener.focus` invoke the client method instead of raising
  `NoMethodError` or sending nothing. Called with arguments the method does
  not take (`view.show_drawer(drawer)`, `pagelet.show_drawer(drawer)`,
  `keyboard_listener.focus(true)`, `view.confirm_pop(true, false)`, an unknown
  keyword), they now raise `ArgumentError`, as `page.show_drawer(drawer)`
  already did; 0.0.23 built an unused generic control and sent nothing
  (#150).
- `Ruflet::Server` reads `callId`/`value` invoke replies as `ConnectionProtocol`
  does (#89). Before a client registers, the server bounds frame and message
  sizes, nesting depth and headers (#130).

**ruflet_rails**

- Action View-shaped `text_field`, `textarea` and `checkbox` calls go to
  Action View, so `form_with`/`form_for` work (#120).
- A raising event handler is logged and the session stays up (#97).
- Each WebSocket message runs in its own Rails executor: query cache and
  connection lease last one message, and code reloads between messages in
  development (#102).
- A second live socket presenting a session id gets its own session; set
  `config.session_resume_probe_timeout = nil` for the old behavior (#121).
- `native_shell` ignores `ruflet:*` messages from pages outside the trusted
  origins; list extra origins in `trusted_origins:` (#123).
- Native-shell helper labels are escaped like `link_to`; the `erb_to_native`
  error screen shows text, not markup (#129).
- `helper_method` helpers work in `erb_to_native` screens (#153).

**ruflet_record**

- A bound `Time` is stored as UTC; string offsets are applied (#90).
- `transaction` commits on `return`, `break` and `throw`; a killed thread
  rolls back (#99).
- Open-ended ranges in `where` match rows (#107).
- `update_all`, `delete_all`, `count`, `last` and `find_each` honor the
  relation's limit, offset, distinct and order (#118).
- Each thread gets the connection to itself; pending changes survive
  `update_columns` and `touch` (#126).

### Upgrade notes

- Upgrade all five gems together. `ruflet_server` pins `ruflet_core` to the
  same version, `ruflet_rails` needs 0.0.24 of `ruflet`, `ruflet_core` and
  `ruflet_server`, and `ruflet new` writes `>= 0.0.24` into new Gemfiles.
- `ruflet build` fetches the Flutter client template from ruflet-template
  `main`. The new controls render once the template carries them; until then
  `build`, `run` and `doctor` warn about the missing ones (#80).
- ruflet_record: rows written from a non-UTC `Time` by earlier versions are
  not migrated. They read back as before, but `where(at: that_time)` no longer
  matches them (#90).
- ruflet_rails: apps that serve pages from more than one origin must list the
  others in `trusted_origins:` (#123). A label that relied on an HTML entity
  (`"Caf&eacute;"`) shows it literally; use the character or an `html_safe`
  label (#129).
- CI that pre-escaped `RUFLET_ANDROID_*` secrets must set the plain value
  (#132).
- Self-contained (`--self`) apps run the `ruflet_core`/`ruflet_server` code
  compiled into the `ruby_runtime` VM, not these gems. No published
  `ruby_runtime` carries the 0.0.24 changes: pub.dev's newest is 0.0.14, and
  the VMs committed in this repository embed 0.0.21 (see each
  `vm-manifest.json`). Until a rebuilt `ruby_runtime` is published, `--self`
  apps get none of the `ruflet_core`/`ruflet_server` changes above; the
  `ruflet` CLI changes apply to their builds.
