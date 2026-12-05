# frozen_string_literal: true

require_relative "test_helper"

# A native client keeps its control tree across a reconnect, and its View
# holds the page's _overlay and _dialogs containers it looked up once. The
# Rails endpoint must hand it containers it merges into those instances: in
# the register reply, under the same wire ids, never as replace ops.
class RufletRailsLocalServerReconnectTest < Minitest::Test
  CONTAINER_KEYS = %w[_overlay _services _dialogs].freeze

  class Socket
    attr_reader :sent

    def initialize(key)
      @key = key
      @sent = []
    end

    def session_key = @key
    def closed? = false
    def close; end
    def send_binary(bytes) = @sent << Ruflet::WireCodec.unpack(bytes)
  end

  def setup
    @registry = Ruflet::Rails::SessionRegistry.new
    @server = Ruflet::Rails::Protocol::LocalServer.new(session_registry: @registry) do |page|
      rows = page.route == "/" ? 1 : 6
      page.add(Ruflet.column(controls: Array.new(rows) { |i| Ruflet.text("row #{i}") }))
    end
  end

  def register(ws, route)
    @server.send(:on_register_client, ws, { "session_id" => "native-session", "page" => { "route" => route } })
  end

  def container_ids(ws)
    reply = ws.sent.first[1]
    reply.fetch("page_patch").slice(*CONTAINER_KEYS).transform_values { |container| container["_i"] }
  end

  def replaced_keys(ws)
    ws.sent.drop(1).flat_map { |_action, payload| payload["patch"][1..].map { |op| op[2] } } & CONTAINER_KEYS
  end

  # Native clients send no session id they can resume (the engine's
  # non-web session store returns null), so every reconnect is a fresh Page,
  # here on a route that registers more controls first.
  def test_a_fresh_page_after_the_old_socket_closed_names_the_same_containers
    first = Socket.new("socket-1")
    register(first, "/")
    @server.send(:remove_session, first)
    assert_nil @registry["native-session"]

    second = Socket.new("socket-2")
    register(second, "/settings")

    expected = { "_overlay" => 3, "_services" => 4, "_dialogs" => 5 }
    assert_equal expected, container_ids(first)
    assert_equal expected, container_ids(second)
    assert_empty replaced_keys(first)
    assert_empty replaced_keys(second)
  end

  # The register reply mounts the containers, so page.snack_bar= patches
  # container 5 at once, adding the snack bar to the client's list. A prop
  # set on the snack bar after that, before the block's first view patch,
  # must still reach the client, as it did inside that view patch before:
  # it goes out as a patch to the snack bar.
  def test_a_snack_bar_opened_after_snack_bar_assignment_in_the_app_block_reaches_the_client
    server = Ruflet::Rails::Protocol::LocalServer.new(session_registry: @registry) do |page|
      snack_bar = Ruflet.snack_bar(Ruflet.text("Welcome back"))
      page.snack_bar = snack_bar
      snack_bar.props["open"] = true
      page.add(Ruflet.text("body"))
    end
    ws = Socket.new("socket-1")
    server.send(:on_register_client, ws, { "session_id" => "native-session", "page" => { "route" => "/" } })

    patches = ws.sent.drop(1).map { |_action, payload| payload }
    add_op = patches.first["patch"][1]
    assert_equal [1, 1, 0, "SnackBar"], [*add_op[0, 3], add_op[3]["_c"]]
    snack_bar_id = add_op[3]["_i"]
    assert_equal [5, 1, snack_bar_id], patches.map { |payload| payload["id"] }
    assert_equal [[0], [0, 0, "open", true]], patches.last["patch"]
  end

  # page.services << control sends nothing; before the containers moved
  # into the register reply, the block's first view patch carried the
  # service inside _services. It must still reach the client.
  def test_a_service_added_in_the_app_block_reaches_the_client
    server = Ruflet::Rails::Protocol::LocalServer.new(session_registry: @registry) do |page|
      page.services << Ruflet::UI::ControlFactory.build("clipboard")
      page.add(Ruflet.text("body"))
    end
    ws = Socket.new("socket-1")
    server.send(:on_register_client, ws, { "session_id" => "native-session", "page" => { "route" => "/" } })

    patches = ws.sent.drop(1).map { |_action, payload| payload }
    assert_equal [1, 4], patches.map { |payload| payload["id"] }
    op = patches.last["patch"][1]
    assert_equal "_services", op[2]
    assert_equal ["Clipboard"], op[3].map { |control| control["_c"] }
  end

  def test_a_dialog_shown_after_a_fresh_reconnect_patches_the_same_container
    first = Socket.new("socket-1")
    register(first, "/")
    @server.send(:remove_session, first)
    second = Socket.new("socket-2")
    register(second, "/settings")
    second.sent.clear

    @registry["native-session"].page.show_dialog(Ruflet.alert_dialog(title: Ruflet.text("After reconnect")))

    assert_equal [5], second.sent.map { |_action, payload| payload["id"] }
  end
end
