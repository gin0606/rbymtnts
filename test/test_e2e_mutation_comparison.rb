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
    expected_boolean = expected_mutation(
      file_path: "lib/policy.rb",
      mutator: "boolean",
      expected_file: fixture_expected("declaration_arg", "boolean_strict_mode_false.rb"),
      label: "declaration_arg boolean true -> false"
    )

    killed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib:support checks/detecting.rb"
    )
    assert_equal "killed", killed_report.status_for(expected_boolean)
    assert_equal 0, killed_report.cli_exit_status

    survived_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib:support checks/non_detecting.rb"
    )
    assert_equal "survived", survived_report.status_for(expected_boolean)
    assert_equal 1, survived_report.cli_exit_status
  end

  def test_boolean_block_defined_method_killed_and_survived_match_manual_execution
    project_dir = fixture_project("block_method")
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
    expected = [expected_boolean, expected_body]

    killed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: "#{RbConfig.ruby} -Ilib:support checks/detecting.rb"
    )
    assert_equal "killed", killed_report.status_for(expected_boolean)
    assert_equal "killed", killed_report.status_for(expected_body)
    assert_equal 0, killed_report.cli_exit_status

    mixed_report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: expected,
      test_command: "#{RbConfig.ruby} -Ilib:support checks/non_detecting.rb"
    )
    assert_equal "survived", mixed_report.status_for(expected_boolean)
    assert_equal "killed", mixed_report.status_for(expected_body)
    assert_equal 1, mixed_report.cli_exit_status
  end

  def test_same_comparison_input_matches_across_execution_modes
    project_dir = fixture_project("block_method")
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

    sequential = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean, expected_body],
      test_command: test_command,
      cli_args: ["-j", "1"]
    )
    parallel = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean, expected_body],
      test_command: test_command,
      cli_args: ["-j", "2"]
    )

    assert_equal "survived", sequential.status_for(expected_boolean)
    assert_equal "killed", sequential.status_for(expected_body)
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
    assert_includes err_extra.message, "unexpected CLI (1)"
    assert_includes err_extra.message, "[method_body]"
  end

  def test_load_failure_is_classified_as_killed_and_preserves_original_files
    project_dir = fixture_project("load_failure")
    expected_boolean = expected_mutation(
      file_path: "lib/boot_config.rb",
      mutator: "boolean",
      expected_file: fixture_expected("load_failure", "boolean_ready_false.rb"),
      label: "load_failure boolean true -> false"
    )

    report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib:support checks/check.rb"
    )

    assert_includes report.baseline_result.stdout, "BOOT_CHECK_BODY_REACHED"
    match = report.match_for(expected_boolean)
    assert_equal "killed", match.status
    assert_equal 0, report.cli_exit_status
    refute_includes match.manual_result.stdout, "BOOT_CHECK_BODY_REACHED"
    assert_includes match.manual_result.stderr, "LoadError"
  end

  def test_timeout_is_classified_as_timeout_and_preserves_original_files
    project_dir = fixture_project("timeout")
    expected_boolean = expected_mutation(
      file_path: "lib/wait_config.rb",
      mutator: "boolean",
      expected_file: fixture_expected("timeout", "boolean_fast_false.rb"),
      label: "timeout boolean true -> false"
    )

    report = compare_cli_with_manual(
      project_dir: project_dir,
      expected_mutations: [expected_boolean],
      test_command: "#{RbConfig.ruby} -Ilib:support checks/check.rb",
      timeout: 1.5
    )

    match = report.match_for(expected_boolean)
    assert_equal "timeout", match.status
    assert_equal true, match.manual_result.timed_out
    assert_equal 1, report.cli_exit_status
    assert_equal 1, report.run_json.dig("summary", "timeout")
    assert_equal 0, report.run_json.dig("summary", "killed")
    assert_equal 0, report.run_json.dig("summary", "survived")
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

  private

  def fixture_project(name)
    File.join(FIXTURES_ROOT, name, "project")
  end

  def fixture_expected(name, filename)
    File.join(FIXTURES_ROOT, name, "expected", filename)
  end
end
