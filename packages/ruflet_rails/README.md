# Ruflet Rails

`ruflet_rails` is the Rails-first integration package for Ruflet.

It mounts Ruby-driven Ruflet interfaces in a Rails application, makes Rails
views able to opt into native WebView chrome, and connects Ruflet clients to
the same application entrypoint.

## Add The Gem

```ruby
# Gemfile
gem "ruflet_rails"
```

## Install Into Rails

```bash
bin/rails generate ruflet:install
bin/rails generate ruflet:install --desktop
```

This generator will:
- create `app/views/ruflet/main.rb`
- create `config/initializers/ruflet.rb`
- add the Ruflet WebSocket route to `config/routes.rb`
- download the prebuilt desktop client when `--desktop` or
  `--client=desktop` is used

Generated `config/initializers/ruflet.rb`:

```ruby
Ruflet::Rails.configure do |config|
  config.app_name = "My App"
  config.backend_url = ENV.fetch("RUFLET_BACKEND_URL", "http://localhost:3000")

  config.services = []

  config.splash_screen = Rails.root.join("app/assets/images/splash.png")
  config.icon_launcher = Rails.root.join("app/assets/images/icon.png")
end
```

At build time `ruflet_rails` serializes this Rails config into the Ruflet CLI
config shape, so the initializer remains the source of truth for app name,
backend URL, services, assets, and build colors.

## Connect a Ruflet client

The generator adds an explicit WebSocket endpoint backed by the application
entrypoint:

```ruby
match "/ws", to: Ruflet::Rails.native(Rails.root.join("app/views/ruflet/main.rb")), via: :all
```

Start Rails, then connect a Ruflet mobile or desktop client to that endpoint.
The Rails gem does not install or serve a second static web application.

Native clients send no `Origin` header. When a browser page from another site
opens the endpoint, the endpoint logs a warning once per origin and accepts the
connection. To make it refuse origins other than the app's own host (on any
port) and localhost, list the origins that may connect:

```ruby
Ruflet::Rails.configure do |config|
  config.allowed_origins = %w[https://app.example.com]
end
```

`RUFLET_ALLOWED_ORIGINS` (comma-separated) adds to that list. `"*"` accepts
every origin without a warning; it is also the only way to accept
`Origin: null`, which `file://` pages and sandboxed iframes send.

### Session resume

A Flutter web client stores its session id and sends it when it reconnects,
and the endpoint gives it back the same Page. A duplicated browser tab copies
that id too, so before resuming, the endpoint pings the socket that owns the
session. If that socket answers, the newcomer gets its own session. If it is
closed or does not answer in time, the reconnecting client resumes the Page.
Both settings are runtime only and are not written to `ruflet.yaml`:

```ruby
Ruflet::Rails.configure do |config|
  # Seconds to wait for the owner's pong (default 1.0). nil or 0 skips the
  # ping: a socket that presents the id resumes the session (if the guard
  # below, when set, allows it).
  config.session_resume_probe_timeout = 1.0

  # Optional. Called before a resume with the Rack env of the request that
  # owns the session and the env of the request asking for it. A falsy
  # result, or an error, gives the new client a fresh session.
  config.session_resume_guard = lambda do |original_env, new_env|
    user_id = ->(env) { ActionDispatch::Request.new(env).session[:user_id] }
    user_id.call(original_env) == user_id.call(new_env)
  end
end
```

The owner's pong is read between its messages, so while its handler runs
longer than the timeout, a newcomer with its id still resumes the session.

## Build native clients from Rails

Uses the same native build pipeline as `ruflet build`:

```bash
bundle exec rake ruflet:build[macos]
bundle exec rake ruflet:build[windows]
bundle exec rake ruflet:build[linux]
bundle exec rake ruflet:build[apk]
bundle exec rake ruflet:build[android]
bundle exec rake ruflet:build[ios]
bundle exec rake ruflet:build[aab]
```

`desktop` is also accepted as a host-platform alias:

```bash
bundle exec rake ruflet:build[desktop]
```

Rails desktop builds are server-driven. The built desktop app connects back to the
Rails backend configured in `config/initializers/ruflet.rb`; it does not package a self-contained
Ruby runtime.

Plain Rails dev server commands do not launch the desktop app. Request a desktop
client explicitly with a flag:

