# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "open3"
require "rbconfig"

# A controller's `helper_method`s are part of what an erb_to_native screen
# reaches for, as a Rails view does. Rails defines each one in the helpers
# module as `controller.send(name, ...)`, and TemplateSource renders with no
# controller on the view, so every such call raised
# "undefined method '...' for nil" (#152). The harness
# (support/template_source_helper_methods_app.rb) boots a real Rails app with
# the Railtie loaded, in its own process.
class RufletRailsTemplateSourceHelperMethodsTest < Minitest::Test
  HARNESS = File.expand_path("support/template_source_helper_methods_app.rb", __dir__)
  LIB = File.expand_path("../lib", __dir__)
  MARKER = "RUFLET_HELPER_METHODS_RESULT "

  def setup
    @result = self.class.result
    skip(@result["skip"]) if @result["skip"]
    flunk("template_source_helper_methods_app.rb: #{@result["error"]}") if @result["error"]
  end

  def test_helper_methods_reach_the_screens_controller_with_arguments_keywords_and_blocks
    assert_equal "<column><text>home Lin</text><text>Hello Ada?</text><text>[x]</text><text>Shop</text>" \
                 "<text>true</text><text>badge Lin</text> </column>",
                 @result["home"]
  end

  def test_a_helper_method_reads_the_controller_that_ran_the_action
    assert_equal "<text>visits 1</text>", @result["visit_1"]
    assert_equal "<text>visits 2</text>", @result["visit_2"]
  end

  def test_each_session_reaches_its_own_controller
    assert_equal "<text>visits 1</text>", @result["second_session_visit"]
  end

  def test_a_helper_method_inherited_from_the_parent_controller_works
    assert_equal "<text>plain Shop</text>", @result["plain"]
  end

  # Not a request: the view keeps no controller.
  def test_the_view_still_has_no_controller
    assert_equal "<text>controller nil</text>", @result["context"]
  end

  # Each screen reaches the controller that ran its own action, also when two
  # controllers take turns in one session.
  def test_two_controllers_in_one_session_each_reach_their_own
    assert_equal "<text>who native native-state</text>", @result["who_native"]
    assert_equal "<text>who plain plain-state</text>", @result["who_plain"]
    assert_equal "<text>who native native-state</text>", @result["who_native_again"]
  end

  # The helper methods Rails declares on ActionController::Base read the
  # request. They are not sent to the screen's controller, so each screen
  # renders, or fails, exactly as it did before #152, with forgery protection
  # on or off.
  FAILS_ON_NIL = {
    "form_with" => "protect_against_forgery?",
    "button_to" => "protect_against_forgery?",
    "csrf_meta_tags" => "protect_against_forgery?",
    "protect_against_forgery" => "protect_against_forgery?",
    "form_authenticity_token" => "form_authenticity_token",
    "notice" => "notice",
    "alert" => "alert",
    "cookies" => "cookies",
    "content_security_policy" => "content_security_policy?",
    "content_security_policy_nonce" => "content_security_policy_nonce"
  }.freeze

  RENDERS = {
    "form_with_no_token" => '<form action="/x" accept-charset="UTF-8" method="post">' \
                            '<input type="text" name="name" id="name" /></form>',
    "cache" => "<text>cached</text>",
    "dsl_form" => %(<form action="/signup" method="post"><text-field name='e'></text-field></form>)
  }.freeze

  %w[protected unprotected].each do |mode|
    define_method("test_rails_request_helpers_are_unchanged_with_forgery_protection_#{mode}") do
      screens = @result["framework_#{mode}"]
      assert_equal (FAILS_ON_NIL.keys + RENDERS.keys).sort, screens.keys.sort
      FAILS_ON_NIL.each do |screen, helper|
        assert_match(/Screen failed.*undefined method (?:&#39;|`)#{Regexp.escape(helper)}(?:&#39;|') for nil/,
                     screens[screen], "#{screen} (#{mode})")
      end
      RENDERS.each { |screen, markup| assert_equal markup, screens[screen], "#{screen} (#{mode})" }
    end
  end

  def self.result
    @result ||= begin
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", LIB, HARNESS)
      line = stdout.lines.reverse.find { |entry| entry.start_with?(MARKER) }
      if line
        JSON.parse(line.delete_prefix(MARKER))
      else
        { "error" => "printed no result (exit #{status.exitstatus})\n#{stdout}\n#{stderr}" }
      end
    end
  end
end
