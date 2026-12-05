# frozen_string_literal: true

# Boots a minimal Rails app in this process (the ruflet_rails Railtie loaded,
# as Bundler.require loads it in a host app) whose controllers declare
# `helper_method`s, renders erb_to_native screens through
# Ruflet::Rails::HtmlDsl::TemplateSource and prints what came back as one
# JSON line.
#
# template_source_helper_methods_test.rb runs it in its own process: a booted
# Rails app must not share a process with the other test files, some of which
# stub ::Rails.
#
#   ruby -Ilib test/support/template_source_helper_methods_app.rb

require "json"
require "tmpdir"
require "fileutils"
require "logger"

RESULT_MARKER = "RUFLET_HELPER_METHODS_RESULT "

def report(result)
  $stdout.puts(RESULT_MARKER + JSON.generate(result))
  $stdout.flush
  # exit! skips at_exit, so remove the app directory here.
  FileUtils.rm_rf(APP_ROOT) if defined?(APP_ROOT)
  exit!(0)
end

Thread.new do
  sleep 60
  report("error" => "scenario did not finish within 60s")
end

begin
  require "rails"
  require "action_controller/railtie"
rescue LoadError => e
  report("skip" => "Rails is not available: #{e.message}")
end

APP_ROOT = Dir.mktmpdir("ruflet-helper-methods")
at_exit { FileUtils.rm_rf(APP_ROOT) }

def write(relative, body)
  path = File.join(APP_ROOT, relative)
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, body)
end

write("config/routes.rb", "Rails.application.routes.draw { }\n")
write("app/controllers/application_controller.rb", <<~RUBY)
  class ApplicationController < ActionController::Base
    # Declared on the parent: every screen controller inherits it.
    helper_method :app_name, :owner

    private

    def app_name = "Shop"

    # Reads the state of whichever controller it is called on.
    def owner = "\#{controller_name} \#{@owner}"
  end
RUBY
write("app/controllers/native_controller.rb", <<~RUBY)
  class NativeController < ApplicationController
    helper_method :current_name, :greeting, :wrapped, :visits, :signed_in?

    def home
      @title = "home"
    end

    def context; end

    def who
      @owner = "native-state"
    end

    def visit
      session[:visits] = session[:visits].to_i + 1
    end

    private

    # Memoized on the controller, as a current_user helper is.
    def current_name
      @current_name ||= "Lin"
    end

    def greeting(name, punctuation: "!")
      "Hello \#{name}\#{punctuation}"
    end

    def wrapped
      "[\#{yield}]"
    end

    def visits = session[:visits].to_i

    def signed_in? = true
  end
RUBY
write("app/views/native/home.html.erb", <<~ERB)
  <column><text><%= @title %> <%= current_name %></text><text><%= greeting("Ada", punctuation: "?") %></text><text><%= wrapped { "x" } %></text><text><%= app_name %></text><text><%= signed_in? %></text><%= render "badge" %></column>
ERB
write("app/views/native/_badge.html.erb", "<text>badge <%= current_name %></text>\n")
# The view still has no controller: helpers bound to a request (such as
# protect_against_forgery? and the authenticity token in a form) behave as
# they did before helper methods reached the controller.
write("app/views/native/context.html.erb", "<text>controller <%= controller.inspect %></text>\n")
write("app/views/native/visit.html.erb", "<text>visits <%= visits %></text>\n")
write("app/views/native/who.html.erb", "<text>who <%= owner %></text>\n")
# A controller with no helper_method of its own still gets the inherited one.
write("app/controllers/plain_controller.rb", <<~RUBY)
  class PlainController < ApplicationController
    def show; end

    def who
      @owner = "plain-state"
    end
  end
RUBY
write("app/views/plain/show.html.erb", "<text>plain <%= app_name %></text>\n")
write("app/views/plain/who.html.erb", "<text>who <%= owner %></text>\n")