```bash
bin/dev --desktop
bin/rails server --desktop
bin/rails s --desktop
```

## Update the prebuilt desktop client

Update the native desktop client:

```bash
bundle exec rake ruflet:update[desktop]
```

The Rails app does not vendor Flutter source code.

## Install mobile build

Uses the same install pipeline as `ruflet install`:

```bash
bundle exec rake ruflet:install
bundle exec rake ruflet:install[DEVICE_ID]
```

## HTML as the UI DSL (no WebView)

Beyond the WebView shell, Ruflet can treat HTML itself as the UI language:
Rails views describe screens with markup, and `Ruflet::Rails.erb_to_native`
compiles each page into **real native Ruflet controls** — no WebView anywhere.
State lives in Rails: each interaction runs a controller action inside the
WebSocket session, and the markup it renders re-renders the screen.

```ruby
# app/views/ruflet/main.rb
Ruflet.run do |page|
  Ruflet::Rails.erb_to_native(page, start_url: "/native")
end
```

Screens are ordinary Rails views and controller actions (ERB, partials,
helpers, `params`, `render` and `redirect_to` all work). A screen path names
the action by convention, so a screen needs no route of its own: `/native`
runs `NativeController#home` (without `home`, `#index`, then `#show`),
`/native/counter` runs `#counter`, and `/native/counter/increment` runs
`#counter_increment`, which re-renders `counter.html.erb`.

No request is made for a screen. Ruflet calls the action directly, inside the
WebSocket session, and keeps the controller instance for the life of the
session, so `@count` survives from one tap to the next. Rails routing,
middleware and the controller's callbacks (`before_action`, `after_action`,
`around_action`) do not run, and `cookies`, `flash` and CSRF tokens are not
available. `session` is a hash held by the connection, and `params` holds form
fields and trailing path segments. A filter such as
`before_action :authenticate_user!` or `http_basic_authenticate_with` therefore
does not guard an erb_to_native screen; check what the screen needs inside the
action. The first time a controller with callbacks of its own serves a screen,
the log names the skipped callbacks once (set
`RUFLET_RAILS_QUIET_CALLBACKS=1` to silence it).

```erb
<%# app/views/native/counter.html.erb %>
<appbar title="Counter"></appbar>

<column class="p-6 gap-4 items-center justify-center flex-1">
  <text class="text-5xl font-bold text-slate-900"><%= @count %></text>
  <row class="gap-3">
    <button variant="outlined" icon="remove" on-click="/native/counter/decrement">Down</button>
    <button variant="filled" icon="add" on-click="/native/counter/increment">Up</button>
  </row>
  <a href="/native/settings">Settings</a>
</column>
```

- **Layout** — `<column>`, `<row>`, `<stack>`, `<div>`/`<section>` (container),
  `<card>`, `<center>`, `<spacer>`, `<list>`, `<grid>`.
- **Content** — `<text>`, `<h1>`–`<h6>`, `<p>`, `<markdown>`, `<img>`, `<icon>`,
  `<hr>`, `<ul>`/`<li>`.
- **Styling** — a broad Tailwind-flavored `class` vocabulary that maps onto
  each control's real props (only the ones a control accepts are applied):
  - spacing & size: `p-4`, `px-6`, `m-2`, `-mt-2`, `gap-3`, `w-64`, `h-full`,
    `flex-1`, `aspect-video`, `aspect-[4/3]`
  - color: `bg-slate-100`, `text-emerald-600`, `bg-[#123456]`, theme tokens
    (`bg-primary`, `text-on-surface`), gradients
    (`bg-gradient-to-r from-blue-500 via-sky-400 to-cyan-300`)
  - typography: `text-xl`, `text-[42]`, `font-bold`, `font-mono`, `italic`,
    `text-center`, `tracking-wide`, `leading-relaxed`, `underline`,
    `line-through`, `uppercase`/`lowercase`/`capitalize`, `truncate`,
    `line-clamp-2`, `whitespace-nowrap`, `select-none`, `text-ellipsis`
  - shape & borders: `rounded-2xl`, `rounded-t-lg`, `rounded-br-sm`, `border`,
    `border-2`, `border-t`, `border-red-500`, `shadow-lg`, `opacity-75`, `blur-md`
  - transforms & position: `rotate-45`, `-rotate-12`, `scale-95`, `top-4`,
    `left-2`, `inset-0`/`inset-x-4` (Stack children)
  - transitions: `transition`, `duration-300`, `ease-in-out` (implicit animation)
  - layout & display: `items-center`, `justify-between`, `place-center`,
    `flex-wrap`, `gap-x-3`/`gap-y-2`, `size-12`, `w-screen`, `min-h-screen`,
    `scroll`, `overflow-hidden`, `object-cover` (image fit), `hidden`/`invisible`
  Anything not mapped is ignored; the full native prop is always available as
  an explicit attribute (`gradient='{…}'`, `blur="8"`, …).
