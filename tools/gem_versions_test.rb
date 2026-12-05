# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"

# The five Ruflet gems ship together with one version (release.md,
# CHANGELOG.md). Check that every version.rb says the same version, that the
# built gemspecs carry it, and that the inter-gem dependencies and the
# packages' Gemfile.lock path entries require exactly that release.
class GemVersionsTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  VERSION_FILES = {
    "ruflet" => "packages/ruflet/lib/ruflet/version.rb",
    "ruflet_core" => "packages/ruflet_core/lib/ruflet/version.rb",
    "ruflet_server" => "packages/ruflet_server/lib/ruflet/version.rb",
    "ruflet_rails" => "packages/ruflet_rails/lib/ruflet/version.rb",
    "ruflet_record" => "packages/ruflet_record/lib/ruflet_record/version.rb"
  }.freeze

  # Every version.rb guards its constant with `unless const_defined?`, so one
  # process loading several gemspecs would keep the first VERSION. Load each
  # gemspec in its own process.
  LOAD_SPEC = <<~RUBY
    require "rubygems"
    require "json"
    spec = Gem::Specification.load(ARGV[0]) or abort("cannot load \#{ARGV[0]}")
    deps = spec.runtime_dependencies.to_h { |d| [d.name, d.requirement.to_s] }
    puts JSON.generate("name" => spec.name, "version" => spec.version.to_s, "deps" => deps)
  RUBY

  def version_in(path)
    File.read(File.join(ROOT, path))[/VERSION\s*=\s*"([^"]+)"/, 1] || flunk("no VERSION in #{path}")
  end

  def versions
    @versions ||= VERSION_FILES.transform_values { |path| version_in(path) }
  end

  def release
    versions.fetch("ruflet")
  end

  def spec(name)
    dir = File.join(ROOT, "packages", name)
    out, err, status = Open3.capture3(RbConfig.ruby, "-e", LOAD_SPEC, "#{name}.gemspec", chdir: dir)
    assert status.success?, "loading #{name}.gemspec failed: #{err}"
    JSON.parse(out)
  end

  def test_every_version_file_names_the_same_version
    assert_equal [release], versions.values.uniq, "version.rb files disagree: #{versions.inspect}"
  end

  def test_each_gemspec_builds_its_package_version
    VERSION_FILES.each_key do |name|
      loaded = spec(name)
      assert_equal name, loaded["name"]
      assert_equal versions.fetch(name), loaded["version"], "#{name}.gemspec version"
    end
  end

  def test_ruflet_server_pins_ruflet_core_to_its_own_version
    assert_equal "= #{versions.fetch('ruflet_server')}", spec("ruflet_server").dig("deps", "ruflet_core")
  end

  def test_ruflet_rails_requires_this_release_of_the_other_gems
    deps = spec("ruflet_rails")["deps"]
    %w[ruflet ruflet_core ruflet_server].each do |name|
      assert_equal ">= #{versions.fetch('ruflet_rails')}", deps[name], "ruflet_rails dependency on #{name}"
    end
  end

  def test_package_lockfiles_record_the_path_gems_at_this_release
    {
      "packages/ruflet_rails/Gemfile.lock" => %w[ruflet ruflet_core ruflet_server ruflet_rails],
      "packages/ruflet_record/Gemfile.lock" => %w[ruflet_record]
    }.each do |lockfile, names|
      text = File.read(File.join(ROOT, lockfile))
      names.each do |name|
        assert_includes text, "\n    #{name} (#{versions.fetch(name)})\n", "#{lockfile}: #{name}"
      end
    end
  end
end
