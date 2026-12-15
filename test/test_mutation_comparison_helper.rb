# frozen_string_literal: true

require "test_helper"
require_relative "support/mutation_comparison_helper"

class TestMutationComparisonHelper < Minitest::Test
  include MutationComparisonHelper

  SAMPLE_SOURCE = <<~RUBY
    # frozen_string_literal: true

    class Sample
      ENABLED = true

      def self.check
        a = true
        a
      end
    end
  RUBY

  def test_reconstruct_and_verify_single_line_multiline_and_line_deletion
    expected_const = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "boolean",
      expected_source: SAMPLE_SOURCE.sub("ENABLED = true", "ENABLED = false"),
      label: "constant boolean"
    )
    expected_body = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "method_body",
      expected_source: <<~RUBY,
        # frozen_string_literal: true

        class Sample
          ENABLED = true

          def self.check
            nil
          end
        end
      RUBY
      label: "multiline method_body"
    )

    cli_const = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = false"],
      "status" => "killed"
    }
    cli_body = {
      "file_path" => "lib/sample.rb",
      "start_line" => 7,
      "end_line" => 8,
      "mutator" => "method_body",
      "original" => "a = true\n    a",
      "replacement" => "nil",
      "before_lines" => ["    a = true", "    a"],
      "after_lines" => ["    nil"],
      "status" => "survived"
    }

    originals = {"lib/sample.rb" => SAMPLE_SOURCE}
    list_json = {"total" => 2, "ignored" => 0, "mutations" => [cli_const, cli_body]}
    verify_cli_list_matches(
      original_sources: originals,
      expected_mutations: [expected_const, expected_body],
      list_json: list_json
    )

    manual_results = {
      expected_const.diff_key => ManualRunResult.new(exit_status: 1, termsig: nil, timed_out: false, stdout: "", stderr: ""),
      expected_body.diff_key => ManualRunResult.new(exit_status: 0, termsig: nil, timed_out: false, stdout: "", stderr: "")
    }
    run_json = {
      "summary" => {"total" => 2, "killed" => 1, "survived" => 1, "timeout" => 0, "ignored" => 0, "score" => 50.0},
      "mutations" => [cli_const, cli_body]
    }
    matched = verify_cli_run_matches(
      original_sources: originals,
      expected_mutations: [expected_const, expected_body],
      manual_results_by_key: manual_results,
      run_json: run_json,
      cli_exit_status: 1
    )
    assert_equal %w[killed survived], matched.map(&:status)

    # Whole-line deletion including trailing newline reconstructs exact expected file
    mixin_src = "class C\n  include M\n  def x; 1; end\nend\n"
    deletion_entry = {
      "file_path" => "lib/c.rb",
      "start_line" => 2,
      "end_line" => 3,
      "mutator" => "mixin_removal",
      "original" => "  include M\n",
      "replacement" => "",
      "before_lines" => ["  include M", "  def x; 1; end"],
      "after_lines" => ["  def x; 1; end"]
    }
    assert_equal "class C\n  def x; 1; end\nend\n", reconstruct_mutated_source(mixin_src, deletion_entry)
  end

  def test_rejects_missing_expected_mutation
    expected_const = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "boolean",
      expected_source: SAMPLE_SOURCE.sub("ENABLED = true", "ENABLED = false"),
      label: "constant boolean"
    )
    expected_method = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "boolean",
      expected_source: SAMPLE_SOURCE.sub("a = true", "a = false"),
      label: "method boolean"
    )

    only_const = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = false"],
      "status" => "killed"
    }

    originals = {"lib/sample.rb" => SAMPLE_SOURCE}

    list_err = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const, expected_method],
        list_json: {"total" => 1, "mutations" => [only_const]}
      )
    end
    assert_includes list_err.message, "missing expected (1): method boolean"

    manual_results = {
      expected_const.diff_key => ManualRunResult.new(exit_status: 1, termsig: nil, timed_out: false, stdout: "", stderr: ""),
      expected_method.diff_key => ManualRunResult.new(exit_status: 1, termsig: nil, timed_out: false, stdout: "", stderr: "")
    }
    run_err = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const, expected_method],
        manual_results_by_key: manual_results,
        run_json: {"summary" => {"total" => 1, "killed" => 1, "survived" => 0, "timeout" => 0}, "mutations" => [only_const]},
        cli_exit_status: 0
      )
    end
    assert_includes run_err.message, "missing expected (1): method boolean"
  end

  def test_rejects_different_mutation_wrong_mutator_wrong_line_and_extra_mutation
    expected_const = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "boolean",
      expected_source: SAMPLE_SOURCE.sub("ENABLED = true", "ENABLED = false"),
      label: "constant boolean"
    )
    originals = {"lib/sample.rb" => SAMPLE_SOURCE}

    # Different replacement (nil instead of false)
    different_replacement = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "nil",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = nil"],
      "status" => "killed"
    }
    err_diff = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        list_json: {"total" => 1, "mutations" => [different_replacement]}
      )
    end
    assert_includes err_diff.message, "missing expected (1): constant boolean"
    assert_includes err_diff.message, "unexpected CLI (1)"

    # Wrong mutator name for same diff
    wrong_mutator = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "conditional",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = false"]
    }
    err_mut = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        list_json: {"total" => 1, "mutations" => [wrong_mutator]}
      )
    end
    assert_includes err_mut.message, "missing expected (1): constant boolean"
    assert_includes err_mut.message, "[conditional]"

    # Mutated a different line (line 7 instead of line 4)
    wrong_line = {
      "file_path" => "lib/sample.rb",
      "start_line" => 7,
      "end_line" => 7,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["    a = true"],
      "after_lines" => ["    a = false"]
    }
    err_line = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        list_json: {"total" => 1, "mutations" => [wrong_line]}
      )
    end
    assert_includes err_line.message, "lib/sample.rb:7"

    # Extra unexpected mutation alongside expected one
    valid_const = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = false"]
    }
    err_extra = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        list_json: {"total" => 2, "mutations" => [valid_const, wrong_line]}
      )
    end
    assert_includes err_extra.message, "unexpected CLI (1)"

    # Duplicate CLI mutation
    err_dup = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        list_json: {"total" => 2, "mutations" => [valid_const, valid_const]}
      )
    end
    assert_includes err_dup.message, "duplicate CLI mutation"
  end

  def test_rejects_status_summary_exit_code_and_diff_metadata_mismatches
    expected_const = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "boolean",
      expected_source: SAMPLE_SOURCE.sub("ENABLED = true", "ENABLED = false"),
      label: "constant boolean"
    )
    originals = {"lib/sample.rb" => SAMPLE_SOURCE}
    base_entry = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = false"],
      "status" => "survived"
    }

    # Status mismatch: manual killed vs CLI survived
    manual_killed = {
      expected_const.diff_key => ManualRunResult.new(exit_status: 1, termsig: nil, timed_out: false, stdout: "", stderr: "failed")
    }
    err_status = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        manual_results_by_key: manual_killed,
        run_json: {"summary" => {"total" => 1, "killed" => 0, "survived" => 1, "timeout" => 0}, "mutations" => [base_entry]},
        cli_exit_status: 1
      )
    end
    assert_includes err_status.message, "Status mismatch for constant boolean"
    assert_includes err_status.message, 'manual="killed", cli="survived"'

    # Summary mismatch
    manual_survived = {
      expected_const.diff_key => ManualRunResult.new(exit_status: 0, termsig: nil, timed_out: false, stdout: "", stderr: "")
    }
    err_summary = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        manual_results_by_key: manual_survived,
        run_json: {"summary" => {"total" => 1, "killed" => 1, "survived" => 0, "timeout" => 0}, "mutations" => [base_entry]},
        cli_exit_status: 1
      )
    end
    assert_includes err_summary.message, "CLI summary mismatch"

    # Exit status mismatch (0 when a mutant survived)
    err_exit = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        manual_results_by_key: manual_survived,
        run_json: {"summary" => {"total" => 1, "killed" => 0, "survived" => 1, "timeout" => 0}, "mutations" => [base_entry]},
        cli_exit_status: 0
      )
    end
    assert_includes err_exit.message, "CLI exit status mismatch: expected 1, got 0"

    # Corrupted before_lines
    err_before = assert_raises(MutationComparisonHelper::ComparisonError) do
      reconstruct_mutated_source(SAMPLE_SOURCE, base_entry.merge("before_lines" => ["  ENABLED = wrong"]))
    end
    assert_includes err_before.message, "do not match original source"

    # Inconsistent original/replacement vs before_lines/after_lines
    err_rep = assert_raises(MutationComparisonHelper::ComparisonError) do
      reconstruct_mutated_source(SAMPLE_SOURCE, base_entry.merge("replacement" => "nil"))
    end
    assert_includes err_rep.message, "inconsistent with before_lines/after_lines"

    # No-op diff (after_lines identical to before_lines)
    err_noop = assert_raises(MutationComparisonHelper::ComparisonError) do
      reconstruct_mutated_source(SAMPLE_SOURCE, base_entry.merge("replacement" => "true", "after_lines" => ["  ENABLED = true"]))
    end
    assert_includes err_noop.message, "no-op diff"

    # Out-of-bounds start_line and inconsistent end_line
    err_oob = assert_raises(MutationComparisonHelper::ComparisonError) do
      reconstruct_mutated_source(SAMPLE_SOURCE, base_entry.merge("start_line" => 99, "end_line" => 99))
    end
    assert_includes err_oob.message, "exceeds source length"

    err_end = assert_raises(MutationComparisonHelper::ComparisonError) do
      reconstruct_mutated_source(SAMPLE_SOURCE, base_entry.merge("end_line" => 6))
    end
    assert_includes err_end.message, "end_line 6 is inconsistent"

    # List total mismatch
    err_total = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        list_json: {"total" => 2, "mutations" => [base_entry]}
      )
    end
    assert_includes err_total.message, "CLI --list total (2) does not match mutations count (1)"

    # Timeout vs killed status mismatch and invalid CLI status
    manual_timeout = {
      expected_const.diff_key => ManualRunResult.new(exit_status: nil, termsig: 15, timed_out: true, stdout: "", stderr: "")
    }
    err_timeout = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        manual_results_by_key: manual_timeout,
        run_json: {"summary" => {"total" => 1, "killed" => 1, "survived" => 0, "timeout" => 0}, "mutations" => [base_entry.merge("status" => "killed")]},
        cli_exit_status: 0
      )
    end
    assert_includes err_timeout.message, 'manual="timeout", cli="killed"'

    # Timeout without survived expects exit status 0
    matched_timeout = verify_cli_run_matches(
      original_sources: originals,
      expected_mutations: [expected_const],
      manual_results_by_key: manual_timeout,
      run_json: {"summary" => {"total" => 1, "killed" => 0, "survived" => 0, "timeout" => 1}, "mutations" => [base_entry.merge("status" => "timeout")]},
      cli_exit_status: 0
    )
    assert_equal %w[timeout], matched_timeout.map(&:status)

    err_timeout_exit = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        manual_results_by_key: manual_timeout,
        run_json: {"summary" => {"total" => 1, "killed" => 0, "survived" => 0, "timeout" => 1}, "mutations" => [base_entry.merge("status" => "timeout")]},
        cli_exit_status: 1
      )
    end
    assert_includes err_timeout_exit.message, "CLI exit status mismatch: expected 0, got 1"

    err_invalid_status = assert_raises(MutationComparisonHelper::ComparisonError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const],
        manual_results_by_key: manual_killed,
        run_json: {"summary" => {"total" => 1, "killed" => 1, "survived" => 0, "timeout" => 0}, "mutations" => [base_entry.merge("status" => "unknown")]},
        cli_exit_status: 0
      )
    end
    assert_includes err_invalid_status.message, 'Invalid CLI status "unknown"'
  end

  def test_reconstruct_handles_repeated_token_on_same_line
    source = "flag = true && true\n"
    second_token_entry = {
      "file_path" => "lib/flag.rb",
      "start_line" => 1,
      "end_line" => 1,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["flag = true && true"],
      "after_lines" => ["flag = true && false"]
    }
    assert_equal "flag = true && false\n", reconstruct_mutated_source(source, second_token_entry)
  end

  def test_rejects_empty_and_duplicate_expected_mutations_in_direct_verification
    expected_const = expected_mutation(
      file_path: "lib/sample.rb",
      mutator: "boolean",
      expected_source: SAMPLE_SOURCE.sub("ENABLED = true", "ENABLED = false"),
      label: "constant boolean"
    )
    cli_const = {
      "file_path" => "lib/sample.rb",
      "start_line" => 4,
      "end_line" => 4,
      "mutator" => "boolean",
      "original" => "true",
      "replacement" => "false",
      "before_lines" => ["  ENABLED = true"],
      "after_lines" => ["  ENABLED = false"],
      "status" => "killed"
    }
    originals = {"lib/sample.rb" => SAMPLE_SOURCE}
    manual_results = {
      expected_const.diff_key => ManualRunResult.new(exit_status: 1, termsig: nil, timed_out: false, stdout: "", stderr: "")
    }

    assert_raises(ArgumentError) do
      verify_cli_list_matches(original_sources: originals, expected_mutations: [], list_json: {"total" => 0, "mutations" => []})
    end
    assert_raises(ArgumentError) do
      verify_cli_list_matches(
        original_sources: originals,
        expected_mutations: [expected_const, expected_const],
        list_json: {"total" => 1, "mutations" => [cli_const]}
      )
    end
    assert_raises(ArgumentError) do
      verify_cli_run_matches(
        original_sources: originals,
        expected_mutations: [expected_const, expected_const],
        manual_results_by_key: manual_results,
        run_json: {"summary" => {"total" => 2, "killed" => 2, "survived" => 0, "timeout" => 0}, "mutations" => [cli_const]},
        cli_exit_status: 0
      )
    end
  end

  def test_value_types_enforce_invariants_and_immutability
    # ComparisonError must inherit StandardError (not Minitest::Assertion) so Minitest counts errors accurately
    assert_operator MutationComparisonHelper::ComparisonError, :<, StandardError
    refute_operator MutationComparisonHelper::ComparisonError, :<, Minitest::Assertion

    # ExpectedMutation validates types, normalizes UTF-8, and freezes fields
    mutable_source = +"# 日本語\nENABLED = false\n"
    exp = expected_mutation(file_path: "lib/sample.rb", mutator: "boolean", expected_source: mutable_source)
    mutable_source.replace("mutated")
    assert_equal "# 日本語\nENABLED = false\n", exp.expected_source
    assert_predicate exp.expected_source, :frozen?

    binary_utf8 = expected_mutation(file_path: "lib/sample.rb", mutator: "boolean", expected_source: "# 日本語\nENABLED = false\n".b)
    assert_equal exp.diff_key, binary_utf8.diff_key

    assert_raises(ArgumentError) { expected_mutation(file_path: "lib/sample.rb", mutator: :boolean, expected_source: "false\n") }
    assert_raises(ArgumentError) { expected_mutation(file_path: "", mutator: "boolean", expected_source: "false\n") }
    assert_raises(ArgumentError) { expected_mutation(file_path: "lib/sample.rb", mutator: "boolean", expected_source: "\xFF".b) }

    # ManualRunResult derives status from process termination fields and rejects invalid types
    survived = ManualRunResult.new(exit_status: 0, termsig: nil, timed_out: false, stdout: "", stderr: "")
    killed_exit = ManualRunResult.new(exit_status: 1, termsig: nil, timed_out: false, stdout: "", stderr: "")
    killed_sig = ManualRunResult.new(exit_status: nil, termsig: 9, timed_out: false, stdout: "", stderr: "")
    timed_out = ManualRunResult.new(exit_status: 0, termsig: nil, timed_out: true, stdout: "", stderr: "")
    assert_equal "survived", survived.status
    assert_predicate survived, :passed?
    assert_equal "killed", killed_exit.status
    refute_predicate killed_exit, :passed?
    assert_equal "killed", killed_sig.status
    assert_equal "timeout", timed_out.status
    refute_predicate timed_out, :passed?
    assert_raises(ArgumentError) { ManualRunResult.new(exit_status: "0", termsig: nil, timed_out: false, stdout: "", stderr: "") }
    assert_raises(ArgumentError) { ManualRunResult.new(exit_status: 0, termsig: nil, timed_out: nil, stdout: "", stderr: "") }

    # MatchedMutation freezes cli_entry independently and rejects mismatched status
    raw_entry = {"status" => "killed", "before_lines" => ["a"]}
    matched = MatchedMutation.new(expected: exp, cli_entry: raw_entry, manual_result: killed_exit)
    raw_entry["status"] = "survived"
    raw_entry["before_lines"] << "b"
    assert_equal "killed", matched.status
    assert_equal ["a"], matched.cli_entry["before_lines"]
    assert_raises(ArgumentError) { MatchedMutation.new(expected: exp, cli_entry: {"status" => "survived"}, manual_result: killed_exit) }
    assert_raises(ArgumentError) { MatchedMutation.new(expected: exp, cli_entry: {}, manual_result: killed_exit) }
  end
end