- **Navigation** — `<a href>` pushes a native screen; `nav="replace|root|back"`
  change the mode. The native back button/gesture pops.
- **Actions** — `on-click="/native/counter/increment"` runs
  `NativeController#counter_increment` and re-renders the current screen in
  place with the markup it renders (`redirect_to` is followed). A leading verb
  such as `post:` or `delete:` is stripped, not obeyed.
- **Forms** — `<form action>` with named `<input>`, `<textarea>`, `<select>`
  fields tracks values natively, runs the action its `action` names with the
  field values in `params`, and shows the screen that action renders or
  redirects to. Field names become `params` keys as written; they are not
  nested.
- **App chrome** — `<appbar title="Inbox" leading-icon="menu">` with
  `<action icon="search" href="/search"/>` children becomes the native AppBar.
- **The whole widget catalog** — any other tag falls through to the ruflet_core
  control registry with its attributes as props:
  `<progress-bar value="0.4">`, `<switch label="Dark mode">`,
  `<chip label="New">`… kebab-case maps to the control name.

**First-class components** — these have dedicated tags/helpers that map to the
right native shape (some Ruflet "components" are *props* on another control,
not controls of their own — the DSL handles that for you):

| Tag | Helper | Notes |
| --- | --- | --- |
| `<badge label="3">…</badge>` | `badge` | wraps its child; badge is a prop on it |
| `<tooltip message="…">…</tooltip>` | `tooltip` | prop on its child |
| `<chip label="Ruby" icon="star">` | `chip` | text → `label`; `on-click`/`href` supported |
| `<avatar src>` / `<avatar>AM</avatar>` | `avatar` | image or initials |
| `<list-tile title subtitle leading href>` | `list_tile` | taps navigate/act natively |
| `<expansion-tile title>…</expansion-tile>` | `expansion_tile` | collapsible section |
| `<switch>` `<checkbox>` `<slider>` `<radio>` | same | standalone; `name` makes them form fields |
| `<radio-group name value>…radios…</radio-group>` | `radio_group` | |
| `<segmented-button name value>…<segment>…</segmented-button>` | `segmented_button` | |
| `<tabs><tab label icon>…</tab></tabs>` | `tabs` / `tab` | native TabBar + panes |
| `<table><thead><tr><th>…` | — | plain HTML tables → native `DataTable` |
| `<fab icon href>` | `fab` | mounts as the screen's FloatingActionButton |
| `<bottom-nav><nav-item icon label href selected>…` | `bottom_nav` / `nav_item` | screen's NavigationBar; a tab resets to that URL as root |

**Every Ruflet control is reachable.** Any tag without a dedicated builder
maps straight onto the ruflet_core control registry — the entire catalog
(charts, canvas, cupertino_*, maps, sensors, list/menu/expansion controls, …)
works from markup. The passthrough is schema-aware: a control's text and child
elements are routed into whichever prop it actually accepts (`content`,
`controls`, `label`, `title`), so `<filled-button>Save</filled-button>`,
`<banner><text>…</text></banner>`, and `<responsive-row>…</responsive-row>`
all build correctly. Use the raw tag (kebab-case → control name) or the
`widget` helper:

```erb
<%= widget "bar-chart", expand: true do %>
  <%= widget "bar-chart-group", x: 0 do %>
    <%= widget "bar-chart-rod", from_y: 0, to_y: 10 %>
  <% end %>
<% end %>

<cupertino-activity-indicator animating="true"></cupertino-activity-indicator>
```

