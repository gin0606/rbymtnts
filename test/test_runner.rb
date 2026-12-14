# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

class TestRunner < Minitest::Test
  include GitTestHelper

  class StubCommandRunner
    attr_reader :calls

    def initialize(responses)
      @responses = responses.dup
      @calls = []
    end

    def run(command, chdir:, timeout: nil, env: {})
      @calls << {command: command, chdir: chdir, timeout: timeout, env: env}
      response = @responses.shift
      raise response if response.is_a?(Exception)
      response
    end
  end

  def test_raises_baseline_error_when_baseline_fails
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 1, duration: 0.1, stderr: "1 failure")
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      error = assert_raises(Rbymtnts::BaselineError) { runner.run }
      assert_match(/Baseline test command failed \(exited with status 1\)/, error.message)
      assert_match(/1 failure/, error.message)
      assert_equal 1, stub.calls.size
    end
  end

  def test_raises_baseline_error_with_timeout_reason_and_without_trailing_newline_when_quiet
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: nil, timed_out: true, duration: 2.0)
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", timeout: 2.0)
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      error = assert_raises(Rbymtnts::BaselineError) { runner.run }
      assert_equal "Baseline test command failed (timed out after 2.0s): rake test", error.message
    end
  end

  def test_raises_baseline_error_with_signal_reason
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: nil, termsig: 11, duration: 0.1)
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      error = assert_raises(Rbymtnts::BaselineError) { runner.run }
      assert_equal "Baseline test command failed (terminated by signal 11): rake test", error.message
    end
  end

  def test_passes_copy_exclude_to_workspace_and_skips_copy_excluded_files
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      FileUtils.mkdir_p(File.join(dir, "custom_excluded"))
      File.write(File.join(dir, "custom_excluded/ignored.rb"), "true\n")
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        paths:
          - "**/*.rb"
        copy_exclude:
          - custom_excluded
      YAML

      excluded_present_in_workspace = nil
      inspector = Object.new
      inspector.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        excluded_present_in_workspace = File.exist?(File.join(chdir, "custom_excluded"))
        Rbymtnts::CommandRunner::Result.new(
          exit_status: 0,
          timed_out: false,
          duration: 0.1,
          stdout: "",
          stderr: ""
        )
      end

      config = Rbymtnts::Config.load(root: dir)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: inspector).run

      assert_equal false, excluded_present_in_workspace
      assert_equal 2, run_result.results.size
      assert_equal ["method_body", "boolean"], run_result.results.map { |r| r.mutation.mutator }
      assert_equal ["lib/sample.rb", "lib/sample.rb"], run_result.results.map { |r| r.mutation.file_path }
    end
  end

  def test_mutation_result_rejects_invalid_status
    mutation = Rbymtnts::Generator.new.generate("lib/a.rb", "true\n").first
    assert_raises(ArgumentError) do
      Rbymtnts::MutationResult.new(mutation: mutation, status: :unknown, duration: 0.1)
    end
  end

  def test_run_requires_test_command
    Dir.mktmpdir do |dir|
      config = Rbymtnts::Config.load(root: dir, list: true)
      runner = Rbymtnts::Runner.new(config: config, root: dir)

      assert_raises(Rbymtnts::ConfigError) { runner.run }
    end
  end

  def test_computes_auto_timeout_with_30s_floor_and_5x_multiplier
    Dir.mktmpdir do |dir|
      create_sample_file(dir)

      # Fast baseline (0.2s) -> floor 30.0s
      fast_stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.2),
        cmd_result(exit_status: 1, duration: 0.1),
        cmd_result(exit_status: 1, duration: 0.1)
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      fast_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: fast_stub).run
      assert_equal 30.0, fast_result.timeout
      assert_equal 30.0, fast_stub.calls[1][:timeout]

      # Slow baseline (8.0s) -> 8.0 * 5.0 = 40.0s
      slow_stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 8.0),
        cmd_result(exit_status: 1, duration: 0.1),
        cmd_result(exit_status: 1, duration: 0.1)
      ])
      slow_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: slow_stub).run
      assert_equal 40.0, slow_result.timeout
      assert_equal 40.0, slow_stub.calls[1][:timeout]

      # Explicit timeout overrides auto calculation
      explicit_stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 8.0),
        cmd_result(exit_status: 1, duration: 0.1),
        cmd_result(exit_status: 1, duration: 0.1)
      ])
      explicit_config = Rbymtnts::Config.load(root: dir, test_command: "rake test", timeout: 12.5)
      explicit_result = Rbymtnts::Runner.new(config: explicit_config, root: dir, command_runner: explicit_stub).run
      assert_equal 12.5, explicit_result.timeout
      assert_equal 12.5, explicit_stub.calls[0][:timeout]
      assert_equal 12.5, explicit_stub.calls[1][:timeout]
    end
  end

  def test_classifies_killed_survived_and_timeout_and_formats_text_report
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        def sample(x)
          if x
            true
          end
        end
      RUBY

      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.1), # baseline
        cmd_result(exit_status: 1, duration: 0.1), # method_body -> nil : killed
        cmd_result(exit_status: 1, duration: 0.1), # conditional -> true : killed
        cmd_result(exit_status: 0, duration: 0.1), # conditional -> false : survived
        cmd_result(exit_status: nil, timed_out: true, duration: 1.0) # boolean -> false : timeout
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run

      refute_predicate run_result, :passed?
      summary = run_result.summary
      assert_equal 4, summary.total
      assert_equal 2, summary.killed
      assert_equal 1, summary.survived
      assert_equal 1, summary.timeout
      assert_equal 0, summary.ignored
      assert_in_delta 50.0, summary.score, 0.01

      report = Rbymtnts::Reporter::Text.new.format(run_result)
      assert_includes report, "SURVIVED [conditional] lib/sample.rb:2"
      assert_includes report, "  -  if x"
      assert_includes report, "  +  if false"
      assert_includes report, "TIMEOUT [boolean] lib/sample.rb:3"
      assert_includes report, "  -    true"
      assert_includes report, "  +    false"
      assert_includes report, "Summary: total=4 killed=2 survived=1 timeout=1 ignored=0 score=50.00%"
    end
  end

  def test_propagates_io_error_during_mutant_execution
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.1),
        Errno::EIO.new("disk failure")
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      assert_raises(Errno::EIO) { runner.run }
    end
  end

  def test_zero_mutations_skips_baseline_and_reports_100_percent
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/empty.rb"), "def noop\n  nil\nend\n")

      stub = StubCommandRunner.new([])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run

      assert_equal 0, stub.calls.size
      assert_predicate run_result, :passed?
      assert_equal 100.0, run_result.summary.score
    end
  end

  def test_ignores_mutations_from_config_and_comments_without_double_counting_or_running_tests
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        class Sample
          def kept
            true
          end

          def by_comment
            true # rbymtnts:disable boolean
          end

          def by_both
            true # rbymtnts:disable boolean
          end
        end
      RUBY
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        disabled_mutators:
          - method_body
        ignore:
          - method: Sample#by_both
            mutators:
              - boolean
      YAML

      config = Rbymtnts::Config.load(root: dir)
      # Generated: 3 method_body (all ignored by disabled_mutators) + 3 boolean
      # (by_comment ignored by comment, by_both ignored by BOTH ignore rule & comment -> counted once)
      # Active: 1 boolean in Sample#kept; Ignored: 5
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.1), # baseline
        cmd_result(exit_status: 1, duration: 0.1)  # kept boolean -> killed
      ])
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      list_result = runner.list
      assert_equal 1, list_result.mutations.size
      assert_equal "Sample#kept", list_result.mutations.first.method_scope
      assert_equal "boolean", list_result.mutations.first.mutator
      assert_equal 5, list_result.ignored_count

      formatted_list = Rbymtnts::Reporter::Text.new.format_list(list_result.mutations, ignored_count: list_result.ignored_count)
      assert_includes formatted_list, "lib/sample.rb:3 [boolean] true -> false"
      refute_includes formatted_list, "lib/sample.rb:7"
      assert_includes formatted_list, "Total: 1 mutations (ignored: 5)"

      run_result = runner.run
      assert_equal 2, stub.calls.size # baseline + 1 active mutant only
      assert_predicate run_result, :passed?
      summary = run_result.summary
      assert_equal 1, summary.total
      assert_equal 1, summary.killed
      assert_equal 0, summary.survived
      assert_equal 5, summary.ignored
      assert_equal 100.0, summary.score
    end
  end

  def test_all_mutations_ignored_skips_baseline_and_preserves_ignored_count
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        disabled_mutators:
          - method_body
          - boolean
      YAML

      stub = StubCommandRunner.new([])
      config = Rbymtnts::Config.load(root: dir)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run

      assert_equal 0, stub.calls.size
      assert_predicate run_result, :passed?
      assert_equal 0, run_result.summary.total
      assert_equal 2, run_result.summary.ignored
      assert_equal 100.0, run_result.summary.score
    end
  end

  def test_invalid_comment_directive_stops_before_running_baseline
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/bad.rb"), "def noop\n  # rbymtnts:disable bogus_mut\n  nil\nend\n")

      stub = StubCommandRunner.new([])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      error = assert_raises(Rbymtnts::DirectiveError) { runner.run }
      assert_match(/lib\/bad\.rb:2:.*bogus_mut/, error.message)
      assert_equal 0, stub.calls.size

      # Syntax error takes precedence over directive errors in the same file
      File.write(File.join(dir, "lib/bad.rb"), "def broken(\n  # rbymtnts:disable bogus_mut\n")
      syntax_error = assert_raises(Rbymtnts::ExecutionError) { runner.run }
      assert_match(%r{Failed to parse lib/bad\.rb}, syntax_error.message)
      assert_equal 0, stub.calls.size
    end
  end

  def test_ignoring_one_mutator_does_not_suppress_identical_mutation_from_enabled_mutator
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/overlap.rb"), <<~RUBY)
        def f(a)
          return 1 if true
          a
        end
      RUBY

      # Disabling conditional must NOT drop boolean's `true -> false` mutation
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        disabled_mutators:
          - conditional
          - method_body
      YAML
      config = Rbymtnts::Config.load(root: dir)
      list_result = Rbymtnts::Runner.new(config: config, root: dir).list
      assert_equal 1, list_result.mutations.size
      assert_equal "boolean", list_result.mutations.first.mutator
      assert_equal "true", list_result.mutations.first.original
      assert_equal "false", list_result.mutations.first.replacement
      # method_body is ignored (1); conditional `true -> false` is still tested via boolean so not counted as ignored
      assert_equal 1, list_result.ignored_count

      # Disabling BOTH conditional and boolean counts the shared `true -> false` mutant ONCE
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        disabled_mutators:
          - conditional
          - boolean
          - method_body
      YAML
      both_config = Rbymtnts::Config.load(root: dir)
      both_list = Rbymtnts::Runner.new(config: both_config, root: dir).list
      assert_equal 0, both_list.mutations.size
      assert_equal 2, both_list.ignored_count
    end
  end

  def test_aggregates_mutations_and_ignored_counts_across_multiple_files_independently
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      # File A has an unclosed block disable for boolean; active: 1 arithmetic, ignored: 1 boolean + 1 method_body
      File.write(File.join(dir, "lib/alpha.rb"), <<~RUBY)
        def alpha(x)
          # rbymtnts:disable boolean
          flag = true
          x + 1
        end
      RUBY
      # File B must NOT inherit File A's unclosed block disable; active: 1 boolean, ignored: 1 method_body + 1 arithmetic
      File.write(File.join(dir, "lib/beta.rb"), <<~RUBY)
        def beta(x)
          flag = true
          x + 1 # rbymtnts:disable arithmetic
        end
      RUBY
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        ignore:
          - path: lib/alpha.rb
            mutators:
              - method_body
          - path: lib/beta.rb
            mutators:
              - method_body
      YAML

      config = Rbymtnts::Config.load(root: dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.1), # baseline
        cmd_result(exit_status: 1, duration: 0.1), # alpha arithmetic -> killed
        cmd_result(exit_status: 1, duration: 0.1)  # beta boolean -> killed
      ])
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      list_result = runner.list
      assert_equal [["lib/alpha.rb", "arithmetic"], ["lib/beta.rb", "boolean"]],
        list_result.mutations.map { |m| [m.file_path, m.mutator] }
      assert_equal 4, list_result.ignored_count

      run_result = runner.run
      assert_equal 3, stub.calls.size
      assert_equal 2, run_result.summary.total
      assert_equal 2, run_result.summary.killed
      assert_equal 4, run_result.summary.ignored
    end
  end

  def test_diff_mode_scopes_mutations_and_ignored_counts_to_changed_lines_and_respects_paths_and_exclude
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        FileUtils.mkdir_p(File.join(dir, "lib"))
        File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
          class Sample
            def compute(a, b)
              ignored_unchanged = true # rbymtnts:disable boolean
              x = a + 1
              y = b + 2
              x + y
            end

            def untouched
              true
            end
          end
        RUBY
        File.write(File.join(dir, "lib/excluded.rb"), "def ex\n  true\nend\n")
        File.write(File.join(dir, "lib/other.rb"), "def other\n  true\nend\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Modify lines 5..6 AND line 10 (disjoint hunks) in lib/sample.rb
        File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
          class Sample
            def compute(a, b)
              ignored_unchanged = true # rbymtnts:disable boolean
              x = a + 1
              y = b + 20
              x + y # rbymtnts:disable arithmetic
            end

            def untouched
              false
            end
          end
        RUBY
        # Modify excluded file and another file outside explicit paths
        File.write(File.join(dir, "lib/excluded.rb"), "def ex\n  false\nend\n")
        File.write(File.join(dir, "lib/other.rb"), "def other\n  false\nend\n")
        # Add untracked file inside lib/
        File.write(File.join(dir, "lib/untracked.rb"), "def fresh\n  true\nend\n")
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: rake test
          exclude:
            - lib/excluded.rb
        YAML

        config = Rbymtnts::Config.load(
          root: dir,
          paths: ["lib/sample.rb", "lib/excluded.rb", "lib/untracked.rb"],
          uncommitted: true
        )
        runner = Rbymtnts::Runner.new(config: config, root: dir)
        list_result = runner.list

        # lib/sample.rb has two disjoint hunks (lines 5..6 and line 10):
        #   - method_body (lines 3..6) overlaps 5..6 -> active
        #   - line 3 (ignored_unchanged) does NOT overlap either hunk -> skipped (NOT in ignored_count)
        #   - line 4 (a + 1) does NOT overlap either hunk -> skipped
        #   - line 5 (b + 20) overlaps 5..6 -> active arithmetic
        #   - line 6 (x + y # rbymtnts:disable arithmetic) overlaps 5..6 -> counted in ignored_count (1)
        #   - line 10 (false) overlaps 10..10 -> active method_body + boolean
        # lib/excluded.rb -> excluded by config exclude
        # lib/other.rb -> excluded by explicit paths intersection
        # lib/untracked.rb -> untracked, all lines mutated (method_body + boolean)
        found = list_result.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        assert_equal(
          [
            ["lib/sample.rb", 3, 6, "method_body"],
            ["lib/sample.rb", 5, 5, "arithmetic"],
            ["lib/sample.rb", 10, 10, "method_body"],
            ["lib/sample.rb", 10, 10, "boolean"],
            ["lib/untracked.rb", 2, 2, "method_body"],
            ["lib/untracked.rb", 2, 2, "boolean"]
          ],
          found
        )
        assert_equal 1, list_result.ignored_count
      end
    end
  end

  def test_diff_mode_delete_only_and_unchanged_rename_produce_zero_mutations_and_skip_baseline
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        FileUtils.mkdir_p(File.join(dir, "lib"))
        File.write(File.join(dir, "lib/shrink.rb"), "def f\n  a = true\n  b = false\n  a\nend\n")
        File.write(File.join(dir, "lib/move_me.rb"), "def m\n  true\nend\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Delete line 3 only (count=0) and rename move_me.rb without edits
        File.write(File.join(dir, "lib/shrink.rb"), "def f\n  a = true\n  a\nend\n")
        run_git!(dir, "mv", "lib/move_me.rb", "lib/moved.rb")

        stub = StubCommandRunner.new([])
        config = Rbymtnts::Config.load(root: dir, test_command: "rake test", uncommitted: true)
        run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run

        assert_equal 0, stub.calls.size
        assert_predicate run_result, :passed?
        assert_equal 0, run_result.summary.total
        assert_equal 100.0, run_result.summary.score
      end
    end
  end

  private

  def create_sample_file(dir)
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "lib/sample.rb"), "def flag\n  true\nend\n")
  end

  def cmd_result(exit_status:, duration:, timed_out: false, stdout: "", stderr: "", termsig: nil)
    Rbymtnts::CommandRunner::Result.new(
      exit_status: exit_status,
      termsig: termsig,
      timed_out: timed_out,
      duration: duration,
      stdout: stdout,
      stderr: stderr
    )
  end
end
