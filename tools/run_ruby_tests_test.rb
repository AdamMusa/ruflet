# frozen_string_literal: true

require "minitest/autorun"
require "stringio"
require "tmpdir"
require "json"
require "rbconfig"
require "fileutils"
require_relative "run_ruby_tests"

# tools/run_ruby_tests.rb decides whether CI's Ruby tests pass, so check that it
# fails a failing or erroring file, a file that exits non-zero, a file that
# never ran its tests, and, with --strict, a skip nobody allowed. The suites
# here are real minitest files in a temporary directory.
class RunRubyTestsTest < Minitest::Test
  PASSING = <<~RUBY
    require "minitest/autorun"
    class PassingTest < Minitest::Test
      def test_one = assert(true)
      def test_two = assert(true)
    end
  RUBY

  SKIPPING = <<~RUBY
    require "minitest/autorun"
    class SkippingTest < Minitest::Test
      def test_runs = assert(true)
      def test_needs_a_gem = skip("frobnicator is not installed")
    end
  RUBY

  FAILING = <<~RUBY
    require "minitest/autorun"
    class FailingTest < Minitest::Test
      def test_wrong = assert_equal(1, 2)
    end
  RUBY

  ERRORING = <<~RUBY
    require "minitest/autorun"
    class ErroringTest < Minitest::Test
      def test_raises = raise("boom")
    end
  RUBY

  # Skips without the --show-skips the runner passes, so minitest counts the
  # skip in its summary but never names it.
  UNNAMED_SKIP = SKIPPING.sub("require \"minitest/autorun\"\n", "ARGV.delete(\"--show-skips\")\nrequire \"minitest/autorun\"\n")

  # Exits 0 without running anything minitest reports on.
  SILENT = <<~RUBY
    puts "nothing here"
  RUBY

  # Prints a clean summary, then exits 3.
  EXITS_NONZERO_AFTER_A_CLEAN_SUMMARY = <<~RUBY
    require "minitest/autorun"
    Minitest.after_run { exit 3 }
    class CleanButExitsNonzeroTest < Minitest::Test
      def test_one = assert(true)
    end
  RUBY

  # +body+ with its exit status forced to 0 after minitest's summary, so only
  # the summary's counts tell the runner the file failed.
  def self.exiting_zero(body)
    body.sub("require \"minitest/autorun\"\n", "require \"minitest/autorun\"\nMinitest.after_run { exit 0 }\n")
  end

  def test_a_suite_of_passing_files_passes
    runner = run_files({ "a_test.rb" => PASSING, "b_test.rb" => PASSING })

    assert runner.success?
    assert_equal [2, 2], runner.runs.map(&:runs)
    assert_includes @out.string, "== 2 processes, 4 runs, 0 failed, 0 skips"
  end

  def test_a_failing_file_fails_the_run
    runner = run_files({ "a_test.rb" => PASSING, "b_test.rb" => FAILING })

    refute runner.success?
    assert_match(/^FAILED  .*b_test\.rb$/, @out.string)
  end

  def test_an_erroring_file_fails_the_run
    runner = run_files({ "a_test.rb" => PASSING, "b_test.rb" => ERRORING })

    refute runner.success?
    assert_match(/^FAILED  .*b_test\.rb$/, @out.string)
    assert_match(/^-- .*b_test\.rb: FAILED: 1 runs, 0 assertions, 0 failures, 1 errors, 0 skips$/, @out.string)
  end

  def test_a_file_that_exits_nonzero_after_a_clean_summary_fails_the_run
    runner = run_files({ "a_test.rb" => EXITS_NONZERO_AFTER_A_CLEAN_SUMMARY })

    refute runner.success?
    assert_equal [3], runner.runs.map { |run| run.status.exitstatus }
    assert_match(/^FAILED  .*a_test\.rb$/, @out.string)
  end

  # Each count fails the file on its own, even when the process exits 0.
  def test_failures_or_errors_in_the_summary_fail_the_run_even_on_exit_zero
    { "failures" => FAILING, "errors" => ERRORING }.each do |count, body|
      runner = run_files({ "a_test.rb" => self.class.exiting_zero(body) })

      assert_equal [0], runner.runs.map { |run| run.status.exitstatus }, "#{count}: the sample exits 0"
      refute runner.success?, "#{count} in the summary fail the run"
    end
  end

  def test_a_file_that_prints_no_minitest_summary_fails_the_run
    runner = run_files({ "a_test.rb" => SILENT })

    refute runner.success?
    assert_includes @out.string, "no minitest summary"
  end

  def test_a_file_that_cannot_load_fails_the_run
    runner = run_files({ "a_test.rb" => "require \"no/such/library\"\n" })

    refute runner.success?
  end

  def test_skips_are_named_and_pass_without_strict
    runner = run_files({ "a_test.rb" => SKIPPING }, strict: false)

    assert runner.success?
    assert_match(/^skipped SkippingTest#test_needs_a_gem \(.*a_test\.rb\): frobnicator is not installed$/, @out.string)
  end

  def test_strict_fails_on_a_skip_that_is_not_allowed
    runner = run_files({ "a_test.rb" => SKIPPING }, strict: true)

    refute runner.success?
    assert_equal ["SkippingTest#test_needs_a_gem"], runner.unexpected_skips.map { |_run, skip| skip.test }
    assert_includes @out.string, "1 unexpected skip(s)"
  end

  def test_strict_passes_a_skip_on_the_allow_list
    allowed = { "SkippingTest#test_needs_a_gem" => "CI has no frobnicator" }
    runner = run_files({ "a_test.rb" => SKIPPING }, strict: true, allowed: allowed)

    assert runner.success?
    assert_includes @out.string, "allowed because: CI has no frobnicator"
  end

  # The summary's skip count is the safety net for a skip --show-skips does
  # not name (another reporter, another output format): strict still fails.
  def test_strict_fails_on_a_skip_the_summary_counts_but_nobody_named
    runner = run_files({ "a_test.rb" => UNNAMED_SKIP }, strict: true)

    assert_equal [[1, 0]], runner.runs.map { |run| [run.skip_count, run.skips.length] }
    refute runner.success?
    assert_includes @out.string, "skipped 1 test(s) in"
    assert_includes @out.string, "1 unexpected skip(s)"
    assert run_files({ "a_test.rb" => UNNAMED_SKIP }, strict: false).success?
  end

  # A per-file suite with a Gemfile (ruflet_core, ruflet_server, ruflet) runs
  # each file with -rbundler/setup, so it loads the gems that Gemfile locks and
  # not whatever is installed globally. A stand-in bundler/setup on RUBYLIB
  # records that it was loaded and which Gemfile it was given, so a plain suite
  # that loads it shows up even without a BUNDLE_GEMFILE.
  BUNDLER_SETUP_PROBE = <<~RUBY
    puts "bundler/setup: \#{$run_ruby_tests_bundler_setup || "not loaded"}"
    puts "1 runs, 1 assertions, 0 failures, 0 errors, 0 skips"
  RUBY

  def test_a_per_file_suite_with_a_gemfile_runs_each_file_under_it
    Dir.mktmpdir("run-ruby-tests-bundled") do |dir|
      stub = File.join(dir, "stub")
      FileUtils.mkdir_p(File.join(stub, "bundler"))
      File.write(File.join(stub, "bundler", "setup.rb"), "$run_ruby_tests_bundler_setup = ENV[\"BUNDLE_GEMFILE\"] || \"loaded without BUNDLE_GEMFILE\"\n")
      suites = %w[bundled plain].map do |name|
        suite_dir = File.join(dir, name)
        FileUtils.mkdir_p(File.join(suite_dir, "test"))
        File.write(File.join(suite_dir, "test", "a_test.rb"), BUNDLER_SETUP_PROBE)
        File.write(File.join(suite_dir, "Gemfile"), "") if name == "bundled"
        RufletRubyTests::Suite.new(name: name, dir: suite_dir, pattern: "test/*_test.rb")
      end
      @out = StringIO.new
      runner = RufletRubyTests::Runner.new(suites, strict: true, out: @out, allowed: {})
      with_env("RUBYLIB" => stub, "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil) { runner.run }

      assert runner.success?, @out.string
      bundled, plain = runner.runs
      assert_includes bundled.output, "bundler/setup: #{File.join(dir, "bundled", "Gemfile")}"
      assert_includes plain.output, "bundler/setup: not loaded"
    end
  end

  # ruflet_rails and ruflet_record run `bundle exec rake test` in their own
  # folder, under their own Gemfile, with --show-skips passed through TESTOPTS.
  # A stand-in `bundle` on PATH records how it was called and prints what a
  # rake test run with one skip prints.
  def test_a_rake_suite_runs_bundle_exec_rake_test_in_its_folder_under_its_gemfile
    Dir.mktmpdir("run-ruby-tests-rake") do |dir|
      bin = File.join(dir, "bin")
      suite_dir = File.join(dir, "pkg")
      FileUtils.mkdir_p([bin, File.join(suite_dir, "test")])
      File.write(File.join(suite_dir, "Gemfile"), "")
      File.write(File.join(suite_dir, "test", "a_test.rb"), PASSING)
      record = File.join(dir, "bundle.json")
      File.write(File.join(bin, "bundle"), <<~STUB)
        #!#{RbConfig.ruby}
        require "json"
        File.write(#{record.inspect}, JSON.generate("argv" => ARGV, "cwd" => Dir.pwd,
                                                    "gemfile" => ENV["BUNDLE_GEMFILE"], "testopts" => ENV["TESTOPTS"]))
        puts "  1) Skipped:", "RakeTest#test_needs_a_gem [test/a_test.rb:3]:", "frobnicator is not installed", ""
        puts "2 runs, 1 assertions, 0 failures, 0 errors, 1 skips"
      STUB
      File.chmod(0o755, File.join(bin, "bundle"))

      suite = RufletRubyTests::Suite.new(name: "sample", dir: suite_dir, pattern: "test/*_test.rb", rake: true)
      @out = StringIO.new
      runner = RufletRubyTests::Runner.new([suite], strict: true, out: @out, allowed: {})
      with_path(bin) { runner.run }

      assert File.exist?(record), "the runner ran `bundle`"
      called = JSON.parse(File.read(record))
      assert_equal %w[exec rake test], called["argv"]
      assert_equal File.realpath(suite_dir), File.realpath(called["cwd"])
      assert_equal File.join(suite_dir, "Gemfile"), called["gemfile"]
      assert_equal "--show-skips", called["testopts"]
      assert_equal 1, runner.runs.length
      assert_equal ["RakeTest#test_needs_a_gem"], runner.unexpected_skips.map { |_run, skip| skip.test }
      refute runner.success?
    end
  end

  def test_main_exits_nonzero_for_an_unknown_suite
    _out, err = capture_io do
      assert_raises(SystemExit) { RufletRubyTests.main(["no_such_suite"]) }
    end
    assert_includes err, "Unknown suite no_such_suite"
  end

  # The allow-list starts empty: CI gives every cross-check what it needs.
  def test_nothing_is_allowed_to_skip_in_ci
    assert_empty RufletRubyTests::ALLOWED_SKIPS
  end

  private

  def with_path(dir)
    previous = ENV.fetch("PATH", nil)
    ENV["PATH"] = [dir, previous].compact.join(File::PATH_SEPARATOR)
    yield
  ensure
    ENV["PATH"] = previous
  end

  # Sets (or, with nil, removes) each variable for the block.
  def with_env(vars)
    previous = vars.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    vars.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  def run_files(files, strict: true, allowed: {})
    Dir.mktmpdir("run-ruby-tests") do |dir|
      FileUtils.mkdir_p(File.join(dir, "test"))
      files.each { |name, body| File.write(File.join(dir, "test", name), body) }
      suite = RufletRubyTests::Suite.new(name: "sample", dir: dir, pattern: "test/*_test.rb")
      @out = StringIO.new
      runner = RufletRubyTests::Runner.new([suite], strict: strict, out: @out, allowed: allowed)
      runner.run
      runner
    end
  end
end
