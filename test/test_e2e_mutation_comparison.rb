# frozen_string_literal: true

require "test_helper"
require_relative "support/mutation_comparison_helper"

class TestE2EMutationComparison < Minitest::Test
  include MutationComparisonHelper

  FIXTURES_ROOT = File.expand_path("fixtures/mutation_comparison", __dir__)

  def test_boolean_constant_killed_and_survived_match_manual_execution
    project_dir = fixture_project("constant")
    expected_boolean = expected_mutation(
      file_path: "lib/feature_flag.rb",
      mutator: "boolean",
      expected_file: fixture_expected("constant", "boolean_enabled_false.rb"),
      label: "constant boolean true -> false"
    )
    fixture_before = snapshot_project_tree(project_dir)

    killed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb"
    )
    assert_equal "killed", killed_report.status_for(expected_boolean)
    assert_equal 0, killed_report.cli_exit_status

    survived_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib checks/non_detecting.rb"
    )
    assert_equal "survived", survived_report.status_for(expected_boolean)
    assert_equal 1, survived_report.cli_exit_status

    assert_equal fixture_before, snapshot_project_tree(project_dir)
  end

  def test_boolean_class_body_declaration_arg_killed_and_survived_match_manual_execution
    project_dir = fixture_project("declaration_arg")
    original_policy = File.read(File.join(project_dir, "lib/policy.rb"), encoding: Encoding::UTF_8)
    expected_require = expected_mutation(
      file_path: "lib/policy.rb",
      mutator: "string_literal",
      expected_source: original_policy.sub('require "declarative_config"', 'require ""'),
      label: 'declaration_arg string_literal "declarative_config" -> ""'
    )
    expected_extend = expected_mutation(
      file_path: "lib/policy.rb",
      mutator: "mixin_removal",
      expected_source: original_policy.sub("extend DeclarativeConfig", ""),
      label: "declaration_arg mixin_removal extend DeclarativeConfig -> removed"
    )
    expected_boolean = expected_mutation(
      file_path: "lib/policy.rb",
      mutator: "boolean",
      expected_file: fixture_expected("declaration_arg", "boolean_strict_mode_false.rb"),
      label: "declaration_arg boolean true -> false"
    )
    expected = [expected_require, expected_extend, expected_boolean]

    killed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: "#{RbConfig.ruby} -Ilib:support checks/detecting.rb"
    )
    assert_equal "killed", killed_report.status_for(expected_require)
    assert_equal "killed", killed_report.status_for(expected_extend)
    assert_equal "killed", killed_report.status_for(expected_boolean)
    assert_equal 0, killed_report.cli_exit_status

    survived_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: "#{RbConfig.ruby} -Ilib:support checks/non_detecting.rb"
    )
    assert_equal "killed", survived_report.status_for(expected_require)
    assert_equal "killed", survived_report.status_for(expected_extend)
    assert_equal "survived", survived_report.status_for(expected_boolean)
    assert_equal 1, survived_report.cli_exit_status
  end

  def test_boolean_block_defined_method_killed_and_survived_match_manual_execution
    project_dir = fixture_project("block_method")
    original_ext = File.read(File.join(project_dir, "lib/collection_extensions.rb"), encoding: Encoding::UTF_8)
    expected_require = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "string_literal",
      expected_source: original_ext.sub('require "extension_registry"', 'require ""'),
      label: 'block_method string_literal "extension_registry" -> ""'
    )
    expected_extend = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "mixin_removal",
      expected_source: original_ext.sub("extend ExtensionRegistry", ""),
      label: "block_method mixin_removal extend ExtensionRegistry -> removed"
    )
    expected_boolean = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "boolean",
      expected_file: fixture_expected("block_method", "boolean_active_false.rb"),
      label: "block_method boolean true -> false"
    )
    expected_body = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "method_body",
      expected_file: fixture_expected("block_method", "method_body_active_nil.rb"),
      label: "block_method method_body true -> nil"
    )
    expected = [expected_require, expected_extend, expected_boolean, expected_body]

    killed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: "#{RbConfig.ruby} -Ilib:support checks/detecting.rb"
    )
    assert_equal "killed", killed_report.status_for(expected_require)
    assert_equal "killed", killed_report.status_for(expected_extend)
    assert_equal "killed", killed_report.status_for(expected_boolean)
    assert_equal "killed", killed_report.status_for(expected_body)
    assert_equal 0, killed_report.cli_exit_status

    mixed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: "#{RbConfig.ruby} -Ilib:support checks/non_detecting.rb"
    )
    assert_equal "killed", mixed_report.status_for(expected_require)
    assert_equal "killed", mixed_report.status_for(expected_extend)
    assert_equal "survived", mixed_report.status_for(expected_boolean)
    assert_equal "killed", mixed_report.status_for(expected_body)
    assert_equal 1, mixed_report.cli_exit_status
  end

  def test_same_comparison_input_matches_across_execution_modes
    project_dir = fixture_project("block_method")
    original_ext = File.read(File.join(project_dir, "lib/collection_extensions.rb"), encoding: Encoding::UTF_8)
    expected_require = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "string_literal",
      expected_source: original_ext.sub('require "extension_registry"', 'require ""'),
      label: 'block_method string_literal "extension_registry" -> ""'
    )
    expected_extend = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "mixin_removal",
      expected_source: original_ext.sub("extend ExtensionRegistry", ""),
      label: "block_method mixin_removal extend ExtensionRegistry -> removed"
    )
    expected_boolean = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "boolean",
      expected_file: fixture_expected("block_method", "boolean_active_false.rb"),
      label: "block_method boolean true -> false"
    )
    expected_body = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "method_body",
      expected_file: fixture_expected("block_method", "method_body_active_nil.rb"),
      label: "block_method method_body true -> nil"
    )
    test_command = "#{RbConfig.ruby} -Ilib:support checks/non_detecting.rb"
    expected = [expected_require, expected_extend, expected_boolean, expected_body]

    sequential = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: test_command,
      cli_args: ["-j", "1"]
    )
    parallel = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: test_command,
      cli_args: ["-j", "2"]
    )

    assert_equal "killed", sequential.status_for(expected_require)
    assert_equal "killed", sequential.status_for(expected_extend)
    assert_equal "survived", sequential.status_for(expected_boolean)
    assert_equal "killed", sequential.status_for(expected_body)
    assert_equal sequential.status_for(expected_require), parallel.status_for(expected_require)
    assert_equal sequential.status_for(expected_extend), parallel.status_for(expected_extend)
    assert_equal sequential.status_for(expected_boolean), parallel.status_for(expected_boolean)
    assert_equal sequential.status_for(expected_body), parallel.status_for(expected_body)
  end

  def test_real_cli_comparison_rejects_missing_target_and_different_mutation
    constant_dir = fixture_project("constant")
    expected_boolean = expected_mutation(
      file_path: "lib/feature_flag.rb",
      mutator: "boolean",
      expected_file: fixture_expected("constant", "boolean_enabled_false.rb"),
      label: "constant boolean true -> false"
    )
    missing_target = expected_mutation(
      file_path: "lib/feature_flag.rb",
      mutator: "boolean",
      expected_source: File.read(File.join(constant_dir, "lib/feature_flag.rb"), encoding: Encoding::UTF_8)
        .sub("ENABLED = true", "ENABLED = nil"),
      label: "unemitted target"
    )

    # CLI lacks an expected target mutation
    err_missing = assert_raises(MutationComparisonHelper::ComparisonError) do
      compare_cli_with_manual(
        project_dir: constant_dir,
        expected_mutations: [expected_boolean, missing_target],
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb"
      )
    end
    assert_includes err_missing.message, "missing expected (1): unemitted target"

    # CLI emits a different mutation than expected
    err_different = assert_raises(MutationComparisonHelper::ComparisonError) do
      compare_cli_with_manual(
        project_dir: constant_dir,
        expected_mutations: [missing_target],
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb"
      )
    end
    assert_includes err_different.message, "missing expected (1): unemitted target"
    assert_includes err_different.message, "unexpected CLI (1)"

    # CLI emits an extra mutation not in expected list
    block_dir = fixture_project("block_method")
    only_boolean = expected_mutation(
      file_path: "lib/collection_extensions.rb",
      mutator: "boolean",
      expected_file: fixture_expected("block_method", "boolean_active_false.rb"),
      label: "block_method boolean only"
    )
    err_extra = assert_raises(MutationComparisonHelper::ComparisonError) do
      compare_cli_with_manual(
        project_dir: block_dir,
        expected_mutations: [only_boolean],
        test_command: "#{RbConfig.ruby} -Ilib:support checks/detecting.rb"
      )
    end
    assert_includes err_extra.message, "unexpected CLI (3)"
    assert_includes err_extra.message, "[string_literal]"
    assert_includes err_extra.message, "[mixin_removal]"
    assert_includes err_extra.message, "[method_body]"
  end

  def test_load_failure_is_classified_as_killed_and_preserves_original_files
    project_dir = fixture_project("load_failure")
    original_boot = File.read(File.join(project_dir, "lib/boot_config.rb"), encoding: Encoding::UTF_8)
    expected_require = expected_mutation(
      file_path: "lib/boot_config.rb",
      mutator: "string_literal",
      expected_source: original_boot.sub('require "boot_support"', 'require ""'),
      label: 'load_failure string_literal "boot_support" -> ""'
    )
    expected_extend = expected_mutation(
      file_path: "lib/boot_config.rb",
      mutator: "mixin_removal",
      expected_source: original_boot.sub("extend BootSupport", ""),
      label: "load_failure mixin_removal extend BootSupport -> removed"
    )
    expected_boolean = expected_mutation(
      file_path: "lib/boot_config.rb",
      mutator: "boolean",
      expected_file: fixture_expected("load_failure", "boolean_ready_false.rb"),
      label: "load_failure boolean true -> false"
    )

    report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_require, expected_extend, expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib:support checks/check.rb"
    )

    assert_includes report.baseline_result.stdout, "BOOT_CHECK_BODY_REACHED"
    match = report.match_for(expected_boolean)
    assert_equal "killed", match.status
    assert_equal "killed", report.status_for(expected_require)
    assert_equal "killed", report.status_for(expected_extend)
    assert_equal 0, report.cli_exit_status
    refute_includes match.manual_result.stdout, "BOOT_CHECK_BODY_REACHED"
    assert_includes match.manual_result.stderr, "LoadError"
  end

  def test_timeout_is_classified_as_timeout_and_preserves_original_files
    project_dir = fixture_project("timeout")
    original_wait = File.read(File.join(project_dir, "lib/wait_config.rb"), encoding: Encoding::UTF_8)
    expected_require = expected_mutation(
      file_path: "lib/wait_config.rb",
      mutator: "string_literal",
      expected_source: original_wait.sub('require "wait_support"', 'require ""'),
      label: 'timeout string_literal "wait_support" -> ""'
    )
    expected_extend = expected_mutation(
      file_path: "lib/wait_config.rb",
      mutator: "mixin_removal",
      expected_source: original_wait.sub("extend WaitSupport", ""),
      label: "timeout mixin_removal extend WaitSupport -> removed"
    )
    expected_boolean = expected_mutation(
      file_path: "lib/wait_config.rb",
      mutator: "boolean",
      expected_file: fixture_expected("timeout", "boolean_fast_false.rb"),
      label: "timeout boolean true -> false"
    )

    report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_require, expected_extend, expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib:support checks/check.rb",
      timeout: 1.5
    )

    match = report.match_for(expected_boolean)
    assert_equal "timeout", match.status
    assert_equal "killed", report.status_for(expected_require)
    assert_equal "killed", report.status_for(expected_extend)
    assert_equal true, match.manual_result.timed_out
    assert_equal 0, report.cli_exit_status
    assert_equal 1, report.run_json.dig("summary", "timeout")
    assert_equal 2, report.run_json.dig("summary", "killed")
    assert_equal 0, report.run_json.dig("summary", "survived")
    assert_in_delta 100.0, report.run_json.dig("summary", "score"), 0.001
    assert_includes report.cli_stderr, "Warning: 1 mutation timed out and was counted as detected."
    assert_includes report.cli_stderr, "--timeout"
  end

  def test_baseline_failure_is_distinguished_from_killed_and_preserves_original_files
    project_dir = fixture_project("constant")
    expected_boolean = expected_mutation(
      file_path: "lib/feature_flag.rb",
      mutator: "boolean",
      expected_file: fixture_expected("constant", "boolean_enabled_false.rb"),
      label: "constant boolean true -> false"
    )
    failing_cmd = "#{RbConfig.ruby} -Ilib checks/failing_baseline.rb"

    manual_baseline = run_manual_baseline(project_dir: project_dir, test_command: failing_cmd)
    refute_predicate manual_baseline, :passed?
    assert_equal 1, manual_baseline.exit_status

    err = assert_raises(MutationComparisonHelper::ComparisonError) do
      compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_boolean],
        test_command: failing_cmd
      )
    end
    assert_match(/Baseline test command failed before mutation/, err.message)

    Dir.mktmpdir("baseline-failure-cli-") do |work_project|
      copy_directory_contents(project_dir, work_project)
      before_snapshot = snapshot_project_tree(work_project)

      stdout, stderr, status = run_cli_raw(["--format", "json", "--test-command", failing_cmd], chdir: work_project)
      after_snapshot = snapshot_project_tree(work_project)

      assert_equal 2, status.exitstatus
      assert_equal "", stdout
      assert_match(/Baseline test command failed/, stderr)
      assert_equal before_snapshot, after_snapshot
    end
  end

  def test_find_detect_swap_match_manual_execution_for_equivalent_and_divergent_receivers
    original_source = <<~RUBY
      class FinderService
        def self.array_find(items)
          items.find(&:even?)
        end

        def self.array_detect(items)
          items.detect(&:even?)
        end

        def self.store_find(store, key)
          store.find(key)
        end

        def self.store_detect(store, key)
          store.detect(key)
        end
      end
    RUBY

    test_script = <<~RUBY
      require "finder_service"

      class DistinctStore
        def initialize(by_id, by_tag)
          @by_id = by_id
          @by_tag = by_tag
        end

        def find(key)
          @by_id.fetch(key)
        end

        def detect(key)
          @by_tag.fetch(key)
        end
      end

      abort("array_find failed") unless FinderService.array_find([1, 2, 4]) == 2
      abort("array_detect failed") unless FinderService.array_detect([1, 2, 4]) == 2

      store = DistinctStore.new({1 => :id_record}, {1 => :tag_record})
      abort("store_find failed") unless FinderService.store_find(store, 1) == :id_record
      abort("store_detect failed") unless FinderService.store_detect(store, 1) == :tag_record
    RUBY

    with_inline_project(
      "lib/finder_service.rb" => original_source,
      "checks/check.rb" => test_script
    ) do |project_dir|
      expected_array_find = expected_mutation(
        file_path: "lib/finder_service.rb",
        mutator: "find_detect_swap",
        expected_source: original_source.sub("items.find(&:even?)", "items.detect(&:even?)"),
        label: "equivalent receiver find -> detect"
      )
      expected_array_detect = expected_mutation(
        file_path: "lib/finder_service.rb",
        mutator: "find_detect_swap",
        expected_source: original_source.sub("items.detect(&:even?)", "items.find(&:even?)"),
        label: "equivalent receiver detect -> find"
      )
      expected_store_find = expected_mutation(
        file_path: "lib/finder_service.rb",
        mutator: "find_detect_swap",
        expected_source: original_source.sub("store.find(key)", "store.detect(key)"),
        label: "divergent receiver find -> detect"
      )
      expected_store_detect = expected_mutation(
        file_path: "lib/finder_service.rb",
        mutator: "find_detect_swap",
        expected_source: original_source.sub("store.detect(key)", "store.find(key)"),
        label: "divergent receiver detect -> find"
      )

      config_yaml = <<~YAML
        enabled_mutators:
          - find_detect_swap
        disabled_mutators:
          - method_body
      YAML

      report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [
          expected_array_find,
          expected_array_detect,
          expected_store_find,
          expected_store_detect
        ],
        test_command: "#{RbConfig.ruby} -Ilib checks/check.rb",
        config_yaml: config_yaml
      )

      # Equivalent-behavior receiver (Array) is NOT speculatively skipped: both directions run and survive
      assert_equal "survived", report.status_for(expected_array_find)
      assert_equal "survived", report.status_for(expected_array_detect)
      # Divergent-behavior receiver (DistinctStore): both directions are killed
      assert_equal "killed", report.status_for(expected_store_find)
      assert_equal "killed", report.status_for(expected_store_detect)
      assert_equal 1, report.cli_exit_status
      assert_equal 4, report.run_json.dig("summary", "ignored") # 4 disabled method_body only

      # Divergent-only run exits 0 when all find_detect_swap mutations are killed
      divergent_config_yaml = <<~YAML
        enabled_mutators:
          - find_detect_swap
        disabled_mutators:
          - method_body
        ignore:
          - method: FinderService.array_find
            mutators:
              - find_detect_swap
          - method: FinderService.array_detect
            mutators:
              - find_detect_swap
      YAML
      divergent_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_store_find, expected_store_detect],
        test_command: "#{RbConfig.ruby} -Ilib checks/check.rb",
        config_yaml: divergent_config_yaml
      )
      assert_equal "killed", divergent_report.status_for(expected_store_find)
      assert_equal "killed", divergent_report.status_for(expected_store_detect)
      assert_equal 0, divergent_report.cli_exit_status
      assert_equal 6, divergent_report.run_json.dig("summary", "ignored")
    end
  end

  def test_find_detect_swap_shorthand_preserves_key_and_matches_manual_execution
    original_source = <<~RUBY
      class ShorthandHolder
        def initialize(find_val, detect_val)
          @find_val = find_val
          @detect_val = detect_val
        end

        def find
          @find_val
        end

        def detect
          @detect_val
        end

        def as_hash
          {find:}
        end

        def via_keyword
          consume(detect:)
        end

        def consume(detect:)
          detect
        end
      end
    RUBY

    equivalent_check = <<~RUBY
      require "shorthand_holder"

      holder = ShorthandHolder.new(42, 42)
      abort("hash failed") unless holder.as_hash == {find: 42}
      abort("keyword failed") unless holder.via_keyword == 42
    RUBY

    divergent_check = <<~RUBY
      require "shorthand_holder"

      holder = ShorthandHolder.new(:from_find, :from_detect)
      abort("hash failed") unless holder.as_hash == {find: :from_find}
      abort("keyword failed") unless holder.via_keyword == :from_detect
    RUBY

    with_inline_project(
      "lib/shorthand_holder.rb" => original_source,
      "checks/equivalent.rb" => equivalent_check,
      "checks/divergent.rb" => divergent_check
    ) do |project_dir|
      expected_hash = expected_mutation(
        file_path: "lib/shorthand_holder.rb",
        mutator: "find_detect_swap",
        expected_source: original_source.sub("{find:}", "{find: detect}"),
        label: "shorthand hash {find:} -> {find: detect}"
      )
      expected_kw = expected_mutation(
        file_path: "lib/shorthand_holder.rb",
        mutator: "find_detect_swap",
        expected_source: original_source.sub("consume(detect:)", "consume(detect: find)"),
        label: "shorthand keyword consume(detect:) -> consume(detect: find)"
      )
      config_yaml = <<~YAML
        enabled_mutators:
          - find_detect_swap
        disabled_mutators:
          - method_body
          - collection_empty
      YAML

      eq_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_hash, expected_kw],
        test_command: "#{RbConfig.ruby} -Ilib checks/equivalent.rb",
        config_yaml: config_yaml
      )
      assert_equal "survived", eq_report.status_for(expected_hash)
      assert_equal "survived", eq_report.status_for(expected_kw)
      assert_equal 1, eq_report.cli_exit_status

      div_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_hash, expected_kw],
        test_command: "#{RbConfig.ruby} -Ilib checks/divergent.rb",
        config_yaml: config_yaml
      )
      assert_equal "killed", div_report.status_for(expected_hash)
      assert_equal "killed", div_report.status_for(expected_kw)
      assert_equal 0, div_report.cli_exit_status
    end
  end

  def test_declaration_keyword_arg_options_map_to_each_and_collect_match_manual_execution
    original_source = <<~RUBY
      class StatusPolicy
        OPTIONS = [[:draft, "draft"], [:paid, "paid"]].freeze

        def self.validates(attribute, inclusion:)
          @rules ||= {}
          @rules[attribute] = inclusion.fetch(:in)
        end

        def self.allowed_values(attribute)
          @rules.fetch(attribute)
        end

        validates :status, inclusion: {in: OPTIONS.map(&:last)}
      end
    RUBY

    detecting_check = <<~RUBY
      require "status_policy"

      abort("allowed mismatch") unless StatusPolicy.allowed_values(:status) == ["draft", "paid"]
    RUBY

    non_detecting_check = <<~RUBY
      require "status_policy"

      abort("not an Array") unless StatusPolicy.allowed_values(:status).is_a?(Array)
    RUBY

    with_inline_project(
      "lib/status_policy.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/non_detecting.rb" => non_detecting_check
    ) do |project_dir|
      expected_each = expected_mutation(
        file_path: "lib/status_policy.rb",
        mutator: "method_call",
        expected_source: original_source.sub("OPTIONS.map(&:last)", "OPTIONS.each(&:last)"),
        label: "declaration keyword arg OPTIONS.map(&:last) -> OPTIONS.each(&:last)"
      )
      expected_collect = expected_mutation(
        file_path: "lib/status_policy.rb",
        mutator: "alias_swap",
        expected_source: original_source.sub("OPTIONS.map(&:last)", "OPTIONS.collect(&:last)"),
        label: "declaration keyword arg OPTIONS.map(&:last) -> OPTIONS.collect(&:last)"
      )

      default_config = <<~YAML
        disabled_mutators:
          - method_body
          - string_literal
          - array_element_removal
          - collection_empty
      YAML

      killed_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_each],
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: default_config
      )
      assert_equal "killed", killed_report.status_for(expected_each)
      assert_equal 0, killed_report.cli_exit_status

      survived_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_each],
        test_command: "#{RbConfig.ruby} -Ilib checks/non_detecting.rb",
        config_yaml: default_config
      )
      assert_equal "survived", survived_report.status_for(expected_each)
      assert_equal 1, survived_report.cli_exit_status

      alias_config = <<~YAML
        enabled_mutators:
          - alias_swap
        disabled_mutators:
          - method_body
          - string_literal
          - array_element_removal
          - collection_empty
      YAML

      alias_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_each, expected_collect],
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: alias_config
      )
      assert_equal "killed", alias_report.status_for(expected_each)
      assert_equal "survived", alias_report.status_for(expected_collect)
      assert_equal 1, alias_report.cli_exit_status
    end
  end

  def test_collection_swaps_match_manual_execution_across_settings_for_equivalent_and_divergent_receivers
    original_source = <<~RUBY
      class CollectionOps
        def self.eq_map(items) = items.map(&:to_s)
        def self.eq_collect(items) = items.collect(&:to_s)
        def self.eq_select(items) = items.select(&:even?)
        def self.eq_filter(items) = items.filter(&:even?)
        def self.eq_count(items) = items.count
        def self.eq_size(items) = items.size
        def self.eq_length(items) = items.length

        def self.div_map(obj) = obj.map(&:to_s)
        def self.div_collect(obj) = obj.collect(&:to_s)
        def self.div_select(obj) = obj.select(&:even?)
        def self.div_filter(obj) = obj.filter(&:even?)
        def self.div_count(obj) = obj.count(2)
        def self.div_size(obj) = obj.size
        def self.div_length(obj) = obj.length
      end
    RUBY

    test_script = <<~RUBY
      require "collection_ops"

      class DistinctCollection
        def map(&block) = [:map, block.call(1)]
        def collect(&block) = [:collect, block.call(1)]
        def each(&block) = [:each, block.call(1)]
        def select(&block) = [:select, block.call(2)]
        def filter(&block) = [:filter, block.call(2)]
        def reject(&block) = [:reject, block.call(2)]
        def count(arg = nil) = [:count, arg]
        def size(arg = nil) = [:size, arg]
        def length(arg = nil) = [:length, arg]
      end

      items = [1, 2, 3, 4]
      abort("eq_map") unless CollectionOps.eq_map(items) == %w[1 2 3 4]
      abort("eq_collect") unless CollectionOps.eq_collect(items) == %w[1 2 3 4]
      abort("eq_select") unless CollectionOps.eq_select(items) == [2, 4]
      abort("eq_filter") unless CollectionOps.eq_filter(items) == [2, 4]
      abort("eq_count") unless CollectionOps.eq_count(items) == 4
      abort("eq_size") unless CollectionOps.eq_size(items) == 4
      abort("eq_length") unless CollectionOps.eq_length(items) == 4

      custom = DistinctCollection.new
      abort("div_map") unless CollectionOps.div_map(custom) == [:map, "1"]
      abort("div_collect") unless CollectionOps.div_collect(custom) == [:collect, "1"]
      abort("div_select") unless CollectionOps.div_select(custom) == [:select, true]
      abort("div_filter") unless CollectionOps.div_filter(custom) == [:filter, true]
      abort("div_count") unless CollectionOps.div_count(custom) == [:count, 2]
      abort("div_size") unless CollectionOps.div_size(custom) == [:size, nil]
      abort("div_length") unless CollectionOps.div_length(custom) == [:length, nil]
    RUBY

    with_inline_project(
      "lib/collection_ops.rb" => original_source,
      "checks/check.rb" => test_script
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        expected_mutation(
          file_path: "lib/collection_ops.rb",
          mutator: mutator,
          expected_source: original_source.sub(from, to),
          label: label
        )
      end

      method_call_muts = [
        mut.call("method_call", "eq_map(items) = items.map(&:to_s)", "eq_map(items) = items.each(&:to_s)", "eq map -> each"),
        mut.call("method_call", "eq_select(items) = items.select(&:even?)", "eq_select(items) = items.reject(&:even?)", "eq select -> reject"),
        mut.call("method_call", "eq_filter(items) = items.filter(&:even?)", "eq_filter(items) = items.reject(&:even?)", "eq filter -> reject"),
        mut.call("method_call", "div_map(obj) = obj.map(&:to_s)", "div_map(obj) = obj.each(&:to_s)", "div map -> each"),
        mut.call("method_call", "div_select(obj) = obj.select(&:even?)", "div_select(obj) = obj.reject(&:even?)", "div select -> reject"),
        mut.call("method_call", "div_filter(obj) = obj.filter(&:even?)", "div_filter(obj) = obj.reject(&:even?)", "div filter -> reject")
      ]

      alias_eq_muts = [
        mut.call("alias_swap", "eq_map(items) = items.map(&:to_s)", "eq_map(items) = items.collect(&:to_s)", "eq map -> collect"),
        mut.call("alias_swap", "eq_collect(items) = items.collect(&:to_s)", "eq_collect(items) = items.map(&:to_s)", "eq collect -> map"),
        mut.call("alias_swap", "eq_select(items) = items.select(&:even?)", "eq_select(items) = items.filter(&:even?)", "eq select -> filter"),
        mut.call("alias_swap", "eq_filter(items) = items.filter(&:even?)", "eq_filter(items) = items.select(&:even?)", "eq filter -> select")
      ]
      alias_div_muts = [
        mut.call("alias_swap", "div_map(obj) = obj.map(&:to_s)", "div_map(obj) = obj.collect(&:to_s)", "div map -> collect"),
        mut.call("alias_swap", "div_collect(obj) = obj.collect(&:to_s)", "div_collect(obj) = obj.map(&:to_s)", "div collect -> map"),
        mut.call("alias_swap", "div_select(obj) = obj.select(&:even?)", "div_select(obj) = obj.filter(&:even?)", "div select -> filter"),
        mut.call("alias_swap", "div_filter(obj) = obj.filter(&:even?)", "div_filter(obj) = obj.select(&:even?)", "div filter -> select")
      ]

      card_eq_muts = [
        mut.call("cardinality_swap", "eq_count(items) = items.count", "eq_count(items) = items.size", "eq count -> size"),
        mut.call("cardinality_swap", "eq_count(items) = items.count", "eq_count(items) = items.length", "eq count -> length"),
        mut.call("cardinality_swap", "eq_size(items) = items.size", "eq_size(items) = items.count", "eq size -> count"),
        mut.call("cardinality_swap", "eq_size(items) = items.size", "eq_size(items) = items.length", "eq size -> length"),
        mut.call("cardinality_swap", "eq_length(items) = items.length", "eq_length(items) = items.count", "eq length -> count"),
        mut.call("cardinality_swap", "eq_length(items) = items.length", "eq_length(items) = items.size", "eq length -> size")
      ]
      card_div_muts = [
        mut.call("cardinality_swap", "div_count(obj) = obj.count(2)", "div_count(obj) = obj.size(2)", "div count -> size"),
        mut.call("cardinality_swap", "div_count(obj) = obj.count(2)", "div_count(obj) = obj.length(2)", "div count -> length"),
        mut.call("cardinality_swap", "div_size(obj) = obj.size", "div_size(obj) = obj.count", "div size -> count"),
        mut.call("cardinality_swap", "div_size(obj) = obj.size", "div_size(obj) = obj.length", "div size -> length"),
        mut.call("cardinality_swap", "div_length(obj) = obj.length", "div_length(obj) = obj.count", "div length -> count"),
        mut.call("cardinality_swap", "div_length(obj) = obj.length", "div_length(obj) = obj.size", "div length -> size")
      ]

      test_cmd = "#{RbConfig.ruby} -Ilib checks/check.rb"

      # 1. Default config: only method_call (all killed; optional mutators absent)
      default_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: method_call_muts,
        test_command: test_cmd,
        config_yaml: "disabled_mutators:\n  - method_body\n  - numeric_literal\n  - numeric_boundary\n"
      )
      method_call_muts.each { |m| assert_equal "killed", default_report.status_for(m) }
      assert_equal 0, default_report.cli_exit_status
      assert_equal 17, default_report.run_json.dig("summary", "ignored")

      # 2. enabled_mutators: [alias_swap]
      alias_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: method_call_muts + alias_eq_muts + alias_div_muts,
        test_command: test_cmd,
        config_yaml: "enabled_mutators:\n  - alias_swap\ndisabled_mutators:\n  - method_body\n  - numeric_literal\n  - numeric_boundary\n"
      )
      method_call_muts.each { |m| assert_equal "killed", alias_report.status_for(m) }
      alias_eq_muts.each { |m| assert_equal "survived", alias_report.status_for(m) }
      alias_div_muts.each { |m| assert_equal "killed", alias_report.status_for(m) }
      assert_equal 1, alias_report.cli_exit_status

      # 3. enabled_mutators: [cardinality_swap]
      card_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: method_call_muts + card_eq_muts + card_div_muts,
        test_command: test_cmd,
        config_yaml: "enabled_mutators:\n  - cardinality_swap\ndisabled_mutators:\n  - method_body\n  - numeric_literal\n  - numeric_boundary\n"
      )
      method_call_muts.each { |m| assert_equal "killed", card_report.status_for(m) }
      card_eq_muts.each { |m| assert_equal "survived", card_report.status_for(m) }
      card_div_muts.each { |m| assert_equal "killed", card_report.status_for(m) }
      assert_equal 1, card_report.cli_exit_status

      # 4. enabled_mutators: [alias_swap, cardinality_swap]
      both_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: method_call_muts + alias_eq_muts + alias_div_muts + card_eq_muts + card_div_muts,
        test_command: test_cmd,
        config_yaml: "enabled_mutators:\n  - alias_swap\n  - cardinality_swap\ndisabled_mutators:\n  - method_body\n  - numeric_literal\n  - numeric_boundary\n"
      )
      method_call_muts.each { |m| assert_equal "killed", both_report.status_for(m) }
      alias_eq_muts.each { |m| assert_equal "survived", both_report.status_for(m) }
      alias_div_muts.each { |m| assert_equal "killed", both_report.status_for(m) }
      card_eq_muts.each { |m| assert_equal "survived", both_report.status_for(m) }
      card_div_muts.each { |m| assert_equal "killed", both_report.status_for(m) }
      assert_equal 1, both_report.cli_exit_status
    end
  end

  def test_numeric_and_string_literals_in_constants_declarations_and_methods_match_manual_execution
    original_source = <<~RUBY
      class BillingPolicy
        MAX_ITEMS = 5
        NEGATIVE_FLOOR = -3
        TAX_RATE = 0.25
        LABEL = "standard"
        LEGACY_TAG = 'v1'

        # Excluded literal forms must produce zero numeric_literal / string_literal mutations
        ZERO_INT = 0
        ZERO_HEX = 0x0
        ZERO_FLOAT = 0.0
        ZERO_EXP = 0e0
        RAT_VAL = 1r
        IMAG_VAL = 1i
        EMPTY_STR = ""
        EMPTY_SINGLE = ''
        WORDS = %w[alpha beta]
        SYM_MAP = {code: 0, "quoted_sym": 0}
        REGEX = /standard/
        SRC_FILE = __FILE__
        SRC_LINE = __LINE__
        HEREDOC = <<~TXT
          billing note
        TXT

        def self.validates(attribute, min:, rate:, message:)
          @rules ||= {}
          @rules[attribute] = {min: min, rate: rate, message: message}
        end

        def self.rule_for(attribute)
          @rules.fetch(attribute)
        end

        validates :order, min: 2, rate: 1.5, message: "invalid order"

        def self.summary(prefix = "ORD", weight: 10, scale: 0.5)
          tag = %q(live)
          header = {"kind" => tag}
          "\#{prefix}-\#{header["kind"]}-\#{weight * scale}"
        end
      end
    RUBY

    detecting_check = <<~RUBY
      require "billing_policy"

      abort("MAX_ITEMS") unless BillingPolicy::MAX_ITEMS == 5
      abort("NEGATIVE_FLOOR") unless BillingPolicy::NEGATIVE_FLOOR == -3
      abort("TAX_RATE") unless BillingPolicy::TAX_RATE == 0.25
      abort("LABEL") unless BillingPolicy::LABEL == "standard"
      abort("LEGACY_TAG") unless BillingPolicy::LEGACY_TAG == "v1"

      rule = BillingPolicy.rule_for(:order)
      abort("rule min") unless rule[:min] == 2
      abort("rule rate") unless rule[:rate] == 1.5
      abort("rule message") unless rule[:message] == "invalid order"

      abort("summary") unless BillingPolicy.summary == "ORD-live-5.0"
    RUBY

    non_detecting_check = <<~RUBY
      require "billing_policy"

      abort("MAX_ITEMS type") unless BillingPolicy::MAX_ITEMS.is_a?(Integer)
      abort("NEGATIVE_FLOOR type") unless BillingPolicy::NEGATIVE_FLOOR.is_a?(Integer)
      abort("TAX_RATE type") unless BillingPolicy::TAX_RATE.is_a?(Numeric)
      abort("LABEL type") unless BillingPolicy::LABEL.is_a?(String)
      abort("LEGACY_TAG type") unless BillingPolicy::LEGACY_TAG.is_a?(String)

      rule = BillingPolicy.rule_for(:order)
      abort("rule hash") unless rule.is_a?(Hash)

      abort("summary string") unless BillingPolicy.summary.is_a?(String)
    RUBY

    with_inline_project(
      "lib/billing_policy.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/non_detecting.rb" => non_detecting_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        expected_mutation(
          file_path: "lib/billing_policy.rb",
          mutator: mutator,
          expected_source: original_source.sub(from, to),
          label: label
        )
      end

      expected = [
        mut.call("numeric_literal", "MAX_ITEMS = 5", "MAX_ITEMS = 0", "const positive int -> 0"),
        mut.call("numeric_literal", "NEGATIVE_FLOOR = -3", "NEGATIVE_FLOOR = 0", "const negative int -> 0"),
        mut.call("numeric_literal", "TAX_RATE = 0.25", "TAX_RATE = 0", "const float -> 0"),
        mut.call("string_literal", 'LABEL = "standard"', 'LABEL = ""', "const double-quoted string -> empty"),
        mut.call("string_literal", "LEGACY_TAG = 'v1'", 'LEGACY_TAG = ""', "const single-quoted string -> empty"),
        mut.call("numeric_literal", "min: 2, rate: 1.5", "min: 0, rate: 1.5", "decl arg int -> 0"),
        mut.call("numeric_literal", "min: 2, rate: 1.5", "min: 2, rate: 0", "decl arg float -> 0"),
        mut.call("string_literal", 'message: "invalid order"', 'message: ""', "decl arg string -> empty"),
        mut.call("string_literal", 'prefix = "ORD"', 'prefix = ""', "method default positional string -> empty"),
        mut.call("numeric_literal", "weight: 10", "weight: 0", "method default keyword int -> 0"),
        mut.call("numeric_literal", "scale: 0.5", "scale: 0", "method default keyword float -> 0"),
        mut.call("string_literal", "tag = %q(live)", 'tag = ""', "method body %q string -> empty"),
        mut.call("string_literal", '{"kind" => tag}', '{"" => tag}', "method body hash string key -> empty"),
        mut.call("string_literal", 'header["kind"]', 'header[""]', "method body string inside interpolation -> empty")
      ]

      config_yaml = <<~YAML
        disabled_mutators:
          - method_body
          - default_argument
          - arithmetic
          - numeric_boundary
          - string_interpolation
          - heredoc
          - regexp
          - array_element_removal
          - hash_element_removal
          - collection_empty
      YAML

      killed_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", killed_report.status_for(m) }
      assert_equal 0, killed_report.cli_exit_status

      survived_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/non_detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", survived_report.status_for(m) }
      assert_equal 1, survived_report.cli_exit_status
    end
  end

  def test_superclass_mixin_declaration_and_attr_accessor_mutators_match_manual_execution
    support_source = <<~RUBY
      class BaseModel
        def inherited_marker
          :from_base
        end
      end

      module Auditable
        def audited_tag
          :audited
        end
      end

      module ClassMeta
        def meta_kind
          :document
        end
      end

      module Wrapper
        def label
          :"wrapped_\#{super}"
        end
      end

      module SimpleDelegate
        def delegate(*methods, to:)
          methods.each do |method_name|
            define_method(method_name) { send(to).send(method_name) }
          end
        end
      end
    RUBY

    original_source = <<~RUBY
      require "decl_support"

      class Document < BaseModel
        include Auditable
        extend ClassMeta
        extend SimpleDelegate
        prepend Wrapper

        attr_reader :id
        attr_writer :secret
        attr_accessor :title

        def label
          :doc
        end

        alias_method :headline, :label
        delegate :author,
          to: :metadata

        # Non-target calls must emit zero declaration mutations
        private attr_reader :hidden
        alias legacy_label label
        attr :legacy_attr

        def initialize(id:, title:, metadata:)
          @id = id
          @title = title
          @metadata = metadata
          @hidden = :internal
        end

        def metadata
          @metadata
        end

        def secret_value
          @secret
        end

        def call_like_names
          include(:noop)
          delegate(:noop)
          attr_accessor(:noop)
        end

        private

        def include(_arg)
          :local_include
        end

        def delegate(_arg)
          :local_delegate
        end

        def attr_accessor(_arg)
          :local_attr
        end
      end

      class CompactDoc < BaseModel; def own; :compact; end; end
    RUBY

    full_detecting = <<~RUBY
      require "document"

      meta = Struct.new(:author).new(:alice)
      doc = Document.new(id: :d1, title: :init, metadata: meta)

      abort("superclass") unless Document < BaseModel && doc.inherited_marker == :from_base
      abort("compact superclass") unless CompactDoc < BaseModel && CompactDoc.new.inherited_marker == :from_base && CompactDoc.new.own == :compact
      abort("include") unless doc.audited_tag == :audited
      abort("extend") unless Document.meta_kind == :document
      abort("prepend") unless doc.label == :wrapped_doc
      abort("attr_reader") unless doc.id == :d1
      doc.secret = :top
      abort("attr_writer") unless doc.secret_value == :top
      abort("attr_accessor read") unless doc.title == :init
      doc.title = :updated
      abort("attr_accessor write") unless doc.title == :updated
      abort("alias_method") unless doc.headline == :wrapped_doc
      abort("delegate") unless doc.author == :alice
    RUBY

    # Checks reader of :title only (does not call title=); leaves attr_accessor -> attr_reader survived
    # while killing attr_accessor removal and attr_accessor -> attr_writer.
    # Also omits superclass, include, extend(ClassMeta), prepend, attr_reader, attr_writer, alias_method checks.
    reader_only_check = <<~RUBY
      require "document"

      meta = Struct.new(:author).new(:alice)
      doc = Document.new(id: :d1, title: :init, metadata: meta)

      abort("title read") unless doc.title == :init
      abort("delegate") unless doc.author == :alice
      abort("compact own") unless CompactDoc.new.own == :compact
    RUBY

    # Checks writer of :title only (does not call doc.title); leaves attr_accessor -> attr_writer survived
    # while killing attr_accessor removal and attr_accessor -> attr_reader.
    writer_only_check = <<~RUBY
      require "document"

      meta = Struct.new(:author).new(:alice)
      doc = Document.new(id: :d1, title: :init, metadata: meta)

      doc.title = :updated
      abort("title ivar") unless doc.instance_variable_get(:@title) == :updated
      abort("delegate") unless doc.author == :alice
      abort("compact own") unless CompactDoc.new.own == :compact
    RUBY

    with_inline_project(
      "support/decl_support.rb" => support_source,
      "lib/document.rb" => original_source,
      "checks/full_detecting.rb" => full_detecting,
      "checks/reader_only.rb" => reader_only_check,
      "checks/writer_only.rb" => writer_only_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        expected_mutation(
          file_path: "lib/document.rb",
          mutator: mutator,
          expected_source: original_source.sub(from, to),
          label: label
        )
      end

      super_doc = mut.call("superclass_removal", "class Document < BaseModel", "class Document", "Document < BaseModel removed")
      super_compact = mut.call("superclass_removal", "class CompactDoc < BaseModel; def own", "class CompactDoc; def own", "CompactDoc < BaseModel removed")
      mix_include = mut.call("mixin_removal", "include Auditable", "", "include Auditable removed")
      mix_extend_meta = mut.call("mixin_removal", "extend ClassMeta", "", "extend ClassMeta removed")
      mix_extend_del = mut.call("mixin_removal", "extend SimpleDelegate", "", "extend SimpleDelegate removed")
      mix_prepend = mut.call("mixin_removal", "prepend Wrapper", "", "prepend Wrapper removed")
      decl_alias = mut.call("declaration_removal", "alias_method :headline, :label", "", "alias_method removed")
      decl_delegate = mut.call("declaration_removal", "delegate :author,\n    to: :metadata", "", "delegate removed")
      attr_reader_del = mut.call("attr_accessor", "attr_reader :id", "", "attr_reader removed")
      attr_writer_del = mut.call("attr_accessor", "attr_writer :secret", "", "attr_writer removed")
      attr_acc_del = mut.call("attr_accessor", "attr_accessor :title", "", "attr_accessor removed")
      attr_acc_reader = mut.call("attr_accessor", "attr_accessor :title", "attr_reader :title", "attr_accessor -> attr_reader")
      attr_acc_writer = mut.call("attr_accessor", "attr_accessor :title", "attr_writer :title", "attr_accessor -> attr_writer")

      expected = [
        super_doc,
        super_compact,
        mix_include,
        mix_extend_meta,
        mix_extend_del,
        mix_prepend,
        decl_alias,
        decl_delegate,
        attr_reader_del,
        attr_writer_del,
        attr_acc_del,
        attr_acc_reader,
        attr_acc_writer
      ]

      config_yaml = <<~YAML
        disabled_mutators:
          - method_body
          - string_literal
          - statement_removal
      YAML

      full_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib:support checks/full_detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", full_report.status_for(m) }
      assert_equal 0, full_report.cli_exit_status

      reader_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib:support checks/reader_only.rb",
        config_yaml: config_yaml
      )
      assert_equal "survived", reader_report.status_for(super_doc)
      assert_equal "survived", reader_report.status_for(super_compact)
      assert_equal "survived", reader_report.status_for(mix_include)
      assert_equal "survived", reader_report.status_for(mix_extend_meta)
      assert_equal "killed", reader_report.status_for(mix_extend_del)
      assert_equal "survived", reader_report.status_for(mix_prepend)
      assert_equal "survived", reader_report.status_for(decl_alias)
      assert_equal "killed", reader_report.status_for(decl_delegate)
      assert_equal "survived", reader_report.status_for(attr_reader_del)
      assert_equal "survived", reader_report.status_for(attr_writer_del)
      assert_equal "killed", reader_report.status_for(attr_acc_del)
      assert_equal "survived", reader_report.status_for(attr_acc_reader)
      assert_equal "killed", reader_report.status_for(attr_acc_writer)
      assert_equal 1, reader_report.cli_exit_status

      writer_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib:support checks/writer_only.rb",
        config_yaml: config_yaml
      )
      assert_equal "killed", writer_report.status_for(attr_acc_del)
      assert_equal "killed", writer_report.status_for(attr_acc_reader)
      assert_equal "survived", writer_report.status_for(attr_acc_writer)
      assert_equal 1, writer_report.cli_exit_status
    end
  end

  def test_statement_removal_post_example_and_method_body_distinction_match_manual_execution
    original_source = "def post(log,id); log.push(id); :ok; end\n"

    return_only_check = <<~RUBY
      require "poster"

      log = []
      abort("return mismatch") unless post(log, 42) == :ok
    RUBY

    side_effect_check = <<~RUBY
      require "poster"

      log = []
      abort("return mismatch") unless post(log, 42) == :ok
      abort("log mismatch") unless log == [42]
    RUBY

    with_inline_project(
      "lib/poster.rb" => original_source,
      "checks/return_only.rb" => return_only_check,
      "checks/side_effect.rb" => side_effect_check
    ) do |project_dir|
      expected_body = expected_mutation(
        file_path: "lib/poster.rb",
        mutator: "method_body",
        expected_source: "def post(log,id); nil; end\n",
        label: "post method_body -> nil"
      )
      expected_stmt = expected_mutation(
        file_path: "lib/poster.rb",
        mutator: "statement_removal",
        expected_source: "def post(log,id); ; :ok; end\n",
        label: "post statement_removal log.push(id) -> removed"
      )

      # Return-only check kills method_body (:ok -> nil) while statement_removal survives
      return_only_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_body, expected_stmt],
        test_command: "#{RbConfig.ruby} -Ilib checks/return_only.rb"
      )
      assert_equal "killed", return_only_report.status_for(expected_body)
      assert_equal "survived", return_only_report.status_for(expected_stmt)
      assert_equal 1, return_only_report.cli_exit_status
      assert_equal 0, return_only_report.run_json.dig("summary", "ignored")

      # Checking both return value and array push kills both method_body and statement_removal
      full_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_body, expected_stmt],
        test_command: "#{RbConfig.ruby} -Ilib checks/side_effect.rb"
      )
      assert_equal "killed", full_report.status_for(expected_body)
      assert_equal "killed", full_report.status_for(expected_stmt)
      assert_equal 0, full_report.cli_exit_status
      assert_equal 0, full_report.run_json.dig("summary", "ignored")

      # Text output for --list and run reflects statement_removal accurately
      list_out, list_err, list_status = run_cli_raw(["--list", "lib/poster.rb"], chdir: project_dir)
      assert_equal 0, list_status.exitstatus
      assert_equal "", list_err
      assert_includes list_out, "lib/poster.rb:1 [statement_removal] log.push(id) -> "
      assert_includes list_out, "Total: 2 mutations (ignored: 0)"

      text_out, _text_err, text_status = run_cli_raw(
        ["--test-command", "#{RbConfig.ruby} -Ilib checks/return_only.rb", "lib/poster.rb"],
        chdir: project_dir
      )
      assert_equal 1, text_status.exitstatus
      assert_includes text_out, "SURVIVED [statement_removal] lib/poster.rb:1"
      assert_includes text_out, "  -def post(log,id); log.push(id); :ok; end"
      assert_includes text_out, "  +def post(log,id); ; :ok; end"
      assert_includes text_out, "Summary: total=2 killed=1 survived=1 timeout=0 ignored=0 score=50.00%"

      # enabled_mutators: [statement_removal] is allowed without duplicating; disabled_mutators ignores it
      enabled_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_body, expected_stmt],
        test_command: "#{RbConfig.ruby} -Ilib checks/side_effect.rb",
        config_yaml: "enabled_mutators:\n  - statement_removal\n"
      )
      assert_equal 0, enabled_report.cli_exit_status
      assert_equal 0, enabled_report.run_json.dig("summary", "ignored")

      disabled_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_body],
        test_command: "#{RbConfig.ruby} -Ilib checks/return_only.rb",
        config_yaml: "disabled_mutators:\n  - statement_removal\n"
      )
      assert_equal "killed", disabled_report.status_for(expected_body)
      assert_equal 0, disabled_report.cli_exit_status
      assert_equal 1, disabled_report.run_json.dig("summary", "ignored")

      ignore_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: [expected_body],
        test_command: "#{RbConfig.ruby} -Ilib checks/return_only.rb",
        config_yaml: "ignore:\n  - method: \"#post\"\n    mutators:\n      - statement_removal\n"
      )
      assert_equal "killed", ignore_report.status_for(expected_body)
      assert_equal 0, ignore_report.cli_exit_status
      assert_equal 1, ignore_report.run_json.dig("summary", "ignored")
    end
  end

  def test_statement_removal_forms_and_side_effects_match_manual_execution
    original_source = <<~RUBY
      class SideEffects
        attr_accessor :label, :counter, :flag

        def initialize
          @label = nil
          @counter = 0
          @flag = true
        end

        def run(log, store, items, active)
          log.push(
            :started
          )
          log << :shoveled
          self.label = :assigned
          self.counter += 1
          store[:key] = :stored
          store[:hits] += 1
          if active
            log.push(:branched)
          end
          items.each do |item|
            log.push(item)
            item
          end
          :ok
        ensure
          log.push(:ensured)
        end
      end
    RUBY

    return_only_check = <<~RUBY
      require "side_effects"

      svc = SideEffects.new
      log = []
      store = {hits: 0}
      abort("return") unless svc.run(log, store, [:i1], true) == :ok
    RUBY

    full_check = <<~RUBY
      require "side_effects"

      svc = SideEffects.new
      log = []
      store = {hits: 0}
      abort("return") unless svc.run(log, store, [:i1], true) == :ok
      abort("label") unless svc.label == :assigned
      abort("counter") unless svc.counter == 1
      abort("store key") unless store[:key] == :stored
      abort("store hits") unless store[:hits] == 1
      abort("log") unless log == [:started, :shoveled, :branched, :i1, :ensured]
    RUBY

    with_inline_project(
      "lib/side_effects.rb" => original_source,
      "checks/return_only.rb" => return_only_check,
      "checks/full.rb" => full_check
    ) do |project_dir|
      mut = lambda do |from, label|
        expected_mutation(
          file_path: "lib/side_effects.rb",
          mutator: "statement_removal",
          expected_source: original_source.sub(from, ""),
          label: label
        )
      end

      expected = [
        mut.call("log.push(\n      :started\n    )", "multiline call"),
        mut.call("log << :shoveled", "shovel <<"),
        mut.call("self.label = :assigned", "attribute write"),
        mut.call("self.counter += 1", "attribute compound write"),
        mut.call("store[:key] = :stored", "index write"),
        mut.call("store[:hits] += 1", "index compound write"),
        mut.call("log.push(:branched)", "branch tail call"),
        mut.call("items.each do |item|\n      log.push(item)\n      item\n    end", "block call"),
        mut.call("log.push(item)", "inside block call"),
        mut.call("log.push(:ensured)", "ensure tail call")
      ]

      config_yaml = <<~YAML
        disabled_mutators:
          - attr_accessor
          - block_body
          - boolean
          - conditional
          - method_body
          - numeric_literal
          - numeric_boundary
      YAML

      survived_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/return_only.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", survived_report.status_for(m) }
      assert_equal 1, survived_report.cli_exit_status

      killed_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/full.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", killed_report.status_for(m) }
      assert_equal 0, killed_report.cli_exit_status
    end
  end

  def test_numeric_boundary_forms_dedup_and_disable_pairs_match_manual_execution
    original_source = <<~RUBY
      class Window
        START = 0
        STEP = 1
        MASK = 0x10
        FLOAT_PAD = 1.5

        def self.slice_head(arr, limit = -1)
          arr[0..2] + [arr[limit]]
        end

        def self.power_zero
          0**2
        end

        def self.in_range?(x)
          x < 10
        end
      end
    RUBY

    # Strict check kills every non-equivalent boundary, literal, and comparison mutation (leaving only equivalent 0**1 and 0**3 surviving)
    detecting_check = <<~RUBY
      require "window"

      abort("START") unless Window::START == 0
      abort("STEP") unless Window::STEP == 1
      abort("MASK") unless Window::MASK == 16
      abort("FLOAT_PAD") unless Window::FLOAT_PAD == 1.5
      abort("slice_head") unless Window.slice_head([:a, :b, :c, :d]) == [:a, :b, :c, :d]
      abort("power_zero") unless Window.power_zero == 0
      abort("in_range 9") unless Window.in_range?(9) == true
      abort("in_range 10") unless Window.in_range?(10) == false
    RUBY

    # Weak check tests far from boundaries: in_range?(5) and in_range?(20) let 10 -> 9 / 11 and < -> <= survive,
    # and power_zero >= 0 lets 0**2 -> (-1)**2 and 1**2 survive (proving (-1)**2 == 1, NOT -1**2 == -1!)
    weak_check = <<~RUBY
      require "window"

      abort("START") unless Window::START == 0
      abort("STEP") unless Window::STEP == 1
      abort("MASK") unless Window::MASK == 16
      abort("FLOAT_PAD") unless Window::FLOAT_PAD == 1.5
      abort("slice_head") unless Window.slice_head([:a, :b, :c, :d]) == [:a, :b, :c, :d]
      abort("power_zero non-negative") unless Window.power_zero >= 0
      abort("in_range 5") unless Window.in_range?(5) == true
      abort("in_range 20") unless Window.in_range?(20) == false
    RUBY

    with_inline_project(
      "lib/window.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/weak.rb" => weak_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        expected_mutation(
          file_path: "lib/window.rb",
          mutator: mutator,
          expected_source: original_source.sub(from, to),
          label: label
        )
      end

      # 1. Both numeric_literal and numeric_boundary active (plus comparison on `x < 10`)
      lit_step_zero = mut.call("numeric_literal", "STEP = 1", "STEP = 0", "STEP numeric_literal 1 -> 0")
      lit_mask_zero = mut.call("numeric_literal", "MASK = 0x10", "MASK = 0", "MASK numeric_literal 0x10 -> 0")
      lit_float_zero = mut.call("numeric_literal", "FLOAT_PAD = 1.5", "FLOAT_PAD = 0", "FLOAT_PAD numeric_literal 1.5 -> 0")
      lit_limit_zero = mut.call("numeric_literal", "limit = -1", "limit = 0", "limit numeric_literal -1 -> 0")
      lit_range_end_zero = mut.call("numeric_literal", "arr[0..2]", "arr[0..0]", "range end numeric_literal 2 -> 0")
      lit_pow_exp_zero = mut.call("numeric_literal", "0**2", "0**0", "power exp numeric_literal 2 -> 0")
      lit_cmp_zero = mut.call("numeric_literal", "x < 10", "x < 0", "cmp numeric_literal 10 -> 0")

      bnd_start_neg = mut.call("numeric_boundary", "START = 0", "START = -1", "START 0 -> -1")
      bnd_start_pos = mut.call("numeric_boundary", "START = 0", "START = 1", "START 0 -> 1")
      bnd_step_zero = mut.call("numeric_boundary", "STEP = 1", "STEP = 0", "STEP numeric_boundary 1 -> 0")
      bnd_step_two = mut.call("numeric_boundary", "STEP = 1", "STEP = 2", "STEP 1 -> 2")
      bnd_mask_15 = mut.call("numeric_boundary", "MASK = 0x10", "MASK = 15", "MASK 0x10 -> 15")
      bnd_mask_17 = mut.call("numeric_boundary", "MASK = 0x10", "MASK = 17", "MASK 0x10 -> 17")
      bnd_limit_neg2 = mut.call("numeric_boundary", "limit = -1", "limit = -2", "limit -1 -> -2")
      bnd_limit_zero = mut.call("numeric_boundary", "limit = -1", "limit = 0", "limit numeric_boundary -1 -> 0")
      bnd_rstart_neg = mut.call("numeric_boundary", "arr[0..2]", "arr[-1..2]", "range start 0 -> -1")
      bnd_rstart_pos = mut.call("numeric_boundary", "arr[0..2]", "arr[1..2]", "range start 0 -> 1")
      bnd_rend_1 = mut.call("numeric_boundary", "arr[0..2]", "arr[0..1]", "range end 2 -> 1")
      bnd_rend_3 = mut.call("numeric_boundary", "arr[0..2]", "arr[0..3]", "range end 2 -> 3")
      bnd_pow_base_neg = mut.call("numeric_boundary", "0**2", "(-1)**2", "power base 0 -> (-1)")
      bnd_pow_base_pos = mut.call("numeric_boundary", "0**2", "1**2", "power base 0 -> 1")
      bnd_pow_exp_1 = mut.call("numeric_boundary", "0**2", "0**1", "power exp 2 -> 1")
      bnd_pow_exp_3 = mut.call("numeric_boundary", "0**2", "0**3", "power exp 2 -> 3")
      bnd_cmp_9 = mut.call("numeric_boundary", "x < 10", "x < 9", "cmp 10 -> 9")
      bnd_cmp_11 = mut.call("numeric_boundary", "x < 10", "x < 11", "cmp 10 -> 11")

      cmp_lte = mut.call("comparison", "x < 10", "x <= 10", "cmp < -> <=")
      cmp_gt = mut.call("comparison", "x < 10", "x > 10", "cmp < -> >")

      base_disabled = "disabled_mutators:\n  - method_body\n  - default_argument\n  - arithmetic\n  - range_boundary\n  - collection_empty\n"
      both_expected = [
        bnd_start_neg, bnd_start_pos,
        lit_step_zero, bnd_step_two,
        lit_mask_zero, bnd_mask_15, bnd_mask_17,
        lit_float_zero,
        lit_limit_zero, bnd_limit_neg2,
        bnd_rstart_neg, bnd_rstart_pos,
        lit_range_end_zero, bnd_rend_1, bnd_rend_3,
        bnd_pow_base_neg, bnd_pow_base_pos,
        lit_pow_exp_zero, bnd_pow_exp_1, bnd_pow_exp_3,
        cmp_lte, cmp_gt,
        lit_cmp_zero, bnd_cmp_9, bnd_cmp_11
      ]

      killed_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: both_expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: base_disabled
      )
      both_expected.each do |m|
        expected_status = (m == bnd_pow_exp_1 || m == bnd_pow_exp_3) ? "survived" : "killed"
        assert_equal expected_status, killed_report.status_for(m), "Unexpected status for #{m.label}"
      end
      assert_equal 1, killed_report.cli_exit_status

      weak_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: both_expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/weak.rb",
        config_yaml: base_disabled
      )
      # Notice (-1)**2 == 1 >= 0 SURVIVES weak_check (if unparenthesized -1**2 == -1 it would have failed!)
      assert_equal "survived", weak_report.status_for(bnd_pow_base_neg)
      assert_equal "survived", weak_report.status_for(bnd_pow_base_pos)
      assert_equal "survived", weak_report.status_for(bnd_cmp_9)
      assert_equal "survived", weak_report.status_for(bnd_cmp_11)
      assert_equal "survived", weak_report.status_for(cmp_lte)
      assert_equal "killed", weak_report.status_for(cmp_gt)
      assert_equal "killed", weak_report.status_for(bnd_start_neg)
      assert_equal "killed", weak_report.status_for(bnd_step_two)
      assert_equal 1, weak_report.cli_exit_status

      # 2. Disabling numeric_literal leaves numeric_boundary emitting `1 -> 0` and `-1 -> 0`
      no_lit_expected = [
        bnd_start_neg, bnd_start_pos,
        bnd_step_zero, bnd_step_two,
        bnd_mask_15, bnd_mask_17,
        bnd_limit_neg2, bnd_limit_zero,
        bnd_rstart_neg, bnd_rstart_pos,
        bnd_rend_1, bnd_rend_3,
        bnd_pow_base_neg, bnd_pow_base_pos,
        bnd_pow_exp_1, bnd_pow_exp_3,
        bnd_cmp_9, bnd_cmp_11
      ]
      no_lit_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: no_lit_expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: "#{base_disabled}  - comparison\n  - numeric_literal\n"
      )
      assert_equal "killed", no_lit_report.status_for(bnd_step_zero)
      assert_equal "killed", no_lit_report.status_for(bnd_limit_zero)
      assert_equal "killed", no_lit_report.status_for(bnd_pow_base_neg)

      # 3. Disabling numeric_boundary leaves numeric_literal and comparison intact
      no_bnd_expected = [
        lit_step_zero, lit_mask_zero, lit_float_zero,
        lit_limit_zero, lit_range_end_zero, lit_pow_exp_zero,
        cmp_lte, cmp_gt, lit_cmp_zero
      ]
      no_bnd_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: no_bnd_expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: "#{base_disabled}  - numeric_boundary\n"
      )
      no_bnd_expected.each { |m| assert_equal "killed", no_bnd_report.status_for(m) }
      assert_equal 0, no_bnd_report.cli_exit_status
    end
  end

  def test_visibility_removal_callability_and_kept_definitions_match_manual_execution
    original_source = <<~RUBY
      class Account
        def self.build; :build; end
        private_class_method :build
        private_class_method def self.secret_factory; :secret_factory; end

        def balance; :balance; end
        def statement; :statement; end
        private :balance, :statement
        private
        def pin; :pin; end
        public
        def summary; :summary; end
        protected def compare_key; :compare_key; end

        class << self
          private
          def audit; :audit; end
        end
      end
    RUBY

    # Checks the external callability of every method (and that each definition is kept)
    detecting_check = <<~RUBY
      require "account"

      %i[build secret_factory audit].each do |name|
        abort("singleton \#{name} callable") if Account.respond_to?(name)
        abort("singleton \#{name} lost") unless Account.send(name) == name
      end
      account = Account.new
      %i[balance statement pin compare_key].each do |name|
        abort("\#{name} callable") if account.respond_to?(name)
        abort("\#{name} lost") unless account.send(name) == name
      end
      abort("summary hidden") unless account.summary == :summary
    RUBY

    # Calls every method through send only, so visibility changes are not observed
    definition_only_check = <<~RUBY
      require "account"

      %i[build secret_factory audit].each do |name|
        abort("singleton \#{name} lost") unless Account.send(name) == name
      end
      account = Account.new
      %i[balance statement pin summary compare_key].each do |name|
        abort("\#{name} lost") unless account.send(name) == name
      end
    RUBY

    with_inline_project(
      "lib/account.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/definition_only.rb" => definition_only_check
    ) do |project_dir|
      mut = lambda do |from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/account.rb",
          mutator: "visibility_removal",
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end

      expected = [
        mut.call("  private_class_method :build\n", "  \n", "private_class_method :build removed"),
        mut.call("private_class_method def self.secret_factory", "def self.secret_factory", "private_class_method def modifier removed"),
        mut.call("private :balance, :statement", "private :statement", ":balance removed"),
        mut.call("private :balance, :statement", "private :balance", ":statement removed"),
        mut.call("  private\n  def pin", "  \n  def pin", "private before pin removed"),
        mut.call("  public\n  def summary", "  \n  def summary", "public after private removed"),
        mut.call("protected def compare_key", "def compare_key", "protected def modifier removed"),
        mut.call("    private\n    def audit", "    \n    def audit", "singleton class private removed")
      ]
      config_yaml = "enabled_mutators:\n  - visibility_removal\ndisabled_mutators:\n  - method_body\n"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status
      assert_equal 8, detecting_report.run_json.dig("summary", "ignored")

      definition_only_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{RbConfig.ruby} -Ilib checks/definition_only.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", definition_only_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, definition_only_report.cli_exit_status
    end
  end

  def test_concern_block_declarations_match_manual_execution
    original_source = <<~RUBY
      module Trackable
        extend ActiveSupport::Concern

        included do
          include Labeling
          attr_accessor :tag
          alias_method :title, :label
          private :secret
        end

        class_methods do
          include Registry
          attr_reader :registry
          private :build
        end
      end
    RUBY

    requires = <<~RUBY
      require "active_support/concern"
      require "labeling"
      require "registry"
      require "trackable"
      require "item"
    RUBY

    # Observes every declaration through the including class
    detecting_check = requires + <<~RUBY
      item = Item.new
      abort("Labeling missing") unless item.is_a?(Labeling)
      item.tag = :t
      abort("tag accessor broken") unless item.tag == :t
      abort("title alias missing") unless item.title == :label
      abort("secret callable") if item.respond_to?(:secret)
      abort("registry reader missing") unless Item.respond_to?(:registry)
      abort("build callable") if Item.respond_to?(:build)
      abort("build lost") unless Item.send(:build).is_a?(Item)
    RUBY

    # Only loads the files, so only removals that break later declarations are detected
    load_only_check = requires + "Item.new\n"

    with_inline_project(
      "lib/trackable.rb" => original_source,
      "lib/labeling.rb" => "module Labeling\n  def label; :label; end\n  def secret; :secret; end\nend\n",
      "lib/registry.rb" => "module Registry\n  def build; new; end\nend\n",
      "lib/item.rb" => "class Item\n  include Trackable\nend\n",
      "support/active_support/concern.rb" => File.read(File.expand_path("fixtures/active_support/concern.rb", __dir__)),
      "checks/detecting.rb" => detecting_check,
      "checks/load_only.rb" => load_only_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/trackable.rb",
          mutator: mutator,
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end

      load_breaking = [
        mut.call("mixin_removal", "  extend ActiveSupport::Concern\n", "  \n", "extend ActiveSupport::Concern removed"),
        mut.call("mixin_removal", "    include Labeling\n", "    \n", "included include removed"),
        mut.call("mixin_removal", "    include Registry\n", "    \n", "class_methods include removed")
      ]
      behavioural = [
        mut.call("attr_accessor", "    attr_accessor :tag\n", "    \n", "included attr_accessor removed"),
        mut.call("attr_accessor", "attr_accessor :tag", "attr_reader :tag", "included attr_accessor to reader"),
        mut.call("attr_accessor", "attr_accessor :tag", "attr_writer :tag", "included attr_accessor to writer"),
        mut.call("declaration_removal", "    alias_method :title, :label\n", "    \n", "included alias_method removed"),
        mut.call("visibility_removal", "    private :secret\n", "    \n", "included private removed"),
        mut.call("attr_accessor", "    attr_reader :registry\n", "    \n", "class_methods attr_reader removed"),
        mut.call("visibility_removal", "    private :build\n", "    \n", "class_methods private removed")
      ]
      expected = load_breaking + behavioural
      config_yaml = "enabled_mutators:\n  - visibility_removal\n"
      ruby = "#{RbConfig.ruby} -Ilib:support"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: ["lib/trackable.rb"],
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      load_only_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/load_only.rb",
        target_paths: ["lib/trackable.rb"],
        config_yaml: config_yaml
      )
      load_breaking.each { |m| assert_equal "killed", load_only_report.status_for(m), "Unexpected status for #{m.label}" }
      behavioural.each { |m| assert_equal "survived", load_only_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, load_only_report.cli_exit_status
    end
  end

  def test_rails_validation_removal_matches_manual_execution
    user_source = <<~RUBY
      class User < ApplicationRecord
        include Trackable
        attr_accessor :name, :email, :token, :age, :note

        validates :name, presence: true
        validates! :token, presence: true
        validates_presence_of :email
        validate :check_age
        validate { errors.add(:email, :format) if email.to_s.include?(" ") }
        validates_with AgeLimit, maximum: 150
        validates_each :name do |record, attribute, value|
          record.errors.add(attribute, :lowercase) if value.to_s.match?(/\\A[a-z]/)
        end
        validate def check_note_length
          errors.add(:note, :too_long) if note.to_s.size > 5
        end

        def check_age
          errors.add(:age, :negative) if age.to_i.negative?
        end
      end
    RUBY
    trackable_source = <<~RUBY
      module Trackable
        extend ActiveSupport::Concern

        included do
          validates :note, presence: true
        end
      end
    RUBY

    requires = <<~RUBY
      require "active_support/concern"
      require "active_record/base"
      require "application_record"
      require "age_limit"
      require "concerns/trackable"
      require "user"
      VALID = {name: "Ann", email: "ann@example.com", token: "t", age: 30, note: "n"}.freeze
    RUBY

    # Checks a valid input and one invalid input per declaration
    detecting_check = requires + <<~RUBY
      abort("valid input rejected") unless User.new(**VALID).valid?
      {name: "", email: "", age: -1, note: ""}.each do |attribute, value|
        abort("blank or negative \#{attribute} accepted") if User.new(**VALID, attribute => value).valid?
      end
      abort("email with a space accepted") if User.new(**VALID, email: "ann @example.com").valid?
      abort("age over the limit accepted") if User.new(**VALID, age: 151).valid?
      abort("lowercase name accepted") if User.new(**VALID, name: "ann").valid?
      abort("long note accepted") if User.new(**VALID, note: "too long").valid?
      abort("check_note_length lost") unless User.new(**VALID).respond_to?(:check_note_length)
      begin
        User.new(**VALID, token: nil).valid?
        abort("missing token accepted")
      rescue ActiveRecord::StrictValidationFailed
      end
    RUBY

    # Checks only that a valid input is accepted, so no removed validation is noticed
    valid_only_check = requires + "abort('valid input rejected') unless User.new(**VALID).valid?\n"

    with_inline_project(
      "app/models/user.rb" => user_source,
      "app/models/concerns/trackable.rb" => trackable_source,
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base\nend\n",
      "app/models/age_limit.rb" => "class AgeLimit\n  def initialize(maximum:) = @maximum = maximum\n\n  def validate(record)\n    record.errors.add(:age, :too_large) if record.age > @maximum\n  end\nend\n",
      "support/active_record/base.rb" => File.read(File.expand_path("fixtures/active_record/base.rb", __dir__)),
      "support/active_support/concern.rb" => File.read(File.expand_path("fixtures/active_support/concern.rb", __dir__)),
      "checks/detecting.rb" => detecting_check,
      "checks/valid_only.rb" => valid_only_check
    ) do |project_dir|
      mut = lambda do |file_path, source, from, label|
        assert_equal 1, source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: file_path,
          mutator: "rails_validation_removal",
          expected_source: source.sub(from) { from[/\A */] + "\n" },
          label: label
        )
      end
      user = ->(from, label) { mut.call("app/models/user.rb", user_source, from, label) }

      expected = [
        user.call("  validates :name, presence: true\n", "validates removed"),
        user.call("  validates! :token, presence: true\n", "validates! removed"),
        user.call("  validates_presence_of :email\n", "validates_presence_of removed"),
        user.call("  validate :check_age\n", "validate method removed"),
        user.call("  validate { errors.add(:email, :format) if email.to_s.include?(\" \") }\n", "validate block removed"),
        user.call("  validates_with AgeLimit, maximum: 150\n", "validates_with removed"),
        user.call("  validates_each :name do |record, attribute, value|\n    record.errors.add(attribute, :lowercase) if value.to_s.match?(/\\A[a-z]/)\n  end\n", "validates_each removed"),
        expected_mutation(
          file_path: "app/models/user.rb",
          mutator: "rails_validation_removal",
          expected_source: user_source.sub("  validate def check_note_length\n") { "  def check_note_length\n" },
          label: "validate def modifier removed"
        ),
        mut.call("app/models/concerns/trackable.rb", trackable_source, "    validates :note, presence: true\n", "concern included validates removed")
      ]
      # Only rails_validation_removal is active, so the comparison covers exactly its mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - ["rails_validation_removal"]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Iapp/models:support"
      target_paths = ["app/models/user.rb", "app/models/concerns/trackable.rb"]

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      valid_only_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/valid_only.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", valid_only_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, valid_only_report.cli_exit_status
    end
  end

  def test_rails_callback_removal_matches_manual_execution
    controller_source = <<~RUBY
      class PostsController < ApplicationController
        skip_before_action :require_login, only: :index
        prepend_before_action :set_locale
        before_action :load_post, only: :show
        around_action :measure
        after_action { headers["X-Done"] = "1" }
        before_action def track_visit
          headers["X-Visit"] = action_name_for_log
        end

        def index = render(plain: "index \#{@locale}")

        def show = render(plain: "show \#{@post}")

        private

        def set_locale = @locale = params.fetch(:locale, "en")

        def load_post = @post = params.fetch(:id)

        def measure
          headers["X-Measured"] = "before"
          yield
          headers["X-Measured"] = "after"
        end

        def action_name_for_log = "visited"
      end
    RUBY
    user_source = <<~RUBY
      class User < ApplicationRecord
        include Trackable
        attr_accessor :name, :email, :status, :saves

        after_initialize { self.status ||= "draft" }
        before_validation :normalize_email
        before_save :strip_name
        around_save :count_saves
        after_save :log_save
        after_create_commit :enqueue_welcome

        def normalize_email = self.email = email.to_s.downcase

        def strip_name = self.name = name.to_s.strip

        def count_saves
          self.saves = saves.to_i + 1
          yield
        end

        def log_save = AUDIT << [:saved, name]

        def enqueue_welcome = AUDIT << [:welcome, email]
      end
    RUBY
    trackable_source = <<~RUBY
      module Trackable
        extend ActiveSupport::Concern

        included do
          after_save { AUDIT << [:tracked, name] }
        end
      end
    RUBY

    requires = <<~RUBY
      require "action_controller/base"
      require "active_support/concern"
      require "active_record/base"
      require "application_controller"
      require "application_record"
      require "posts_controller"
      require "concerns/trackable"
      require "user"
      AUDIT = []
    RUBY

    # Checks each action's response and each save side effect
    detecting_check = requires + <<~RUBY
      index = PostsController.new(locale: "ja").process(:index)
      abort("index: \#{index.status} \#{index.body.inspect}") unless [index.status, index.body] == [200, "index ja"]
      abort("index headers: \#{index.headers}") unless index.headers == {"X-Visit" => "visited", "X-Measured" => "after", "X-Done" => "1"}
      abort("show without login") unless PostsController.new(id: "1").process(:show).status == 401
      show = PostsController.new(id: "1", user: "ann").process(:show)
      abort("show: \#{show.body.inspect}") unless show.body == "show 1"
      abort("track_visit lost") unless PostsController.private_method_defined?(:track_visit) || PostsController.method_defined?(:track_visit)

      user = User.new(name: " Ann ", email: "ANN@EXAMPLE.COM")
      abort("initialize: \#{user.status.inspect}") unless user.status == "draft"
      abort("save failed") unless user.save
      abort("attributes: \#{[user.name, user.email, user.saves].inspect}") unless [user.name, user.email, user.saves] == ["Ann", "ann@example.com", 1]
      expected_audit = [[:tracked, "Ann"], [:saved, "Ann"], [:welcome, "ann@example.com"]]
      abort("audit: \#{AUDIT.inspect}") unless AUDIT == expected_audit
    RUBY

    # Checks only the return values, so no removed callback is noticed
    return_value_check = requires + <<~RUBY
      abort("index raised") unless PostsController.new.process(:index).is_a?(PostsController)
      abort("save failed") unless User.new(name: "Ann", email: "ann@example.com").save
    RUBY

    with_inline_project(
      "app/controllers/posts_controller.rb" => controller_source,
      "app/controllers/application_controller.rb" => "class ApplicationController < ActionController::Base\n  before_action :require_login\n\n  private\n\n  def require_login = params[:user] || head(401)\nend\n",
      "app/models/user.rb" => user_source,
      "app/models/concerns/trackable.rb" => trackable_source,
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base\nend\n",
      "support/action_controller/base.rb" => File.read(File.expand_path("fixtures/action_controller/base.rb", __dir__)),
      "support/active_record/base.rb" => File.read(File.expand_path("fixtures/active_record/base.rb", __dir__)),
      "support/active_support/concern.rb" => File.read(File.expand_path("fixtures/active_support/concern.rb", __dir__)),
      "checks/detecting.rb" => detecting_check,
      "checks/return_value.rb" => return_value_check
    ) do |project_dir|
      mut = lambda do |file_path, source, from, label|
        assert_equal 1, source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: file_path,
          mutator: "rails_callback_removal",
          expected_source: source.sub(from) { from[/\A */] + "\n" },
          label: label
        )
      end
      controller = ->(from, label) { mut.call("app/controllers/posts_controller.rb", controller_source, from, label) }
      user = ->(from, label) { mut.call("app/models/user.rb", user_source, from, label) }

      expected = [
        controller.call("  skip_before_action :require_login, only: :index\n", "skip_before_action removed"),
        controller.call("  prepend_before_action :set_locale\n", "prepend_before_action removed"),
        controller.call("  before_action :load_post, only: :show\n", "before_action removed"),
        controller.call("  around_action :measure\n", "around_action removed"),
        controller.call("  after_action { headers[\"X-Done\"] = \"1\" }\n", "after_action block removed"),
        expected_mutation(
          file_path: "app/controllers/posts_controller.rb",
          mutator: "rails_callback_removal",
          expected_source: controller_source.sub("  before_action def track_visit\n") { "  def track_visit\n" },
          label: "before_action def modifier removed"
        ),
        user.call("  after_initialize { self.status ||= \"draft\" }\n", "after_initialize block removed"),
        user.call("  before_validation :normalize_email\n", "before_validation removed"),
        user.call("  before_save :strip_name\n", "before_save removed"),
        user.call("  around_save :count_saves\n", "around_save removed"),
        user.call("  after_save :log_save\n", "after_save removed"),
        user.call("  after_create_commit :enqueue_welcome\n", "after_create_commit removed"),
        mut.call("app/models/concerns/trackable.rb", trackable_source, "    after_save { AUDIT << [:tracked, name] }\n", "concern included after_save removed")
      ]
      # Only rails_callback_removal is active, so the comparison covers exactly its mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - ["rails_callback_removal"]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Iapp/controllers:app/models:support"
      target_paths = ["app/controllers/posts_controller.rb", "app/models/user.rb", "app/models/concerns/trackable.rb"]

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      return_value_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/return_value.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", return_value_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, return_value_report.cli_exit_status
    end
  end

  def test_string_interpolation_and_heredoc_match_manual_execution
    original_source = <<~RUBY
      # frozen_string_literal: true

      class Notifier
        def initialize(name, count)
          @name = name
          @count = count
        end

        def subject
          %Q(Hello \#@name)
        end

        def summary
          "\#{@count} new for \#{@name}"
        end

        def body
          <<~TEXT
            Dear \#@name,
            \#{@count} messages
          TEXT
        end

        def footer(lines)
          [<<~A, <<~B]
            Regards
          A
            \#{lines} lines
          B
        end
      end
    RUBY

    requires = <<~RUBY
      require "notifier"
      notifier = Notifier.new("Ann", 3)
    RUBY

    # Checks the full text of every message
    detecting_check = requires + <<~RUBY
      abort("subject: \#{notifier.subject.inspect}") unless notifier.subject == "Hello Ann"
      abort("summary: \#{notifier.summary.inspect}") unless notifier.summary == "3 new for Ann"
      abort("body: \#{notifier.body.inspect}") unless notifier.body == "Dear Ann,\\n3 messages\\n"
      abort("footer: \#{notifier.footer(2).inspect}") unless notifier.footer(2) == ["Regards\\n", "2 lines\\n"]
    RUBY

    # Checks only that messages are strings, so no missing interpolation or empty body is noticed.
    # Appending also checks that emptied interpolated strings stay unfrozen under the magic comment.
    type_check = requires + <<~RUBY
      abort("types") unless [notifier.subject, notifier.summary, notifier.body, *notifier.footer(2)].all?(String)
      notifier.subject << "!"
      notifier.summary << "!"
    RUBY

    with_inline_project(
      "lib/notifier.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/type_only.rb" => type_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/notifier.rb",
          mutator: mutator,
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end

      expected = [
        mut.call("string_interpolation", "%Q(Hello \#@name)", "%Q(Hello \#{})", "%Q instance variable interpolation emptied"),
        mut.call("string_interpolation", "%Q(Hello \#@name)", "\"\#{}\"", "%Q string emptied"),
        mut.call("string_interpolation", "\"\#{@count} new for", "\"\#{} new for", "first interpolation emptied"),
        mut.call("string_interpolation", "new for \#{@name}\"", "new for \#{}\"", "last interpolation emptied"),
        mut.call("string_interpolation", "\"\#{@count} new for \#{@name}\"", "\"\#{}\"", "interpolated string emptied"),
        mut.call("string_interpolation", "Dear \#@name,", "Dear \#{},", "heredoc instance variable interpolation emptied"),
        mut.call("string_interpolation", "      \#{@count} messages", "      \#{} messages", "heredoc line-leading interpolation emptied"),
        mut.call("heredoc", "      Dear \#@name,\n      \#{@count} messages\n", "", "heredoc body emptied"),
        mut.call("heredoc", "      Regards\n", "", "first heredoc on a line emptied"),
        mut.call("string_interpolation", "      \#{lines} lines", "      \#{} lines", "second heredoc interpolation emptied"),
        mut.call("heredoc", "      \#{lines} lines\n", "", "second heredoc on a line emptied")
      ]
      # Only string_interpolation and heredoc are active, so the comparison covers exactly their mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - %w[string_interpolation heredoc]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      type_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/type_only.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", type_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, type_report.cli_exit_status
    end
  end

  def test_case_branch_matches_manual_execution_for_checks_of_every_branch_and_of_fallbacks_only
    original_source = <<~RUBY
      # frozen_string_literal: true

      class Shipping
        def self.zone(country)
          case country
          when "JP", "KR" then :asia
          when "US"
            :america
          else
            :other
          end
        end

        def self.fee(zone)
          case zone
          when :asia then 500
          else 1000
          end
        end

        def self.size(weight)
          case
          when weight > 10 then :heavy
          when weight > 1, weight == 1 then :medium
          else :light
          end
        end
      end
    RUBY

    requires = <<~RUBY
      require "shipping"
    RUBY

    # Checks every clause and condition, and that a value matching the only clause gets its fee
    detecting_check = requires + <<~RUBY
      abort("zone") unless %w[JP KR US FR].map { |c| Shipping.zone(c) } == %i[asia asia america other]
      abort("fee") unless [Shipping.fee(:asia), Shipping.fee(:europe)] == [500, 1000]
      abort("size") unless [20, 5, 1, 0].map { |w| Shipping.size(w) } == %i[heavy medium medium light]
    RUBY

    # Checks only the fallback values and that the results are symbols, so no missing branch is noticed
    fallback_check = requires + <<~RUBY
      abort("zone") unless Shipping.zone("FR") == :other && Shipping.zone("JP").is_a?(Symbol)
      abort("fee") unless Shipping.fee(:europe) == 1000
      abort("size") unless Shipping.size(0) == :light && Shipping.size(5).is_a?(Symbol)
    RUBY

    with_inline_project(
      "lib/shipping.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/fallback.rb" => fallback_check
    ) do |project_dir|
      mut = lambda do |from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/shipping.rb",
          mutator: "case_branch",
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end

      expected = [
        mut.call("    when \"JP\", \"KR\" then :asia\n", "    \n", "clause with two conditions removed"),
        mut.call("when \"JP\", \"KR\"", "when \"KR\"", "first condition removed"),
        mut.call("when \"JP\", \"KR\"", "when \"JP\"", "last condition removed"),
        mut.call("    when \"US\"\n      :america\n", "    \n      \n", "multi-line clause removed"),
        mut.call("when :asia then 500", "when :asia then nil", "only clause's body turned into nil"),
        mut.call("    when weight > 10 then :heavy\n", "    \n", "first clause of a case without a subject removed"),
        mut.call("    when weight > 1, weight == 1 then :medium\n", "    \n", "last clause before else removed"),
        mut.call("when weight > 1, weight == 1", "when weight == 1", "first expression condition removed"),
        mut.call("when weight > 1, weight == 1", "when weight > 1", "last expression condition removed")
      ]
      # Only case_branch is active, so the comparison covers exactly its mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - %w[case_branch]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      fallback_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/fallback.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", fallback_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, fallback_report.cli_exit_status
    end
  end

  def test_rescue_body_matches_manual_execution_for_checks_of_failures_and_of_successes_only
    original_source = <<~RUBY
      # frozen_string_literal: true

      class Gateway
        def self.charge(client, log)
          client.call
        rescue ArgumentError
          log << :invalid
          raise
        rescue IOError
          :offline
        ensure
          log << :closed
        end

        def self.amount(text) = Integer(text) rescue 0
      end
    RUBY

    requires = <<~RUBY
      require "gateway"
    RUBY

    # Checks the value, the exception raised again and the cleanup when each exception is caught
    detecting_check = requires + <<~RUBY
      log = []
      abort("paid") unless Gateway.charge(-> { :paid }, log) == :paid && log == [:closed]
      log = []
      begin
        Gateway.charge(-> { raise ArgumentError }, log)
        abort("not raised again")
      rescue ArgumentError
      end
      abort("invalid") unless log == [:invalid, :closed]
      log = []
      abort("offline") unless Gateway.charge(-> { raise IOError }, log) == :offline && log == [:closed]
      abort("amount") unless Gateway.amount("x") == 0 && Gateway.amount("5") == 5
    RUBY

    # Checks only runs that raise no exception, so no handling going missing is noticed
    success_check = requires + <<~RUBY
      log = []
      abort("paid") unless Gateway.charge(-> { :paid }, log) == :paid && log == [:closed]
      abort("amount") unless Gateway.amount("5") == 5
    RUBY

    with_inline_project(
      "lib/gateway.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/success.rb" => success_check
    ) do |project_dir|
      mut = lambda do |from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/gateway.rb",
          mutator: "rescue_body",
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end

      expected = [
        mut.call("    log << :invalid\n    raise\n", "    nil\n    \n", "body raising again turned into nil"),
        mut.call("rescue IOError\n    :offline", "rescue IOError\n    nil", "fallback body turned into nil"),
        mut.call("rescue 0", "rescue nil", "rescue modifier fallback turned into nil")
      ]
      # Only rescue_body is active, so the comparison covers exactly its mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - %w[rescue_body]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      success_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/success.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", success_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, success_report.cli_exit_status
    end
  end

  def test_regexp_matches_manual_execution_for_checks_of_extra_characters_empty_input_and_case_and_of_matches_only
    original_source = <<~'RUBY'
      # frozen_string_literal: true

      class Token
        CODE = /\A[A-Z]+-\d*\z/

        def self.valid?(text) = CODE.match?(text)

        def self.version?(text) = /^v\d+(?:\.\d+)?$/i.match?(text)
      end
    RUBY

    requires = <<~RUBY
      require "token"
    RUBY

    # Checks text with an extra character before or after, without the repeated or optional part,
    # and in another case, each of which the original rejects or accepts
    detecting_check = requires + <<~RUBY
      abort("code") unless Token.valid?("AB-12") && Token.valid?("AB-")
      abort("code prefix") if Token.valid?("xAB-1")
      abort("code suffix") if Token.valid?("AB-1x")
      abort("code letters") if Token.valid?("-1")
      abort("code case") if Token.valid?("ab-1")
      abort("code empty") if Token.valid?("")
      abort("version") unless Token.version?("v1.2") && Token.version?("v1") && Token.version?("V1")
      abort("version prefix") if Token.version?("xv1")
      abort("version suffix") if Token.version?("v1x")
      abort("version digits") if Token.version?("v") || Token.version?("v1.")
    RUBY

    # Checks only text that matches, so no anchor, quantifier or flag going missing is noticed
    match_check = requires + <<~RUBY
      abort("code") unless Token.valid?("AB-12")
      abort("version") unless Token.version?("v1.2")
    RUBY

    with_inline_project(
      "lib/token.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/match.rb" => match_check
    ) do |project_dir|
      mut = lambda do |from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/token.rb",
          mutator: "regexp",
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end

      expected = [
        mut.call('/\A[A-Z]+-', "/[A-Z]+-", "\\A removed"),
        mut.call("[A-Z]+-", "[A-Z]*-", "+ after a class swapped for *"),
        mut.call('-\d*\z/', '-\d+\z/', "* swapped for +"),
        mut.call('\d*\z/', '\d*/', "\\z removed"),
        mut.call("\\d*\\z/\n", "\\d*\\z/i\n", "i added"),
        mut.call("/^v", "/v", "^ removed"),
        mut.call('v\d+(', 'v\d*(', "+ after a character type swapped for *"),
        mut.call('.\d+)', '.\d*)', "+ in a group swapped for *"),
        mut.call(")?$", ")$", "optional group made required"),
        mut.call("?$/", "?/", "$ removed"),
        mut.call("$/i", "$/", "i removed")
      ]
      # Only regexp is active, so the comparison covers exactly its mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - %w[regexp]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      match_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/match.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", match_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, match_report.cli_exit_status
    end
  end

  def test_collection_mutators_match_manual_execution_for_value_checks_and_type_only_checks
    original_source = <<~RUBY
      # frozen_string_literal: true

      class Menu
        SIZES = %i[small large].freeze
        DEFAULTS = {size: :small, extras: [], cup: :paper}.freeze

        def initialize(extras)
          @extras = extras
        end

        def items
          [
            "tea", # hot
            "juice",
          ]
        end

        def order(size)
          {**DEFAULTS, size: size, extras: [*@extras, "ice"]}
        end

        def tags
          %w[cold]
        end
      end
    RUBY

    requires = <<~RUBY
      require "menu"
      menu = Menu.new(["lemon"])
    RUBY

    # Checks every value
    detecting_check = requires + <<~RUBY
      abort("sizes") unless Menu::SIZES == [:small, :large]
      abort("defaults") unless Menu::DEFAULTS == {size: :small, extras: [], cup: :paper}
      abort("items") unless menu.items == ["tea", "juice"]
      abort("order") unless menu.order(:large) == {size: :large, extras: ["lemon", "ice"], cup: :paper}
      abort("tags") unless menu.tags == ["cold"]
    RUBY

    # Checks only the types, so no missing element or emptied literal is noticed.
    # Appending also checks that an emptied literal is a new, unfrozen one like the original.
    type_check = requires + <<~RUBY
      abort("types") unless [Menu::SIZES, menu.items, menu.tags].all?(Array) && [Menu::DEFAULTS, menu.order(:large)].all?(Hash)
      menu.items << "water"
      menu.order(:large)[:note] = "x"
    RUBY

    with_inline_project(
      "lib/menu.rb" => original_source,
      "checks/detecting.rb" => detecting_check,
      "checks/type_only.rb" => type_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        assert_equal 1, original_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/menu.rb",
          mutator: mutator,
          expected_source: original_source.sub(from) { to },
          label: label
        )
      end
      defaults = "{size: :small, extras: [], cup: :paper}"
      items = "[\n      \"tea\", # hot\n      \"juice\",\n    ]"
      order = "{**DEFAULTS, size: size, extras: [*@extras, \"ice\"]}"

      expected = [
        mut.call("array_element_removal", "%i[small large]", "%i[large]", "first symbol removed"),
        mut.call("array_element_removal", "%i[small large]", "%i[small]", "last symbol removed"),
        mut.call("collection_empty", "%i[small large]", "%i[]", "symbol array emptied"),
        mut.call("hash_element_removal", defaults, "{extras: [], cup: :paper}", "first pair removed"),
        mut.call("hash_element_removal", defaults, "{size: :small, cup: :paper}", "middle pair removed"),
        mut.call("hash_element_removal", defaults, "{size: :small, extras: []}", "last pair removed"),
        mut.call("collection_empty", defaults, "{}", "constant hash emptied"),
        mut.call("array_element_removal", "      \"tea\", # hot\n", "      # hot\n", "element before a comment removed"),
        mut.call("array_element_removal", "      \"juice\",\n", "      \n", "last element with a trailing comma removed"),
        mut.call("collection_empty", items, "[\n       # hot\n      \n    ]", "multi-line array emptied, keeping its lines and comment"),
        mut.call("hash_element_removal", order, "{size: size, extras: [*@extras, \"ice\"]}", "double splat removed"),
        mut.call("hash_element_removal", order, "{**DEFAULTS, extras: [*@extras, \"ice\"]}", "pair after a double splat removed"),
        mut.call("hash_element_removal", order, "{**DEFAULTS, size: size}", "pair holding an array removed"),
        mut.call("collection_empty", order, "{}", "hash with a double splat emptied"),
        mut.call("array_element_removal", "[*@extras, \"ice\"]", "[\"ice\"]", "splat removed"),
        mut.call("array_element_removal", "[*@extras, \"ice\"]", "[*@extras]", "element after a splat removed"),
        mut.call("collection_empty", "[*@extras, \"ice\"]", "[]", "nested array emptied"),
        mut.call("collection_empty", "%w[cold]", "%w[]", "single-word array emptied")
      ]
      # Only the collection mutators are active, so the comparison covers exactly their mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - %w[array_element_removal hash_element_removal collection_empty]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      type_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/type_only.rb",
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", type_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, type_report.cli_exit_status
    end
  end

  def test_rails_scope_removal_matches_manual_execution
    post_source = <<~RUBY
      class Post < ApplicationRecord
        include Visible
        attr_accessor :title, :published, :position, :visible

        default_scope { order(:position) }
        scope :published, -> { where(published: true) }
        scope :titled, ->(title) { where(title:) }
        scope :labeled, -> { all } do
          def labels = map(&:title).join(",")
        end
      end
    RUBY
    visible_source = <<~RUBY
      module Visible
        extend ActiveSupport::Concern

        included do
          default_scope { where(visible: true) }
          scope :at, ->(position) { where(position:) }
        end
      end
    RUBY

    requires = <<~RUBY
      require "active_support/concern"
      require "active_record/base"
      require "application_record"
      require "concerns/visible"
      require "post"
      [["b", true, 2, true], ["a", true, 1, true], ["c", false, 3, true], ["hidden", true, 0, false]].each do |title, published, position, visible|
        abort("save failed") unless Post.new(title:, published:, position:, visible:).save
      end
    RUBY

    # Checks each named scope's response and the rows the default scopes leave
    detecting_check = requires + <<~RUBY
      abort("all: \#{Post.all.map(&:title)}") unless Post.all.map(&:title) == %w[a b c]
      abort("published: \#{Post.published.map(&:title)}") unless Post.published.map(&:title) == %w[a b]
      abort("titled") unless Post.titled("c").map(&:title) == %w[c]
      abort("labeled") unless Post.labeled.labels == "a,b,c"
      abort("at") unless Post.at(2).map(&:title) == %w[b]
    RUBY

    # Checks only that records are saved, so no removed scope is noticed
    return_value_check = requires + <<~RUBY
      abort("unscoped") unless Post.unscoped.count == 4
    RUBY

    with_inline_project(
      "app/models/post.rb" => post_source,
      "app/models/concerns/visible.rb" => visible_source,
      "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base\nend\n",
      "support/active_record/base.rb" => File.read(File.expand_path("fixtures/active_record/base.rb", __dir__)),
      "support/active_support/concern.rb" => File.read(File.expand_path("fixtures/active_support/concern.rb", __dir__)),
      "checks/detecting.rb" => detecting_check,
      "checks/return_value.rb" => return_value_check
    ) do |project_dir|
      mut = lambda do |file_path, source, from, label|
        assert_equal 1, source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: file_path,
          mutator: "rails_scope_removal",
          expected_source: source.sub(from) { from[/\A */] + "\n" },
          label: label
        )
      end
      post = ->(from, label) { mut.call("app/models/post.rb", post_source, from, label) }
      visible = ->(from, label) { mut.call("app/models/concerns/visible.rb", visible_source, from, label) }

      expected = [
        post.call("  default_scope { order(:position) }\n", "default_scope removed"),
        post.call("  scope :published, -> { where(published: true) }\n", "scope removed"),
        post.call("  scope :titled, ->(title) { where(title:) }\n", "scope with an argument removed"),
        post.call("  scope :labeled, -> { all } do\n    def labels = map(&:title).join(\",\")\n  end\n", "scope with an extension block removed"),
        visible.call("    default_scope { where(visible: true) }\n", "concern included default_scope removed"),
        visible.call("    scope :at, ->(position) { where(position:) }\n", "concern included scope removed")
      ]
      # Only rails_scope_removal is active, so the comparison covers exactly its mutations
      config_yaml = "disabled_mutators:\n" + (Rbymtnts::Mutators::DEFAULT_NAMES - ["rails_scope_removal"]).map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Iapp/models:support"
      target_paths = ["app/models/post.rb", "app/models/concerns/visible.rb"]

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      return_value_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/return_value.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", return_value_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, return_value_report.cli_exit_status
    end
  end

  def test_rails_persistence_matches_manual_execution_for_invalid_and_successful_records
    # A plain service object outside any Rails base class; every bang call is followed by a log entry.
    accounts_source = <<~RUBY
      module Accounts
        LOG = []

        module_function

        def register(name)
          user = User.new(name:)
          user.save!
          LOG << [:registered, name]
          user
        end

        def sign_up(name) = User.create!(name:).tap { LOG << [:signed_up, name] }

        def rename(user, name)
          user.update!(name:)
          LOG << [:renamed, name]
        end

        def close(user)
          user&.destroy!
          LOG << [:closed, user.name]
        end

        def invite(name)
          User.find_or_create_by!(name:) { |user| user.email = "invited" }
            .tap { LOG << [:invited, name] }
        end

        def claim(name) = User.create_or_find_by!(name:).tap { LOG << [:claimed, name] }

        def first_named(name) = User.where(name:).first_or_create!.tap { LOG << [:first_named, name] }
      end
    RUBY
    user_source = <<~RUBY
      class User < ActiveRecord::Base
        attr_accessor :name, :email, :locked

        validates :name, presence: true
        before_destroy { throw :abort if locked }
      end
    RUBY
    requires = <<~RUBY
      require "active_record/base"
      require "user"
      require "accounts"
    RUBY

    # Feeds invalid records and checks that each call raises before its log entry is written
    detecting_check = requires + <<~RUBY
      def expect_failure(label, error)
        yield
        abort("\#{label}: no \#{error}")
      rescue error
        abort("\#{label}: logged after failure \#{Accounts::LOG.inspect}") unless Accounts::LOG.empty?
      end

      expect_failure("register", ActiveRecord::RecordInvalid) { Accounts.register(nil) }
      expect_failure("sign_up", ActiveRecord::RecordInvalid) { Accounts.sign_up(nil) }
      expect_failure("rename", ActiveRecord::RecordInvalid) { Accounts.rename(User.create!(name: "ann"), "") }
      expect_failure("close", ActiveRecord::RecordNotDestroyed) { Accounts.close(User.create!(name: "bob", locked: true)) }
      expect_failure("invite", ActiveRecord::RecordInvalid) { Accounts.invite(nil) }
      expect_failure("claim", ActiveRecord::RecordInvalid) { Accounts.claim(nil) }
      expect_failure("first_named", ActiveRecord::RecordInvalid) { Accounts.first_named(nil) }
    RUBY

    # Uses only valid records, where the bang and non-bang calls behave the same
    success_check = requires + <<~RUBY
      abort("register") unless Accounts.register("ann").persisted?
      abort("sign_up") unless Accounts.sign_up("bob").persisted?
      Accounts.rename(User.find_or_create_by!(name: "cat"), "cy")
      abort("rename") unless User.where(name: "cy").any?
      closed = User.create!(name: "dan")
      Accounts.close(closed)
      abort("close") unless closed.destroyed?
      abort("invite") unless Accounts.invite("eve").email == "invited"
      abort("claim") unless Accounts.claim("fay").persisted?
      abort("first_named") unless Accounts.first_named("ann").equal?(User.where(name: "ann").first)
      expected_log = [
        [:registered, "ann"], [:signed_up, "bob"], [:renamed, "cy"], [:closed, "dan"],
        [:invited, "eve"], [:claimed, "fay"], [:first_named, "ann"]
      ]
      abort("log: \#{Accounts::LOG.inspect}") unless Accounts::LOG == expected_log
    RUBY

    with_inline_project(
      "app/services/accounts.rb" => accounts_source,
      "app/models/user.rb" => user_source,
      "support/active_record/base.rb" => File.read(File.expand_path("fixtures/active_record/base.rb", __dir__)),
      "checks/detecting.rb" => detecting_check,
      "checks/success.rb" => success_check
    ) do |project_dir|
      mut = lambda do |from, label|
        assert_equal 1, accounts_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "app/services/accounts.rb",
          mutator: "rails_persistence",
          expected_source: accounts_source.sub(from) { from.sub("!", "") },
          label: label
        )
      end

      expected = [
        mut.call("user.save!", "save! to save"),
        mut.call("User.create!", "create! to create"),
        mut.call("user.update!", "update! to update"),
        mut.call("user&.destroy!", "destroy! to destroy"),
        mut.call("User.find_or_create_by!", "find_or_create_by! to find_or_create_by"),
        mut.call("User.create_or_find_by!", "create_or_find_by! to create_or_find_by"),
        mut.call("first_or_create!", "first_or_create! to first_or_create")
      ]
      # Only rails_persistence is active, so the comparison covers exactly its mutations
      config_yaml = "enabled_mutators:\n  - rails_persistence\ndisabled_mutators:\n" +
        Rbymtnts::Mutators::DEFAULT_NAMES.map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Iapp/services:app/models:support"
      target_paths = ["app/services/accounts.rb", "app/models/user.rb"]

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      success_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/success.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", success_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, success_report.cli_exit_status
    end
  end

  def test_argument_mutators_match_manual_execution_for_value_checks_and_type_only_checks
    pricing_source = <<~RUBY
      class Base
        def parts = @parts
        def initialize(*parts) = (@parts = parts)
      end

      class Quote < Base
        def tax = @tax

        def initialize(net, tax = 0)
          super(net)
          @tax = tax
        end
      end

      module Pricing
        def self.build(net, tax)
          Quote.new net, tax
        end

        def self.charge(quote, rate)
          quote&.parts&.sum.then { |sum| price(sum + quote.tax, rate, fee: 1) }
        end

        def self.price(amount, rate = 0, fee: 0) = (amount * (1 + rate)) + fee

        def self.each_part(quote) = quote.parts.each { |part| yield part, quote.tax }
      end
    RUBY

    # Checks the values each argument carries
    detecting_check = <<~RUBY
      require "pricing"

      quote = Pricing.build(100, 8)
      abort("parts: \#{quote.parts.inspect}") unless quote.parts == [100]
      abort("tax: \#{quote.tax.inspect}") unless quote.tax == 8
      charged = Pricing.charge(quote, 0.5)
      abort("charge: \#{charged.inspect}") unless charged == 163.0
      seen = []
      Pricing.each_part(quote) { |part, tax| seen << [part, tax] }
      abort("each_part: \#{seen.inspect}") unless seen == [[100, 8]]
    RUBY

    # Only checks that the calls return without errors
    type_only_check = <<~RUBY
      require "pricing"

      quote = Pricing.build(100, 8)
      abort("charge") unless Pricing.charge(quote, 0.5).is_a?(Numeric)
      Pricing.each_part(quote) { |*| }
    RUBY

    with_inline_project(
      "lib/pricing.rb" => pricing_source,
      "checks/detecting.rb" => detecting_check,
      "checks/type_only.rb" => type_only_check
    ) do |project_dir|
      mut = lambda do |mutator, from, to, label|
        assert_equal 1, pricing_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/pricing.rb",
          mutator: mutator,
          expected_source: pricing_source.sub(from) { to },
          label: label
        )
      end

      expected = [
        mut.call("argument_removal", "super(net)", "super()", "super without its argument"),
        mut.call("argument_removal", "Quote.new net, tax", "Quote.new(tax)", "new without net"),
        mut.call("argument_removal", "Quote.new net, tax", "Quote.new net", "new without tax"),
        mut.call("argument_swap", "Quote.new net, tax", "Quote.new(tax, net)", "new with net and tax swapped"),
        mut.call("argument_removal", "price(sum + quote.tax, rate, fee: 1)", "price(rate, fee: 1)", "price without amount"),
        mut.call("argument_removal", "price(sum + quote.tax, rate, fee: 1)", "price(sum + quote.tax, fee: 1)", "price without rate"),
        mut.call("argument_removal", "price(sum + quote.tax, rate, fee: 1)", "price(sum + quote.tax, rate)", "price without fee"),
        mut.call("argument_swap", "price(sum + quote.tax, rate, fee: 1)", "price(rate, sum + quote.tax, fee: 1)", "price with amount and rate swapped"),
        mut.call("argument_removal", "yield part, quote.tax", "yield(quote.tax)", "yield without part"),
        mut.call("argument_removal", "yield part, quote.tax", "yield part", "yield without tax"),
        mut.call("argument_swap", "yield part, quote.tax", "yield(quote.tax, part)", "yield with part and tax swapped")
      ]
      # Only the argument mutators are active, so the comparison covers exactly their mutations
      config_yaml = "enabled_mutators:\n  - argument_removal\n  - argument_swap\ndisabled_mutators:\n" +
        Rbymtnts::Mutators::DEFAULT_NAMES.map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"
      target_paths = ["lib/pricing.rb"]

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      type_only_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/type_only.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", type_only_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, type_only_report.cli_exit_status
    end
  end

  def test_symbol_literal_matches_manual_execution_for_value_checks_and_type_only_checks
    ticket_source = <<~RUBY
      class Ticket
        attr_reader :state
        STATES = %i[open closed].freeze

        def initialize(state = :open) = (@state = state)

        def closed? = state == :closed

        def summary = {state: state, priority: :"high priority"}

        def names = STATES.map(&:to_s)

        def escalate = label(:urgent)

        def label(name) = send(:format_label, name)

        def format_label(name) = name
      end
    RUBY

    # Compares the values the symbols carry
    detecting_check = <<~RUBY
      require "ticket"

      ticket = Ticket.new
      abort("states: \#{Ticket::STATES.inspect}") unless Ticket::STATES == [:open, :closed]
      abort("state: \#{ticket.state.inspect}") unless ticket.state == :open
      abort("closed?") unless !ticket.closed? && Ticket.new(:closed).closed?
      abort("summary: \#{ticket.summary.inspect}") unless ticket.summary == {state: :open, priority: :"high priority"}
      abort("names: \#{ticket.names.inspect}") unless ticket.names == %w[open closed]
      abort("escalate: \#{ticket.escalate.inspect}") unless ticket.escalate == :urgent
    RUBY

    # Only checks that the values are symbols (or booleans)
    type_only_check = <<~RUBY
      require "ticket"

      ticket = Ticket.new
      abort("states") unless Ticket::STATES.all?(Symbol)
      abort("state") unless ticket.state.is_a?(Symbol)
      abort("closed?") unless [true, false].include?(Ticket.new(:closed).closed?)
      abort("summary") unless ticket.summary.values.all?(Symbol)
      abort("names") unless ticket.names.all?(String)
      abort("escalate") unless ticket.escalate.is_a?(Symbol)
    RUBY

    with_inline_project(
      "lib/ticket.rb" => ticket_source,
      "checks/detecting.rb" => detecting_check,
      "checks/type_only.rb" => type_only_check
    ) do |project_dir|
      mut = lambda do |from, to, label|
        assert_equal 1, ticket_source.scan(from).size, "Ambiguous fragment for #{label}"
        expected_mutation(
          file_path: "lib/ticket.rb",
          mutator: "symbol_literal",
          expected_source: ticket_source.sub(from) { to },
          label: label
        )
      end

      # attr_reader's name, the hash key, &:to_s and send's method name are left alone
      expected = [
        mut.call("%i[open closed]", "%i[__rbymtnts__ closed]", "first state"),
        mut.call("%i[open closed]", "%i[open __rbymtnts__]", "second state"),
        mut.call("state = :open", "state = :__rbymtnts__", "default state"),
        mut.call("== :closed", "== :__rbymtnts__", "compared state"),
        mut.call(":\"high priority\"", ":\"__rbymtnts__\"", "hash value"),
        mut.call("label(:urgent)", "label(:__rbymtnts__)", "argument")
      ]
      # Only symbol_literal is active, so the comparison covers exactly its mutations
      config_yaml = "enabled_mutators:\n  - symbol_literal\ndisabled_mutators:\n" +
        Rbymtnts::Mutators::DEFAULT_NAMES.map { |name| "  - #{name}\n" }.join
      ruby = "#{RbConfig.ruby} -Ilib"
      target_paths = ["lib/ticket.rb"]

      detecting_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/detecting.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "killed", detecting_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 0, detecting_report.cli_exit_status

      type_only_report = compare_cli_with_manual(
        project_dir: project_dir,
        expected_mutations: expected,
        test_command: "#{ruby} checks/type_only.rb",
        target_paths: target_paths,
        config_yaml: config_yaml
      )
      expected.each { |m| assert_equal "survived", type_only_report.status_for(m), "Unexpected status for #{m.label}" }
      assert_equal 1, type_only_report.cli_exit_status
    end
  end

  private

  def fixture_project(name)
    File.join(FIXTURES_ROOT, name, "project")
  end

  def fixture_expected(name, filename)
    File.join(FIXTURES_ROOT, name, "expected", filename)
  end
end
