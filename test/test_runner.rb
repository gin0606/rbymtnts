# frozen_string_literal: true

require "test_helper"
require "digest"
require "json"
require "socket"
require "stringio"
require "tmpdir"
require "fileutils"

class TestRunner < Minitest::Test
  include GitTestHelper
  include ProcessTestHelper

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

  # Records whether each command ran against mutated sources.
  class SourceAwareCommandRunner
    def initialize(&respond)
      @respond = respond
      @mutex = Mutex.new
      @calls = []
    end

    def calls
      @mutex.synchronize { @calls.dup }
    end

    def run(command, chdir:, timeout: nil, env: {})
      mutated = Dir.glob(File.join(chdir, "lib/*.rb")).any? { |path| File.read(path).include?("false") }
      call = {command: command, chdir: chdir, timeout: timeout, worker: env.fetch("RBYMTNTS_WORKER"), mutated: mutated}
      @mutex.synchronize { @calls << call }
      @respond.call(call)
    end
  end

  # Lets a test script what each worker does and records how the runner cancels running commands.
  class ScriptedCommandRunner < Rbymtnts::CommandRunner
    attr_reader :cancellations, :cancel_requested

    def initialize(&respond)
      super()
      @source_aware = SourceAwareCommandRunner.new(&respond)
      @cancellations = Thread::Queue.new
      @cancel_requested = Thread::Queue.new
      @running = {"1" => Thread::Queue.new, "2" => Thread::Queue.new}
    end

    # Blocks until both of two workers are running a command.
    def wait_for_both_workers(call)
      @running.fetch(call[:worker]).close
      @running.each_value { |queue| queue.pop(timeout: 10) }
    end

    def calls
      @source_aware.calls
    end

    def run(...)
      @source_aware.run(...)
    end

    def cancel(signal_name: "INT", force: false)
      @cancellations << [signal_name, force]
      super
      @cancel_requested.close
    end
  end

  def test_raises_baseline_error_when_baseline_fails
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 1, duration: 0.1, stderr: "1 failure", stdout: "details on stdout")
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      error = assert_raises(Rbymtnts::BaselineError) { runner.run }
      assert_equal(
        "Baseline test command failed (exited with status 1): rake test\n1 failure\ndetails on stdout",
        error.message
      )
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

  def test_list_result_defaults_ignored_count_to_zero_and_freezes_mutations
    mutations = Rbymtnts::Generator.new.generate("lib/a.rb", "true\n")
    result = Rbymtnts::ListResult.new(mutations: mutations)

    assert_equal mutations, result.mutations
    assert_predicate result.mutations, :frozen?
    assert_equal 0, result.ignored_count
    assert_equal 0, result.unmatched_id_count

    run_result = Rbymtnts::RunResult.new(results: [])
    assert_equal 0, run_result.ignored_count
    assert_equal 0, run_result.unmatched_id_count
  end

  def test_run_requires_test_command
    Dir.mktmpdir do |dir|
      config = Rbymtnts::Config.load(root: dir, list: true)
      runner = Rbymtnts::Runner.new(config: config, root: dir)

      error = assert_raises(Rbymtnts::ConfigError) { runner.run }
      assert_equal "test_command is required", error.message
    end
  end

  def test_uses_explicit_generator_when_provided
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      config = Rbymtnts::Config.load(root: dir, list: true)
      custom_generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new])

      list_result = Rbymtnts::Runner.new(config: config, root: dir, generator: custom_generator).list

      assert_equal ["boolean"], list_result.mutations.map(&:mutator)
      assert_equal 0, list_result.ignored_count
    end
  end

  def test_optional_mutators_are_not_invoked_or_counted_as_ignored_when_unselected
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/mapper.rb"), <<~RUBY)
        class Mapper
          def self.to_strings(items)
            items.map(&:to_s)
          end

          def self.to_symbols(items)
            items.collect(&:to_sym)
          end
        end
      RUBY

      alias_swap_new_calls = 0
      alias_swap_mutate_calls = 0
      original_new = Rbymtnts::Mutators::AliasSwap.method(:new)
      Rbymtnts::Mutators::AliasSwap.define_singleton_method(:new) do |*args, **kwargs, &block|
        alias_swap_new_calls += 1
        instance = original_new.call(*args, **kwargs, &block)
        instance.define_singleton_method(:mutate) do |node|
          alias_swap_mutate_calls += 1
          super(node)
        end
        instance
      end

      begin
        # Default config: alias_swap is not instantiated/called and not counted in ignored_count
        default_config = Rbymtnts::Config.load(root: dir, list: true)
        default_list = Rbymtnts::Runner.new(config: default_config, root: dir).list
        assert_equal %w[method_body method_call method_body], default_list.mutations.map(&:mutator)
        assert_equal 0, default_list.ignored_count
        assert_equal 0, alias_swap_new_calls
        assert_equal 0, alias_swap_mutate_calls

        # Explicitly disabling an unselected optional mutator still skips generation and ignored_count
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          disabled_mutators:
            - alias_swap
          ignore:
            - path: lib/mapper.rb
              mutators:
                - alias_swap
        YAML
        disabled_config = Rbymtnts::Config.load(root: dir, list: true)
        disabled_list = Rbymtnts::Runner.new(config: disabled_config, root: dir).list
        assert_equal %w[method_body method_call method_body], disabled_list.mutations.map(&:mutator)
        assert_equal 0, disabled_list.ignored_count
        assert_equal 0, alias_swap_new_calls
        assert_equal 0, alias_swap_mutate_calls

        # Enabling alias_swap invokes it and applies ignore rules and inline directives
        File.write(File.join(dir, "lib/mapper.rb"), <<~RUBY)
          class Mapper
            def self.to_strings(items)
              items.map(&:to_s)
            end

            def self.to_symbols(items)
              items.collect(&:to_sym) # rbymtnts:disable alias_swap -- intentional
            end

            def self.to_integers(items)
              items.collect(&:to_i)
            end
          end
        RUBY
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          enabled_mutators:
            - alias_swap
          disabled_mutators:
            - method_body
            - method_call
          ignore:
            - method: Mapper.to_integers
              mutators:
                - alias_swap
        YAML
        enabled_config = Rbymtnts::Config.load(root: dir, list: true)
        enabled_list = Rbymtnts::Runner.new(config: enabled_config, root: dir).list
        assert_equal 1, alias_swap_new_calls
        assert_operator alias_swap_mutate_calls, :>, 0
        assert_equal 1, enabled_list.mutations.size
        assert_equal "alias_swap", enabled_list.mutations.first.mutator
        assert_equal "Mapper.to_strings", enabled_list.mutations.first.method_scope
        assert_equal "map", enabled_list.mutations.first.original
        assert_equal "collect", enabled_list.mutations.first.replacement
        # Ignored: 3 method_body + 1 method_call (disabled_mutators) + 1 alias_swap (inline comment) + 1 alias_swap (ignore rule)
        assert_equal 6, enabled_list.ignored_count
      ensure
        Rbymtnts::Mutators::AliasSwap.singleton_class.remove_method(:new)
      end
    end
  end

  def test_runner_selects_find_detect_swap_independently_from_alias_swap
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/finder.rb"), <<~RUBY)
        class Finder
          def self.first_even(items)
            items.find(&:even?)
          end

          def self.first_odd(items)
            items.detect(&:odd?) # rbymtnts:disable find_detect_swap -- intentional
          end

          def self.second_even(items)
            items.find(&:even?)
          end

          def self.labels(items)
            items.map(&:to_s)
          end
        end
      RUBY

      find_detect_new_calls = 0
      find_detect_mutate_calls = 0
      original_new = Rbymtnts::Mutators::FindDetectSwap.method(:new)
      Rbymtnts::Mutators::FindDetectSwap.define_singleton_method(:new) do |*args, **kwargs, &block|
        find_detect_new_calls += 1
        instance = original_new.call(*args, **kwargs, &block)
        instance.define_singleton_method(:mutate) do |node|
          find_detect_mutate_calls += 1
          super(node)
        end
        instance
      end

      begin
        # Default config: find_detect_swap is not instantiated/called and not counted in ignored_count
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          disabled_mutators:
            - method_body
            - method_call
        YAML
        default_config = Rbymtnts::Config.load(root: dir, list: true)
        default_list = Rbymtnts::Runner.new(config: default_config, root: dir).list
        assert_empty default_list.mutations
        assert_equal 5, default_list.ignored_count # 4 method_body + 1 method_call only
        assert_equal 0, find_detect_new_calls
        assert_equal 0, find_detect_mutate_calls

        # Enabling only alias_swap emits map -> collect only and does not instantiate find_detect_swap
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          enabled_mutators:
            - alias_swap
          disabled_mutators:
            - method_body
            - method_call
            - find_detect_swap
          ignore:
            - method: Finder.second_even
              mutators:
                - find_detect_swap
        YAML
        alias_only_config = Rbymtnts::Config.load(root: dir, list: true)
        alias_only_list = Rbymtnts::Runner.new(config: alias_only_config, root: dir).list
        assert_equal [["Finder.labels", "alias_swap", "map", "collect"]],
          alias_only_list.mutations.map { |m| [m.method_scope, m.mutator, m.original, m.replacement] }
        assert_equal 5, alias_only_list.ignored_count # 4 method_body + 1 method_call only
        assert_equal 0, find_detect_new_calls
        assert_equal 0, find_detect_mutate_calls

        # Enabling find_detect_swap runs it and applies inline directive and ignore rule
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          enabled_mutators:
            - find_detect_swap
          disabled_mutators:
            - method_body
            - method_call
          ignore:
            - method: Finder.second_even
              mutators:
                - find_detect_swap
        YAML
        fd_config = Rbymtnts::Config.load(root: dir, list: true)
        fd_list = Rbymtnts::Runner.new(config: fd_config, root: dir).list
        assert_equal 1, find_detect_new_calls
        assert_operator find_detect_mutate_calls, :>, 0
        assert_equal [["Finder.first_even", "find_detect_swap", "find", "detect"]],
          fd_list.mutations.map { |m| [m.method_scope, m.mutator, m.original, m.replacement] }
        # Ignored: 4 method_body + 1 method_call + 1 find_detect_swap (inline) + 1 find_detect_swap (ignore rule)
        assert_equal 7, fd_list.ignored_count
      ensure
        Rbymtnts::Mutators::FindDetectSwap.singleton_class.remove_method(:new)
      end
    end
  end

  def test_runner_selects_cardinality_swap_independently_from_alias_swap
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/collection_ops.rb"), <<~RUBY)
        class CollectionOps
          def self.total(items)
            items.count
          end

          def self.skipped_inline(items)
            items.size # rbymtnts:disable cardinality_swap -- equivalent on Array
          end

          def self.skipped_rule(items)
            items.length
          end
        end
      RUBY

      cardinality_new_calls = 0
      cardinality_mutate_calls = 0
      original_new = Rbymtnts::Mutators::CardinalitySwap.method(:new)
      Rbymtnts::Mutators::CardinalitySwap.define_singleton_method(:new) do |*args, **kwargs, &block|
        cardinality_new_calls += 1
        instance = original_new.call(*args, **kwargs, &block)
        instance.define_singleton_method(:mutate) do |node|
          cardinality_mutate_calls += 1
          super(node)
        end
        instance
      end

      begin
        # Enabling only alias_swap does not instantiate cardinality_swap or count it in ignored_count
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          enabled_mutators:
            - alias_swap
          disabled_mutators:
            - method_body
            - cardinality_swap
          ignore:
            - method: CollectionOps.skipped_rule
              mutators:
                - cardinality_swap
        YAML
        alias_only_config = Rbymtnts::Config.load(root: dir, list: true)
        alias_only_list = Rbymtnts::Runner.new(config: alias_only_config, root: dir).list
        assert_empty alias_only_list.mutations
        assert_equal 3, alias_only_list.ignored_count # 3 method_body only
        assert_equal 0, cardinality_new_calls
        assert_equal 0, cardinality_mutate_calls

        # Enabling cardinality_swap runs it and applies inline directive and ignore rule
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          enabled_mutators:
            - cardinality_swap
          disabled_mutators:
            - method_body
          ignore:
            - method: CollectionOps.skipped_rule
              mutators:
                - cardinality_swap
        YAML
        card_config = Rbymtnts::Config.load(root: dir, list: true)
        card_list = Rbymtnts::Runner.new(config: card_config, root: dir).list
        assert_equal 1, cardinality_new_calls
        assert_operator cardinality_mutate_calls, :>, 0
        assert_equal(
          [
            ["CollectionOps.total", "cardinality_swap", "count", "size"],
            ["CollectionOps.total", "cardinality_swap", "count", "length"]
          ],
          card_list.mutations.map { |m| [m.method_scope, m.mutator, m.original, m.replacement] }
        )
        # Ignored: 3 method_body + 2 cardinality_swap (inline size) + 2 cardinality_swap (rule length)
        assert_equal 7, card_list.ignored_count
      ensure
        Rbymtnts::Mutators::CardinalitySwap.singleton_class.remove_method(:new)
      end
    end
  end

  def test_enabled_mutators_respects_diff_mode_line_ranges
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        FileUtils.mkdir_p(File.join(dir, "lib"))
        File.write(File.join(dir, "lib/finder.rb"), <<~RUBY)
          class Finder
            def self.unchanged(items)
              items.find(&:even?)
            end

            def self.changed(items)
              items.first
            end
          end
        RUBY
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          enabled_mutators:
            - find_detect_swap
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        File.write(File.join(dir, "lib/finder.rb"), <<~RUBY)
          class Finder
            def self.unchanged(items)
              items.find(&:even?)
            end

            def self.changed(items)
              items.detect(&:odd?)
            end
          end
        RUBY

        config = Rbymtnts::Config.load(root: dir, list: true, uncommitted: true)
        list_result = Rbymtnts::Runner.new(config: config, root: dir).list
        assert_equal [["lib/finder.rb", 7, "find_detect_swap", "detect", "find"]],
          list_result.mutations.map { |m| [m.file_path, m.start_line, m.mutator, m.original, m.replacement] }
        assert_equal 1, list_result.ignored_count
      end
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
      assert_in_delta 75.0, summary.score, 0.01

      report = Rbymtnts::Reporter::Text.new.format(run_result)
      expected_report = <<~TEXT
        SURVIVED [conditional] lib/sample.rb:2
          -  if x
          +  if false

        TIMEOUT [boolean] lib/sample.rb:3
          -    true
          +    false

        Summary: total=4 killed=2 survived=1 timeout=1 ignored=0 score=75.00%
      TEXT
      assert_equal expected_report, report
    end
  end

  def test_run_result_counts_timeout_as_detected_while_preserving_unresolved_details
    mutation = Rbymtnts::Generator.new.generate("lib/a.rb", "def f\n  true\nend\n").first
    killed = Rbymtnts::MutationResult.new(mutation: mutation, status: :killed, duration: 0.1)
    survived = Rbymtnts::MutationResult.new(mutation: mutation, status: :survived, duration: 0.1)
    timeout = Rbymtnts::MutationResult.new(mutation: mutation, status: :timeout, duration: 1.0)

    # 2 killed + 1 timeout -> passed, 100%, timeout remains in unresolved_results for text output
    killed_and_timeout = Rbymtnts::RunResult.new(results: [killed, killed, timeout], ignored_count: 2)
    assert_predicate killed_and_timeout, :passed?
    assert_equal 1, killed_and_timeout.unresolved_results.size
    assert_predicate killed_and_timeout.unresolved_results.first, :timeout?
    assert_equal 3, killed_and_timeout.summary.total
    assert_equal 2, killed_and_timeout.summary.killed
    assert_equal 0, killed_and_timeout.summary.survived
    assert_equal 1, killed_and_timeout.summary.timeout
    assert_equal 2, killed_and_timeout.summary.ignored
    assert_in_delta 100.0, killed_and_timeout.summary.score, 0.001

    # 1 killed + 1 survived + 1 timeout -> failed, 66.67%
    mixed = Rbymtnts::RunResult.new(results: [killed, survived, timeout])
    assert_equal 0, mixed.ignored_count
    assert_equal 0, mixed.summary.ignored
    assert_nil mixed.baseline_duration
    assert_nil mixed.timeout
    assert_equal({}, mixed.file_digests)
    assert_predicate mixed.file_digests, :frozen?
    refute_predicate mixed, :passed?
    assert_equal 2, mixed.unresolved_results.size
    assert_in_delta 66.67, mixed.summary.score, 0.001

    # All timeout -> passed, 100%
    all_timeout = Rbymtnts::RunResult.new(results: [timeout, timeout])
    assert_predicate all_timeout, :passed?
    assert_equal 2, all_timeout.unresolved_results.size
    assert_in_delta 100.0, all_timeout.summary.score, 0.001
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
      assert_nil run_result.baseline_duration
      assert_nil run_result.timeout
      assert_equal({"lib/empty.rb" => Digest::SHA256.hexdigest("def noop\n  nil\nend\n")}, run_result.file_digests)

      zero_json = JSON.parse(Rbymtnts::Reporter::Json.new.format(run_result))
      assert_equal Rbymtnts::VERSION, zero_json["rbymtnts_version"]
      assert_nil zero_json["baseline_duration"]
      assert_nil zero_json["timeout_seconds"]
      assert_equal({"lib/empty.rb" => Digest::SHA256.hexdigest("def noop\n  nil\nend\n")}, zero_json["file_digests"])

      explicit_timeout_config = Rbymtnts::Config.load(root: dir, test_command: "rake test", timeout: 5.0)
      explicit_result = Rbymtnts::Runner.new(config: explicit_timeout_config, root: dir, command_runner: stub).run
      assert_equal 0, stub.calls.size
      assert_nil explicit_result.baseline_duration
      assert_in_delta 5.0, explicit_result.timeout, 0.001
      explicit_json = JSON.parse(Rbymtnts::Reporter::Json.new.format(explicit_result))
      assert_nil explicit_json["baseline_duration"]
      assert_in_delta 5.0, explicit_json["timeout_seconds"], 0.001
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
      assert_equal(
        "lib/sample.rb:3 [boolean] true -> false\nTotal: 1 mutations (ignored: 5)\n",
        formatted_list
      )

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
          - numeric_literal
          - numeric_boundary
      YAML
      config = Rbymtnts::Config.load(root: dir)
      list_result = Rbymtnts::Runner.new(config: config, root: dir).list
      assert_equal 1, list_result.mutations.size
      assert_equal "boolean", list_result.mutations.first.mutator
      assert_equal "true", list_result.mutations.first.original
      assert_equal "false", list_result.mutations.first.replacement
      # method_body (1) + shared `1 -> 0` (1) + numeric_boundary `1 -> 2` (1) = 3; conditional `true -> false` is still tested via boolean so not counted as ignored
      assert_equal 3, list_result.ignored_count

      # Disabling BOTH conditional and boolean counts the shared `true -> false` mutant ONCE
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        disabled_mutators:
          - conditional
          - boolean
          - method_body
          - numeric_literal
          - numeric_boundary
      YAML
      both_config = Rbymtnts::Config.load(root: dir)
      both_list = Rbymtnts::Runner.new(config: both_config, root: dir).list
      assert_equal 0, both_list.mutations.size
      assert_equal 4, both_list.ignored_count
    end
  end

  def test_aggregates_mutations_and_ignored_counts_across_multiple_files_independently
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      # File A has an unclosed block disable for boolean; active: 1 arithmetic + 1 numeric_literal + 1 numeric_boundary, ignored: 1 boolean + 1 method_body
      File.write(File.join(dir, "lib/alpha.rb"), <<~RUBY)
        def alpha(x)
          # rbymtnts:disable boolean
          flag = true
          x + 1
        end
      RUBY
      # File B must NOT inherit File A's unclosed block disable; active: 1 boolean + 1 numeric_literal + 1 numeric_boundary, ignored: 1 method_body + 1 arithmetic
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
        cmd_result(exit_status: 1, duration: 0.1), # alpha numeric_literal (1 -> 0) -> killed
        cmd_result(exit_status: 1, duration: 0.1), # alpha numeric_boundary (1 -> 2) -> killed
        cmd_result(exit_status: 1, duration: 0.1), # beta boolean -> killed
        cmd_result(exit_status: 1, duration: 0.1), # beta numeric_literal (1 -> 0) -> killed
        cmd_result(exit_status: 1, duration: 0.1)  # beta numeric_boundary (1 -> 2) -> killed
      ])
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      list_result = runner.list
      assert_equal(
        [
          ["lib/alpha.rb", "arithmetic"],
          ["lib/alpha.rb", "numeric_literal"],
          ["lib/alpha.rb", "numeric_boundary"],
          ["lib/beta.rb", "boolean"],
          ["lib/beta.rb", "numeric_literal"],
          ["lib/beta.rb", "numeric_boundary"]
        ],
        list_result.mutations.map { |m| [m.file_path, m.mutator] }
      )
      assert_equal 4, list_result.ignored_count

      run_result = runner.run
      assert_equal 7, stub.calls.size
      assert_equal 6, run_result.summary.total
      assert_equal 6, run_result.summary.killed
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
        #   - line 5 (b + 20) overlaps 5..6 -> active arithmetic + numeric_literal + numeric_boundary (19, 21)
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
            ["lib/sample.rb", 5, 5, "numeric_literal"],
            ["lib/sample.rb", 5, 5, "numeric_boundary"],
            ["lib/sample.rb", 5, 5, "numeric_boundary"],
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

  def test_diff_mode_mutates_only_changed_lines_of_minus_diff_targets_and_preserves_git_error_priority
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        FileUtils.mkdir_p(File.join(dir, "lib"))
        FileUtils.mkdir_p(File.join(dir, "bin"))
        FileUtils.mkdir_p(File.join(dir, "assets"))
        File.write(File.join(dir, ".gitattributes"), <<~ATTR)
          lib/target.rb -diff
          bin/tool -diff
          lib/excluded.rb -diff
          lib/copy_excluded.rb -diff
        ATTR
        File.write(File.join(dir, "lib/target.rb"), <<~RUBY)
          class Target
            def unchanged
              true
            end

            def changed
              true
            end
          end
        RUBY
        File.write(File.join(dir, "bin/tool"), "def run_tool\n  true\nend\n")
        File.write(File.join(dir, "lib/excluded.rb"), "def ex\n  true\nend\n")
        File.write(File.join(dir, "lib/copy_excluded.rb"), "def copy_ex\n  true\nend\n")
        File.binwrite(File.join(dir, "assets/logo.png"), "\x89PNG\r\n\x1a\n\x00\x01".b)
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: rake test
          paths:
            - lib
            - bin/tool
          exclude:
            - lib/excluded.rb
          copy_exclude:
            - lib/copy_excluded.rb
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        File.write(File.join(dir, "lib/target.rb"), <<~RUBY)
          class Target
            def unchanged
              true
            end

            def changed
              false
            end
          end
        RUBY
        File.write(File.join(dir, "bin/tool"), "def run_tool\n  false\nend\n")
        File.write(File.join(dir, "lib/excluded.rb"), "def ex\n  false\nend\n")
        File.write(File.join(dir, "lib/copy_excluded.rb"), "def copy_ex\n  false\nend\n")
        File.binwrite(File.join(dir, "assets/logo.png"), "\x89PNG\r\n\x1a\n\x00\x02".b)

        config = Rbymtnts::Config.load(root: dir, uncommitted: true)
        list_result = Rbymtnts::Runner.new(config: config, root: dir).list
        found = list_result.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        assert_equal(
          [
            ["bin/tool", 2, 2, "method_body"],
            ["bin/tool", 2, 2, "boolean"],
            ["lib/target.rb", 7, 7, "method_body"],
            ["lib/target.rb", 7, 7, "boolean"]
          ],
          found
        )

        # Commit target changes so only excluded/copy_excluded -diff .rb files and logo.png remain modified:
        # Runner must pass FileFinder-filtered targets so stage 2 never runs git diff --text
        run_git!(dir, "add", "lib/target.rb", "bin/tool")
        run_git!(dir, "commit", "-m", "commit target changes")

        git_commands = []
        original_new = Rbymtnts::GitDiff.method(:new)
        Rbymtnts::GitDiff.define_singleton_method(:new) do |*args, **kwargs, &block|
          instance = original_new.call(*args, **kwargs, &block)
          instance.define_singleton_method(:capture_git) do |*git_args|
            git_commands << git_args
            super(*git_args)
          end
          instance
        end
        begin
          excluded_only_result = Rbymtnts::Runner.new(config: config, root: dir).list
        ensure
          Rbymtnts::GitDiff.singleton_class.remove_method(:new)
        end
        assert_empty excluded_only_result.mutations
        assert git_commands.any? { |args| args.include?("--numstat") }
        refute git_commands.any? { |args| args.include?("--text") }
      end

      # Non-git directory with a missing explicit path must still raise GitError before FileFinder ConfigError
      Dir.mktmpdir do |non_git_dir|
        config = Rbymtnts::Config.load(root: non_git_dir, paths: ["lib/missing.rb"], list: true, uncommitted: true)
        err = assert_raises(Rbymtnts::GitError) { Rbymtnts::Runner.new(config: config, root: non_git_dir).list }
        assert_match(/Not a git repository/, err.message)
      end
    end
  end

  def test_sequential_run_sets_worker_1_without_test_env_number_and_emits_progress
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.12), # baseline
        cmd_result(exit_status: 1, duration: 0.05), # method_body -> killed
        cmd_result(exit_status: 0, duration: 0.08)  # boolean -> survived
      ])
      err_io = StringIO.new
      progress = Rbymtnts::Reporter::Progress.new(err_io)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 1)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub, progress: progress).run

      assert_equal 3, stub.calls.size
      stub.calls.each do |call|
        assert_equal({"RBYMTNTS_WORKER" => "1"}, call[:env])
      end
      assert_equal [:killed, :survived], run_result.results.map(&:status)

      lines = err_io.string.lines.map(&:chomp)
      assert_equal "Running baseline...", lines[0]
      assert_match(/\ABaseline passed in 0\.12s \(timeout: 30\.00s\)\. Running 2 mutations with 1 worker\.\.\.\z/, lines[1])
      assert_equal "[1/2] KILLED lib/sample.rb:2 (method_body) 0.05s", lines[2]
      assert_equal "[2/2] SURVIVED lib/sample.rb:2 (boolean) 0.08s", lines[3]

      progress.interrupted("INT")
      assert_includes err_io.string, "Interrupted (SIGINT), stopping workers and cleaning up..."
    end
  end

  def test_parallel_run_uses_distinct_workspaces_sets_worker_envs_and_preserves_order
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        def a
          true
        end

        def b
          false
        end
      RUBY

      mutex = Mutex.new
      recorded = []
      mutant_calls = 0
      parallel_stub = Object.new
      parallel_stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        content = File.read(File.join(chdir, "lib/sample.rb"))
        call_num = mutex.synchronize do
          recorded << {chdir: chdir, env: env.dup, content: content}
          mutant_calls += 1
        end

        # Baselines are calls 1..2 (one per worker); make worker 1 slower on mutants so worker 2 finishes first
        if call_num <= 2
          Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: 0.1, stdout: "", stderr: "")
        else
          sleep 0.08 if env["RBYMTNTS_WORKER"] == "1"
          # Make mutations of `def b` survive (content contains `def b\n  nil` or `def b\n  true`)
          survived = content.include?("def b\n  nil") || content.include?("def b\n  true")
          Rbymtnts::CommandRunner::Result.new(
            exit_status: survived ? 0 : 1,
            timed_out: false,
            duration: 0.05,
            stdout: "",
            stderr: ""
          )
        end
      end

      err_io = StringIO.new
      progress = Rbymtnts::Reporter::Progress.new(err_io)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 2)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: parallel_stub, progress: progress).run

      # Baselines run on both workers with their respective worker envs
      baseline_envs = recorded[0, 2].map { |r| r[:env] }.sort_by { |e| e["RBYMTNTS_WORKER"] }
      assert_equal(
        [
          {"RBYMTNTS_WORKER" => "1", "TEST_ENV_NUMBER" => ""},
          {"RBYMTNTS_WORKER" => "2", "TEST_ENV_NUMBER" => "2"}
        ],
        baseline_envs
      )

      mutant_records = recorded[2..]
      assert_equal 4, mutant_records.size
      worker_envs = mutant_records.map { |r| r[:env] }.uniq.sort_by { |e| e["RBYMTNTS_WORKER"] }
      assert_equal(
        [
          {"RBYMTNTS_WORKER" => "1", "TEST_ENV_NUMBER" => ""},
          {"RBYMTNTS_WORKER" => "2", "TEST_ENV_NUMBER" => "2"}
        ],
        worker_envs
      )

      dirs_by_worker = mutant_records.group_by { |r| r[:env]["RBYMTNTS_WORKER"] }.transform_values { |rs| rs.map { |r| r[:chdir] }.uniq }
      assert_equal 1, dirs_by_worker["1"].size
      assert_equal 1, dirs_by_worker["2"].size
      refute_equal dirs_by_worker["1"].first, dirs_by_worker["2"].first

      # All temporary worker workspaces must be cleaned up
      recorded.map { |r| r[:chdir] }.uniq.each do |ws_dir|
        refute Dir.exist?(ws_dir), "Worker workspace #{ws_dir} must be removed"
      end

      # Results preserve deterministic mutation order regardless of completion order
      assert_equal [2, 2, 6, 6], run_result.results.map { |r| r.mutation.start_line }
      assert_equal %w[method_body boolean method_body boolean], run_result.results.map { |r| r.mutation.mutator }
      assert_equal [:killed, :killed, :survived, :survived], run_result.results.map(&:status)

      # Progress lines have monotonic [1/4]..[4/4] counters and mention 2 workers
      progress_lines = err_io.string.lines.map(&:chomp)
      assert_includes progress_lines[1], "Running 4 mutations with 2 workers..."
      assert_equal ["[1/4]", "[2/4]", "[3/4]", "[4/4]"], progress_lines[2..5].map { |l| l.split.first }

      # Parallel run also works cleanly when progress is nil (default)
      recorded.clear
      mutant_calls = 0
      quiet_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: parallel_stub).run
      assert_equal [:killed, :killed, :survived, :survived], quiet_result.results.map(&:status)
    end
  end

  def test_jobs_gt_1_with_single_mutation_still_sets_test_env_number_and_caps_workers
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/one.rb"), "true\n")

      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.1),
        cmd_result(exit_status: 1, duration: 0.05)
      ])
      err_io = StringIO.new
      progress = Rbymtnts::Reporter::Progress.new(err_io)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 4)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub, progress: progress).run

      assert_equal 1, run_result.results.size
      assert_equal 2, stub.calls.size
      stub.calls.each do |call|
        assert_equal({"RBYMTNTS_WORKER" => "1", "TEST_ENV_NUMBER" => ""}, call[:env])
      end
      assert_includes err_io.string, "Running 1 mutation with 1 worker..."
    end
  end

  def test_parallel_worker_error_propagates_and_cleans_up_all_workspaces
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        def a; true; end
        def b; false; end
        def c; true; end
        def d; false; end
        def e; true; end
      RUBY

      mutex = Mutex.new
      seen_dirs = []
      calls = 0
      failing_stub = Object.new
      failing_stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        n = mutex.synchronize do
          seen_dirs << chdir
          calls += 1
        end
        if n <= 2
          Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: 0.1, stdout: "", stderr: "")
        elsif n == 3
          raise Errno::EIO, "worker disk failure"
        else
          sleep 0.05
          Rbymtnts::CommandRunner::Result.new(exit_status: 1, timed_out: false, duration: 0.05, stdout: "", stderr: "")
        end
      end

      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 2)
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: failing_stub)

      assert_raises(Errno::EIO) { runner.run }
      assert_operator calls, :<, 7, "Worker error should abort remaining queued mutations"
      seen_dirs.uniq.each do |ws_dir|
        refute Dir.exist?(ws_dir), "Workspace #{ws_dir} must be removed after worker error"
      end
    end
  end

  def test_parallel_baseline_failure_on_worker_2_raises_and_cleans_up_workspaces
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")

      calls = 0
      mutex = Mutex.new
      stub = Object.new
      stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        mutex.synchronize { calls += 1 }
        if env["TEST_ENV_NUMBER"] == "2"
          Rbymtnts::CommandRunner::Result.new(
            exit_status: 1,
            timed_out: false,
            duration: 0.05,
            stdout: "",
            stderr: "missing test2 db"
          )
        else
          Rbymtnts::CommandRunner::Result.new(
            exit_status: 0,
            timed_out: false,
            duration: 0.05,
            stdout: "",
            stderr: ""
          )
        end
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 2)
        error = assert_raises(Rbymtnts::BaselineError) do
          Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run
        end
        assert_match(/Baseline test command failed on worker 2/, error.message)
        assert_match(/missing test2 db/, error.message)
        assert_equal 2, calls, "Must not run any mutations when worker 2 baseline fails"
        assert_equal [], Dir.children(tmp_root)
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_workspaces_do_not_copy_sibling_workspaces_when_tmpdir_is_inside_root
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\ndef c; true; end\n")
      nested_tmp = File.join(dir, ".cache/tmp")
      FileUtils.mkdir_p(nested_tmp)

      observed_entries = []
      mutex = Mutex.new
      inspector = Object.new
      inspector.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        cache_tmp = File.join(chdir, ".cache/tmp")
        entries = Dir.exist?(cache_tmp) ? Dir.children(cache_tmp) : []
        mutex.synchronize { observed_entries << entries }
        Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: 0.01, stdout: "", stderr: "")
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = nested_tmp
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 3)
        Rbymtnts::Runner.new(config: config, root: dir, command_runner: inspector).run
        assert observed_entries.all?(&:empty?), "No workspace should contain sibling rbymtnts-* dirs: #{observed_entries.inspect}"
        assert_equal [], Dir.children(nested_tmp)
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_worker_error_with_real_command_runner_cancels_sibling_and_resets_state
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      pid_file = File.join(parent, "worker2.pid")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")
      File.write(File.join(dir, "test_script.rb"), <<~RUBY)
        require_relative "lib/sample"
        if a != true || b != false
          if ENV["RBYMTNTS_WORKER"] == "2"
            File.write(#{"#{pid_file}.tmp".inspect}, Process.pid.to_s)
            File.rename(#{"#{pid_file}.tmp".inspect}, #{pid_file.inspect})
            sleep 5
          end
        end
      RUBY

      # Override run on a real CommandRunner instance so super executes real child processes
      failing_cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
      failing_cmd_runner.define_singleton_method(:run) do |command, chdir:, timeout: nil, env: {}|
        if env["RBYMTNTS_WORKER"] == "1" && File.read(File.join(chdir, "lib/sample.rb")) != "def a; true; end\ndef b; false; end\n"
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
          sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise Errno::EIO, "simulated worker 1 failure"
        end
        super(command, chdir: chdir, timeout: timeout, env: env)
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(
          root: dir,
          test_command: "#{RbConfig.ruby} test_script.rb",
          jobs: 2,
          timeout: 10.0
        )
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        assert_raises(Errno::EIO) do
          Rbymtnts::Runner.new(config: config, root: dir, command_runner: failing_cmd_runner).run
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        assert_operator elapsed, :<, 3.5, "Sibling worker process must be cancelled promptly on worker error"
        assert File.file?(pid_file), "Expected worker 2 child process to have started"
        worker2_pid = Integer(File.read(pid_file).strip)
        refute process_alive?(worker2_pid), "Worker 2 child process must be killed"
        refute_predicate failing_cmd_runner, :cancelled?, "CommandRunner cancellation state must be reset"
        assert_equal [], Dir.children(tmp_root), "All temporary directories and tempfiles must be cleaned up"
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_external_cancel_propagates_interrupted_error_and_allows_subsequent_list
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      pid_file = File.join(parent, "running.pid")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")
      File.write(File.join(dir, "test_script.rb"), <<~RUBY)
        require_relative "lib/sample"
        if a != true || b != false
          tmp_path = "#{pid_file}.\#{Process.pid}.tmp"
          File.write(tmp_path, Process.pid.to_s)
          File.rename(tmp_path, #{pid_file.inspect})
          sleep 5
        end
      RUBY

      cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
      canceller = Thread.new do
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
        sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        cmd_runner.cancel(signal_name: "TERM")
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 2, timeout: 10.0)
        runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: cmd_runner)

        err = assert_raises(Rbymtnts::InterruptedError) { runner.run }
        canceller.join
        assert_equal "TERM", err.signal_name
        assert_equal [], Dir.children(tmp_root)

        # Reusing the same Runner instance for #list after interruption must succeed
        list_result = runner.list
        assert_equal 4, list_result.mutations.size
      ensure
        canceller.join
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_signal_interrupt_with_closed_stderr_pipe_still_cancels_and_resets_runner
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      pid_file = File.join(parent, "child.pid")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\n")
      File.write(File.join(dir, "test_script.rb"), <<~RUBY)
        require_relative "lib/sample"
        if a != true
          File.write(#{"#{pid_file}.tmp".inspect}, Process.pid.to_s)
          File.rename(#{"#{pid_file}.tmp".inspect}, #{pid_file.inspect})
          sleep 5
        end
      RUBY

      r_err, w_err = IO.pipe
      r_err.close # Force Errno::EPIPE on any progress write

      sender = Thread.new do
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
        sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        Process.kill("TERM", Process.pid) if File.file?(pid_file)
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 1, timeout: 10.0)
        cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
        progress = Rbymtnts::Reporter::Progress.new(w_err)
        runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: cmd_runner, progress: progress)

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        err = assert_raises(Rbymtnts::InterruptedError) { runner.run }
        sender.join
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        assert_equal "TERM", err.signal_name
        assert_operator elapsed, :<, 2.5, "SIGTERM must cancel child promptly via signal monitor"
        refute process_alive?(Integer(File.read(pid_file).strip))
        assert_equal [], Dir.children(tmp_root)
        assert_equal 2, runner.list.mutations.size
      ensure
        sender.join
        w_err.close unless w_err.closed?
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_signal_handlers_are_restored_and_ignore_and_nil_are_preserved
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      custom_int = proc {}

      ["IGNORE", nil].each do |ignored_handler|
        term_sent = false
        stub = Object.new
        stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
          unless term_sent
            term_sent = true
            Process.kill("TERM", Process.pid)
          end
          Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: 0.05, stdout: "", stderr: "")
        end

        orig_int = Signal.trap("INT", custom_int)
        orig_term = Signal.trap("TERM", ignored_handler)
        begin
          runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)
          result = runner.run
          assert_equal 2, result.results.size

          after_int = Signal.trap("INT", orig_int)
          after_term = Signal.trap("TERM", orig_term)
          assert_same custom_int, after_int
          if ignored_handler.nil?
            assert_nil after_term
          else
            assert_equal ignored_handler, after_term
          end

          # After restoration, subsequent #list remains unaffected
          assert_equal 2, runner.list.mutations.size
        ensure
          Signal.trap("INT", orig_int)
          Signal.trap("TERM", orig_term)
        end
      end
    end
  end

  def test_signal_during_error_in_run_raises_interrupted_error
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = Object.new
      stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        Process.kill("INT", Process.pid)
        raise Rbymtnts::GitError, "simulated git failure on SIGINT"
      end

      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      err = assert_raises(Rbymtnts::InterruptedError) do
        Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run
      end
      assert_equal "INT", err.signal_name
    end
  end

  def test_parallel_non_standard_error_on_any_worker_cancels_sibling_and_cleans_up_workspaces
    %w[1 2].each do |failing_worker|
      sibling_worker = (failing_worker == "1") ? "2" : "1"
      Dir.mktmpdir do |parent|
        dir = File.join(parent, "project")
        tmp_root = File.join(parent, "tmpdir")
        pid_file = File.join(parent, "sibling.pid")
        FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
        File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")
        File.write(File.join(dir, "test_script.rb"), <<~RUBY)
          require_relative "lib/sample"
          if a != true || b != false
            if ENV["RBYMTNTS_WORKER"] == #{sibling_worker.inspect}
              tmp_path = "#{pid_file}.\#{Process.pid}.tmp"
              File.write(tmp_path, Process.pid.to_s)
              File.rename(tmp_path, #{pid_file.inspect})
              sleep 5
            end
          end
        RUBY

        cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
        cmd_runner.define_singleton_method(:run) do |command, chdir:, timeout: nil, env: {}|
          if env["RBYMTNTS_WORKER"] == failing_worker && File.read(File.join(chdir, "lib/sample.rb")) != "def a; true; end\ndef b; false; end\n"
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
            sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            raise SecurityError, "simulated non-StandardError failure on worker #{failing_worker}"
          end
          super(command, chdir: chdir, timeout: timeout, env: env)
        end

        previous_tmpdir = ENV["TMPDIR"]
        ENV["TMPDIR"] = tmp_root
        begin
          config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 2, timeout: 10.0)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          assert_raises(SecurityError) do
            Rbymtnts::Runner.new(config: config, root: dir, command_runner: cmd_runner).run
          end
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          assert_operator elapsed, :<, 3.5, "Sibling must be cancelled promptly when worker #{failing_worker} fails"
          assert File.file?(pid_file), "Expected sibling worker process to start"
          refute process_alive?(Integer(File.read(pid_file).strip)), "Sibling process must be killed on non-StandardError"
          refute_predicate cmd_runner, :cancelled?, "CommandRunner cancellation state must be reset"
          assert_equal [], Dir.children(tmp_root), "All temporary directories and tempfiles must be cleaned up"
        ensure
          ENV["TMPDIR"] = previous_tmpdir
        end
      end
    end
  end

  def test_parallel_baseline_failure_cancels_sibling_baseline_promptly
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      pid_file = File.join(parent, "baseline_w1.pid")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")
      File.write(File.join(dir, "test_script.rb"), <<~RUBY)
        if ENV["RBYMTNTS_WORKER"] == "1"
          tmp_path = "#{pid_file}.\#{Process.pid}.tmp"
          File.write(tmp_path, Process.pid.to_s)
          File.rename(tmp_path, #{pid_file.inspect})
          sleep 5
        else
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
          sleep 0.02 until File.file?(#{pid_file.inspect}) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          warn "worker 2 db missing"
          exit 1
        end
      RUBY

      cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 2, timeout: 10.0)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        err = assert_raises(Rbymtnts::BaselineError) do
          Rbymtnts::Runner.new(config: config, root: dir, command_runner: cmd_runner).run
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        assert_match(/Baseline test command failed on worker 2/, err.message)
        assert_operator elapsed, :<, 3.5, "Slow worker 1 baseline must be cancelled promptly when worker 2 baseline fails"
        refute process_alive?(Integer(File.read(pid_file).strip))
        refute_predicate cmd_runner, :cancelled?
        assert_equal [], Dir.children(tmp_root)
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_second_signal_escalates_to_force_kill_via_runner
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      pid_file = File.join(parent, "stubborn.pid")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\n")
      File.write(File.join(dir, "test_script.rb"), <<~RUBY)
        require_relative "lib/sample"
        if a != true
          trap("TERM") {}
          tmp_path = "#{pid_file}.\#{Process.pid}.tmp"
          File.write(tmp_path, Process.pid.to_s)
          File.rename(tmp_path, #{pid_file.inspect})
          sleep 5
        end
      RUBY

      sender = Thread.new do
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
        sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        if File.file?(pid_file)
          Process.kill("INT", Process.pid)
          sleep 0.08
          Process.kill("INT", Process.pid)
        end
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 1, timeout: 10.0)
        cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0)
        err_io = StringIO.new
        progress = Rbymtnts::Reporter::Progress.new(err_io)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        err = assert_raises(Rbymtnts::InterruptedError) do
          Rbymtnts::Runner.new(config: config, root: dir, command_runner: cmd_runner, progress: progress).run
        end
        sender.join
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        assert_equal "INT", err.signal_name
        assert_includes err_io.string, "Interrupted (SIGINT)"
        assert_operator elapsed, :<, 2.5, "Second SIGINT via Runner must bypass 5s kill_grace"
        refute process_alive?(Integer(File.read(pid_file).strip))
        assert_equal [], Dir.children(tmp_root)
      ensure
        sender.join
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_baseline_external_cancel_raises_interrupted_error
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")

      calls = 0
      mutex = Mutex.new
      stub = Object.new
      stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        mutex.synchronize { calls += 1 }
        raise Rbymtnts::InterruptedError.new("TERM")
      end

      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 2)
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)
      err = assert_raises(Rbymtnts::InterruptedError) { runner.run }
      assert_equal "TERM", err.signal_name
      assert_equal 2, calls, "Must abort after cancelled parallel baselines without running mutations"
      assert_nil runner.send(:notify_interrupted, "INT")
    end
  end

  def test_parallel_run_uses_max_baseline_duration_for_auto_timeout
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")

      stub = Object.new
      stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        content = File.read(File.join(chdir, "lib/sample.rb"))
        if content == "def a; true; end\ndef b; false; end\n"
          duration = (env["RBYMTNTS_WORKER"] == "1") ? 2.0 : 10.0
          Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: duration, stdout: "", stderr: "")
        else
          Rbymtnts::CommandRunner::Result.new(exit_status: 1, timed_out: false, duration: 0.05, stdout: "", stderr: "")
        end
      end

      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 2)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run

      assert_in_delta 10.0, run_result.baseline_duration, 0.001
      assert_in_delta 50.0, run_result.timeout, 0.001
    end
  end

  def test_parallel_auto_timeout_keeps_a_longer_baseline_that_finished_first
    with_test_commands_project("lib/a.rb" => 2) do |dir|
      runner_stub = SourceAwareCommandRunner.new do |call|
        sleep 0.05 if call[:worker] == "2" && !call[:mutated]
        cmd_result(exit_status: call[:mutated] ? 1 : 0, duration: (call[:worker] == "1") ? 10.0 : 8.0)
      end

      assert_equal 50.0, run_with_name_rule(dir, runner_stub, jobs: 2).timeout
    end
  end

  def test_parallel_normal_completion_with_real_command_runner_does_not_cancel_slower_sibling
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")
      File.write(File.join(dir, "test_script.rb"), <<~RUBY)
        require_relative "lib/sample"
        if a != true || b != false
          sleep 0.15 if ENV["RBYMTNTS_WORKER"] == "2"
          exit 1
        end
      RUBY

      config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 2, timeout: 10.0)
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: Rbymtnts::CommandRunner.new).run

      assert_predicate run_result, :passed?
      assert_equal 4, run_result.summary.killed
    end
  end

  def test_parallel_baseline_non_standard_error_on_any_worker_cancels_sibling_and_propagates
    %w[1 2].each do |failing_worker|
      sibling_worker = (failing_worker == "1") ? "2" : "1"
      Dir.mktmpdir do |parent|
        dir = File.join(parent, "project")
        tmp_root = File.join(parent, "tmpdir")
        pid_file = File.join(parent, "baseline_sibling.pid")
        FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
        File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")
        File.write(File.join(dir, "test_script.rb"), <<~RUBY)
          if ENV["RBYMTNTS_WORKER"] == #{sibling_worker.inspect}
            tmp_path = "#{pid_file}.\#{Process.pid}.tmp"
            File.write(tmp_path, Process.pid.to_s)
            File.rename(tmp_path, #{pid_file.inspect})
            sleep 5
          end
        RUBY

        cmd_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
        cmd_runner.define_singleton_method(:run) do |command, chdir:, timeout: nil, env: {}|
          if env["RBYMTNTS_WORKER"] == failing_worker
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
            sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            raise SecurityError, "simulated baseline non-StandardError on worker #{failing_worker}"
          end
          super(command, chdir: chdir, timeout: timeout, env: env)
        end

        previous_tmpdir = ENV["TMPDIR"]
        ENV["TMPDIR"] = tmp_root
        begin
          config = Rbymtnts::Config.load(root: dir, test_command: "#{RbConfig.ruby} test_script.rb", jobs: 2, timeout: 10.0)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          assert_raises(SecurityError) do
            Rbymtnts::Runner.new(config: config, root: dir, command_runner: cmd_runner).run
          end
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          assert_operator elapsed, :<, 3.5, "Sibling baseline must be cancelled promptly on worker #{failing_worker} SecurityError"
          assert File.file?(pid_file), "Expected sibling baseline process to start"
          refute process_alive?(Integer(File.read(pid_file).strip)), "Sibling baseline process must be killed"
          refute_predicate cmd_runner, :cancelled?, "CommandRunner cancellation state must be reset"
          assert_equal [], Dir.children(tmp_root)
        ensure
          ENV["TMPDIR"] = previous_tmpdir
        end
      end
    end
  end

  def test_only_the_first_of_several_worker_errors_cancels_siblings_and_is_raised
    [false, true].each do |mutated|
      failing_thread = Thread::Queue.new
      command_runner = ScriptedCommandRunner.new do |call|
        next passing_result if call[:mutated] != mutated

        command_runner.wait_for_both_workers(call)
        if call[:worker] == "2"
          failing_thread << Thread.current
          raise Errno::EIO, "first"
        else
          wait_until_ended(failing_thread)
          raise Errno::ENOSPC, "second"
        end
      end

      assert_raises(Errno::EIO) { run_two_workers(command_runner) }
      assert_equal [["TERM", false]], drain(command_runner.cancellations)
      assert_equal [mutated ? 2 : 0, 2], count_calls(command_runner)
    end
  end

  def test_an_interrupted_worker_stops_siblings_without_cancelling_their_running_commands
    interrupted_thread = Thread::Queue.new
    command_runner = ScriptedCommandRunner.new do |call|
      next passing_result unless call[:mutated]

      command_runner.wait_for_both_workers(call)
      if call[:worker] == "2"
        interrupted_thread << Thread.current
        raise Rbymtnts::InterruptedError.new("TERM")
      else
        wait_until_ended(interrupted_thread)
        passing_result
      end
    end

    error = assert_raises(Rbymtnts::InterruptedError) { run_two_workers(command_runner) }
    assert_equal "TERM", error.signal_name
    assert_empty drain(command_runner.cancellations)
    assert_equal [2, 2], count_calls(command_runner)
  end

  def test_a_worker_error_takes_precedence_over_an_earlier_interruption_of_a_sibling
    [false, true].each do |mutated|
      interrupted_thread = Thread::Queue.new
      command_runner = ScriptedCommandRunner.new do |call|
        next passing_result if call[:mutated] != mutated

        command_runner.wait_for_both_workers(call)
        if call[:worker] == "2"
          interrupted_thread << Thread.current
          raise Rbymtnts::InterruptedError.new("TERM")
        else
          wait_until_ended(interrupted_thread)
          raise Errno::EIO, "failed after the interruption"
        end
      end

      assert_raises(Errno::EIO) { run_two_workers(command_runner) }
      assert_equal [["TERM", false]], drain(command_runner.cancellations)
    end
  end

  def test_a_signal_takes_precedence_over_worker_script_errors
    [false, true].each do |mutated|
      progress, interrupted = progress_with_interruption_queue
      command_runner = ScriptedCommandRunner.new do |call|
        next passing_result if call[:mutated] != mutated

        command_runner.wait_for_both_workers(call)
        Process.kill("INT", Process.pid) if call[:worker] == "1"
        interrupted.pop(timeout: 10)
        raise NotImplementedError, "failed after the signal"
      end

      error = assert_raises(Rbymtnts::InterruptedError) { run_two_workers(command_runner, progress: progress) }
      assert_equal "INT", error.signal_name
    end
  end

  def test_workers_take_no_more_mutations_after_a_signal
    progress, interrupted = progress_with_interruption_queue
    command_runner = ScriptedCommandRunner.new do |call|
      if call[:mutated]
        command_runner.wait_for_both_workers(call)
        Process.kill("INT", Process.pid) if call[:worker] == "1"
        interrupted.pop(timeout: 10)
      end
      passing_result
    end

    assert_raises(Rbymtnts::InterruptedError) { run_two_workers(command_runner, progress: progress) }
    assert_equal [2, 2], count_calls(command_runner)
  end

  def test_a_dying_worker_thread_waits_for_cancelled_siblings_without_reporting_to_stderr
    [false, true].each do |mutated|
      workspace_present = Thread::Queue.new
      command_runner = ScriptedCommandRunner.new do |call|
        next passing_result if call[:mutated] != mutated

        command_runner.wait_for_both_workers(call)
        if call[:worker] == "1"
          raise SecurityError, "worker thread dies"
        else
          command_runner.cancel_requested.pop(timeout: 10)
          sleep 0.05
          workspace_present << Dir.exist?(call[:chdir])
          passing_result
        end
      end

      _out, err = capture_io do
        assert_raises(SecurityError) { run_two_workers(command_runner) }
      end
      assert_empty err
      assert_equal [true], drain(workspace_present)
      assert_equal [["TERM", false]], drain(command_runner.cancellations).uniq
      assert_equal [mutated ? 2 : 0, 2], count_calls(command_runner)
    end
  end

  def test_failing_to_start_a_worker_thread_cancels_and_waits_for_the_started_worker
    # The signal monitor takes the first thread, then each phase starts one thread per worker.
    {false => 3, true => 5}.each do |mutated, failing_thread_number|
      worker_running = Thread::Queue.new
      workspace_present = Thread::Queue.new
      command_runner = ScriptedCommandRunner.new do |call|
        if call[:mutated] == mutated
          worker_running.close
          command_runner.cancel_requested.pop(timeout: 10)
          sleep 0.05
          workspace_present << Dir.exist?(call[:chdir])
        end
        passing_result
      end
      started = 0
      fail_to_start = ->(original, *args, **kwargs, &block) {
        started += 1
        if started == failing_thread_number
          worker_running.pop(timeout: 10)
          raise ThreadError, "cannot start worker thread"
        end
        original.call(*args, **kwargs, &block)
      }

      with_singleton_override(Thread, :new, fail_to_start) do
        error = assert_raises(ThreadError) { run_two_workers(command_runner) }
        assert_equal "cannot start worker thread", error.message
      end
      assert_equal [["TERM", false]], drain(command_runner.cancellations)
      assert_equal [true], drain(workspace_present)
      assert_equal (mutated ? 1 : 0), count_calls(command_runner).first
    end
  end

  def test_run_returns_only_after_the_interruption_was_reported
    reported = false
    progress = Rbymtnts::Reporter::Progress.new(StringIO.new)
    progress.define_singleton_method(:interrupted) do |_signal_name|
      sleep 0.1
      reported = true
    end
    command_runner = ScriptedCommandRunner.new do
      Process.kill("INT", Process.pid)
      command_runner.cancel_requested.pop(timeout: 10)
      passing_result
    end

    assert_raises(Rbymtnts::InterruptedError) { run_two_workers(command_runner, progress: progress) }
    assert reported
  end

  def test_a_failure_to_report_the_interruption_does_not_replace_it
    progress = Rbymtnts::Reporter::Progress.new(StringIO.new)
    progress.define_singleton_method(:interrupted) { |_signal_name| raise "cannot report" }
    command_runner = ScriptedCommandRunner.new do
      Process.kill("INT", Process.pid)
      command_runner.cancel_requested.pop(timeout: 10)
      passing_result
    end

    _out, err = capture_io do
      assert_raises(Rbymtnts::InterruptedError) { run_two_workers(command_runner, progress: progress) }
    end
    assert_empty err
  end

  def test_a_failure_to_cancel_running_commands_does_not_replace_the_interruption
    command_runner = ScriptedCommandRunner.new do
      Process.kill("INT", Process.pid)
      command_runner.cancel_requested.pop(timeout: 10)
      passing_result
    end
    command_runner.define_singleton_method(:cancel) do |signal_name:, force:|
      super(signal_name: signal_name, force: force)
      raise "cannot cancel"
    end

    _out, err = capture_io do
      assert_raises(Rbymtnts::InterruptedError) { run_two_workers(command_runner) }
    end
    assert_empty err
  end

  def test_run_leaves_no_open_io
    before = ObjectSpace.each_object(IO).to_a
    run_two_workers(ScriptedCommandRunner.new { passing_result })
    opened = ObjectSpace.each_object(IO).to_a - before

    assert_empty opened.reject(&:closed?)
  end

  def test_cancels_before_opening_additional_worker_workspaces
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\n")

      open_calls = 0
      clone_calls = 0
      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        with_singleton_override(Rbymtnts::Workspace, :open, ->(original_open, *args, **kwargs, &block) {
          open_calls += 1
          ws = original_open.call(*args, **kwargs, &block)
          Process.kill("INT", Process.pid) if open_calls == 1
          ws
        }) do
          with_singleton_override(Rbymtnts::Workspace, :clone_from, ->(original_clone_from, *args, **kwargs, &block) {
            clone_calls += 1
            original_clone_from.call(*args, **kwargs, &block)
          }) do
            stub = StubCommandRunner.new([])
            config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 3)
            err = assert_raises(Rbymtnts::InterruptedError) do
              Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run
            end
            assert_equal "INT", err.signal_name
            assert_equal 1, open_calls, "Must not start additional workspaces after cancellation"
            assert_equal 0, clone_calls, "Must not start clone_from after cancellation"
            assert_equal 0, stub.calls.size
            assert_equal [], Dir.children(tmp_root)
          end
        end
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_run_handles_readonly_dirs_files_and_special_files
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      ro_dir = File.join(dir, "lib/ro_dir")
      FileUtils.mkdir_p([ro_dir, tmp_root])
      ro_file = File.join(ro_dir, "sample.rb")
      File.write(ro_file, "def a; true; end\ndef b; false; end\n")
      File.symlink("ro_dir/sample.rb", File.join(dir, "lib/link.rb"))
      sock_path = File.join(dir, "lib/named.sock")
      server = UNIXServer.new(sock_path)
      File.chmod(0o444, ro_file)
      File.chmod(0o555, ro_dir)

      observed_dirs = []
      mutex = Mutex.new
      inspector = Object.new
      inspector.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        ws_ro_dir = File.join(chdir, "lib/ro_dir")
        ws_ro_file = File.join(ws_ro_dir, "sample.rb")
        ws_link = File.join(chdir, "lib/link.rb")
        ws_sock = File.join(chdir, "lib/named.sock")
        content = File.read(ws_ro_file)
        mutex.synchronize do
          observed_dirs << {
            chdir: chdir,
            ro_dir_mode: File.stat(ws_ro_dir).mode & 0o777,
            link_target: File.readlink(ws_link),
            sock_exists: File.exist?(ws_sock),
            mutated: content != "def a; true; end\ndef b; false; end\n"
          }
        end
        Rbymtnts::CommandRunner::Result.new(
          exit_status: (content == "def a; true; end\ndef b; false; end\n") ? 0 : 1,
          timed_out: false,
          duration: 0.01,
          stdout: "",
          stderr: ""
        )
      end

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 4)
        run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: inspector).run

        assert_predicate run_result, :passed?
        assert_equal 4, run_result.summary.killed
        assert_equal 4, observed_dirs.map { |d| d[:chdir] }.uniq.size
        assert observed_dirs.all? { |d| d[:ro_dir_mode] == 0o555 }
        assert observed_dirs.all? { |d| d[:link_target] == "ro_dir/sample.rb" }
        assert observed_dirs.none? { |d| d[:sock_exists] }
        assert_equal [], Dir.children(tmp_root)
      ensure
        ENV["TMPDIR"] = previous_tmpdir
        server.close
        File.chmod(0o755, ro_dir)
        File.chmod(0o644, ro_file)
      end
    end
  end

  def test_parallel_run_falls_back_to_copy_tree_when_cow_cp_fails
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      fake_bin = File.join(parent, "fake_bin")
      marker = File.join(parent, "cp_calls")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root, fake_bin])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\ndef c; true; end\n")

      fake_cp = File.join(fake_bin, "cp")
      File.write(fake_cp, <<~SH)
        #!/bin/sh
        echo "$$" >> #{marker.inspect}
        exit 1
      SH
      File.chmod(0o755, fake_cp)

      observed_dirs = []
      mutex = Mutex.new
      stub = Object.new
      stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
        content = File.read(File.join(chdir, "lib/sample.rb"))
        mutex.synchronize { observed_dirs << chdir }
        Rbymtnts::CommandRunner::Result.new(
          exit_status: (content == "def a; true; end\ndef b; false; end\ndef c; true; end\n") ? 0 : 1,
          timed_out: false,
          duration: 0.01,
          stdout: "",
          stderr: ""
        )
      end

      previous_tmpdir = ENV["TMPDIR"]
      previous_path = ENV["PATH"]
      ENV["TMPDIR"] = tmp_root
      ENV["PATH"] = "#{fake_bin}:#{previous_path}"
      begin
        config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 3)
        run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run

        assert_predicate run_result, :passed?
        assert_equal 6, run_result.summary.killed
        assert_equal 3, observed_dirs.uniq.size
        assert_equal 2, File.readlines(marker).size, "CoW cp must be attempted for the 2 cloned workspaces before fallback"
        assert_equal [], Dir.children(tmp_root)
      ensure
        ENV["PATH"] = previous_path
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_clone_cancellation_and_errors_leak_no_dirs_or_threads
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      fake_bin = File.join(parent, "fake_bin")
      pid_dir = File.join(parent, "pids")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root, fake_bin, pid_dir])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\ndef c; true; end\ndef d; false; end\n")

      fake_cp = File.join(fake_bin, "cp")
      File.write(fake_cp, <<~SH)
        #!/bin/sh
        echo $$ > #{pid_dir.inspect}/$$.pid
        sleep 5
      SH
      File.chmod(0o755, fake_cp)

      previous_tmpdir = ENV["TMPDIR"]
      previous_path = ENV["PATH"]
      ENV["TMPDIR"] = tmp_root
      ENV["PATH"] = "#{fake_bin}:#{previous_path}"
      begin
        # 1. SIGINT during cloning for both -j 2 (direct clone_workspace) and -j 3 (parallel clone_workspaces)
        [2, 3].each do |jobs|
          Dir.children(pid_dir).each { |name| File.delete(File.join(pid_dir, name)) }
          expected_clones = jobs - 1
          before_threads = Thread.list
          sender = Thread.new do
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
            sleep 0.02 until Dir.children(pid_dir).size >= expected_clones || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            Process.kill("INT", Process.pid) if Dir.children(pid_dir).size >= expected_clones
          end
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: jobs)
          err = assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Runner.new(config: config, root: dir, command_runner: StubCommandRunner.new([])).run
          end
          sender.join
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          assert_equal "INT", err.signal_name
          assert_operator elapsed, :<, 2.5, "Clone with jobs=#{jobs} must abort promptly on SIGINT"
          pids = Dir.children(pid_dir).map { |name| Integer(File.read(File.join(pid_dir, name)).strip) }
          assert_equal expected_clones, pids.size
          pids.each { |pid| refute process_alive?(pid), "CoW cp process #{pid} must be terminated on SIGINT" }
          assert_equal [], Dir.children(tmp_root)
          assert_empty Thread.list - before_threads
        end

        # 2. StandardError, InterruptedError, and non-StandardError during parallel cloning abort slow sibling and clean up already-finished sibling clones
        config4 = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 4)
        [
          [Errno::ENOSPC, 1],
          [Rbymtnts::InterruptedError, 1],
          [SecurityError, 1],
          [SecurityError, 3]
        ].each do |error_class, failing_slot|
          Dir.children(pid_dir).each { |name| File.delete(File.join(pid_dir, name)) }
          before_threads = Thread.list
          clone_calls = 0
          fast_done = false
          clone_mutex = Mutex.new
          with_singleton_override(Rbymtnts::Workspace, :clone_from, ->(original_clone_from, source_root, check_cancelled: nil, &block) {
            idx = clone_mutex.synchronize { clone_calls += 1 }
            if idx == failing_slot
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
              sleep 0.02 until (clone_mutex.synchronize { fast_done } && !Dir.empty?(pid_dir)) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
              if error_class == Rbymtnts::InterruptedError
                raise Rbymtnts::InterruptedError.new("TERM")
              else
                raise error_class, "simulated clone failure"
              end
            elsif idx == 2
              # Bypass slow fake cp so this sibling finishes before the failing slot raises
              ws = Rbymtnts::Workspace.open(source_root, copy_exclude: [])
              clone_mutex.synchronize { fast_done = true }
              ws
            else
              original_clone_from.call(source_root, check_cancelled: check_cancelled, &block)
            end
          }) do
            started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            assert_raises(error_class) do
              Rbymtnts::Runner.new(config: config4, root: dir, command_runner: StubCommandRunner.new([])).run
            end
            elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

            assert_operator elapsed, :<, 2.5, "Slow sibling clone must abort promptly on #{error_class} (slot #{failing_slot})"
            pids = Dir.children(pid_dir).map { |name| Integer(File.read(File.join(pid_dir, name)).strip) }
            assert_equal 1, pids.size
            pids.each { |pid| refute process_alive?(pid), "Sibling cp process #{pid} must be terminated on #{error_class}" }
            assert_equal [], Dir.children(tmp_root), "All temp dirs (including fast sibling clone) must be cleaned up on #{error_class}"
            assert_empty Thread.list - before_threads
          end
        end
      ensure
        ENV["PATH"] = previous_path
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_cleanup_recovers_when_one_cleanup_thread_cannot_start
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmp")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "true\nfalse\ntrue\n")
      config = Rbymtnts::Config.load(root: dir, test_command: "true", jobs: 3)
      before_threads = Thread.list
      all_mutations_finished = false
      progress = Rbymtnts::Reporter::Progress.new(StringIO.new)
      progress.define_singleton_method(:mutation_finished) do |completed:, total:, result:|
        super(completed: completed, total: total, result: result)
        all_mutations_finished = true if completed == total
      end
      destinations = nil
      cleanup_thread_attempts = 0
      fail_second_cleanup_thread = ->(original, *args, **kwargs, &block) {
        if all_mutations_finished
          destinations ||= Dir.children(tmp_root).map { |entry| File.join(tmp_root, entry) }
          cleanup_thread_attempts += 1
          raise ThreadError, "cannot start cleanup thread" if cleanup_thread_attempts == 2
        end
        original.call(*args, **kwargs, &block)
      }

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        with_singleton_override(Thread, :new, fail_second_cleanup_thread) do
          result = Rbymtnts::Runner.new(config: config, root: dir, progress: progress).run
          assert_equal 3, result.summary.total
        end
        assert_equal 3, cleanup_thread_attempts
        assert_equal 3, destinations.size
        destinations.each { |path| refute File.exist?(path) }
        assert_empty Dir.children(tmp_root)
        assert_empty Thread.list - before_threads
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_parallel_cleanup_errors_and_signals_still_clean_remaining_workspaces_and_leak_no_threads
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      FileUtils.mkdir_p([File.join(dir, "lib"), tmp_root])
      File.write(File.join(dir, "lib/sample.rb"), "def a; true; end\ndef b; false; end\ndef c; true; end\n")

      previous_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = tmp_root
      begin
        # 1. StandardError and non-StandardError in one workspace's cleanup still clean up sibling workspaces without double-calling the failing one
        [Errno::EIO, SecurityError].each do |error_class|
          before_threads = Thread.list
          created_workspaces = []
          failing_calls = 0
          ws_mutex = Mutex.new
          original_new = Rbymtnts::Workspace.method(:new)
          Rbymtnts::Workspace.define_singleton_method(:new) do |**kwargs|
            ws = original_new.call(**kwargs)
            idx = ws_mutex.synchronize do
              created_workspaces << ws
              created_workspaces.size
            end
            if idx == 1
              ws.define_singleton_method(:cleanup) do
                call_num = ws_mutex.synchronize { failing_calls += 1 }
                raise error_class, "simulated cleanup failure #{call_num}"
              end
            else
              ws.define_singleton_method(:cleanup) do
                sleep 0.05
                super()
              end
            end
            ws
          end

          begin
            stub = Object.new
            stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
              Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: 0.01, stdout: "", stderr: "")
            end
            config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 3)
            err = assert_raises(error_class) do
              Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run
            end

            assert_includes err.message, "simulated cleanup failure 1"
            assert_equal 1, failing_calls, "Failing workspace cleanup must not be invoked a second time in ensure"
            assert_equal 3, created_workspaces.size
            assert_equal [File.basename(created_workspaces.first.dir)], Dir.children(tmp_root)
            created_workspaces[1..].each do |ws|
              refute Dir.exist?(ws.dir), "Sibling workspace must still be removed when another cleanup raises #{error_class}"
            end
            assert_empty Thread.list - before_threads
          ensure
            Rbymtnts::Workspace.singleton_class.send(:remove_method, :new)
            created_workspaces.each { |ws| FileUtils.rm_rf(ws.dir) }
          end
        end

        # 1b. ThreadError fallback and Thread.new non-ThreadError still clean unstarted workspaces even if an unstarted cleanup fails
        runner = Rbymtnts::Runner.new(config: Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 3), root: dir)
        [
          [ThreadError, Errno::EIO, "sync fallback failure 1"],
          [ThreadError, SecurityError, "unstarted ws1 failure"],
          [SecurityError, nil, "thread creation failure"]
        ].each do |thread_err, ws1_err, expected_msg|
          before_threads = Thread.list
          ws_list = Array.new(3) { Rbymtnts::Workspace.open(dir) }
          ws0_calls = 0
          if thread_err == ThreadError
            ws_list[0].define_singleton_method(:cleanup) do
              ws0_calls += 1
              raise SecurityError, "sync fallback failure #{ws0_calls}"
            end
          end
          if ws1_err
            ws_list[1].define_singleton_method(:cleanup) { raise ws1_err, "unstarted ws1 failure" }
          end
          with_singleton_override(Thread, :new, ->(_orig, *_args, **_kwargs, &_blk) { raise thread_err, "thread creation failure" }) do
            err = assert_raises(SecurityError) { runner.send(:cleanup_workspaces, ws_list) }
            assert_includes err.message, expected_msg
          end
          if thread_err == ThreadError
            assert_equal 1, ws0_calls
            ws_list[0].instance_eval { remove_tree(@cleanup_root) }
          else
            refute Dir.exist?(ws_list[0].dir), "Workspace whose Thread.new raised non-ThreadError must be cleaned up"
          end
          if ws1_err
            ws_list[1].instance_eval { remove_tree(@cleanup_root) }
          else
            refute Dir.exist?(ws_list[1].dir)
          end
          refute Dir.exist?(ws_list[2].dir), "Remaining unstarted workspace must be cleaned up"
          assert_empty Thread.list - before_threads
        end

        # 2. SIGINT arriving during parallel cleanup finishes removing all workspaces and raises InterruptedError
        before_threads = Thread.list
        signal_sent = false
        signal_mutex = Mutex.new
        original_new = Rbymtnts::Workspace.method(:new)
        Rbymtnts::Workspace.define_singleton_method(:new) do |**kwargs|
          ws = original_new.call(**kwargs)
          ws.define_singleton_method(:cleanup) do
            should_signal = signal_mutex.synchronize do
              if signal_sent
                false
              else
                signal_sent = true
                true
              end
            end
            Process.kill("INT", Process.pid) if should_signal
            sleep 0.05
            super()
          end
          ws
        end

        begin
          stub = Object.new
          stub.define_singleton_method(:run) do |_cmd, chdir:, timeout: nil, env: {}|
            Rbymtnts::CommandRunner::Result.new(exit_status: 0, timed_out: false, duration: 0.01, stdout: "", stderr: "")
          end
          config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 3)
          err = assert_raises(Rbymtnts::InterruptedError) do
            Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run
          end
          assert_equal "INT", err.signal_name
          assert_equal [], Dir.children(tmp_root)
          assert_empty Thread.list - before_threads
        ensure
          Rbymtnts::Workspace.singleton_class.send(:remove_method, :new)
        end
      ensure
        ENV["TMPDIR"] = previous_tmpdir
      end
    end
  end

  def test_json_reporter_formats_run_result_and_list_with_all_fields
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        class Sample
          def run(x)
            if x
              true # rbymtnts:disable boolean
            end
          end
        end
      RUBY

      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.25), # baseline
        cmd_result(exit_status: 1, duration: 0.10, stdout: "out1", stderr: "err1"), # method_body -> killed
        cmd_result(exit_status: 0, duration: 0.15, stdout: "out2", stderr: "err2"), # conditional true -> survived
        cmd_result(exit_status: nil, termsig: 15, timed_out: true, duration: 2.0, stdout: "out3", stderr: "err3") # conditional false -> timeout
      ])
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", timeout: 2.0)
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub)

      list_result = runner.list
      list_json = JSON.parse(Rbymtnts::Reporter::Json.new.format_list(list_result.mutations, ignored_count: list_result.ignored_count))
      assert_equal 3, list_json["total"]
      assert_equal 1, list_json["ignored"]
      refute list_json.key?("rbymtnts_version")
      refute list_json.key?("file_digests")
      assert_equal 3, list_json["mutations"].size
      assert_equal list_result.mutations.map(&:id), list_json["mutations"].map { |m| m["id"] }
      list_json["mutations"].each { |m| assert_match(/\A[0-9a-f]{64}\z/, m["id"]) }
      assert_equal "Sample#run", list_json["mutations"].first["method_scope"]
      assert_equal "lib/sample.rb", list_json["mutations"].first["file_path"]
      refute list_json["mutations"].first.key?("exit_status")
      refute list_json["mutations"].first.key?("termsig")
      refute list_json["mutations"].first.key?("stdout_excerpt")
      refute list_json["mutations"].first.key?("stderr_excerpt")

      run_result = runner.run
      run_json = JSON.parse(Rbymtnts::Reporter::Json.new.format(run_result))
      assert_equal Rbymtnts::VERSION, run_json["rbymtnts_version"]
      expected_sample_digest = Digest::SHA256.hexdigest(File.binread(File.join(dir, "lib/sample.rb")))
      assert_equal({"lib/sample.rb" => expected_sample_digest}, run_json["file_digests"])
      assert_equal list_json["mutations"].map { |m| m["id"] }, run_json["mutations"].map { |m| m["id"] }
      assert_equal(
        {
          "total" => 3,
          "killed" => 1,
          "survived" => 1,
          "timeout" => 1,
          "ignored" => 1,
          "score" => 66.67
        },
        run_json["summary"]
      )
      assert_in_delta 0.25, run_json["baseline_duration"], 0.001
      assert_in_delta 2.0, run_json["timeout_seconds"], 0.001
      assert_equal %w[killed survived timeout], run_json["mutations"].map { |m| m["status"] }
      assert_equal [1, 0, nil], run_json["mutations"].map { |m| m["exit_status"] }
      assert_equal [nil, nil, 15], run_json["mutations"].map { |m| m["termsig"] }
      run_json["mutations"].each do |entry|
        assert entry.key?("exit_status")
        assert entry.key?("termsig")
        refute entry.key?("stdout_excerpt")
        refute entry.key?("stderr_excerpt")
      end
      run_result.results.each do |res|
        assert_nil res.stdout_excerpt
        assert_nil res.stderr_excerpt
      end
      assert_equal %w[method_body conditional conditional], run_json["mutations"].map { |m| m["mutator"] }
      assert_equal 3, run_json["mutations"][0]["start_line"]
      assert_equal 5, run_json["mutations"][0]["end_line"]
      assert_equal 3, run_json["mutations"][1]["start_line"]
      assert_equal 3, run_json["mutations"][1]["end_line"]
      assert_equal "x", run_json["mutations"][1]["original"]
      assert_equal "true", run_json["mutations"][1]["replacement"]
      assert_equal ["    if x"], run_json["mutations"][1]["before_lines"]
      assert_equal ["    if true"], run_json["mutations"][1]["after_lines"]
      assert_equal "Sample#run", run_json["mutations"][1]["method_scope"]
      assert_in_delta 0.15, run_json["mutations"][1]["duration"], 0.001

      # include_output: true records truncated stdout/stderr excerpts (including empty strings) and signal termsig
      long_stdout = "START:" + ("あ" * 2000) + ":END"
      stub_with_output = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.25), # baseline
        cmd_result(exit_status: nil, termsig: 9, duration: 0.10, stdout: long_stdout, stderr: ""), # method_body -> killed by SIGKILL
        cmd_result(exit_status: 0, duration: 0.15, stdout: "", stderr: "warn\xFF".b), # conditional true -> survived
        cmd_result(exit_status: nil, termsig: 15, timed_out: true, duration: 2.0, stdout: "loop", stderr: "err") # conditional false -> timeout
      ])
      output_config = Rbymtnts::Config.load(root: dir, test_command: "rake test", timeout: 2.0, include_output: true)
      output_run = Rbymtnts::Runner.new(config: output_config, root: dir, command_runner: stub_with_output).run
      output_json = JSON.parse(Rbymtnts::Reporter::Json.new.format(output_run))

      assert_equal [nil, 0, nil], output_json["mutations"].map { |m| m["exit_status"] }
      assert_equal [9, nil, 15], output_json["mutations"].map { |m| m["termsig"] }
      assert_operator output_json["mutations"][0]["stdout_excerpt"].bytesize, :<=, 4096
      assert_includes output_json["mutations"][0]["stdout_excerpt"], "START:"
      assert_includes output_json["mutations"][0]["stdout_excerpt"], Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
      assert_includes output_json["mutations"][0]["stdout_excerpt"], ":END"
      assert_equal "", output_json["mutations"][0]["stderr_excerpt"]
      assert_equal "", output_json["mutations"][1]["stdout_excerpt"]
      assert_equal "warn\uFFFD", output_json["mutations"][1]["stderr_excerpt"]
      assert_equal "loop", output_json["mutations"][2]["stdout_excerpt"]
      assert_equal "err", output_json["mutations"][2]["stderr_excerpt"]
      assert_predicate output_run.results.first.stdout_excerpt, :frozen?
      assert_predicate output_run.results.first.stderr_excerpt, :frozen?

      # Non-UTF-8 file_path bytes must be scrubbed so JSON generation never fails
      bad_path_mut = Rbymtnts::Mutation.new(
        file_path: "lib/bad_\xFF.rb".b,
        mutator: "boolean",
        start_offset: 0,
        end_offset: 4,
        start_line: 1,
        end_line: 1,
        original: "true",
        replacement: "false",
        before_lines: ["true"],
        after_lines: ["false"]
      )
      bad_path_json = JSON.parse(Rbymtnts::Reporter::Json.new.format_list([bad_path_mut]))
      assert_equal 0, bad_path_json["ignored"]
      assert_equal bad_path_mut.id, bad_path_json["mutations"].first["id"]
      assert_equal "lib/bad_\uFFFD.rb", bad_path_json["mutations"].first["file_path"]

      # Non-UTF-8 file_digests keys are scrubbed to valid UTF-8 in JSON output, and caller hash mutations are isolated
      raw_digests = {"lib/bad_\xFF.rb".b => expected_sample_digest}
      bad_digest_run = Rbymtnts::RunResult.new(results: [], file_digests: raw_digests)
      raw_digests["lib/other.rb"] = "0" * 64
      assert_predicate bad_digest_run.file_digests, :frozen?
      assert_equal({"lib/bad_\xFF.rb".b => expected_sample_digest}, bad_digest_run.file_digests)
      bad_digest_json = JSON.parse(Rbymtnts::Reporter::Json.new.format(bad_digest_run))
      assert_equal({"lib/bad_\uFFFD.rb" => expected_sample_digest}, bad_digest_json["file_digests"])
    end
  end

  def test_json_and_jsonl_reject_colliding_file_digest_keys_before_writing
    ["a" * 64, "b" * 64].each do |second_digest|
      digests = {"lib/\xFE.rb".b => "a" * 64, "lib/\xFF.rb".b => second_digest}
      result = Rbymtnts::RunResult.new(results: [], file_digests: digests)
      json_error = assert_raises(Rbymtnts::ExecutionError) { Rbymtnts::Reporter::Json.new.format(result) }
      assert_includes json_error.message, "same UTF-8 file_digests key"
      assert_includes json_error.message, "lib/\uFFFD.rb"

      io = StringIO.new
      jsonl_error = assert_raises(Rbymtnts::ExecutionError) do
        Rbymtnts::Reporter::Jsonl.new(io).write_header(file_digests: digests)
      end
      assert_equal json_error.message, jsonl_error.message
      assert_empty io.string
    end
  end

  def test_mutation_ids_are_stable_across_parallelism_and_other_files_and_file_digests_cover_discovered_targets
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      alpha_source = "class Alpha\n  def self.flag(x)\n    x ? true : false\n  end\nend\n"
      beta_source = "class Beta\n  def self.value\n    1 + 2\n  end\nend\n"
      empty_source = "def noop\n  nil\nend\n"
      excluded_source = "def skipped\n  true\nend\n"

      File.write(File.join(dir, "lib/alpha.rb"), alpha_source)

      run_with = lambda do |jobs:|
        stub = StubCommandRunner.new([])
        stub.define_singleton_method(:run) do |_command, chdir:, timeout: nil, env: {}|
          @calls << {chdir: chdir, timeout: timeout, env: env}
          status = (@calls.size <= jobs) ? 0 : 1
          Rbymtnts::CommandRunner::Result.new(exit_status: status, termsig: nil, timed_out: false, duration: 0.01, stdout: "", stderr: "")
        end
        config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: jobs)
        Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub).run
      end

      single_j1 = run_with.call(jobs: 1)
      single_j2 = run_with.call(jobs: 2)
      alpha_ids_j1 = single_j1.results.map { |r| r.mutation.id }
      alpha_ids_j2 = single_j2.results.map { |r| r.mutation.id }

      refute_empty alpha_ids_j1
      assert_equal alpha_ids_j1, alpha_ids_j2
      assert_equal({"lib/alpha.rb" => Digest::SHA256.hexdigest(alpha_source)}, single_j1.file_digests)

      # Adding other target files (including a 0-mutation file) and an excluded file does not change alpha's ids
      File.write(File.join(dir, "lib/beta.rb"), beta_source)
      File.write(File.join(dir, "lib/empty.rb"), empty_source)
      File.write(File.join(dir, "lib/excluded.rb"), excluded_source)
      File.write(File.join(dir, ".rbymtnts.yml"), "exclude:\n  - lib/excluded.rb\n")

      multi_j2 = run_with.call(jobs: 2)
      alpha_ids_multi = multi_j2.results
        .select { |r| r.mutation.file_path == "lib/alpha.rb" }
        .map { |r| r.mutation.id }

      assert_equal alpha_ids_j1, alpha_ids_multi
      assert_equal(
        {
          "lib/alpha.rb" => Digest::SHA256.hexdigest(alpha_source),
          "lib/beta.rb" => Digest::SHA256.hexdigest(beta_source),
          "lib/empty.rb" => Digest::SHA256.hexdigest(empty_source)
        },
        multi_j2.file_digests
      )
    end
  end

  def test_jsonl_reporter_flushes_every_record_protects_concurrent_writes_and_handles_close_errors
    # 1. Immediate flush after every header, mutation, and summary write + UTF-8 scrubbing
    events = []
    tracking_io = Object.new
    tracking_io.define_singleton_method(:write) do |str|
      events << [:write, str]
      str.bytesize
    end
    tracking_io.define_singleton_method(:flush) do
      events << [:flush]
      self
    end

    mutation = Rbymtnts::Mutation.new(
      file_path: "lib/bad_\xFF.rb".b,
      mutator: "boolean",
      start_offset: 0,
      end_offset: 4,
      start_line: 1,
      end_line: 1,
      original: "true",
      replacement: "false",
      before_lines: ["true"],
      after_lines: ["false"],
      method_scope: "Foo#bar"
    )
    mutation_result = Rbymtnts::MutationResult.new(
      mutation: mutation,
      status: :killed,
      duration: 0.25,
      exit_status: 1,
      termsig: nil,
      stdout_excerpt: "line1\nline2",
      stderr_excerpt: "err1"
    )
    run_result = Rbymtnts::RunResult.new(
      results: [mutation_result],
      ignored_count: 2,
      baseline_duration: 0.5,
      timeout: 30.0,
      file_digests: {"lib/bad_\xFF.rb".b => "a" * 64}
    )

    writer = Rbymtnts::Reporter::Jsonl.new(tracking_io)
    writer.write_header(file_digests: run_result.file_digests)
    writer.write_mutation(mutation_result)
    writer.write_summary(run_result)

    assert_equal %i[write flush write flush write flush], events.map(&:first)
    lines = events.select { |e| e.first == :write }.map(&:last)
    lines.each do |line|
      assert line.end_with?("\n")
      assert_equal 1, line.count("\n")
    end

    parsed_header, parsed_mutation, parsed_summary = lines.map { |l| JSON.parse(l) }
    assert_equal(
      {
        "type" => "header",
        "schema_version" => 1,
        "rbymtnts_version" => Rbymtnts::VERSION,
        "file_digests" => {"lib/bad_\uFFFD.rb" => "a" * 64}
      },
      parsed_header
    )
    assert_equal "mutation", parsed_mutation["type"]
    assert_equal mutation.id, parsed_mutation["id"]
    assert_equal "lib/bad_\uFFFD.rb", parsed_mutation["file_path"]
    assert_equal "line1\nline2", parsed_mutation["stdout_excerpt"]
    assert_equal "err1", parsed_mutation["stderr_excerpt"]
    assert_equal(
      {
        "type" => "summary",
        "total" => 1,
        "killed" => 1,
        "survived" => 0,
        "timeout" => 0,
        "ignored" => 2,
        "score" => 100.0,
        "baseline_duration" => 0.5,
        "timeout_seconds" => 30.0
      },
      parsed_summary
    )

    # 2. Mutex protection under concurrent writes to a non-atomic IO
    chunked_buffer = +""
    chunked_io = Object.new
    chunked_io.define_singleton_method(:write) do |str|
      mid = str.bytesize / 2
      chunked_buffer << str.byteslice(0, mid)
      Thread.pass
      chunked_buffer << str.byteslice(mid, str.bytesize - mid)
      str.bytesize
    end
    chunked_io.define_singleton_method(:flush) { self }

    concurrent_writer = Rbymtnts::Reporter::Jsonl.new(chunked_io)
    threads = 8.times.map do |t|
      Thread.new do
        15.times do |i|
          res = Rbymtnts::MutationResult.new(
            mutation: mutation,
            status: :killed,
            duration: (t * 100 + i).to_f,
            exit_status: t,
            termsig: nil,
            stdout_excerpt: "t#{t}-i#{i}-#{"あ" * 100}"
          )
          concurrent_writer.write_mutation(res)
        end
      end
    end
    threads.each(&:join)

    parsed_concurrent = chunked_buffer.lines.map { |l| JSON.parse(l) }
    assert_equal 120, parsed_concurrent.size
    parsed_concurrent.each { |rec| assert_equal "mutation", rec["type"] }

    # 3. Jsonl.open closes file, propagates close errors on normal exit, and preserves original errors on failure
    Dir.mktmpdir do |dir|
      path = File.join(dir, "out.jsonl")
      opened_mode = nil
      close_called = false

      fake_io_ok = Object.new
      fake_io_ok.define_singleton_method(:closed?) { close_called }
      fake_io_ok.define_singleton_method(:write) { |s| s.bytesize }
      fake_io_ok.define_singleton_method(:flush) { self }
      fake_io_ok.define_singleton_method(:close) do
        close_called = true
        raise Errno::ENOSPC, "disk full on close"
      end

      with_singleton_override(File, :open, ->(_orig, p, mode = "r", **kwargs) {
        opened_mode = [p, mode]
        fake_io_ok
      }) do
        assert_raises(Errno::ENOSPC) do
          Rbymtnts::Reporter::Jsonl.open(path) { |_w| :ok }
        end
      end
      assert_equal [path, "wb"], opened_mode
      assert close_called

      close_called_on_err = false
      fake_io_err = Object.new
      fake_io_err.define_singleton_method(:closed?) { close_called_on_err }
      fake_io_err.define_singleton_method(:close) do
        close_called_on_err = true
        raise IOError, "secondary close failure"
      end

      with_singleton_override(File, :open, ->(_orig, _p, _mode = "r", **kwargs) { fake_io_err }) do
        err = assert_raises(Rbymtnts::BaselineError) do
          Rbymtnts::Reporter::Jsonl.open(path) { |_w| raise Rbymtnts::BaselineError, "primary failure" }
        end
        assert_equal "primary failure", err.message
      end
      assert close_called_on_err
    end
  end

  def test_runner_propagates_jsonl_write_io_and_system_call_errors_in_sequential_and_parallel_modes
    [1, 2].each do |jobs|
      [
        [:write, IOError.new("closed stream")],
        [:write, Errno::ENOSPC.new("No space left on device")],
        [:flush, IOError.new("broken pipe on flush")],
        [:flush, Errno::ENOSPC.new("No space left on flush")]
      ].each do |fail_stage, write_error|
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, "lib"))
          File.write(File.join(dir, "lib/sample.rb"), "def a\n  true\nend\ndef b\n  false\nend\n")

          workspaces_created = []
          stub = StubCommandRunner.new([])
          stub.define_singleton_method(:run) do |_command, chdir:, timeout: nil, env: {}|
            @calls << chdir
            workspaces_created << chdir unless workspaces_created.include?(chdir)
            status = (@calls.size <= jobs) ? 0 : 1
            Rbymtnts::CommandRunner::Result.new(exit_status: status, termsig: nil, timed_out: false, duration: 0.01, stdout: "", stderr: "")
          end

          records = []
          write_calls = 0
          failing_io = Object.new
          failing_io.define_singleton_method(:write) do |line|
            write_calls += 1
            raise write_error if fail_stage == :write && write_calls >= 2

            records << line
            line.bytesize
          end
          failing_io.define_singleton_method(:flush) do
            raise write_error if fail_stage == :flush && write_calls >= 2

            self
          end

          jsonl_writer = Rbymtnts::Reporter::Jsonl.new(failing_io)
          config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: jobs)
          runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub, jsonl: jsonl_writer)

          raised = assert_raises(write_error.class) { runner.run }
          assert_equal write_error.message, raised.message
          parsed = records.map { |line| JSON.parse(line) }
          assert_equal "header", parsed.first["type"]
          refute parsed.any? { |rec| rec["type"] == "summary" }
          refute_empty workspaces_created
          workspaces_created.each do |ws_dir|
            refute Dir.exist?(ws_dir), "Workspace #{ws_dir} must be cleaned up after JSONL write error"
          end
        end
      end
    end
  end

  def test_runner_cancels_before_jsonl_header_when_interrupted_during_discovery
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      generator = Rbymtnts::Generator.for_mutators(config.generator_mutators)
      generator.define_singleton_method(:generate_filtered) do |*args, **kwargs, &block|
        mutations = super(*args, **kwargs, &block)
        Process.kill("INT", Process.pid)
        mutations
      end
      io = StringIO.new
      runner = Rbymtnts::Runner.new(config: config, root: dir, generator: generator, jsonl: Rbymtnts::Reporter::Jsonl.new(io))

      assert_raises(Rbymtnts::InterruptedError) { runner.run }
      assert_empty io.string
    end
  end

  def test_runner_cancels_before_empty_summary_when_interrupted_during_jsonl_header
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", only_ids: [])
      io = StringIO.new
      writer = Rbymtnts::Reporter::Jsonl.new(io)
      writer.define_singleton_method(:write_header) do |file_digests:|
        super(file_digests: file_digests)
        Process.kill("INT", Process.pid)
      end
      runner = Rbymtnts::Runner.new(config: config, root: dir, jsonl: writer)

      assert_raises(Rbymtnts::InterruptedError) { runner.run }
      assert_equal ["header"], io.string.lines.map { |line| JSON.parse(line).fetch("type") }
    end
  end

  def test_summary_write_failure_propagates_after_the_last_mutation
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test")
      stub = StubCommandRunner.new(Array.new(3) { cmd_result(exit_status: 0, duration: 0.01) })
      io = StringIO.new
      writer = Rbymtnts::Reporter::Jsonl.new(io)
      writer.define_singleton_method(:write_summary) { |_result| raise Errno::ENOSPC }
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub, jsonl: writer)

      assert_raises(Errno::ENOSPC) { runner.run }
      assert_equal %w[header mutation mutation], io.string.lines.map { |line| JSON.parse(line).fetch("type") }
    end
  end

  def test_runner_skips_jsonl_summary_when_interrupted_during_workspace_cleanup
    Dir.mktmpdir do |dir|
      create_sample_file(dir)
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.01),
        cmd_result(exit_status: 1, duration: 0.01),
        cmd_result(exit_status: 1, duration: 0.01)
      ])
      io = StringIO.new
      jsonl_writer = Rbymtnts::Reporter::Jsonl.new(io)
      config = Rbymtnts::Config.load(root: dir, test_command: "rake test", jobs: 1)
      runner = Rbymtnts::Runner.new(config: config, root: dir, command_runner: stub, jsonl: jsonl_writer)

      original_cleanup = runner.method(:cleanup_workspaces)
      runner.define_singleton_method(:cleanup_workspaces) do |workspaces|
        original_cleanup.call(workspaces)
        @signal_mutex.synchronize { @interrupted_signal = "INT" }
      end

      assert_raises(Rbymtnts::InterruptedError) { runner.run }

      records = io.string.lines.map { |line| JSON.parse(line) }
      assert_equal %w[header mutation mutation], records.map { |rec| rec["type"] }
    end
  end

  def test_line_range_filtering_union_full_file_mix_and_diff_intersection
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        FileUtils.mkdir_p(File.join(dir, "lib"))
        File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
          class Sample
            def compute(a, b)
              x = a + 1
              y = b + 2
              x + y
            end

            def flag
              true
            end
          end
        RUBY
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Single line (line 9: `true`)
        single_cfg = Rbymtnts::Config.load(root: dir, list: true, paths: ["lib/sample.rb:9"])
        single_list = Rbymtnts::Runner.new(config: single_cfg, root: dir).list
        assert_equal 0, single_list.unmatched_id_count
        assert_equal(
          [["lib/sample.rb", 9, 9, "method_body"], ["lib/sample.rb", 9, 9, "boolean"]],
          single_list.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        )

        # 2. Range + union across multiple specs for the same file (lines 3-3 and line 9)
        union_cfg = Rbymtnts::Config.load(root: dir, list: true, paths: ["lib/sample.rb:3", "./lib/sample.rb:9-9"])
        union_list = Rbymtnts::Runner.new(config: union_cfg, root: dir).list
        assert_equal(
          [
            ["lib/sample.rb", 3, 5, "method_body"],
            ["lib/sample.rb", 3, 3, "arithmetic"],
            ["lib/sample.rb", 3, 3, "numeric_literal"],
            ["lib/sample.rb", 3, 3, "numeric_boundary"],
            ["lib/sample.rb", 9, 9, "method_body"],
            ["lib/sample.rb", 9, 9, "boolean"]
          ],
          union_list.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        )

        # 3. Full-file path mixed with range resolves to :all
        all_cfg = Rbymtnts::Config.load(root: dir, list: true, paths: ["lib/sample.rb:9", "lib/sample.rb"])
        plain_cfg = Rbymtnts::Config.load(root: dir, list: true, paths: ["lib/sample.rb"])
        assert_equal(
          Rbymtnts::Runner.new(config: plain_cfg, root: dir).list.mutations.map(&:id),
          Rbymtnts::Runner.new(config: all_cfg, root: dir).list.mutations.map(&:id)
        )

        # 4. --base intersection: modify line 4 (`b + 20`) and line 9 (`false`), add untracked file
        File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
          class Sample
            def compute(a, b)
              x = a + 1
              y = b + 20
              x + y
            end

            def flag
              false
            end
          end
        RUBY
        File.write(File.join(dir, "lib/untracked.rb"), "def u\n  a = true\n  b = false\n  a\nend\n")

        # Overlap on line 4 only (range 3-4 intersects diff {4, 9} -> {4})
        overlap_cfg = Rbymtnts::Config.load(root: dir, list: true, base: "main", paths: ["lib/sample.rb:3-4"])
        overlap_list = Rbymtnts::Runner.new(config: overlap_cfg, root: dir).list
        assert_equal(
          [
            ["lib/sample.rb", 3, 5, "method_body"],
            ["lib/sample.rb", 4, 4, "arithmetic"],
            ["lib/sample.rb", 4, 4, "numeric_literal"],
            ["lib/sample.rb", 4, 4, "numeric_boundary"],
            ["lib/sample.rb", 4, 4, "numeric_boundary"]
          ],
          overlap_list.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        )

        # Disjoint range on line 3 (diff is {4, 9}): even though method_body spans 3..5,
        # intersection of [3..3] and [4..4, 9..9] is [] -> 0 mutations and skips baseline!
        disjoint_cfg = Rbymtnts::Config.load(
          root: dir,
          test_command: "rake test",
          base: "main",
          paths: ["lib/sample.rb:3"]
        )
        stub = StubCommandRunner.new([])
        disjoint_list = Rbymtnts::Runner.new(config: disjoint_cfg, root: dir).list
        assert_equal [], disjoint_list.mutations
        disjoint_run = Rbymtnts::Runner.new(config: disjoint_cfg, root: dir, command_runner: stub).run
        assert_equal 0, stub.calls.size
        assert_equal 0, disjoint_run.summary.total
        assert_equal 0, disjoint_run.unmatched_id_count
        assert_predicate disjoint_run, :passed?

        # Untracked file with line range intersects :all with [2..2] -> only line 2
        untracked_range_cfg = Rbymtnts::Config.load(
          root: dir,
          list: true,
          base: "main",
          paths: ["lib/untracked.rb:2"]
        )
        untracked_range_list = Rbymtnts::Runner.new(config: untracked_range_cfg, root: dir).list
        assert_equal(
          [
            ["lib/untracked.rb", 2, 4, "method_body"],
            ["lib/untracked.rb", 2, 2, "boolean"]
          ],
          untracked_range_list.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        )

        # Untracked file without line range -> all lines
        untracked_all_cfg = Rbymtnts::Config.load(
          root: dir,
          list: true,
          base: "main",
          paths: ["lib/untracked.rb"]
        )
        untracked_all_list = Rbymtnts::Runner.new(config: untracked_all_cfg, root: dir).list
        assert_equal(
          [
            ["lib/untracked.rb", 2, 4, "method_body"],
            ["lib/untracked.rb", 2, 2, "boolean"],
            ["lib/untracked.rb", 3, 3, "boolean"]
          ],
          untracked_all_list.mutations.map { |m| [m.file_path, m.start_line, m.end_line, m.mutator] }
        )
      end
    end
  end

  def test_only_ids_filters_after_ignores_tracks_unmatched_and_handles_empty_filter
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      source = <<~RUBY
        def work
          a = true
          b = false # rbymtnts:disable boolean
          a || b
        end
      RUBY
      File.write(File.join(dir, "lib/work.rb"), source)

      # Collect all mutations without ignores to grab the ignored mutation's ID too
      raw_mutations = Rbymtnts::Generator.new.generate("lib/work.rb", source)
      ignored_bool = raw_mutations.find { |m| m.start_line == 3 && m.mutator == "boolean" }
      active_bool = raw_mutations.find { |m| m.start_line == 2 && m.mutator == "boolean" }
      logical_mut = raw_mutations.find { |m| m.start_line == 4 && m.mutator == "logical" }
      missing_id = "0" * 64

      # Filter requesting 2 active IDs + 1 ignored ID + 1 nonexistent ID
      list_cfg = Rbymtnts::Config.load(
        root: dir,
        list: true,
        paths: ["lib/work.rb"],
        only_ids: [logical_mut.id, active_bool.id, ignored_bool.id, missing_id]
      )
      list_result = Rbymtnts::Runner.new(config: list_cfg, root: dir).list
      # Discovery order preserved (line 2 before line 4), ignored_count preserved (1), unmatched = 2
      assert_equal [active_bool.id, logical_mut.id], list_result.mutations.map(&:id)
      assert_equal 1, list_result.ignored_count
      assert_equal 2, list_result.unmatched_id_count

      # Run mode executes only matched IDs (parallel jobs: 2) and preserves file_digests & unmatched_id_count
      stub = StubCommandRunner.new([
        cmd_result(exit_status: 0, duration: 0.1),
        cmd_result(exit_status: 0, duration: 0.1),
        cmd_result(exit_status: 1, duration: 0.1),
        cmd_result(exit_status: 0, duration: 0.1)
      ])
      run_cfg = Rbymtnts::Config.load(
        root: dir,
        test_command: "rake test",
        jobs: 2,
        paths: ["lib/work.rb"],
        only_ids: [logical_mut.id, active_bool.id, ignored_bool.id]
      )
      run_result = Rbymtnts::Runner.new(config: run_cfg, root: dir, command_runner: stub).run
      assert_equal [active_bool.id, logical_mut.id], run_result.results.map { |r| r.mutation.id }
      assert_equal 1, run_result.ignored_count
      assert_equal 1, run_result.unmatched_id_count
      assert_equal({"lib/work.rb" => Digest::SHA256.hexdigest(source)}, run_result.file_digests)

      # Empty only_ids: [] produces 0 active mutations, skips baseline, unmatched = 0
      empty_stub = StubCommandRunner.new([])
      empty_cfg = Rbymtnts::Config.load(
        root: dir,
        test_command: "rake test",
        paths: ["lib/work.rb"],
        only_ids: []
      )
      empty_result = Rbymtnts::Runner.new(config: empty_cfg, root: dir, command_runner: empty_stub).run
      assert_equal 0, empty_stub.calls.size
      assert_equal 0, empty_result.summary.total
      assert_equal 1, empty_result.ignored_count
      assert_equal 0, empty_result.unmatched_id_count

      # All requested IDs unmatched (0 active mutations) skips baseline while propagating unmatched_id_count
      unmatched_stub = StubCommandRunner.new([])
      unmatched_cfg = Rbymtnts::Config.load(
        root: dir,
        test_command: "rake test",
        paths: ["lib/work.rb"],
        only_ids: [ignored_bool.id, missing_id]
      )
      unmatched_result = Rbymtnts::Runner.new(config: unmatched_cfg, root: dir, command_runner: unmatched_stub).run
      assert_equal 0, unmatched_stub.calls.size
      assert_equal 0, unmatched_result.summary.total
      assert_equal 1, unmatched_result.ignored_count
      assert_equal 2, unmatched_result.unmatched_id_count
      assert_predicate unmatched_result, :passed?
    end
  end

  def test_json_reporter_format_list_validates_ignored_mutations_count
    mutation = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/a.rb", "true\n").first
    ignored = Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "disabled_mutator")

    inferred = JSON.parse(Rbymtnts::Reporter::Json.new.format_list([], ignored_mutations: [ignored]))
    assert_equal 1, inferred["ignored"]
    assert_equal 1, inferred["ignored_mutations"].size
    assert_equal "disabled_mutator", inferred["ignored_mutations"].first["ignore_source"]

    mismatch_err = assert_raises(ArgumentError) do
      Rbymtnts::Reporter::Json.new.format_list([], ignored_count: 2, ignored_mutations: [ignored])
    end
    assert_equal "ignored_mutations size (1) must match ignored_count (2)", mismatch_err.message

    assert_equal "Total: 0 mutations (ignored: 0)\n", Rbymtnts::Reporter::Text.new.format_list([])
    assert_equal "Total: 0 mutations (ignored: 1)\n", Rbymtnts::Reporter::Text.new.format_list([], ignored_mutations: [ignored])
    text_mismatch_err = assert_raises(ArgumentError) do
      Rbymtnts::Reporter::Text.new.format_list([], ignored_count: 2, ignored_mutations: [ignored])
    end
    assert_equal "ignored_mutations size (1) must match ignored_count (2)", text_mismatch_err.message
  end

  def test_test_commands_group_mutations_by_command_and_use_a_timeout_per_command
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 2, "lib/c.rb" => 1, "lib/other.rb" => 1) do |dir|
      # a and c share a command; b, which comes between them, does not.
      durations = {"test ac" => 2.0, "test b" => 10.0, "test all" => 20.0}
      runner_stub = SourceAwareCommandRunner.new do |call|
        duration = durations.fetch(call[:command])
        durations["test b"] = 12.0 if call[:command] == "test b"
        cmd_result(exit_status: (call[:mutated] && call[:command] != "test b") ? 1 : 0, duration: duration)
      end
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: test all
        test_commands:
          - {path: "lib/[ac].rb", test_command: test ac}
          - {path: lib/b.rb, test_command: test b}
      YAML
      err_io = StringIO.new
      jsonl_io = StringIO.new
      run_result = Rbymtnts::Runner.new(
        config: Rbymtnts::Config.load(root: dir),
        root: dir,
        command_runner: runner_stub,
        progress: Rbymtnts::Reporter::Progress.new(err_io),
        jsonl: Rbymtnts::Reporter::Jsonl.new(jsonl_io)
      ).run

      assert_equal(
        [
          ["test all", nil, false], ["test b", nil, false], ["test ac", nil, false],
          ["test ac", 30.0, true], ["test ac", 30.0, true],
          ["test b", 100.0, false], ["test b", 60.0, true], ["test b", 60.0, true],
          ["test all", 100.0, false], ["test all", 100.0, true]
        ],
        runner_stub.calls.map { |call| call.values_at(:command, :timeout, :mutated) }
      )
      assert_equal(
        [["lib/a.rb", :killed], ["lib/b.rb", :survived], ["lib/b.rb", :survived], ["lib/c.rb", :killed], ["lib/other.rb", :killed]],
        run_result.results.map { |result| [result.mutation.file_path, result.status] }
      )
      assert_equal %w[1/5 2/5 3/5 4/5 5/5], err_io.string.scan(/^\[(\d\/\d)\]/).flatten
      assert_equal(
        "Baseline passed for 3 test commands (slowest: 20.00s, longest timeout: 100.00s). Running 5 mutations with 1 worker...",
        err_io.string.lines[1].chomp
      )

      expected = [
        {"test_command" => "test ac", "file_paths" => %w[lib/a.rb lib/c.rb], "baseline_duration" => 2.0, "timeout_seconds" => 30.0},
        {"test_command" => "test b", "file_paths" => %w[lib/b.rb], "baseline_duration" => 12.0, "timeout_seconds" => 60.0},
        {"test_command" => "test all", "file_paths" => %w[lib/other.rb], "baseline_duration" => 20.0, "timeout_seconds" => 100.0}
      ]
      json = JSON.parse(Rbymtnts::Reporter::Json.new.format(run_result))
      summary = JSON.parse(jsonl_io.string.lines.last)
      [json, summary].each do |payload|
        assert_equal expected, payload.fetch("test_commands")
        assert_equal 20.0, payload.fetch("baseline_duration")
        assert_equal 100.0, payload.fetch("timeout_seconds")
      end
    end
  end

  def test_test_commands_split_baselines_and_keep_separate_timeouts_across_workers
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 1, "lib/c.rb" => 1) do |dir|
      durations = {"test a" => 8.0, "test b" => 20.0, "test c" => 1.0}
      runner_stub = SourceAwareCommandRunner.new do |call|
        cmd_result(exit_status: call[:mutated] ? 1 : 0, duration: durations.fetch(call[:command]))
      end
      run_result = run_with_name_rule(dir, runner_stub, jobs: 2)

      upfront = runner_stub.calls.take_while { |call| !call[:mutated] }.first(3)
      assert_equal [["test a", "1", nil], ["test b", "2", nil], ["test c", "1", nil]], upfront.map { |call| call.values_at(:command, :worker, :timeout) }.sort_by(&:first)
      mutants = runner_stub.calls.select { |call| call[:mutated] }
      assert_equal({"test a" => 40.0, "test b" => 100.0, "test c" => 30.0}, mutants.to_h { |call| call.values_at(:command, :timeout) })
      assert_equal %w[lib/a.rb lib/b.rb lib/c.rb], run_result.results.map { |result| result.mutation.file_path }
    end
  end

  def test_worker_runs_its_own_baseline_before_sharing_another_command
    [
      {helper: "1", helped: "2", command: "test b", counts: {"lib/a.rb" => 1, "lib/b.rb" => 4}},
      {helper: "2", helped: "1", command: "test a", counts: {"lib/a.rb" => 4, "lib/b.rb" => 1}}
    ].product([[20.0, 100.0], [6.0, 40.0]]).each do |scenario, (shared_duration, timeout)|
      with_test_commands_project(scenario[:counts]) do |dir|
        runner_stub = sharing_command_runner(scenario) do |call, shared_baseline|
          cmd_result(exit_status: call[:mutated] ? 1 : 0, duration: shared_baseline ? shared_duration : 8.0)
        end
        run_result = run_with_name_rule(dir, runner_stub, jobs: 2)

        helper_calls = runner_stub.calls.select { |call| call[:worker] == scenario[:helper] && call[:command] == scenario[:command] }
        assert_equal [false] + [true] * (helper_calls.size - 1), helper_calls.map { |call| call[:mutated] }
        assert_operator helper_calls.size, :>, 1
        # A slower baseline on this worker must leave its mutations the same margin as elsewhere.
        assert_equal [40.0] + [timeout] * (helper_calls.size - 1), helper_calls.map { |call| call[:timeout] }
        assert_equal 3, runner_stub.calls.count { |call| !call[:mutated] }
        assert_equal [40.0, timeout], run_result.test_commands.map(&:timeout).sort
        assert_equal [[shared_duration, 8.0].max, timeout], [run_result.baseline_duration, run_result.timeout]
        assert_equal [:killed] * 5, run_result.results.map(&:status)
      end
    end
  end

  def test_repeated_baseline_is_limited_by_the_longest_timeout_of_all_commands
    scenario = {helper: "1", helped: "2", command: "test b"}
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 4) do |dir|
      runner_stub = sharing_command_runner(scenario) do |call, _shared_baseline|
        cmd_result(exit_status: call[:mutated] ? 1 : 0, duration: (call[:command] == "test a") ? 34.0 : 0.5)
      end
      run_with_name_rule(dir, runner_stub, jobs: 2)

      repeated = runner_stub.calls.find { |call| call[:worker] == "1" && call[:command] == "test b" }
      assert_equal [false, 170.0], repeated.values_at(:mutated, :timeout)
    end
  end

  def test_state_left_by_mutations_of_another_command_stops_the_run_instead_of_killing_mutations
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 1, "lib/c.rb" => 1) do |dir|
      {
        1 => ["", ["test c", "test b", "test a", "test a", "test b"]],
        2 => [" on worker 1", ["test c", "test a", "test a", "test c"]]
      }.each do |jobs, (worker_label, commands)|
        dirty_workers = []
        switched = Thread::Queue.new
        runner_stub = SourceAwareCommandRunner.new do |call|
          dirty = dirty_workers.include?(call[:worker])
          dirty_workers << call[:worker] if call[:mutated] && call[:command] == "test a"
          # Keeps worker 2 from taking over the command that worker 1 must switch to.
          switched.close if dirty
          switched.pop(timeout: 10) if call[:mutated] && call[:worker] == "2"
          cmd_result(exit_status: (dirty || call[:mutated]) ? 1 : 0, duration: 0.1)
        end

        error = assert_raises(Rbymtnts::BaselineError) { run_with_name_rule(dir, runner_stub, jobs: jobs) }
        assert_equal(
          "Baseline test command failed#{worker_label} after running other test commands (exited with status 1): #{commands.last}",
          error.message
        )
        assert_equal commands, runner_stub.calls.select { |call| call[:worker] == "1" }.map { |call| call[:command] }
      end
    end
  end

  def test_state_left_by_another_baseline_stops_the_run_instead_of_killing_mutations
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 1, "lib/c.rb" => 1) do |dir|
      {1 => "", 2 => " on worker 1"}.each do |jobs, worker_label|
        dirty_workers = []
        runner_stub = SourceAwareCommandRunner.new do |call|
          dirty = call[:command] == "test a" && dirty_workers.include?(call[:worker])
          dirty_workers << call[:worker] if call[:command] == "test c"
          cmd_result(exit_status: (dirty || call[:mutated]) ? 1 : 0, duration: 0.1)
        end

        error = assert_raises(Rbymtnts::BaselineError) { run_with_name_rule(dir, runner_stub, jobs: jobs) }
        assert_equal "Baseline test command failed#{worker_label} (exited with status 1): test a", error.message
        refute runner_stub.calls.any? { |call| call[:mutated] }
      end
    end
  end

  def test_parallel_baselines_use_the_configured_timeout_and_each_workers_own_workspace
    with_test_commands_project("lib/a.rb" => 2) do |dir|
      runner_stub = SourceAwareCommandRunner.new { |call| cmd_result(exit_status: call[:mutated] ? 1 : 0, duration: 0.1) }
      run_with_name_rule(dir, runner_stub, jobs: 2, timeout: 7.0)

      baselines = runner_stub.calls.reject { |call| call[:mutated] }
      assert_equal [["1", 7.0], ["2", 7.0]], baselines.map { |call| call.values_at(:worker, :timeout) }.sort
      assert_equal 2, baselines.map { |call| call[:chdir] }.uniq.size
    end
  end

  def test_baseline_failure_while_sharing_a_command_stops_the_run
    scenario = {helper: "1", helped: "2", command: "test b"}
    [
      [cmd_result(exit_status: 1, duration: 0.1), nil, "exited with status 1"],
      [cmd_result(exit_status: nil, timed_out: true, duration: 30.0), nil, "timed out after 30.0s"],
      [cmd_result(exit_status: nil, timed_out: true, duration: 7.0), 7.0, "timed out after 7.0s"]
    ].each do |failure, timeout, reason|
      with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 4) do |dir|
        runner_stub = sharing_command_runner(scenario) do |call, shared_baseline|
          if shared_baseline
            failure
          else
            cmd_result(exit_status: call[:mutated] ? 1 : 0, duration: 0.1)
          end
        end
        jsonl_path = File.join(dir, "out.jsonl")

        error = assert_raises(Rbymtnts::BaselineError) do
          run_with_name_rule(dir, runner_stub, jobs: 2, timeout: timeout, output_jsonl: jsonl_path)
        end
        assert_equal "Baseline test command failed on worker 1 after running other test commands (#{reason}): test b", error.message
        refute runner_stub.calls.any? { |call| call[:worker] == "1" && call[:command] == "test b" && call[:mutated] }
        runner_stub.calls.each { |call| refute Dir.exist?(call[:chdir]) }
        records = File.readlines(jsonl_path).map { |line| JSON.parse(line) }
        assert_equal ["header", "mutation"], records.map { |record| record["type"] }.uniq
        assert_includes records.map { |record| record["file_path"] }, "lib/a.rb"
      end
    end
  end

  def test_failing_baseline_of_one_test_command_stops_before_any_mutation
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 1, "lib/c.rb" => 1, "lib/d.rb" => 1) do |dir|
      [1, 2].each do |jobs|
        runner_stub = SourceAwareCommandRunner.new do |call|
          cmd_result(exit_status: (call[:command] == "test c") ? 1 : 0, duration: 0.1)
        end
        error = assert_raises(Rbymtnts::BaselineError) { run_with_name_rule(dir, runner_stub, jobs: jobs) }

        assert_match(/exited with status 1\): test c\z/, error.message)
        refute runner_stub.calls.any? { |call| call[:mutated] }
        refute_includes runner_stub.calls.map { |call| call[:command] }, "test a"
      end
    end
  end

  def test_files_without_an_applicable_test_command_stop_the_run_before_the_baseline
    with_test_commands_project("lib/a.rb" => 1, "lib/b.rb" => 1, "lib/c.rb" => 1, "lib/empty.rb" => 0) do |dir|
      runner_stub = SourceAwareCommandRunner.new { flunk "must not run tests" }
      jsonl_path = File.join(dir, "out.jsonl")
      File.write(File.join(dir, ".rbymtnts.yml"), "test_commands: [{path: lib/b.rb, test_command: test b}]")
      config = Rbymtnts::Config.load(root: dir, output_jsonl: jsonl_path)

      error = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Runner.new(config: config, root: dir, command_runner: runner_stub).run }
      assert_equal(
        "No test_commands rule applies to these files (add a rule, set test_command as the fallback, or exclude them):\n" \
        "  lib/a.rb\n  lib/c.rb",
        error.message
      )
      assert_equal ["header"], File.readlines(jsonl_path).map { |line| JSON.parse(line).fetch("type") }
    end
  end

  def test_json_reporter_scrubs_invalid_bytes_in_test_commands
    run_result = Rbymtnts::RunResult.new(
      results: [],
      test_commands: [
        Rbymtnts::TestCommandResult.new(test_command: "test 'a\xFF'", file_paths: ["lib/a\xFF.rb"], baseline_duration: 1.0, timeout: 30.0)
      ]
    )

    item = JSON.parse(Rbymtnts::Reporter::Json.new.format(run_result)).fetch("test_commands").first
    assert_equal ["test 'a\uFFFD'", ["lib/a\uFFFD.rb"]], item.values_at("test_command", "file_paths")
  end

  def test_test_commands_are_reported_only_when_configured
    with_test_commands_project("lib/empty.rb" => 0) do |dir|
      runner_stub = SourceAwareCommandRunner.new { flunk "must not run tests" }
      assert_equal [], run_with_name_rule(dir, runner_stub, jobs: 1).test_commands

      config = Rbymtnts::Config.load(root: dir, test_command: "rake")
      run_result = Rbymtnts::Runner.new(config: config, root: dir, command_runner: runner_stub).run
      assert_nil run_result.test_commands
      refute_includes JSON.parse(Rbymtnts::Reporter::Json.new.format(run_result)), "test_commands"
    end
  end

  private

  def create_sample_file(dir)
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "lib/sample.rb"), "def flag\n  true\nend\n")
  end

  # Creates files with the given number of mutations each.
  def with_test_commands_project(mutation_counts)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      mutation_counts.each { |path, count| File.write(File.join(dir, path), "true\n" * count) }
      yield dir
    end
  end

  # Makes the helper worker take over mutations of the helped worker's command:
  # the helper starts its own mutation once the helped worker is busy, and the
  # helped worker stays busy until the helper has run the shared command.
  def sharing_command_runner(scenario)
    helped_busy = Thread::Queue.new
    shared = Thread::Queue.new
    SourceAwareCommandRunner.new do |call|
      sharing = call[:worker] == scenario[:helper] && call[:command] == scenario[:command]
      if sharing
        shared.close if call[:mutated]
      elsif call[:mutated] && call[:worker] == scenario[:helper]
        helped_busy.pop(timeout: 10)
      elsif call[:mutated]
        helped_busy.close
        shared.pop(timeout: 10)
      end
      result = yield(call, sharing && !call[:mutated])
      shared.close unless !sharing || result.success?
      result
    end
  end

  # Six mutations leave work in the queue after each worker has taken one.
  def run_two_workers(command_runner, progress: nil)
    with_test_commands_project("lib/a.rb" => 6) do |dir|
      config = Rbymtnts::Config.load(root: dir, test_command: "test", jobs: 2)
      Rbymtnts::Runner.new(config: config, root: dir, command_runner: command_runner, progress: progress).run
    end
  end

  # The queue is closed once the runner has registered the signal.
  def progress_with_interruption_queue
    interrupted = Thread::Queue.new
    progress = Rbymtnts::Reporter::Progress.new(StringIO.new)
    progress.define_singleton_method(:interrupted) { |_signal_name| interrupted.close }
    [progress, interrupted]
  end

  # Leaves the thread in the queue so that unexpected further calls do not block.
  def wait_until_ended(thread_queue)
    thread = thread_queue.pop(timeout: 10)
    thread_queue << thread
    thread.join(10)
  end

  # Returns the numbers of mutation and baseline runs.
  def count_calls(command_runner)
    command_runner.calls.partition { |call| call[:mutated] }.map(&:size)
  end

  def drain(queue)
    Array.new(queue.size) { queue.pop }
  end

  def passing_result
    cmd_result(exit_status: 0, duration: 0.01)
  end

  def run_with_name_rule(dir, command_runner, jobs:, **options)
    File.write(File.join(dir, ".rbymtnts.yml"), "test_commands: [{path: lib/*.rb, test_command: 'test %{name}'}]")
    config = Rbymtnts::Config.load(root: dir, jobs: jobs, **options)
    Rbymtnts::Runner.new(config: config, root: dir, command_runner: command_runner).run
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

  def with_singleton_override(klass, method_name, wrapper)
    original = klass.method(method_name)
    owned = klass.singleton_class.method_defined?(method_name, false)
    klass.singleton_class.send(:remove_method, method_name) if owned
    klass.define_singleton_method(method_name) do |*args, **kwargs, &block|
      wrapper.call(original, *args, **kwargs, &block)
    end
    yield
  ensure
    if original
      klass.singleton_class.send(:remove_method, method_name) if klass.singleton_class.method_defined?(method_name, false)
      klass.define_singleton_method(method_name, original) if owned
    end
  end
end