# The helper methods Rails itself declares on ActionController::Base (CSRF,
# flash, cookies, CSP) need a request, which a screen does not have. They must
# behave exactly as before helper methods reached the controller: the screens
# that call one directly or through form_with/button_to/csrf_meta_tags fail as
# they did, and the rest render as they did.
FRAMEWORK_SCREENS = {
  "form_with" => "<%= form_with url: '/x' do |f| %><%= f.text_field :name %><% end %>",
  "form_with_no_token" => "<%= form_with url: '/x', authenticity_token: false do |f| %><%= f.text_field :name %><% end %>",
  "button_to" => "<%= button_to 'Go', '/x' %>",
  "csrf_meta_tags" => "<%= csrf_meta_tags %>",
  "form_authenticity_token" => "<text><%= form_authenticity_token %></text>",
  "protect_against_forgery" => "<text><%= protect_against_forgery?.inspect %></text>",
  "notice" => "<text><%= notice.inspect %></text>",
  "alert" => "<text><%= alert.inspect %></text>",
  "cookies" => "<text><%= cookies.inspect %></text>",
  "content_security_policy" => "<text><%= content_security_policy?.inspect %></text>",
  "content_security_policy_nonce" => "<text><%= content_security_policy_nonce.inspect %></text>",
  "cache" => "<% cache 'k' do %><text>cached</text><% end %>",
  "dsl_form" => "<%= form action: '/signup' do %><text-field name='e'></text-field><% end %>"
}.freeze
# Each action is named "use_<helper>", not after the helper: an action named
# `notice`, `alert` or `cookies` would be the Base method of that name, which
# some Rails versions then do not route as a screen ("No screen for ...").
write("app/controllers/forms_controller.rb",
      "class FormsController < ApplicationController\n" +
      FRAMEWORK_SCREENS.keys.map { |name| "  def use_#{name}; end\n" }.join + "end\n")
FRAMEWORK_SCREENS.each { |name, body| write("app/views/forms/use_#{name}.html.erb", body + "\n") }

class HelperMethodsApp < Rails::Application
  config.load_defaults "#{Rails::VERSION::MAJOR}.#{Rails::VERSION::MINOR}"
  config.root = APP_ROOT
  config.eager_load = false
  config.secret_key_base = "x" * 64
  config.logger = Logger.new(nil)
  config.active_support.deprecation = :silence
  config.hosts.clear
end

# Before initialize!, as Bundler.require loads it in a real app, so the
# Railtie's initializers (the view helpers among them) run.
require "ruflet_rails"
HelperMethodsApp.initialize!

source = Ruflet::Rails::HtmlDsl::TemplateSource.new
fetch = lambda do |url|
  source.fetch(url).body.to_s.gsub(/\s+/, " ").strip
end

result = { "rails" => Rails.version }
result["home"] = fetch.call("/native")
result["visit_1"] = fetch.call("/native/visit")
result["visit_2"] = fetch.call("/native/visit")
result["context"] = fetch.call("/native/context")
result["plain"] = fetch.call("/plain")
# Two controllers in one session: each screen's helper method reads the
# controller that ran that screen's action.
result["who_native"] = fetch.call("/native/who")
result["who_plain"] = fetch.call("/plain/who")
result["who_native_again"] = fetch.call("/native/who")
# With forgery protection on (the default) and off (the test-env default).
[true, false].each do |protect|
  ActionController::Base.allow_forgery_protection = protect
  forms = Ruflet::Rails::HtmlDsl::TemplateSource.new
  result["framework_#{protect ? "protected" : "unprotected"}"] =
    FRAMEWORK_SCREENS.keys.to_h { |name| [name, forms.fetch("/forms/use_#{name}").body.to_s.gsub(/\s+/, " ").strip] }
end
# A second session builds its own controller: its helper methods must reach
# that controller, not the first session's.
result["second_session_visit"] = Ruflet::Rails::HtmlDsl::TemplateSource.new.fetch("/native/visit").body.to_s.strip

report(result)
