# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "tmpdir"
require "fileutils"
require "open3"
require "rbconfig"
require_relative "run_ruby_tests"

# CI used to run only three packages' tests and tools/mruby_patches_test.rb.
# ruflet_rails, ruflet_record, ruby_runtime and the other tools tests never ran,
# and a change under tools/ started no workflow at all, so fixes merged with
# their tests unrun. This pins the contract:
# - every Ruby test file in the repository belongs to a suite in
#   tools/run_ruby_tests.rb;
# - .github/workflows/ruby-tests.yml runs every suite with --strict;
# - a change to any file in a suite's folder (its lib/, Gemfile, Gemfile.lock
#   and tests), or to anything under tools/, triggers it;
# - the engine it checks ruflet_core against is pinned to a commit;
# - .github/workflows/dependency-audit.yml audits every package, on a schedule
#   and on any change to what decides the locked versions, and fails when any
#   package has an advisory.
class RubyTestsWorkflowTest < Minitest::Test
  ROOT = RufletRubyTests::ROOT
  WORKFLOW = File.join(ROOT, ".github/workflows/ruby-tests.yml")
  AUDIT = File.join(ROOT, ".github/workflows/dependency-audit.yml")

  # Test files no suite runs, and why.
  NOT_RUN = {
    "tools/embedded_vm_harness/tests/*_test.rb" => "run inside a host mruby VM build (tools/embedded_vm_harness)"
  }.freeze

  def test_every_ruby_test_file_belongs_to_a_suite
    covered = RufletRubyTests::SUITES.flat_map do |suite|
      suite.files.map { |file| File.join(suite.dir, file).delete_prefix("./") }
    end
    test_files = Dir.glob(["packages/*/test/**/*_test.rb", "ruby_runtime/test/**/*_test.rb", "tools/**/*_test.rb"], base: ROOT)
    test_files.reject! { |file| NOT_RUN.keys.any? { |pattern| File.fnmatch?(pattern, file, File::FNM_PATHNAME) } }

    assert_empty test_files.sort - covered, "test files no suite in tools/run_ruby_tests.rb runs"
  end

  def test_the_workflow_runs_every_suite_strictly
    strict = invocations.select { |args| args.include?("--strict") }.flat_map { |args| args - ["--strict"] }
    loose = invocations.reject { |args| args.include?("--strict") }

    assert_empty loose, "every run of tools/run_ruby_tests.rb in ruby-tests.yml passes --strict"
    assert_equal RufletRubyTests::SUITES.map(&:name).sort, strict.sort,
                 "ruby-tests.yml runs each suite exactly once"
  end

  def test_a_change_to_any_suite_or_to_tools_triggers_the_workflow
    watched = RufletRubyTests::SUITES.flat_map do |suite|
      suite.files.map { |file| File.join(suite.dir, file).delete_prefix("./") }
    end
    # Everything else in each suite's folder: the code under test (lib/), the
    # Gemfile and Gemfile.lock it runs under, and what its tests read.
    RufletRubyTests::SUITES.reject { |suite| suite.dir == "." }.each do |suite|
      watched += suite_files(suite.dir)
      watched += %w[Gemfile Gemfile.lock].map { |name| File.join(suite.dir, name) } if suite.bundled?
    end
    # What the suites load from outside their own folders.
    watched += suite_files("tools")
    # tools/ruby_tests_workflow_test.rb reads both workflows.
    watched += %w[.ruby-version .github/workflows/ruby-tests.yml .github/workflows/dependency-audit.yml]
    watched.uniq!

    assert_operator watched.grep(%r{\Apackages/[^/]+/lib/}).length, :>, 0, "the package suites have lib/ files"
    %w[pull_request push].each do |event|
      paths = triggers.fetch(event).fetch("paths")
      unmatched = watched.reject { |file| triggered?(paths, file) }

      assert_empty unmatched.first(20), "#{event} paths in ruby-tests.yml miss #{unmatched.length} file(s), such as these"
    end
  end

  # dsl_presented_controls_test compares ruflet_core with this engine checkout.
  # A moving ref would let an engine merge fail every later ruflet run.
  def test_the_engine_checkout_is_pinned_to_a_commit
    checkouts = workflow.fetch("jobs").values.flat_map { |job| job.fetch("steps") }.select do |step|
      step["uses"].to_s.start_with?("actions/checkout@") && step.dig("with", "repository") == "AdamMusa/ruflet-engine"
    end

    refute_empty checkouts, "ruby-tests.yml checks out ruflet-engine"
    checkouts.each { |step| assert_match(/\A\h{40}\z/, step.dig("with", "ref").to_s, "ruflet-engine checkout ref") }
  end

  def test_package_suites_install_their_gemfiles_before_running
    installed = scripts.flat_map do |script|
      script.scan(/^for package in ([^;\n]+); do\n[^\n]*bundle install/).flat_map { |(names)| names.split }
    end
    expected = RufletRubyTests::SUITES.select(&:bundled?).map { |suite| File.basename(suite.dir) }

    assert_equal expected.sort, installed.sort, "ruby-tests.yml runs bundle install in each package with a Gemfile"
  end

  # The audit runs on its own schedule, so an advisory published for a version
  # already locked is reported without failing unrelated changes. A change to
  # a Gemfile, a lockfile or a gemspec still runs it before it merges.
  def test_the_dependency_audit_covers_every_package_and_runs_on_a_schedule
    audit = YAML.safe_load(File.read(AUDIT))
    packages = Dir.glob("packages/*/Gemfile", base: ROOT).map { |path| File.basename(File.dirname(path)) }
    audited = scripts(audit).grep(/bundle-audit check/).flat_map do |script|
      script.scan(/^\s*for package in ([^;\n]+); do$/).flat_map { |(names)| names.split }
    end

    refute_empty packages
    assert_equal packages.sort, audited.sort, "dependency-audit.yml checks every package with a Gemfile"
    refute_empty Array(triggers(audit)["schedule"]), "dependency-audit.yml runs on a schedule"

    deciding = packages.flat_map do |name|
      dir = "packages/#{name}"
      ["#{dir}/Gemfile", "#{dir}/Gemfile.lock"] + Dir.glob("*.gemspec", base: File.join(ROOT, dir)).map { |spec| "#{dir}/#{spec}" }
    end
    deciding += %w[.ruby-version .github/workflows/dependency-audit.yml]
    %w[pull_request push].each do |event|
      paths = triggers(audit).fetch(event).fetch("paths")
      unmatched = deciding.reject { |file| triggered?(paths, file) }

      assert_empty unmatched, "#{event} paths in dependency-audit.yml miss these"
    end
  end

  # The audit step itself has to fail the run when any package has an
  # advisory, after refreshing the advisory database. Run its script the way
  # GitHub runs a `run:` step (bash -eo pipefail) in a copy of the package
  # layout, with stand-in `bundle-audit` and `bundle` commands that log each
  # call; the stand-in check fails in the package named by AUDIT_FAILS, and the
  # stand-in update fails when AUDIT_FAILS is "update".
  def test_the_dependency_audit_step_fails_when_any_package_has_an_advisory
    packages = Dir.glob("packages/*/Gemfile", base: ROOT).map { |path| File.basename(File.dirname(path)) }.sort
    locked = packages.select { |name| File.file?(File.join(ROOT, "packages", name, "Gemfile.lock")) }

    clean = run_audit_step(packages, locked, fails: nil)
    assert clean[:status].success?, "the audit passes when every package is clean:\n#{clean[:output]}"
    assert_equal "update", clean[:calls].first, "the audit refreshes the advisory database before checking"
    assert_equal packages, clean[:calls].grep(/\Acheck --no-update in /).map { |call| call.split.last }.sort,
                 "the audit runs `bundle-audit check --no-update` in every package"
    assert_equal (packages - locked).sort, clean[:calls].grep(/\Alock in /).map { |call| call.split.last }.sort,
                 "the audit resolves a lock only where none is committed"

    packages.each do |failing|
      result = run_audit_step(packages, locked, fails: failing)
      refute result[:status].success?, "an advisory in #{failing} fails the audit:\n#{result[:output]}"
      assert_equal packages, result[:calls].grep(/\Acheck /).map { |call| call.split.last }.sort,
                   "the other packages are still checked after #{failing} fails"
    end

    # Checking against a database that could not be refreshed would pass a
    # lock with an advisory published since the last update.
    stale = run_audit_step(packages, locked, fails: "update")
    refute stale[:status].success?, "a failed advisory database update fails the audit:\n#{stale[:output]}"
  end

  private

  def run_audit_step(packages, locked, fails:)
    script = scripts(YAML.safe_load(File.read(AUDIT))).find { |run| run.include?("bundle-audit check") }
    refute_nil script, "dependency-audit.yml has a step that runs bundle-audit check"
    Dir.mktmpdir("dependency-audit") do |dir|
      bin = File.join(dir, "bin")
      log = File.join(dir, "calls.log")
      FileUtils.mkdir_p(bin)
      packages.each do |name|
        FileUtils.mkdir_p(File.join(dir, "packages", name))
        File.write(File.join(dir, "packages", name, "Gemfile.lock"), "") if locked.include?(name)
      end
      { "bundle-audit" => <<~'RUBY',
          exit 1 if ARGV.first == "check" && File.basename(Dir.pwd) == ENV["AUDIT_FAILS"]
          exit 1 if ARGV.first == "update" && ENV["AUDIT_FAILS"] == "update"
        RUBY
        "bundle" => "" }.each do |command, body|
        File.write(File.join(bin, command), <<~STUB)
          #!#{RbConfig.ruby}
          File.open(#{log.inspect}, "a") { |file| file.puts [*ARGV, "in", File.basename(Dir.pwd)].join(" ") }
          #{body}
        STUB
        File.chmod(0o755, File.join(bin, command))
      end
      File.write(File.join(dir, "step.sh"), script)
      env = { "PATH" => [bin, ENV.fetch("PATH")].join(File::PATH_SEPARATOR), "AUDIT_FAILS" => fails.to_s }
      output, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "step.sh", chdir: dir)
      calls = File.file?(log) ? File.readlines(log, chomp: true) : []
      # `bundle-audit update` runs at the repository root.
      calls = calls.map { |call| call == "update in #{File.basename(dir)}" ? "update" : call }
      { status: status, output: output, calls: calls }
    end
  end

  def workflow
    @workflow ||= YAML.safe_load(File.read(WORKFLOW))
  end

  # Every file under +dir+ (relative to ROOT), as a path relative to ROOT.
  def suite_files(dir)
    Dir.glob("#{dir}/**/*", base: ROOT).select { |path| File.file?(File.join(ROOT, path)) }
  end

  # YAML 1.1 reads a bare `on:` key as true.
  def triggers(doc = workflow)
    doc.fetch("on") { doc.fetch(true) }
  end

  def scripts(doc = workflow)
    doc.fetch("jobs").values.flat_map { |job| job.fetch("steps").filter_map { |step| step["run"] } }
  end

  # The arguments of each `ruby tools/run_ruby_tests.rb ...` in a run step.
  def invocations
    scripts.flat_map do |script|
      script.scan(%r{ruby tools/run_ruby_tests\.rb([^\n]*)}).map { |(args)| args.split }
    end
  end

  # GitHub's paths filter: patterns apply in order, and a later !pattern
  # excludes what an earlier one matched.
  def triggered?(paths, file)
    paths.reduce(false) do |matched, pattern|
      if pattern.start_with?("!")
        matched && !github_glob?(pattern.delete_prefix("!"), file)
      else
        matched || github_glob?(pattern, file)
      end
    end
  end

  # ** matches across directories, * within one.
  def github_glob?(pattern, path)
    regexp = Regexp.escape(pattern).gsub("\\*\\*", "\u0000").gsub("\\*", "[^/]*").gsub("\u0000", ".*")
    path.match?(/\A#{regexp}\z/)
  end
end