**Services and extensions.** Non-visual platform services (`<geolocator>`,
`<battery>`, `<clipboard>`, `<flashlight>`, `<permission-handler>`,
`<secure-storage>`, `<shared-preferences>`, `<file-picker>`, `<wakelock>`,
`<share>`, `<url-launcher>`, the sensors, …) are non-visual: declaring one
mounts it on the screen's service registry rather than in the layout. Extension
controls that *do* render (`<camera>`, `<audio>`, `<video>`, `<lottie>`,
`<rive>`, `<map>`, `<code-editor>`, `<web-view>`, `<spinkit>`,
`<color-picker>`, the charts) render inline like any other control. Each has a
matching helper:

```erb
<%= geolocator %>
<%= camera id: "camera-preview", preview_enabled: true %>
<%= video src: "clip.mp4" %>
<%= lottie src: "loader.json" %>
<%= map do %><%= widget "tile-layer", url_template: "…" %><% end %>
```

Buttons can invoke native services without a request back to Rails. Common
operations have short names, and the open-ended `method`/`args` form exposes
new service methods without waiting for another `ruflet_rails` release:

```erb
<%= button "Copy", service: "copy", text: "Hello from Rails" %>
<%= button "Locate", service: "location" %>
<%= button "Allow camera",
           service: "permission-handler",
           method: "request",
           args: { permission: "camera" } %>
```

An inline extension can also be controlled by its native ID:

```erb
<%= audio id: "player", src: "https://example.com/song.mp3" %>
<%= button "Play", service: "control", target: "player", method: "play" %>
<%= button "Seek", service: "control", target: "player",
                   method: "seek", position: 2_000 %>
```

Service results and errors are reported in a native dialog by default. For a
stream such as an accelerometer, pass `result_target: "status-control-id"` to
update an inline Text control instead.

```erb
<%# a form, natively rendered %>
<form action="/sessions/create">
  <column class="p-6 gap-4">
    <h2>Sign in</h2>
    <input type="email" name="email" label="Email" placeholder="you@example.com">
    <input type="password" name="password" label="Password">
    <input type="checkbox" name="remember" label="Remember me" checked>
    <input type="submit" value="Sign in">
  </column>
</form>
```

### Ruby helper DSL

The same markup can be authored with Ruby helpers (auto-included into
ActionView), and both styles mix freely in one template. Attribute keys are
snake_case and become kebab-case attributes (`on_click:` → `on-click`);
Hash/Array values serialize as JSON:

```erb
<%= appbar "Counter" %>

<%= column class: "p-6 gap-6 items-center justify-center flex-1" do %>
  <%= text @count, class: "text-[96] font-bold" %>
  <%= row class: "gap-3" do %>
    <%= button "Down", variant: "outlined", icon: "remove",
               on_click: "/native/counter/decrement" %>
    <%= button "Up", variant: "filled", icon: "add",
               on_click: "/native/counter/increment" %>
  <% end %>
  <%= link "Settings", "/native/settings" %>
<% end %>
```

Available helpers: layout (`column`, `row`, `stack`, `card`, `center`,
`list`, `grid`, `spacer`, `divider`), content (`text`, `h1`–`h6`/`heading`,
`markdown`, `image`, `icon`), interaction (`button`, `link`), chrome
(`appbar`, `appbar_action`), forms (`form`, `input`, `textarea`, `dropdown`,
`submit`), and `widget("progress-bar", value: 0.4)` for anything else in the
control registry.

These helpers are available in every view of the app, web pages included.
Where one shares its name with an Action View form helper (`text_field`, and on
Rails 8 `textarea` and `checkbox`), a call in Action View's shape still reaches
Action View: `form_with`/`form_for` builders (`f.text_field :title`,
`f.text_area :body`, `f.check_box :published`) and direct calls such as
`text_field :post, :title` or `textarea :post, :body` render Rails' markup, as
they would without ruflet_rails.

Pick the mode per app: `erb_to_native` when HTML should *become* native controls,
`native_shell` when you want the real web page in a WebView with native chrome.

## Native WebView shell

Beyond the server-driven UI, Ruflet can wrap an existing Rails HTML app in a
managed native WebView. This is an opt-in shell: calling
`Ruflet::Rails.native_shell` wraps web pages in a native Ruflet shell whose body is
a WebView. Plain `Ruflet.run { |page| ... }` remains a normal Ruflet app with no
WebView wrapper or HTML adapter.

