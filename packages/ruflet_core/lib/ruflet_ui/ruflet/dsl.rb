# frozen_string_literal: true

require_relative "ui/control_methods"
require_relative "ui/control_factory"
require_relative "ui/prop_controls"
require_relative "ui/build_scope"
require_relative "ui/service_types"

module Ruflet
  module DSL
    DURATION_FACTORS_MS = {
      days: 86_400_000.0,
      hours: 3_600_000.0,
      minutes: 60_000.0,
      seconds: 1_000.0,
      milliseconds: 1.0,
      microseconds: 0.001
    }.freeze

    module_function

    def default_host
      ENV["RUFLET_HOST"].to_s.strip.empty? ? "0.0.0.0" : ENV["RUFLET_HOST"].to_s
    end

    def default_port
      raw = ENV["RUFLET_PORT"].to_s
      return 8550 if raw.strip.empty?

      value = raw.to_i
      value >= 0 ? value : 8550
    end

    def _pending_app
      @_pending_app ||= App.new(host: default_host, port: default_port)
    end

    def _reset_pending_app!
      @_pending_app = App.new(host: default_host, port: default_port)
    end

    def app(host: nil, port: nil, &block)
      host ||= default_host
      port ||= default_port
      return App.new(host: host, port: port).tap { |a| UI::BuildScope.within(a) { a.instance_eval(&block) } } if block

      pending = _pending_app
      pending.set_endpoint!(host: host, port: port)
      _reset_pending_app!
      pending
    end

    def page(**props, &block) = _pending_app.page(**props, &block)
    def control(type, **props, &block) = _pending_app.control(type, **props, &block)
    def widget(type, **props, &block) = _pending_app.widget(type, **props, &block)
    def service(type, **props, &block) = _pending_app.service(type, **props, &block)
    def view(children = nil, **props, &block) = _pending_app.view(children, **props, &block)
    def base_page(**props, &block) = _pending_app.base_page(**props, &block)
    def basepage(**props, &block) = _pending_app.basepage(**props, &block)
    def dialogs(controls = nil, **props, &block) = _pending_app.dialogs(controls, **props, &block)
    def pagelet(content = nil, **props, &block) = _pending_app.pagelet(content, **props, &block)
    def ruflet_app(**props) = _pending_app.ruflet_app(**props)
    def rufletapp(**props) = _pending_app.rufletapp(**props)
    def service_registry(services = nil, **props) = _pending_app.service_registry(services, **props)
    def serviceregistry(services = nil, **props) = _pending_app.serviceregistry(services, **props)
    def window(**props) = _pending_app.window(**props)
    def column(children = nil, **props, &block) = _pending_app.column(children, **props, &block)
    def center(**props, &block) = _pending_app.center(**props, &block)
    def row(children = nil, **props, &block) = _pending_app.row(children, **props, &block)
    def stack(children = nil, **props, &block) = _pending_app.stack(children, **props, &block)
    def indexed_stack(children = nil, **props, &block) = _pending_app.indexed_stack(children, **props, &block)
    def indexedstack(children = nil, **props, &block) = _pending_app.indexedstack(children, **props, &block)
    def grid_view(children = nil, **props, &block) = _pending_app.grid_view(children, **props, &block)
    def gridview(children = nil, **props, &block) = _pending_app.gridview(children, **props, &block)
    def container(**props, &block) = _pending_app.container(**props, &block)
    def animated_switcher(content = nil, **props, &block) = _pending_app.animated_switcher(content, **props, &block)
    def animatedswitcher(content = nil, **props, &block) = _pending_app.animatedswitcher(content, **props, &block)
    def animation(duration = nil, **props) = _pending_app.animation(duration, **props)
    def animation_style(**props) = _pending_app.animation_style(**props)
    def accelerometer(**props) = _pending_app.accelerometer(**props)
    def audio(**props) = _pending_app.audio(**props)
    def audio_recorder(**props) = _pending_app.audio_recorder(**props)
    def barometer(**props) = _pending_app.barometer(**props)
    def battery(**props) = _pending_app.battery(**props)
    def browser_context_menu(**props) = _pending_app.browser_context_menu(**props)
    def camera(**props, &block) = _pending_app.camera(**props, &block)
    def connectivity(**props) = _pending_app.connectivity(**props)
    def file_picker(**props) = _pending_app.file_picker(**props)
    def flashlight(**props) = _pending_app.flashlight(**props)
    def geolocator(**props) = _pending_app.geolocator(**props)
    def gyroscope(**props) = _pending_app.gyroscope(**props)
    def haptic_feedback(**props) = _pending_app.haptic_feedback(**props)
    def local_auth(**props) = _pending_app.local_auth(**props)
    def local_authentication(**props) = _pending_app.local_authentication(**props)
    def magnetometer(**props) = _pending_app.magnetometer(**props)
    def permission_handler(**props) = _pending_app.permission_handler(**props)
    def screen_brightness(**props) = _pending_app.screen_brightness(**props)
    def secure_storage(**props) = _pending_app.secure_storage(**props)
    def semantics_service(**props) = _pending_app.semantics_service(**props)
    def shake_detector(**props) = _pending_app.shake_detector(**props)
    def share(**props) = _pending_app.share(**props)
    def shared_preferences(**props) = _pending_app.shared_preferences(**props)
    def storage_paths(**props) = _pending_app.storage_paths(**props)
    def url_launcher(**props) = _pending_app.url_launcher(**props)
    def user_accelerometer(**props) = _pending_app.user_accelerometer(**props)
    def wakelock(**props) = _pending_app.wakelock(**props)
    def auto_complete(suggestions = nil, **props) = _pending_app.auto_complete(suggestions, **props)
    def autocomplete(suggestions = nil, **props) = _pending_app.autocomplete(suggestions, **props)
    def auto_complete_suggestion(key = nil, **props) = _pending_app.auto_complete_suggestion(key, **props)
    def autocomplete_suggestion(key = nil, **props) = _pending_app.autocomplete_suggestion(key, **props)
    def autocompletesuggestion(key = nil, **props) = _pending_app.autocompletesuggestion(key, **props)
    def context_menu(content = nil, **props, &block) = _pending_app.context_menu(content, **props, &block)
    def contextmenu(content = nil, **props, &block) = _pending_app.contextmenu(content, **props, &block)
    def context_menu_action(content = nil, **props, &block) = _pending_app.context_menu_action(content, **props, &block)
    def contextmenuaction(content = nil, **props, &block) = _pending_app.contextmenuaction(content, **props, &block)
    def autofill_group(content = nil, **props, &block) = _pending_app.autofill_group(content, **props, &block)
    def autofillgroup(content = nil, **props, &block) = _pending_app.autofillgroup(content, **props, &block)
    def hero(content = nil, **props, &block) = _pending_app.hero(content, **props, &block)
    def overlay(children = nil, **props, &block) = _pending_app.overlay(children, **props, &block)
    def shader_mask(content = nil, **props, &block) = _pending_app.shader_mask(content, **props, &block)
    def shadermask(content = nil, **props, &block) = _pending_app.shadermask(content, **props, &block)
    def shimmer(content = nil, **props, &block) = _pending_app.shimmer(content, **props, &block)
    def text_span(text = nil, **props) = _pending_app.text_span(text, **props)
    def textspan(text = nil, **props) = _pending_app.textspan(text, **props)
    def keyboard_listener(content = nil, **props, &block) = _pending_app.keyboard_listener(content, **props, &block)
    def keyboardlistener(content = nil, **props, &block) = _pending_app.keyboardlistener(content, **props, &block)
    def form_row(content = nil, **props, &block) = _pending_app.form_row(content, **props, &block)
    def formrow(content = nil, **props, &block) = _pending_app.formrow(content, **props, &block)
    def gesture_detector(**props, &block) = _pending_app.gesture_detector(**props, &block)
    def gesturedetector(**props, &block) = _pending_app.gesturedetector(**props, &block)
    def canvas(shapes = nil, **props, &block) = _pending_app.canvas(shapes, **props, &block)
    def line(**props) = _pending_app.line(**props)
    def circle(**props) = _pending_app.circle(**props)
    def arc(**props) = _pending_app.arc(**props)
    def color(**props) = _pending_app.color(**props)
    def canvas_color(**props) = _pending_app.canvas_color(**props)
    def fill(**props) = _pending_app.fill(**props)
    def oval(**props) = _pending_app.oval(**props)
    def points(**props) = _pending_app.points(**props)
    def rect(**props) = _pending_app.rect(**props)
    def path(**props) = _pending_app.path(**props)
    def shadow(**props) = _pending_app.shadow(**props)
    def paint(**props) = _pending_app.paint(**props)
    def path_move_to(x = nil, y = nil, **props) = _pending_app.path_move_to(x, y, **props)
    def path_line_to(x = nil, y = nil, **props) = _pending_app.path_line_to(x, y, **props)
    def path_arc(**props) = _pending_app.path_arc(**props)
    def path_arc_to(**props) = _pending_app.path_arc_to(**props)
    def path_oval(**props) = _pending_app.path_oval(**props)
    def path_rect(**props) = _pending_app.path_rect(**props)
    def path_quadratic_to(**props) = _pending_app.path_quadratic_to(**props)
    def path_cubic_to(**props) = _pending_app.path_cubic_to(**props)
    def path_sub_path(**props) = _pending_app.path_sub_path(**props)
    def path_close(**props) = _pending_app.path_close(**props)
    def draggable(content = nil, **props, &block) = _pending_app.draggable(content, **props, &block)
    def draggable_scrollable_sheet(children = nil, **props, &block) = _pending_app.draggable_scrollable_sheet(children, **props, &block)
    def draggablescrollablesheet(children = nil, **props, &block) = _pending_app.draggablescrollablesheet(children, **props, &block)
    def dismissible(content = nil, **props, &block) = _pending_app.dismissible(content, **props, &block)
    def drag_target(content = nil, **props, &block) = _pending_app.drag_target(content, **props, &block)
    def dragtarget(content = nil, **props, &block) = _pending_app.dragtarget(content, **props, &block)
    def card(content = nil, **props, &block) = _pending_app.card(content, **props, &block)
    def carousel_view(children = nil, **props, &block) = _pending_app.carousel_view(children, **props, &block)
    def carouselview(children = nil, **props, &block) = _pending_app.carouselview(children, **props, &block)
    def list_section(children = nil, **props, &block) = _pending_app.list_section(children, **props, &block)
    def listsection(children = nil, **props, &block) = _pending_app.listsection(children, **props, &block)
    def list_tile(**props) = _pending_app.list_tile(**props)
    def listtile(**props) = _pending_app.listtile(**props)
    def map(layers = nil, **props) = _pending_app.map(layers, **props)
    def tile_layer(**props) = _pending_app.tile_layer(**props)
    def tilelayer(**props) = _pending_app.tilelayer(**props)
    def marker_layer(markers = nil, **props) = _pending_app.marker_layer(markers, **props)
    def markerlayer(markers = nil, **props) = _pending_app.markerlayer(markers, **props)
    def marker(content = nil, **props) = _pending_app.marker(content, **props)
    def circle_layer(circles = nil, **props) = _pending_app.circle_layer(circles, **props)
    def circlelayer(circles = nil, **props) = _pending_app.circlelayer(circles, **props)
    def circle_marker(**props) = _pending_app.circle_marker(**props)
    def circlemarker(**props) = _pending_app.circlemarker(**props)
    def polyline_layer(polylines = nil, **props) = _pending_app.polyline_layer(polylines, **props)
    def polylinelayer(polylines = nil, **props) = _pending_app.polylinelayer(polylines, **props)
    def polyline_marker(**props) = _pending_app.polyline_marker(**props)
    def polylinemarker(**props) = _pending_app.polylinemarker(**props)
    def polygon_layer(polygons = nil, **props) = _pending_app.polygon_layer(polygons, **props)
    def polygonlayer(polygons = nil, **props) = _pending_app.polygonlayer(polygons, **props)
    def polygon_marker(**props) = _pending_app.polygon_marker(**props)
    def polygonmarker(**props) = _pending_app.polygonmarker(**props)
    def simple_attribution(**props) = _pending_app.simple_attribution(**props)
    def simpleattribution(**props) = _pending_app.simpleattribution(**props)
    def map_layer(**props) = _pending_app.map_layer(**props)
    def maplayer(**props) = _pending_app.maplayer(**props)
    def rich_attribution(attributions = nil, **props) = _pending_app.rich_attribution(attributions, **props)
    def richattribution(attributions = nil, **props) = _pending_app.richattribution(attributions, **props)
    def image_source_attribution(image = nil, **props) = _pending_app.image_source_attribution(image, **props)
    def imagesourceattribution(image = nil, **props) = _pending_app.imagesourceattribution(image, **props)
    def text_source_attribution(text = nil, **props) = _pending_app.text_source_attribution(text, **props)
    def textsourceattribution(text = nil, **props) = _pending_app.textsourceattribution(text, **props)
    def list_view(children = nil, **props, &block) = _pending_app.list_view(children, **props, &block)
    def listview(children = nil, **props, &block) = _pending_app.listview(children, **props, &block)
    def custom_scroll_view(slivers = nil, **props, &block) = _pending_app.custom_scroll_view(slivers, **props, &block)
    def customscrollview(slivers = nil, **props, &block) = _pending_app.customscrollview(slivers, **props, &block)
    def sliver_list(children = nil, **props, &block) = _pending_app.sliver_list(children, **props, &block)
    def sliverlist(children = nil, **props, &block) = _pending_app.sliverlist(children, **props, &block)
    def sliver_grid(children = nil, **props, &block) = _pending_app.sliver_grid(children, **props, &block)
    def slivergrid(children = nil, **props, &block) = _pending_app.slivergrid(children, **props, &block)
    def sliver_to_box_adapter(content = nil, **props, &block) = _pending_app.sliver_to_box_adapter(content, **props, &block)
    def slivertoboxadapter(content = nil, **props, &block) = _pending_app.slivertoboxadapter(content, **props, &block)
    def sliver_fill_remaining(content = nil, **props, &block) = _pending_app.sliver_fill_remaining(content, **props, &block)
    def sliverfillremaining(content = nil, **props, &block) = _pending_app.sliverfillremaining(content, **props, &block)
    def sliver_app_bar(**props, &block) = _pending_app.sliver_app_bar(**props, &block)
    def sliverappbar(**props, &block) = _pending_app.sliverappbar(**props, &block)
    def menu_bar(children = nil, **props, &block) = _pending_app.menu_bar(children, **props, &block)
    def menubar(children = nil, **props, &block) = _pending_app.menubar(children, **props, &block)
    def menu_item_button(content = nil, **props, &block) = _pending_app.menu_item_button(content, **props, &block)
    def menuitembutton(content = nil, **props, &block) = _pending_app.menuitembutton(content, **props, &block)
    def merge_semantics(content = nil, **props, &block) = _pending_app.merge_semantics(content, **props, &block)
    def mergesemantics(content = nil, **props, &block) = _pending_app.mergesemantics(content, **props, &block)
    def submenu_button(children = nil, **props, &block) = _pending_app.submenu_button(children, **props, &block)
    def submenubutton(children = nil, **props, &block) = _pending_app.submenubutton(children, **props, &block)
    def divider(**props) = _pending_app.divider(**props)
    def vertical_divider(**props) = _pending_app.vertical_divider(**props)
    def verticaldivider(**props) = _pending_app.verticaldivider(**props)
    def window_drag_area(content = nil, **props, &block) = _pending_app.window_drag_area(content, **props, &block)
    def windowdragarea(content = nil, **props, &block) = _pending_app.windowdragarea(content, **props, &block)
    def date_picker(**props) = _pending_app.date_picker(**props)
    def datepicker(**props) = _pending_app.datepicker(**props)
    def date_range_picker(**props) = _pending_app.date_range_picker(**props)
    def daterangepicker(**props) = _pending_app.daterangepicker(**props)
    def data_table(columns = nil, **props, &block) = _pending_app.data_table(columns, **props, &block)
    def datatable(columns = nil, **props, &block) = _pending_app.datatable(columns, **props, &block)
    def data_column(label = nil, **props) = _pending_app.data_column(label, **props)
    def datacolumn(label = nil, **props) = _pending_app.datacolumn(label, **props)
    def data_row(cells = nil, **props) = _pending_app.data_row(cells, **props)
    def datarow(cells = nil, **props) = _pending_app.datarow(cells, **props)
    def data_cell(content = nil, **props, &block) = _pending_app.data_cell(content, **props, &block)
    def datacell(content = nil, **props, &block) = _pending_app.datacell(content, **props, &block)
    def table(rows = nil, **props, &block) = _pending_app.table(rows, **props, &block)
    def table_row(children = nil, **props, &block) = _pending_app.table_row(children, **props, &block)
    def tablerow(children = nil, **props, &block) = _pending_app.tablerow(children, **props, &block)
    def option(key = nil, **props, &block) = _pending_app.option(key, **props, &block)
    def data_table2(columns = nil, **props) = _pending_app.data_table2(columns, **props)
    def datatable2(columns = nil, **props) = _pending_app.datatable2(columns, **props)
    def data_column2(label = nil, **props) = _pending_app.data_column2(label, **props)
    def datacolumn2(label = nil, **props) = _pending_app.datacolumn2(label, **props)
    def data_row2(cells = nil, **props) = _pending_app.data_row2(cells, **props)
    def datarow2(cells = nil, **props) = _pending_app.datarow2(cells, **props)
    def expansion_tile(children = nil, **props, &block) = _pending_app.expansion_tile(children, **props, &block)
    def expansiontile(children = nil, **props, &block) = _pending_app.expansiontile(children, **props, &block)
    def expansion_panel(**props, &block) = _pending_app.expansion_panel(**props, &block)
    def expansionpanel(**props, &block) = _pending_app.expansionpanel(**props, &block)
    def expansion_panel_list(children = nil, **props, &block) = _pending_app.expansion_panel_list(children, **props, &block)
    def expansionpanellist(children = nil, **props, &block) = _pending_app.expansionpanellist(children, **props, &block)
    def dropdown(options = nil, **props, &block) = _pending_app.dropdown(options, **props, &block)
    def dropdown_option(key = nil, **props, &block) = _pending_app.dropdown_option(key, **props, &block)
    def dropdownoption(key = nil, **props, &block) = _pending_app.dropdownoption(key, **props, &block)
    def dropdown_m2(options = nil, **props, &block) = _pending_app.dropdown_m2(options, **props, &block)
    def dropdownm2(options = nil, **props, &block) = _pending_app.dropdownm2(options, **props, &block)
    def progress_bar(**props) = _pending_app.progress_bar(**props)
    def progressbar(**props) = _pending_app.progressbar(**props)
    def placeholder(content = nil, **props, &block) = _pending_app.placeholder(content, **props, &block)
    def page_view(children = nil, **props, &block) = _pending_app.page_view(children, **props, &block)
    def pageview(children = nil, **props, &block) = _pending_app.pageview(children, **props, &block)
    def progress_ring(**props) = _pending_app.progress_ring(**props)
    def progressring(**props) = _pending_app.progressring(**props)
    def picker(children = nil, **props, &block) = _pending_app.picker(children, **props, &block)
    def timer_picker(**props) = _pending_app.timer_picker(**props)
    def timerpicker(**props) = _pending_app.timerpicker(**props)
    def spinkit(**props) = _pending_app.spinkit(**props)
    def range_slider(**props) = _pending_app.range_slider(**props)
    def rangeslider(**props) = _pending_app.rangeslider(**props)
    def responsive_row(children = nil, **props, &block) = _pending_app.responsive_row(children, **props, &block)
    def responsiverow(children = nil, **props, &block) = _pending_app.responsiverow(children, **props, &block)
    def reorderable_drag_handle(content = nil, **props, &block) = _pending_app.reorderable_drag_handle(content, **props, &block)
    def reorderabledraghandle(content = nil, **props, &block) = _pending_app.reorderabledraghandle(content, **props, &block)
    def reorderable_list_view(children = nil, **props, &block) = _pending_app.reorderable_list_view(children, **props, &block)
    def reorderablelistview(children = nil, **props, &block) = _pending_app.reorderablelistview(children, **props, &block)
    def safe_area(content = nil, **props, &block) = _pending_app.safe_area(content, **props, &block)
    def safearea(content = nil, **props, &block) = _pending_app.safearea(content, **props, &block)
    def segment(value = nil, **props) = _pending_app.segment(value, **props)
    def segmented_button(segments = nil, **props, &block) = _pending_app.segmented_button(segments, **props, &block)
    def segmentedbutton(segments = nil, **props, &block) = _pending_app.segmentedbutton(segments, **props, &block)
    def stepper(steps = nil, **props, &block) = _pending_app.stepper(steps, **props, &block)
    def stepper_step(**props, &block) = _pending_app.stepper_step(**props, &block)
    def stepperstep(**props, &block) = _pending_app.stepperstep(**props, &block)
    def selection_area(content = nil, **props, &block) = _pending_app.selection_area(content, **props, &block)
    def selectionarea(content = nil, **props, &block) = _pending_app.selectionarea(content, **props, &block)
    def search_bar(children = nil, **props, &block) = _pending_app.search_bar(children, **props, &block)
    def searchbar(children = nil, **props, &block) = _pending_app.searchbar(children, **props, &block)
    def semantics(content = nil, **props, &block) = _pending_app.semantics(content, **props, &block)
    def time_picker(**props) = _pending_app.time_picker(**props)
    def timepicker(**props) = _pending_app.timepicker(**props)
    def badge(label = nil, **props) = _pending_app.badge(label, **props)
    def chip(label = nil, **props) = _pending_app.chip(label, **props)
    def circle_avatar(content = nil, **props, &block) = _pending_app.circle_avatar(content, **props, &block)
    def circleavatar(content = nil, **props, &block) = _pending_app.circleavatar(content, **props, &block)
    def banner(content = nil, **props, &block) = _pending_app.banner(content, **props, &block)
    def bottom_app_bar(content = nil, **props, &block) = _pending_app.bottom_app_bar(content, **props, &block)
    def bottomappbar(content = nil, **props, &block) = _pending_app.bottomappbar(content, **props, &block)
    def text(value = nil, **props) = _pending_app.text(value, **props)
    def button(content = nil, **props, &block) = _pending_app.button(content, **props, &block)
    def elevated_button(content = nil, **props, &block) = _pending_app.elevated_button(content, **props, &block)
    def text_field(value = nil, **props) = _pending_app.text_field(value, **props)
    def textfield(value = nil, **props) = _pending_app.textfield(value, **props)
    def icon(icon = nil, **props) = _pending_app.icon(icon, **props)
    def image(src = nil, **props) = _pending_app.image(src, **props)
    def icon_button(icon = nil, **props) = _pending_app.icon_button(icon, **props)
    def iconbutton(icon = nil, **props) = _pending_app.iconbutton(icon, **props)
    def interactive_viewer(content = nil, **props, &block) = _pending_app.interactive_viewer(content, **props, &block)
    def interactiveviewer(content = nil, **props, &block) = _pending_app.interactiveviewer(content, **props, &block)
    def popup_menu_button(items = nil, **props, &block) = _pending_app.popup_menu_button(items, **props, &block)
    def popupmenubutton(items = nil, **props, &block) = _pending_app.popupmenubutton(items, **props, &block)
    def popup_menu_item(content = nil, **props, &block) = _pending_app.popup_menu_item(content, **props, &block)
    def popupmenuitem(content = nil, **props, &block) = _pending_app.popupmenuitem(content, **props, &block)
    def app_bar(**props, &block) = _pending_app.app_bar(**props, &block)
    def appbar(**props, &block) = _pending_app.appbar(**props, &block)
    def clipboard(**props) = _pending_app.clipboard(**props)
    def text_button(content = nil, **props, &block) = _pending_app.text_button(content, **props, &block)
    def textbutton(content = nil, **props, &block) = _pending_app.textbutton(content, **props, &block)
    def filled_button(content = nil, **props, &block) = _pending_app.filled_button(content, **props, &block)
    def filledbutton(content = nil, **props, &block) = _pending_app.filledbutton(content, **props, &block)
    def filled_icon_button(icon = nil, **props) = _pending_app.filled_icon_button(icon, **props)
    def fillediconbutton(icon = nil, **props) = _pending_app.fillediconbutton(icon, **props)
    def filled_tonal_button(content = nil, **props, &block) = _pending_app.filled_tonal_button(content, **props, &block)
    def filledtonalbutton(content = nil, **props, &block) = _pending_app.filledtonalbutton(content, **props, &block)
    def filled_tonal_icon_button(icon = nil, **props) = _pending_app.filled_tonal_icon_button(icon, **props)
    def filledtonaliconbutton(icon = nil, **props) = _pending_app.filledtonaliconbutton(icon, **props)
    def outlined_button(content = nil, **props, &block) = _pending_app.outlined_button(content, **props, &block)
    def outlinedbutton(content = nil, **props, &block) = _pending_app.outlinedbutton(content, **props, &block)
    def outlined_icon_button(icon = nil, **props) = _pending_app.outlined_icon_button(icon, **props)
    def outlinediconbutton(icon = nil, **props) = _pending_app.outlinediconbutton(icon, **props)
    def checkbox(**props) = _pending_app.checkbox(**props)
    def switch(**props) = _pending_app.switch(**props)
    def slider(**props) = _pending_app.slider(**props)
    def transparent_pointer(content = nil, **props, &block) = _pending_app.transparent_pointer(content, **props, &block)
    def transparentpointer(content = nil, **props, &block) = _pending_app.transparentpointer(content, **props, &block)
    def rotated_box(content = nil, **props, &block) = _pending_app.rotated_box(content, **props, &block)
    def rotatedbox(content = nil, **props, &block) = _pending_app.rotatedbox(content, **props, &block)
    def absorb_pointer(content = nil, **props, &block) = _pending_app.absorb_pointer(content, **props, &block)
    def absorbpointer(content = nil, **props, &block) = _pending_app.absorbpointer(content, **props, &block)
    def fractionally_sized_box(content = nil, **props, &block) = _pending_app.fractionally_sized_box(content, **props, &block)
    def fractionallysizedbox(content = nil, **props, &block) = _pending_app.fractionallysizedbox(content, **props, &block)
    def ignore_pointer(content = nil, **props, &block) = _pending_app.ignore_pointer(content, **props, &block)
    def ignorepointer(content = nil, **props, &block) = _pending_app.ignorepointer(content, **props, &block)
    def intrinsic_height(content = nil, **props, &block) = _pending_app.intrinsic_height(content, **props, &block)
    def intrinsicheight(content = nil, **props, &block) = _pending_app.intrinsicheight(content, **props, &block)
    def intrinsic_width(content = nil, **props, &block) = _pending_app.intrinsic_width(content, **props, &block)
    def intrinsicwidth(content = nil, **props, &block) = _pending_app.intrinsicwidth(content, **props, &block)
    def sliver_padding(slivers = nil, **props, &block) = _pending_app.sliver_padding(slivers, **props, &block)
    def sliverpadding(slivers = nil, **props, &block) = _pending_app.sliverpadding(slivers, **props, &block)
    def clip_oval(content = nil, **props, &block) = _pending_app.clip_oval(content, **props, &block)
    def clipoval(content = nil, **props, &block) = _pending_app.clipoval(content, **props, &block)
    def clip_rsuperellipse(content = nil, **props, &block) = _pending_app.clip_rsuperellipse(content, **props, &block)
    def cliprsuperellipse(content = nil, **props, &block) = _pending_app.cliprsuperellipse(content, **props, &block)
    def fade_transition(content = nil, **props, &block) = _pending_app.fade_transition(content, **props, &block)
    def fadetransition(content = nil, **props, &block) = _pending_app.fadetransition(content, **props, &block)
    def rotation_transition(content = nil, **props, &block) = _pending_app.rotation_transition(content, **props, &block)
    def rotationtransition(content = nil, **props, &block) = _pending_app.rotationtransition(content, **props, &block)
    def scale_transition(content = nil, **props, &block) = _pending_app.scale_transition(content, **props, &block)
    def scaletransition(content = nil, **props, &block) = _pending_app.scaletransition(content, **props, &block)
    def size_transition(content = nil, **props, &block) = _pending_app.size_transition(content, **props, &block)
    def sizetransition(content = nil, **props, &block) = _pending_app.sizetransition(content, **props, &block)
    def slide_transition(content = nil, **props, &block) = _pending_app.slide_transition(content, **props, &block)
    def slidetransition(content = nil, **props, &block) = _pending_app.slidetransition(content, **props, &block)
    def form(controls = nil, **props, &block) = _pending_app.form(controls, **props, &block)
    def nested_scroll_view(header_slivers = nil, **props, &block) = _pending_app.nested_scroll_view(header_slivers, **props, &block)
    def nestedscrollview(header_slivers = nil, **props, &block) = _pending_app.nestedscrollview(header_slivers, **props, &block)
    def fitted_box(content = nil, **props, &block) = _pending_app.fitted_box(content, **props, &block)
    def fittedbox(content = nil, **props, &block) = _pending_app.fittedbox(content, **props, &block)
    def screenshot(content = nil, **props, &block) = _pending_app.screenshot(content, **props, &block)
    def radio(**props) = _pending_app.radio(**props)
    def radio_group(content = nil, **props, &block) = _pending_app.radio_group(content, **props, &block)
    def radiogroup(content = nil, **props, &block) = _pending_app.radiogroup(content, **props, &block)
    def about_dialog(**props, &block) = _pending_app.about_dialog(**props, &block)
    def aboutdialog(**props, &block) = _pending_app.aboutdialog(**props, &block)
    def alert_dialog(**props, &block) = _pending_app.alert_dialog(**props, &block)
    def alertdialog(**props, &block) = _pending_app.alertdialog(**props, &block)
    def snack_bar(content = nil, **props, &block) = _pending_app.snack_bar(content, **props, &block)
    def snackbar(content = nil, **props, &block) = _pending_app.snackbar(content, **props, &block)
    def snack_bar_action(label = nil, **props) = _pending_app.snack_bar_action(label, **props)
    def snackbaraction(label = nil, **props) = _pending_app.snackbaraction(label, **props)
    def bottom_sheet(content = nil, **props, &block) = _pending_app.bottom_sheet(content, **props, &block)
    def bottomsheet(content = nil, **props, &block) = _pending_app.bottomsheet(content, **props, &block)
    def action_sheet(**props, &block) = _pending_app.action_sheet(**props, &block)
    def actionsheet(**props, &block) = _pending_app.actionsheet(**props, &block)
    def action_sheet_action(content = nil, **props, &block) = _pending_app.action_sheet_action(content, **props, &block)
    def actionsheetaction(content = nil, **props, &block) = _pending_app.actionsheetaction(content, **props, &block)
    def markdown(value = nil, **props) = _pending_app.markdown(value, **props)
    def floating_action_button(content = nil, **props, &block) = _pending_app.floating_action_button(content, **props, &block)
    def floatingactionbutton(content = nil, **props, &block) = _pending_app.floatingactionbutton(content, **props, &block)
    def tabs(content = nil, **props, &block) = _pending_app.tabs(content, **props, &block)
    def tab(label = nil, **props, &block) = _pending_app.tab(label, **props, &block)
    def tab_bar(tabs = nil, **props, &block) = _pending_app.tab_bar(tabs, **props, &block)
    def tabbar(tabs = nil, **props, &block) = _pending_app.tabbar(tabs, **props, &block)
    def tab_bar_view(children = nil, **props, &block) = _pending_app.tab_bar_view(children, **props, &block)
    def tabbarview(children = nil, **props, &block) = _pending_app.tabbarview(children, **props, &block)
    def navigation_bar(**props, &block) = _pending_app.navigation_bar(**props, &block)
    def navigationbar(**props, &block) = _pending_app.navigationbar(**props, &block)
    def navigation_bar_destination(**props, &block) = _pending_app.navigation_bar_destination(**props, &block)
    def navigationbardestination(**props, &block) = _pending_app.navigationbardestination(**props, &block)
    def navigation_rail(**props, &block) = _pending_app.navigation_rail(**props, &block)
    def navigationrail(**props, &block) = _pending_app.navigationrail(**props, &block)
    def navigation_rail_destination(**props, &block) = _pending_app.navigation_rail_destination(**props, &block)
    def navigationraildestination(**props, &block) = _pending_app.navigationraildestination(**props, &block)
    def navigation_drawer(children = nil, **props, &block) = _pending_app.navigation_drawer(children, **props, &block)
    def navigationdrawer(children = nil, **props, &block) = _pending_app.navigationdrawer(children, **props, &block)
    def navigation_drawer_destination(**props) = _pending_app.navigation_drawer_destination(**props)
    def navigationdrawerdestination(**props) = _pending_app.navigationdrawerdestination(**props)
    def bar_chart(**props) = _pending_app.bar_chart(**props)
    def barchart(**props) = _pending_app.barchart(**props)
    def bar_chart_group(**props) = _pending_app.bar_chart_group(**props)
    def barchartgroup(**props) = _pending_app.barchartgroup(**props)
    def bar_chart_rod(**props) = _pending_app.bar_chart_rod(**props)
    def barchartrod(**props) = _pending_app.barchartrod(**props)
    def bar_chart_rod_stack_item(**props) = _pending_app.bar_chart_rod_stack_item(**props)
    def barchartrodstackitem(**props) = _pending_app.barchartrodstackitem(**props)
    def line_chart(**props) = _pending_app.line_chart(**props)
    def linechart(**props) = _pending_app.linechart(**props)
    def line_chart_data(**props) = _pending_app.line_chart_data(**props)
    def linechartdata(**props) = _pending_app.linechartdata(**props)
    def line_chart_data_point(**props) = _pending_app.line_chart_data_point(**props)
    def linechartdatapoint(**props) = _pending_app.linechartdatapoint(**props)
    def pie_chart(**props) = _pending_app.pie_chart(**props)
    def piechart(**props) = _pending_app.piechart(**props)
    def pie_chart_section(**props) = _pending_app.pie_chart_section(**props)
    def piechartsection(**props) = _pending_app.piechartsection(**props)
    def candlestick_chart(**props) = _pending_app.candlestick_chart(**props)
    def candlestickchart(**props) = _pending_app.candlestickchart(**props)
    def candlestick_chart_spot(**props) = _pending_app.candlestick_chart_spot(**props)
    def candlestickchartspot(**props) = _pending_app.candlestickchartspot(**props)
    def radar_chart(**props) = _pending_app.radar_chart(**props)
    def radarchart(**props) = _pending_app.radarchart(**props)
    def radar_chart_title(**props) = _pending_app.radar_chart_title(**props)
    def radarcharttitle(**props) = _pending_app.radarcharttitle(**props)
    def radar_data_set(**props) = _pending_app.radar_data_set(**props)
    def radardataset(**props) = _pending_app.radardataset(**props)
    def radar_data_set_entry(**props) = _pending_app.radar_data_set_entry(**props)
    def radardatasetentry(**props) = _pending_app.radardatasetentry(**props)
    def scatter_chart(**props) = _pending_app.scatter_chart(**props)
    def scatterchart(**props) = _pending_app.scatterchart(**props)
    def scatter_chart_spot(**props) = _pending_app.scatter_chart_spot(**props)
    def scatterchartspot(**props) = _pending_app.scatterchartspot(**props)
    def chart_axis(**props) = _pending_app.chart_axis(**props)
    def chartaxis(**props) = _pending_app.chartaxis(**props)
    def chart_axis_label(**props) = _pending_app.chart_axis_label(**props)
    def chartaxislabel(**props) = _pending_app.chartaxislabel(**props)
    def web_view(**props) = _pending_app.web_view(**props)
    def webview(**props) = _pending_app.webview(**props)
    def video(**props) = _pending_app.video(**props)
    def block_picker(**props) = _pending_app.block_picker(**props)
    def blockpicker(**props) = _pending_app.blockpicker(**props)
    def color_picker(**props) = _pending_app.color_picker(**props)
    def colorpicker(**props) = _pending_app.colorpicker(**props)
    def hue_ring_picker(**props) = _pending_app.hue_ring_picker(**props)
    def hueringpicker(**props) = _pending_app.hueringpicker(**props)
    def material_picker(**props) = _pending_app.material_picker(**props)
    def materialpicker(**props) = _pending_app.materialpicker(**props)
    def multiple_choice_block_picker(**props) = _pending_app.multiple_choice_block_picker(**props)
    def multiplechoiceblockpicker(**props) = _pending_app.multiplechoiceblockpicker(**props)
    def slide_picker(**props) = _pending_app.slide_picker(**props)
    def slidepicker(**props) = _pending_app.slidepicker(**props)
    def banner_ad(**props) = _pending_app.banner_ad(**props)
    def bannerad(**props) = _pending_app.bannerad(**props)
    def interstitial_ad(**props) = _pending_app.interstitial_ad(**props)
    def interstitialad(**props) = _pending_app.interstitialad(**props)
    def native_ad(**props) = _pending_app.native_ad(**props)
    def nativead(**props) = _pending_app.nativead(**props)
    def code_editor(value = nil, **props) = _pending_app.code_editor(value, **props)
    def codeeditor(value = nil, **props) = _pending_app.codeeditor(value, **props)
    def lottie(src = nil, **props) = _pending_app.lottie(src, **props)
    def rive(src = nil, **props) = _pending_app.rive(src, **props)
    def fab(content = nil, **props, &block) = _pending_app.fab(content, **props, &block)
    def cupertino_button(content = nil, **props, &block) = _pending_app.cupertino_button(content, **props, &block)
    def cupertinobutton(content = nil, **props, &block) = _pending_app.cupertinobutton(content, **props, &block)
    def cupertino_filled_button(content = nil, **props, &block) = _pending_app.cupertino_filled_button(content, **props, &block)
    def cupertinofilledbutton(content = nil, **props, &block) = _pending_app.cupertinofilledbutton(content, **props, &block)
    def cupertino_tinted_button(content = nil, **props, &block) = _pending_app.cupertino_tinted_button(content, **props, &block)
    def cupertinotintedbutton(content = nil, **props, &block) = _pending_app.cupertinotintedbutton(content, **props, &block)
    def cupertino_checkbox(**props) = _pending_app.cupertino_checkbox(**props)
    def cupertinocheckbox(**props) = _pending_app.cupertinocheckbox(**props)
    def cupertino_text_field(value = nil, **props) = _pending_app.cupertino_text_field(value, **props)
    def cupertinotextfield(value = nil, **props) = _pending_app.cupertinotextfield(value, **props)
    def cupertino_timer_picker(**props) = _pending_app.cupertino_timer_picker(**props)
    def cupertinotimerpicker(**props) = _pending_app.cupertinotimerpicker(**props)
    def cupertino_switch(**props) = _pending_app.cupertino_switch(**props)
    def cupertinoswitch(**props) = _pending_app.cupertinoswitch(**props)
    def cupertino_slider(**props) = _pending_app.cupertino_slider(**props)
    def cupertinoslider(**props) = _pending_app.cupertinoslider(**props)
    def cupertino_radio(**props) = _pending_app.cupertino_radio(**props)
    def cupertinoradio(**props) = _pending_app.cupertinoradio(**props)
    def cupertino_alert_dialog(**props, &block) = _pending_app.cupertino_alert_dialog(**props, &block)
    def cupertinoalertdialog(**props, &block) = _pending_app.cupertinoalertdialog(**props, &block)
    def cupertino_action_sheet(**props, &block) = _pending_app.cupertino_action_sheet(**props, &block)
    def cupertinoactionsheet(**props, &block) = _pending_app.cupertinoactionsheet(**props, &block)
    def cupertino_action_sheet_action(**props, &block) = _pending_app.cupertino_action_sheet_action(**props, &block)
    def cupertinoactionsheetaction(**props, &block) = _pending_app.cupertinoactionsheetaction(**props, &block)
    def cupertino_activity_indicator(**props) = _pending_app.cupertino_activity_indicator(**props)
    def cupertinoactivityindicator(**props) = _pending_app.cupertinoactivityindicator(**props)
    def cupertino_app_bar(**props) = _pending_app.cupertino_app_bar(**props)
    def cupertinoappbar(**props) = _pending_app.cupertinoappbar(**props)
    def cupertino_bottom_sheet(content = nil, **props, &block) = _pending_app.cupertino_bottom_sheet(content, **props, &block)
    def cupertinobottomsheet(content = nil, **props, &block) = _pending_app.cupertinobottomsheet(content, **props, &block)
    def cupertino_date_picker(**props) = _pending_app.cupertino_date_picker(**props)
    def cupertinodatepicker(**props) = _pending_app.cupertinodatepicker(**props)
    def cupertino_dialog_action(**props, &block) = _pending_app.cupertino_dialog_action(**props, &block)
    def cupertinodialogaction(**props, &block) = _pending_app.cupertinodialogaction(**props, &block)
    def cupertino_context_menu(**props, &block) = _pending_app.cupertino_context_menu(**props, &block)
    def cupertinocontextmenu(**props, &block) = _pending_app.cupertinocontextmenu(**props, &block)
    def cupertino_context_menu_action(**props, &block) = _pending_app.cupertino_context_menu_action(**props, &block)
    def cupertinocontextmenuaction(**props, &block) = _pending_app.cupertinocontextmenuaction(**props, &block)
    def cupertino_list_tile(**props) = _pending_app.cupertino_list_tile(**props)
    def cupertinolisttile(**props) = _pending_app.cupertinolisttile(**props)
    def cupertino_navigation_bar(**props, &block) = _pending_app.cupertino_navigation_bar(**props, &block)
    def cupertinonavigationbar(**props, &block) = _pending_app.cupertinonavigationbar(**props, &block)
    def cupertino_picker(children = nil, **props, &block) = _pending_app.cupertino_picker(children, **props, &block)
    def cupertinopicker(children = nil, **props, &block) = _pending_app.cupertinopicker(children, **props, &block)
    def cupertino_segmented_button(children = nil, **props, &block) = _pending_app.cupertino_segmented_button(children, **props, &block)
    def cupertinosegmentedbutton(children = nil, **props, &block) = _pending_app.cupertinosegmentedbutton(children, **props, &block)
    def cupertino_sliding_segmented_button(children = nil, **props, &block) = _pending_app.cupertino_sliding_segmented_button(children, **props, &block)
    def cupertinoslidingsegmentedbutton(children = nil, **props, &block) = _pending_app.cupertinoslidingsegmentedbutton(children, **props, &block)
    def duration(**parts) = duration_in_milliseconds(parts)

    class App
      include UI::ControlMethods

      # Where a slot block's controls are attached (see block_slot_children).
      class SlotChildren
        attr_reader :children

        def initialize
          @children = []
        end
      end

      attr_reader :page_props, :host, :port

      def initialize(host:, port:)
        @host = host
        @port = port
        @roots = []
        @services = []
        @stack = []
        @page_props = { "route" => "/" }
        @seq = 0
      end

      def set_endpoint!(host:, port:)
        @host = host
        @port = port
      end

      def page(**props, &block)
        Ruflet::UI::PropControls.reclaim(props)
        @page_props.merge!(normalize_props(props))
        UI::BuildScope.within(self) { instance_eval(&block) } if block
        self
      end

      def widget(type, **props, &block)
        control(type.to_s, **props, &block)
      end

      def control(type, **props, &block)
        mapped_props = props.dup
        prop_children = extract_children_prop(mapped_props)

        id = mapped_props.delete(:id)&.to_s || next_id(type)
        c = Ruflet::UI::ControlFactory.build(type.to_s, id: id, **normalize_props(mapped_props))
        Ruflet::UI::PropControls.reclaim(props)
        # An engine service built as a control (control(:audio_recorder),
        # interstitial_ad(...)) runs as a page service, not in the layout.
        if Ruflet::UI::ServiceTypes.service_wire_type?(c.wire_type)
          @services << c unless @services.include?(c)
        else
          attach(c)
        end

        if block
          @stack.push(c)
          begin
            UI::BuildScope.within(self) { instance_eval(&block) }
          ensure
            @stack.pop
            Ruflet::UI::PropControls.release(c.children)
          end
        end

        if prop_children
          Array(prop_children).each do |child|
            if child.is_a?(Ruflet::Control)
              c.children << child
            else
              UI::BlockSlots.dropped_child(c.wire_type, child)
            end
          end
        end

        c
      end

      def service(type, **props, &block)
        mapped_props = props.dup
        id = mapped_props.delete(:id)&.to_s || next_id(type)
        svc = Ruflet::UI::ControlFactory.build(type.to_s, id: id, **normalize_props(mapped_props))
        Ruflet::UI::PropControls.reclaim(props)
        @services << svc unless @services.include?(svc)
        svc
      end

      def duration(**parts)
        DSL.duration(**parts)
      end

      def run
        app_roots = @roots
        app_services = @services
        page_props = @page_props.dup

        Ruflet::Server.new(host: host, port: port) do |runtime_page|
          runtime_page.set_view_props(page_props)
          runtime_page.add_service(*app_services) if app_services.any?
          app_roots.each { |control| runtime_page.add(control) }
        end.start
      end

      private

      # A slot block (`card { ... }`, see UI::BlockSlotMethods) runs on the
      # app, as a column's block does, so it reaches the app's methods and
      # instance variables, and services built in it go to the app's. Its
      # controls are collected where a parent control's children would be.
      def block_slot_children(block)
        slot = SlotChildren.new
        @stack.push(slot)
        begin
          result = UI::BuildScope.within(self) { instance_eval(&block) }
        ensure
          @stack.pop
        end
        children = Ruflet::UI::PropControls.release(slot.children)
        if result.is_a?(Ruflet::Control) && !children.any? { |child| child.equal?(result) }
          children << result
        end
        children
      end

      # A slot block that raises is dropped (see
      # UI::BlockSlotMethods#run_new_slot_block): the control it was building
      # (list_view and the other builders with a controls list attach it
      # before running the block), the ids it used and the services it built
      # are taken back, so the call builds what it builds without a block.
      # Its other controls went to that control or a slot list, not here.
      def block_slot_state
        target = @stack.empty? ? @roots : @stack.last.children
        [@seq, @services.length, target, target.length]
      end

      # One pop at a time: the embedded VM's Array#pop takes no count.
      def restore_block_slot_state(state)
        seq, services, target, length = state
        @seq = seq
        @services.pop while @services.length > services
        target.pop while target.length > length
      end

      def build_widget(type, **props, &block) = control(type.to_s, **props, &block)
      def build_service(type, **props, &block) = service(type.to_s, **props, &block)

      # Every helper attaches the control it builds, so a control created as
      # an argument (`list_tile(title: text("T"))`, `page(appbar: app_bar(...))`)
      # is attached before the control or page that consumes it.
      # PropControls.reclaim takes it back from this list.
      def attach(control)
        target = @stack.empty? ? @roots : @stack.last.children
        Ruflet::UI::PropControls.attach(target, control)
      end

      def normalize_props(hash)
        hash.transform_keys(&:to_s).transform_values { |v| v.is_a?(Symbol) ? v.to_s : v }
      end

      def extract_children_prop(props)
        props.delete(:children) ||
          props.delete("children") ||
          props.delete(:controls) ||
          props.delete("controls")
      end

      def next_id(type)
        @seq += 1
        "#{type}_#{@seq}"
      end

      def duration_in_milliseconds(parts)
        DSL.send(:duration_in_milliseconds, parts)
      end

    end

    def duration_in_milliseconds(parts)
      return 0 if parts.nil? || parts.empty?

      DURATION_FACTORS_MS.reduce(0.0) do |sum, (key, factor)|
        sum + read_duration_part(parts, key) * factor
      end.round
    end

    def read_duration_part(parts, key)
      raw = parts[key] || parts[key.to_s]
      return 0.0 if raw.nil?
      return raw.to_f if raw.is_a?(Numeric)
      return raw.to_f if raw.is_a?(String) && raw.match?(/\A-?\d+(\.\d+)?\z/)

      0.0
    end
  end
end
