# frozen_string_literal: true

require "bundler"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tempfile"
require "tmpdir"

module MutationComparisonHelper
  EXE_PATH = File.expand_path("../../exe/rbymtnts", __dir__)
  KILL_GRACE = 0.5
  POLL_INTERVAL = 0.02
  VALID_STATUSES = %w[killed survived timeout].freeze

  class ComparisonError < StandardError
  end

  ExpectedMutation = Data.define(:file_path, :mutator, :expected_source, :label) do
    def initialize(file_path:, mutator:, expected_source:, label:)
      unless file_path.is_a?(String) && !file_path.empty?
        raise ArgumentError, "file_path must be a non-empty String: #{file_path.inspect}"
      end
      unless mutator.is_a?(String) && !mutator.empty?
        raise ArgumentError, "mutator must be a non-empty String: #{mutator.inspect}"
      end
      unless expected_source.is_a?(String)
        raise ArgumentError, "expected_source must be a String: #{expected_source.inspect}"
      end
      unless label.is_a?(String) && !label.empty?
        raise ArgumentError, "label must be a non-empty String: #{label.inspect}"
      end

      normalized_source = if expected_source.encoding == Encoding::UTF_8
        raise ArgumentError, "expected_source must be valid UTF-8" unless expected_source.valid_encoding?

        expected_source.dup
      elsif expected_source.encoding == Encoding::ASCII_8BIT
        utf8 = expected_source.dup.force_encoding(Encoding::UTF_8)
        raise ArgumentError, "expected_source must be valid UTF-8" unless utf8.valid_encoding?

        utf8
      else
        expected_source.encode(Encoding::UTF_8)
      end

      super(
        file_path: file_path.dup.freeze,
        mutator: mutator.dup.freeze,
        expected_source: normalized_source.freeze,
        label: label.dup.freeze
      )
    end

    def diff_key
      [file_path, mutator, expected_source]
    end
  end

  ManualRunResult = Data.define(:exit_status, :termsig, :timed_out, :stdout, :stderr) do
    def initialize(exit_status:, termsig:, timed_out:, stdout:, stderr:)
      unless exit_status.nil? || exit_status.is_a?(Integer)
        raise ArgumentError, "exit_status must be an Integer or nil: #{exit_status.inspect}"
      end
      unless termsig.nil? || termsig.is_a?(Integer)
        raise ArgumentError, "termsig must be an Integer or nil: #{termsig.inspect}"
      end
      unless timed_out == true || timed_out == false
        raise ArgumentError, "timed_out must be a boolean: #{timed_out.inspect}"
      end
      unless stdout.is_a?(String) && stderr.is_a?(String)
        raise ArgumentError, "stdout and stderr must be Strings"
      end

      super(
        exit_status: exit_status,
        termsig: termsig,
        timed_out: timed_out,
        stdout: stdout.dup.freeze,
        stderr: stderr.dup.freeze
      )
    end

    def passed?
      !timed_out && termsig.nil? && exit_status == 0
    end

    def status
      if timed_out
        "timeout"
      elsif passed?
        "survived"
      else
        "killed"
      end
    end
  end

  MatchedMutation = Data.define(:expected, :cli_entry, :manual_result) do
    def initialize(expected:, cli_entry:, manual_result:)
      unless expected.is_a?(ExpectedMutation)
        raise ArgumentError, "expected must be an ExpectedMutation: #{expected.inspect}"
      end
      unless cli_entry.is_a?(Hash)
        raise ArgumentError, "cli_entry must be a Hash: #{cli_entry.inspect}"
      end
      unless manual_result.is_a?(ManualRunResult)
        raise ArgumentError, "manual_result must be a ManualRunResult: #{manual_result.inspect}"
      end

      cli_status = cli_entry["status"]
      unless VALID_STATUSES.include?(cli_status)
        raise ArgumentError, "cli_entry status must be one of #{VALID_STATUSES.join(", ")}: #{cli_status.inspect}"
      end
      unless cli_status == manual_result.status
        raise ArgumentError,
          "MatchedMutation requires matching statuses (cli=#{cli_status.inspect}, manual=#{manual_result.status.inspect})"
      end

      frozen_entry = cli_entry.each_with_object({}) do |(k, v), map|
        key = k.is_a?(String) ? k.dup.freeze : k
        val = if v.is_a?(String)
          v.dup.freeze
        elsif v.is_a?(Array)
          v.map { |elem| elem.is_a?(String) ? elem.dup.freeze : elem }.freeze
        else
          v
        end
        map[key] = val
      end.freeze

      super(expected: expected, cli_entry: frozen_entry, manual_result: manual_result)
    end

    def status
      cli_entry.fetch("status")
    end
  end

  ComparisonReport = Data.define(
    :baseline_result,
    :list_json,
    :run_json,
    :cli_exit_status,
    :cli_stderr,
    :matched_mutations
  ) do
    def initialize(baseline_result:, list_json:, run_json:, cli_exit_status:, cli_stderr:, matched_mutations:)
      super(
        baseline_result: baseline_result,
        list_json: list_json,
        run_json: run_json,
        cli_exit_status: cli_exit_status,
        cli_stderr: cli_stderr.dup.freeze,
        matched_mutations: matched_mutations.dup.freeze
      )
    end

    def match_for(expected_mutation)
      matched_mutations.find { |item| item.expected.diff_key == expected_mutation.diff_key } ||
        raise(ComparisonError, "No matched mutation found for #{expected_mutation.label}")
    end

    def status_for(expected_mutation)
      match_for(expected_mutation).status
    end
  end

  def expected_mutation(file_path:, mutator:, expected_file: nil, expected_source: nil, label: nil)
    if expected_file.nil? == expected_source.nil?
      raise ArgumentError, "Specify exactly one of expected_file or expected_source"
    end

    source = expected_file ? File.read(expected_file, encoding: Encoding::UTF_8) : expected_source
    ExpectedMutation.new(
      file_path: file_path,
      mutator: mutator,
      expected_source: source,
      label: label || "#{file_path} [#{mutator}]"
    )
  end

  def with_inline_project(files)
    Dir.mktmpdir("mutation-comparison-inline-") do |dir|
      files.each do |rel_path, content|
        full = File.join(dir, rel_path)
        FileUtils.mkdir_p(File.dirname(full))
        File.binwrite(full, content)
      end
      yield dir
    end
  end

  def run_command_in_fresh_process(command, chdir:, timeout: nil)
    Tempfile.create("manual-mutation-out-") do |out_file|
      Tempfile.create("manual-mutation-err-") do |err_file|
        execute_fresh_process(command, chdir: chdir, timeout: timeout, out_file: out_file, err_file: err_file)
      end
    end
  end

  def run_manual_baseline(project_dir:, test_command:, timeout: nil)
    Dir.mktmpdir("manual-baseline-") do |work_dir|
      copy_directory_contents(project_dir, work_dir)
      run_command_in_fresh_process(test_command, chdir: work_dir, timeout: timeout)
    end
  end

  def run_manual_mutation(project_dir:, expected_mutation:, test_command:, timeout: nil)
    Dir.mktmpdir("manual-mutation-") do |work_dir|
      copy_directory_contents(project_dir, work_dir)
      target = File.join(work_dir, expected_mutation.file_path)
      unless File.file?(target)
        raise ComparisonError, "Expected target file not found in project: #{expected_mutation.file_path}"
      end

      File.binwrite(target, expected_mutation.expected_source.b)
      run_command_in_fresh_process(test_command, chdir: work_dir, timeout: timeout)
    end
  end

  def run_cli_raw(args, chdir:, env: {})
    Open3.capture3(env, RbConfig.ruby, EXE_PATH, *args, chdir: chdir)
  end

  def snapshot_project_tree(root)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: root)
      .reject { |entry| entry.end_with?("/.", "/..") || entry == "." || entry == ".." }
      .sort
      .each_with_object({}) do |rel, map|
        full = File.join(root, rel)
        stat = File.lstat(full)
        map[rel] = if stat.symlink?
          [:symlink, File.readlink(full)]
        elsif stat.directory?
          [:dir, stat.mode & 0o777]
        else
          [:file, stat.mode & 0o777, File.binread(full)]
        end
      end
  end

  def reconstruct_mutated_source(original_source, cli_mutation)
    unless cli_mutation.is_a?(Hash)
      raise ComparisonError, "CLI mutation entry must be a JSON object, got #{cli_mutation.inspect}"
    end

    start_line = cli_mutation["start_line"]
    end_line = cli_mutation["end_line"]
    before_lines = cli_mutation["before_lines"]
    after_lines = cli_mutation["after_lines"]
    original = cli_mutation["original"]
    replacement = cli_mutation["replacement"]

    validate_diff_fields!(start_line, end_line, before_lines, after_lines, original, replacement)

    lines = original_source.split("\n", -1)
    start_idx = start_line - 1
    span = before_lines.size

    if start_idx + span > lines.size
      raise ComparisonError,
        "CLI mutation line range #{start_line}..#{start_line + span - 1} exceeds source length #{lines.size}"
    end

    actual_before = lines[start_idx, span]
    unless actual_before == before_lines
      raise ComparisonError,
        "CLI before_lines at line #{start_line} do not match original source:\n" \
        "  expected: #{actual_before.inspect}\n" \
        "  actual:   #{before_lines.inspect}"
    end

    before_text = before_lines.join("\n")
    after_text = after_lines.join("\n")
    unless replacement_consistent?(before_text, after_text, original, replacement)
      raise ComparisonError,
        "CLI original/replacement (#{original.inspect} -> #{replacement.inspect}) is inconsistent with " \
        "before_lines/after_lines (#{before_text.inspect} -> #{after_text.inspect})"
    end

    reconstructed = (lines[0, start_idx] + after_lines + lines[(start_idx + span)..]).join("\n")
    if reconstructed == original_source
      raise ComparisonError, "CLI mutation reconstructed identical source (no-op diff)"
    end

    reconstructed
  end

  def verify_cli_list_matches(original_sources:, expected_mutations:, list_json:)
    unless list_json.is_a?(Hash) && list_json["mutations"].is_a?(Array) && list_json["total"].is_a?(Integer)
      raise ComparisonError, "Invalid CLI --list JSON payload: #{list_json.inspect}"
    end

    mutations = list_json["mutations"]
    unless list_json["total"] == mutations.size
      raise ComparisonError,
        "CLI --list total (#{list_json["total"]}) does not match mutations count (#{mutations.size})"
    end

    match_entries_to_expected(
      original_sources: original_sources,
      expected_mutations: expected_mutations,
      cli_mutations: mutations,
      context: "CLI --list"
    )
  end

  def verify_cli_run_matches(original_sources:, expected_mutations:, manual_results_by_key:, run_json:, cli_exit_status:)
    unless run_json.is_a?(Hash) && run_json["mutations"].is_a?(Array) && run_json["summary"].is_a?(Hash)
      raise ComparisonError, "Invalid CLI run JSON payload: #{run_json.inspect}"
    end

    entries_by_key = match_entries_to_expected(
      original_sources: original_sources,
      expected_mutations: expected_mutations,
      cli_mutations: run_json["mutations"],
      context: "CLI run"
    )

    matched = expected_mutations.map do |expected|
      key = expected.diff_key
      cli_entry = entries_by_key.fetch(key)
      manual_result = manual_results_by_key.fetch(key)
      cli_status = cli_entry["status"]

      unless VALID_STATUSES.include?(cli_status)
        raise ComparisonError, "Invalid CLI status #{cli_status.inspect} for #{expected.label}"
      end

      unless cli_status == manual_result.status
        raise ComparisonError,
          "Status mismatch for #{expected.label}: manual=#{manual_result.status.inspect}, " \
          "cli=#{cli_status.inspect} (manual exit=#{manual_result.exit_status.inspect}, " \
          "timed_out=#{manual_result.timed_out}, stderr=#{manual_result.stderr.strip.inspect})"
      end

      MatchedMutation.new(expected: expected, cli_entry: cli_entry, manual_result: manual_result)
    end

    verify_summary_and_exit_code!(run_json["summary"], matched, cli_exit_status)
    matched
  end

  def compare_cli_with_manual(
    project_dir:,
    expected_mutations:,
    test_command:,
    timeout: nil,
    cli_args: [],
    target_paths: [],
    config_yaml: nil
  )
    validate_expected_mutations!(expected_mutations)

    Dir.mktmpdir("cli-comparison-project-") do |work_project|
      copy_directory_contents(project_dir, work_project)
      File.write(File.join(work_project, ".rbymtnts.yml"), config_yaml) if config_yaml

      original_sources = load_original_sources(work_project, expected_mutations)
      before_snapshot = snapshot_project_tree(work_project)

      baseline_result = run_manual_baseline(
        project_dir: project_dir,
        test_command: test_command,
        timeout: timeout
      )
      unless baseline_result.passed?
        raise ComparisonError,
          "Baseline test command failed before mutation (exit=#{baseline_result.exit_status.inspect}, " \
          "timed_out=#{baseline_result.timed_out}): #{baseline_result.stderr.strip}"
      end

      manual_results_by_key = expected_mutations.each_with_object({}) do |expected, map|
        map[expected.diff_key] = run_manual_mutation(
          project_dir: project_dir,
          expected_mutation: expected,
          test_command: test_command,
          timeout: timeout
        )
      end

      list_args = ["--list", "--format", "json", *cli_args, *target_paths]
      list_out, list_err, list_status = run_cli_raw(list_args, chdir: work_project)
      assert_tree_preserved!(before_snapshot, snapshot_project_tree(work_project), "CLI --list")
      unless list_status.exitstatus == 0 && list_err.empty?
        raise ComparisonError,
          "CLI --list failed (exit=#{list_status.exitstatus.inspect}): stderr=#{list_err.inspect}"
      end

      list_json = parse_json!(list_out, "CLI --list")
      verify_cli_list_matches(
        original_sources: original_sources,
        expected_mutations: expected_mutations,
        list_json: list_json
      )

      run_args = ["--format", "json", "--test-command", test_command]
      run_args.concat(["--timeout", timeout.to_s]) if timeout
      run_args.concat(cli_args)
      run_args.concat(target_paths)

      run_out, run_err, run_status = run_cli_raw(run_args, chdir: work_project)
      assert_tree_preserved!(before_snapshot, snapshot_project_tree(work_project), "CLI run")
      run_json = parse_json!(run_out, "CLI run (exit=#{run_status.exitstatus.inspect}, stderr=#{run_err.inspect})")

      matched_mutations = verify_cli_run_matches(
        original_sources: original_sources,
        expected_mutations: expected_mutations,
        manual_results_by_key: manual_results_by_key,
        run_json: run_json,
        cli_exit_status: run_status.exitstatus
      )

      ComparisonReport.new(
        baseline_result: baseline_result,
        list_json: list_json,
        run_json: run_json,
        cli_exit_status: run_status.exitstatus,
        cli_stderr: run_err,
        matched_mutations: matched_mutations
      )
    end
  end

  private

  def execute_fresh_process(command, chdir:, timeout:, out_file:, err_file:)
    pid = nil
    wait_thread = nil
    timed_out = false

    Bundler.with_unbundled_env do
      pid = Process.spawn(
        command,
        chdir: chdir,
        pgroup: true,
        in: File::NULL,
        out: out_file,
        err: err_file
      )
      wait_thread = Process.detach(pid)
    end

    begin
      finished = wait_thread.join(timeout)
      if finished.nil?
        timed_out = true
        terminate_fresh_process_group(pid, wait_thread)
      end
      status = wait_thread.value
    ensure
      terminate_fresh_process_group(pid, wait_thread) if pid && wait_thread && (wait_thread.alive? || pgroup_alive?(pid))
    end

    ManualRunResult.new(
      exit_status: status&.exitstatus,
      termsig: status&.termsig,
      timed_out: timed_out,
      stdout: read_captured_io(out_file),
      stderr: read_captured_io(err_file)
    )
  end

  def terminate_fresh_process_group(pid, wait_thread)
    signal_pgroup("TERM", pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_GRACE
    while wait_thread.alive? || pgroup_alive?(pid)
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      break if remaining <= 0

      sleep([remaining, POLL_INTERVAL].min)
    end
    signal_pgroup("KILL", pid) if wait_thread.alive? || pgroup_alive?(pid)
    wait_thread.join
  end

  def signal_pgroup(signal, pid)
    Process.kill(signal, -pid)
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end

  def pgroup_alive?(pid)
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end

  def read_captured_io(file)
    file.rewind
    file.read.force_encoding(Encoding::UTF_8).scrub
  end

  def copy_directory_contents(src_dir, dst_dir)
    FileUtils.mkdir_p(dst_dir)
    Dir.children(src_dir).each do |entry|
      FileUtils.cp_r(File.join(src_dir, entry), File.join(dst_dir, entry), preserve: true)
    end
  end

  def validate_expected_mutations!(expected_mutations)
    if expected_mutations.nil? || expected_mutations.empty?
      raise ArgumentError, "expected_mutations must not be empty"
    end

    seen = {}
    expected_mutations.each do |item|
      key = item.diff_key
      raise ArgumentError, "Duplicate expected mutation: #{item.label}" if seen.key?(key)

      seen[key] = true
    end
  end

  def load_original_sources(work_project, expected_mutations)
    sources = {}
    Dir.glob("**/*.rb", base: work_project).sort.each do |rel_path|
      full = File.join(work_project, rel_path)
      next unless File.file?(full)

      sources[rel_path] = File.read(full, encoding: Encoding::UTF_8)
    end
    expected_mutations.each do |item|
      unless sources.key?(item.file_path)
        full = File.join(work_project, item.file_path)
        raise ComparisonError, "Original file not found: #{item.file_path}" unless File.file?(full)

        sources[item.file_path] = File.read(full, encoding: Encoding::UTF_8)
      end
    end
    sources
  end

  def validate_diff_fields!(start_line, end_line, before_lines, after_lines, original, replacement)
    unless start_line.is_a?(Integer) && start_line >= 1 && end_line.is_a?(Integer) && end_line >= start_line
      raise ComparisonError, "Invalid line range: start_line=#{start_line.inspect}, end_line=#{end_line.inspect}"
    end
    unless before_lines.is_a?(Array) && !before_lines.empty? && before_lines.all?(String)
      raise ComparisonError, "Invalid before_lines: #{before_lines.inspect}"
    end
    unless after_lines.is_a?(Array) && !after_lines.empty? && after_lines.all?(String)
      raise ComparisonError, "Invalid after_lines: #{after_lines.inspect}"
    end
    unless original.is_a?(String) && replacement.is_a?(String)
      raise ComparisonError, "Invalid original/replacement: #{original.inspect} -> #{replacement.inspect}"
    end

    span_end = start_line + before_lines.size - 1
    unless span_end.between?(end_line, end_line + 1)
      raise ComparisonError,
        "end_line #{end_line} is inconsistent with start_line #{start_line} and before_lines size #{before_lines.size}"
    end
  end

  def replacement_consistent?(before_text, after_text, original, replacement)
    idx = 0
    while (found = before_text.index(original, idx))
      candidate = before_text[0, found] + replacement + before_text[(found + original.length)..]
      return true if candidate == after_text
      break if found >= before_text.length

      idx = found + 1
    end
    false
  end

  def match_entries_to_expected(original_sources:, expected_mutations:, cli_mutations:, context:)
    validate_expected_mutations!(expected_mutations)
    actual_by_key = {}
    cli_mutations.each_with_index do |entry, idx|
      file_path = entry["file_path"]
      mutator = entry["mutator"]
      unless file_path.is_a?(String) && !file_path.empty? && mutator.is_a?(String) && !mutator.empty?
        raise ComparisonError, "#{context}: mutation ##{idx} missing valid file_path/mutator: #{entry.inspect}"
      end

      original_source = original_sources[file_path]
      if original_source.nil?
        raise ComparisonError, "#{context}: unexpected file_path #{file_path.inspect} not in project sources"
      end

      reconstructed = reconstruct_mutated_source(original_source, entry)
      key = [file_path, mutator, reconstructed]
      if actual_by_key.key?(key)
        raise ComparisonError, "#{context}: duplicate CLI mutation for #{file_path} [#{mutator}] at line #{entry["start_line"]}"
      end

      actual_by_key[key] = entry
    end

    expected_by_key = expected_mutations.each_with_object({}) { |item, map| map[item.diff_key] = item }
    missing = expected_mutations.reject { |item| actual_by_key.key?(item.diff_key) }
    unexpected = actual_by_key.reject { |key, _| expected_by_key.key?(key) }

    if !missing.empty? || !unexpected.empty?
      parts = ["#{context}: CLI mutations do not match expected mutations"]
      unless missing.empty?
        parts << "  missing expected (#{missing.size}): #{missing.map(&:label).join(", ")}"
      end
      unless unexpected.empty?
        desc = unexpected.map do |(file_path, mutator, _), entry|
          "#{file_path}:#{entry["start_line"]} [#{mutator}] #{entry["original"].inspect} -> #{entry["replacement"].inspect}"
        end
        parts << "  unexpected CLI (#{unexpected.size}): #{desc.join(", ")}"
      end
      raise ComparisonError, parts.join("\n")
    end

    actual_by_key
  end

  def verify_summary_and_exit_code!(summary, matched, cli_exit_status)
    killed = matched.count { |m| m.status == "killed" }
    survived = matched.count { |m| m.status == "survived" }
    timeout = matched.count { |m| m.status == "timeout" }
    expected_summary = {
      "total" => matched.size,
      "killed" => killed,
      "survived" => survived,
      "timeout" => timeout
    }
    actual_summary = {
      "total" => summary["total"],
      "killed" => summary["killed"],
      "survived" => summary["survived"],
      "timeout" => summary["timeout"]
    }
    unless actual_summary == expected_summary
      raise ComparisonError,
        "CLI summary mismatch: expected #{expected_summary.inspect}, got #{actual_summary.inspect}"
    end

    expected_exit = (survived == 0 && timeout == 0) ? 0 : 1
    unless cli_exit_status == expected_exit
      raise ComparisonError,
        "CLI exit status mismatch: expected #{expected_exit}, got #{cli_exit_status.inspect}"
    end
  end

  def assert_tree_preserved!(before_snapshot, after_snapshot, phase)
    return if before_snapshot == after_snapshot

    changed = (before_snapshot.keys | after_snapshot.keys).reject { |k| before_snapshot[k] == after_snapshot[k] }
    raise ComparisonError, "#{phase}: original project files were modified: #{changed.join(", ")}"
  end

  def parse_json!(output, context)
    JSON.parse(output)
  rescue JSON::ParserError => e
    raise ComparisonError, "#{context}: invalid JSON output (#{e.message}): #{output.inspect}"
  end
end
