# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

class TestRunner < Minitest::Test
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