Native behavior is explicit from Rails views: ordinary links and Turbo visits
stay inside the WebView, while links annotated with `data-ruflet-*` can push
native screens, replace/root the stack, open a sheet, show a dialog, toast, or
promote page chrome.

```ruby
# app/views/ruflet/main.rb
Ruflet.run do |page|
  Ruflet::Rails.native_shell(
    page,
    start_url: "https://myapp.com",
    title: "My App",                       # opt into a native AppBar (tracks <title>)
    loading: :shimmer                      # default; can be "Loading..." or false
  )
end
```

### Which pages may drive the shell

Only pages on a trusted origin can drive the native shell. The trusted origins
are `start_url`'s origin, its `https` form when `start_url` is `http`, and its
`www`/bare-domain twin. A page from any other origin still loads in the
WebView, but the shell ignores its `data-ruflet-*` declarations and actions
and logs one line for each one it drops. Examples are an external site the user
followed a link to, or an OAuth provider. Over such a page the shell clears the
AppBar, drawer and rail, as it does over a page without Ruflet markup.

If the app serves its own pages from another origin as well, such as a
separate sign-in host, list that origin:

```ruby
Ruflet::Rails.native_shell(
  page,
  start_url: "https://myapp.com",
  trusted_origins: ["https://auth.myapp.com"]
)
```

List each origin in full. Wildcards such as `https://*.myapp.com` are not
supported and raise `ArgumentError`.

The shell checks nothing when `start_url` has no `http(s)` origin it can read
and no `trusted_origins:` are given. Examples are a `file:` URL, or a host
written in Unicode; write such a host in its ASCII `xn--` form.

The same rule covers sheets, which check the page in the sheet itself.
Request actions (`component: "request"`, or the `post`/`put`/`patch`/`delete`
modes) only run against `http(s)` URLs on a trusted origin, and only inside a
page on a trusted origin.

After the WebView shows a page from another origin, the app's next page counts
once the shell has checked it, a moment after it finishes loading. Lines it logs
before that check are dropped. A line logged while a navigation to another
origin is still loading is dropped too.

Iframes are not covered. The WebView forwards the console lines of every frame
in a page without saying which frame logged them. So an iframe from another
origin inside one of the app's own pages can still drive the shell. Only embed
iframes you trust in the pages the shell shows.

### Crossing web and native from HTML

A tiny HTML adapter reads `data-ruflet-*` attributes from the rendered page and
sends those payloads back to Ruby. Ruby then builds the native AppBar, drawer,
tabs, dialogs, sheets, services, and navigation with normal Ruflet controls. The
page stays a normal page in a plain browser; the attributes only activate inside
the native shell. Keep using normal Rails helpers like `link_to`; add Ruflet data
attributes only where the native app should augment the web behavior.

**Navigation** — `action` is `push` (default), `root` (reset to a root screen,
tab-style), `replace`, `sheet`, or `back`:

```erb
<%= link_to "Messages", messages_path,
      data: { ruflet_screen: { action: "push", title: "Messages" }.to_json } %>

<%= link_to "Sign in", new_session_path,
      data: { ruflet_screen: { action: "push", title: "Sign in",
        leading: { icon: "close", action: "back" } }.to_json } %>

<%= link_to "Sign in", new_session_path,
      data: { ruflet_screen: { action: "sheet" }.to_json } %>

<a href="/dashboard" data-ruflet-screen='{"action":"root","title":"Dashboard"}'>Dashboard</a>
```

**Promote HTML chrome to native** — hide HTML header/nav elements and render
native AppBar, NavigationBar, NavigationDrawer, or desktop NavigationRail:

```erb
<%= tag.div hidden: true,
      data: { ruflet_appbar: { title: "Sign in",
        leading: { icon: "close", action: "back" } }.to_json } %>

<%= ruflet_appbar "Inbox", leading: { icon: "menu", action: "drawer" } do %>
  <%= ruflet_appbar_action "search", search_path %>
<% end %>

<%= ruflet_drawer do %>
  <%= ruflet_drawer_item "Home", root_path, icon: "home", selected: true %>
  <%= ruflet_drawer_item "Settings", settings_path, icon: "settings", nav: :push %>
<% end %>

<%= ruflet_bottom_nav do %>
  <%= ruflet_nav_item "Home", root_path, icon: "house", selected: true %>
  <%= ruflet_nav_item "Profile", profile_path, icon: "person" %>
<% end %>

<%= ruflet_navigation_rail extended: true, breakpoint: 720 do %>
  <%= ruflet_rail_item "Home", root_path, icon: "home", selected: true %>
  <%= ruflet_rail_item "Inbox", inbox_path, icon: "mail" %>
  <%= ruflet_rail_item "Settings", settings_path, icon: "settings", nav: :push %>
<% end %>
```

**Native dialogs and toasts** — from annotated Rails links and buttons.
Dialogs, bottom sheets, and snackbars are adaptive by default, so the native shell
can use platform-appropriate presentation instead of forcing the same Material
look everywhere:

```erb
<%= link_to "Delete", item_path(item),
      data: { ruflet_action: { component: "dialog", title: "Delete?",
        content: "This cannot be undone.", confirm: "Delete", action: "replace" }.to_json } %>

<%= button_tag "Copy link",
      data: { ruflet_action: { component: "toast", message: "Copied to clipboard" }.to_json } %>
```

**Native menus and bottom sheets** — menus are regular Ruflet bottom sheets
driven by Rails payload data. Item taps close the native sheet first, wait for
the native dismiss event, then run the item callback or navigation. This keeps
the overlay lifecycle stable on mobile and desktop.

```erb
<%= ruflet_appbar "T4U",
      actions: [
        {
          icon: "language",
          action: "menu",
          title: "Language",
          items: [
            { label: "FR", icon: "check", url: url_for(locale: :fr), action: "root", selected: I18n.locale == :fr },
            { label: "EN", icon: "translate", url: url_for(locale: :en), action: "root" },
            { label: "AR", icon: "translate", url: url_for(locale: :ar), action: "root" }
          ]
        }
      ] %>
```

Items close the sheet by default. Pass `close: false` only for an item that
should run without dismissing the sheet:

```erb
<%= ruflet_appbar "Filters",
      actions: [
        {
          icon: "tune",
          action: "menu",
          title: "Filters",
          items: [
            { label: "Toggle remote only", icon: "check", close: false }
          ]
        }
      ] %>
```

Use `action: "sheet"` to present a Rails URL inside a native bottom sheet whose
body is still a WebView:

```erb
<%= link_to "Choose language", languages_path,
      data: { ruflet_action: { component: "sheet", url: languages_path }.to_json } %>
```

Inside a WebView sheet, plain Rails links are promoted to native actions so the
sheet closes before navigation:

```erb
<!-- app/views/languages/index.html.erb, rendered inside the sheet -->
<%= link_to "Français", url_for(locale: :fr) %>
<%= link_to "English", url_for(locale: :en) %>
<%= link_to "العربية", url_for(locale: :ar) %>
```

Add `data-ruflet-close="false"` when a sheet link should not dismiss:

```erb
<%= link_to "Preview", preview_path, data: { ruflet_close: "false" } %>
```

**Native services** — ERB can trigger safe platform services through the same
`data-ruflet-action` channel:

```erb
<%= ruflet_share_link "Share", "#",
      text: "Look at this", title: "My App" %>

<%= ruflet_copy_button "Copy invite", text: invite_url(@invite) %>

<%= ruflet_launch_link "Open docs", "https://flutteronrails.com" %>

<%= ruflet_haptic_button "Tap", style: "light" %>
```

For a Fizzy-style web app, keep `Ruflet::Rails.native_shell` simple and opt in from
the views that need native treatment:

```ruby
# app/views/ruflet/main.rb
Ruflet.run do |page|
  Ruflet::Rails.native_shell(page, start_url: "#{Ruflet::Rails.backend_url}/")
end
```

## Manual usage

```ruby
# app/views/ruflet/main.rb
require "ruflet"

Ruflet.run do |page|
  page.title = "Hello"
  page.add(text("Hello Ruflet"))
end
```

Mount it in Rails:

```ruby
match "/ws", to: Ruflet::Rails.native(Rails.root.join("app/views/ruflet/main.rb")), via: :all
```

The same mounted Ruby entrypoint drives mobile, web, and desktop clients.
