# frozen_string_literal: true

require "test_helper"
require "digest"
require "json"
require "rbconfig"
require "stringio"

class TestCLI < Minitest::Test
  include GitTestHelper

  def test_help_and_version_return_0_and_first_flag_wins
    Dir.mktmpdir do |dir|
      expected_help = <<~HELP
        Usage: rbymtnts [options] [PATH ...]
            -c, --config PATH                Path to configuration file (default: .rbymtnts.yml)
                --test-command COMMAND       Command to run tests
            -j, --jobs N                     Number of parallel workers (default: 1)
                --timeout SECONDS            Timeout in seconds per mutant
                --format FORMAT              Output format: text or json (default: text)
                --include-output             Include truncated stdout/stderr excerpts in JSON/JSONL output
                --show-ignored               Include ignored mutation details in JSON output
                --output-jsonl PATH          Write streaming JSONL mutation results to PATH
                --only-ids-file PATH         Filter mutations to IDs listed in PATH (one per line, '-' for stdin)
                --base REF                   Mutate only lines changed since merge-base with REF (including uncommitted and untracked)
                --uncommitted                Mutate only uncommitted changes (staged, unstaged, untracked)
                --list                       List generated mutations without running tests
            -v, --version                    Show version
            -h, --help                       Show this help message
      HELP

      out_h = StringIO.new
      err_h = StringIO.new
      code_h = Rbymtnts::CLI.run(["-h"], stdout: out_h, stderr: err_h, root: dir)
      assert_equal 0, code_h
      assert_equal "", err_h.string
      assert_equal expected_help, out_h.string

      out = StringIO.new
      err = StringIO.new
      argv = ["--help", "--version", "--jobs", "0", "--format", "invalid", "--only-ids-file", "-"]
      original_argv = argv.dup

      stdin_read = false
      guard_stdin = Object.new
      guard_stdin.define_singleton_method(:read) do
        stdin_read = true
        raise "help must not read stdin"
      end

      code = Rbymtnts::CLI.run(argv, stdin: guard_stdin, stdout: out, stderr: err, root: dir)

      assert_equal 0, code
      assert_equal original_argv, argv
      assert_equal "", err.string
      assert_equal expected_help, out.string
      refute stdin_read

      out_v = StringIO.new
      err_v = StringIO.new
      code_v = Rbymtnts::CLI.run(["-v", "-h"], stdout: out_v, stderr: err_v, root: dir)

      assert_equal 0, code_v
      assert_equal "", err_v.string
      assert_equal "rbymtnts #{Rbymtnts::VERSION}\n", out_v.string
    end
  end

  def test_list_supports_text_and_json_formats_paths_config_and_diff_flags
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        write_file(dir, "lib/a.rb", "def a\n  true\nend\n")
        write_file(dir, "lib/b.rb", "def b\n  true\nend\n")
        write_file(dir, "custom.yml", "exclude:\n  - lib/b.rb\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        out = StringIO.new
        err = StringIO.new
        code = Rbymtnts::CLI.run(["-c", "custom.yml", "--list"], stdout: out, stderr: err, root: dir)
        assert_equal 0, code
        assert_equal "", err.string
        assert_includes out.string, "lib/a.rb:2 [boolean] true -> false"
        refute_includes out.string, "lib/b.rb"

        out_path = StringIO.new
        err_path = StringIO.new
        code_path = Rbymtnts::CLI.run(["--list", "--format", "json", "lib/b.rb"], stdout: out_path, stderr: err_path, root: dir)
        assert_equal 0, code_path
        assert_equal "", err_path.string
        parsed = JSON.parse(out_path.string)
        assert_equal 2, parsed["total"]
        assert_equal ["lib/b.rb"], parsed["mutations"].map { |m| m["file_path"] }.uniq

        write_file(dir, "lib/b.rb", "def b\n  false\nend\n")

        out_unc = StringIO.new
        err_unc = StringIO.new
        code_unc = Rbymtnts::CLI.run(["--list", "--uncommitted"], stdout: out_unc, stderr: err_unc, root: dir)
        assert_equal 0, code_unc
        assert_equal "", err_unc.string
        assert_includes out_unc.string, "lib/b.rb:2 [boolean] false -> true"
        refute_includes out_unc.string, "lib/a.rb"

        out_base = StringIO.new
        err_base = StringIO.new
        code_base = Rbymtnts::CLI.run(["--list", "--base", "main"], stdout: out_base, stderr: err_base, root: dir)
        assert_equal 0, code_base
        assert_equal "", err_base.string
        assert_includes out_base.string, "lib/b.rb:2 [boolean] false -> true"
        refute_includes out_base.string, "lib/a.rb"
      end
    end
  end

  def test_run_returns_0_on_all_killed_and_1_on_survived_with_progress
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/flag.rb", "def flag\n  true\nend\n")
      write_file(dir, "test_flag.rb", <<~RUBY)
        require_relative "lib/flag"
        exit(flag == true ? 0 : 1)
      RUBY

      test_cmd = "#{RbConfig.ruby} test_flag.rb"

      out = StringIO.new
      err = StringIO.new
      code = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "-j", "1", "--timeout", "10", "--format", "json"],
        stdout: out,
        stderr: err,
        root: dir
      )
      assert_equal 0, code, "stderr: #{err.string}"
      assert_includes err.string, "Running baseline..."
      assert_includes err.string, "1 worker"
      refute_includes err.string, "Warning:"
      parsed = JSON.parse(out.string)
      assert_equal 2, parsed["summary"]["killed"]
      assert_equal 0, parsed["summary"]["survived"]
      assert_in_delta 10.0, parsed["timeout_seconds"], 0.001

      out_surv = StringIO.new
      err_surv = StringIO.new
      code_surv = Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} -e 'exit 0'"],
        stdout: out_surv,
        stderr: err_surv,
        root: dir
      )
      assert_equal 1, code_surv
      assert_includes err_surv.string, "Running baseline..."
      refute_includes err_surv.string, "Warning:"
      assert_includes out_surv.string, "SURVIVED [boolean] lib/flag.rb:2"
    end
  end

  def test_timeout_handling_exit_codes_scores_and_stderr_warnings
    Dir.mktmpdir do |dir|
      # 2 killed + 1 timeout -> exit 0, score 100.00%, singular warning on stderr, clean stdout in text & json
      write_file(dir, "lib/looper.rb", <<~RUBY)
        class Looper
          def self.run(flag, delay)
            if flag
              _ = sleep(delay)
              :waited
            else
              :skipped
            end
          end
        end
      RUBY
      write_file(dir, "test_looper.rb", <<~RUBY)
        require_relative "lib/looper"
        abort unless Looper.run(true, 0.0) == :waited
        abort unless Looper.run(false, 2.0) == :skipped
      RUBY
      looper_cmd = "#{RbConfig.ruby} --disable-gems test_looper.rb"

      singular_warning = "Warning: 1 mutation timed out and was counted as detected. " \
        "If unexpected, re-run with a higher --timeout to check for surviving mutations."

      out_text = StringIO.new
      err_text = StringIO.new
      code_text = Rbymtnts::CLI.run(
        ["--test-command", looper_cmd, "--timeout", "0.5", "lib/looper.rb"],
        stdout: out_text,
        stderr: err_text,
        root: dir
      )
      assert_equal 0, code_text, "stderr: #{err_text.string}"
      assert_includes out_text.string, "TIMEOUT [conditional] lib/looper.rb:3"
      assert_includes out_text.string, "Summary: total=3 killed=2 survived=0 timeout=1 ignored=0 score=100.00%"
      refute_includes out_text.string, "Warning:"
      assert_equal singular_warning, err_text.string.lines.last&.chomp

      out_json = StringIO.new
      err_json = StringIO.new
      code_json = Rbymtnts::CLI.run(
        ["--test-command", looper_cmd, "--timeout", "0.5", "--format", "json", "lib/looper.rb"],
        stdout: out_json,
        stderr: err_json,
        root: dir
      )
      assert_equal 0, code_json, "stderr: #{err_json.string}"
      refute_includes out_json.string, "Warning:"
      parsed = JSON.parse(out_json.string)
      assert_equal(
        {"total" => 3, "killed" => 2, "survived" => 0, "timeout" => 1, "ignored" => 0, "score" => 100.0},
        parsed["summary"]
      )
      assert_equal singular_warning, err_json.string.lines.last&.chomp

      # Broken stderr pipe (Errno::EPIPE) and closed stderr (IOError) must not turn a passing timeout run into an error
      r_err, w_err = IO.pipe
      r_err.close
      begin
        out_broken = StringIO.new
        code_broken = Rbymtnts::CLI.run(
          ["--test-command", looper_cmd, "--timeout", "0.5", "--format", "json", "lib/looper.rb"],
          stdout: out_broken,
          stderr: w_err,
          root: dir
        )
        assert_equal 0, code_broken
        assert_equal 1, JSON.parse(out_broken.string).dig("summary", "timeout")
      ensure
        w_err.close unless w_err.closed?
      end

      closed_err = StringIO.new
      closed_err.close
      out_closed = StringIO.new
      code_closed = Rbymtnts::CLI.run(
        ["--test-command", looper_cmd, "--timeout", "0.5", "--format", "json", "lib/looper.rb"],
        stdout: out_closed,
        stderr: closed_err,
        root: dir
      )
      assert_equal 0, code_closed
      assert_equal 1, JSON.parse(out_closed.string).dig("summary", "timeout")

      # All mutations timeout (2 mutations) -> exit 0, score 100.00%, plural warning on stderr
      write_file(dir, "lib/all_timeout.rb", "def fast\n  true\nend\n")
      write_file(dir, "test_all_timeout.rb", <<~RUBY)
        require_relative "lib/all_timeout"
        sleep 2.0 unless fast == true
      RUBY
      all_timeout_cmd = "#{RbConfig.ruby} --disable-gems test_all_timeout.rb"
      plural_warning = "Warning: 2 mutations timed out and were counted as detected. " \
        "If unexpected, re-run with a higher --timeout to check for surviving mutations."

      out_all = StringIO.new
      err_all = StringIO.new
      code_all = Rbymtnts::CLI.run(
        ["--test-command", all_timeout_cmd, "-j", "2", "--timeout", "0.5", "lib/all_timeout.rb"],
        stdout: out_all,
        stderr: err_all,
        root: dir
      )
      assert_equal 0, code_all, "stderr: #{err_all.string}"
      assert_includes out_all.string, "Summary: total=2 killed=0 survived=0 timeout=2 ignored=0 score=100.00%"
      assert_equal plural_warning, err_all.string.lines.last&.chomp

      # 1 killed + 1 survived + 1 timeout -> exit 1, score 66.67%, singular warning on stderr
      write_file(dir, "lib/tri.rb", <<~RUBY)
        def tri(flag, delay)
          if flag
            _ = sleep(delay)
            :waited
          else
            :skipped
          end
        end
      RUBY
      write_file(dir, "test_tri.rb", <<~RUBY)
        require_relative "lib/tri"
        abort unless tri(false, 2.0) == :skipped
      RUBY
      out_tri = StringIO.new
      err_tri = StringIO.new
      code_tri = Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} --disable-gems test_tri.rb", "--timeout", "0.5", "lib/tri.rb"],
        stdout: out_tri,
        stderr: err_tri,
        root: dir
      )
      assert_equal 1, code_tri, "stderr: #{err_tri.string}"
      assert_includes out_tri.string, "SURVIVED [conditional] lib/tri.rb:2"
      assert_includes out_tri.string, "TIMEOUT [conditional] lib/tri.rb:2"
      assert_includes out_tri.string, "Summary: total=3 killed=1 survived=1 timeout=1 ignored=0 score=66.67%"
      assert_equal singular_warning, err_tri.string.lines.last&.chomp

      # 0 active mutations -> exit 0, score 100.00%, no warning
      write_file(dir, "lib/empty.rb", "def noop\n  nil\nend\n")
      out_empty = StringIO.new
      err_empty = StringIO.new
      code_empty = Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} --disable-gems -e 'exit 0'", "lib/empty.rb"],
        stdout: out_empty,
        stderr: err_empty,
        root: dir
      )
      assert_equal 0, code_empty
      assert_includes out_empty.string, "Summary: total=0 killed=0 survived=0 timeout=0 ignored=0 score=100.00%"
      assert_equal "", err_empty.string

      # Baseline timeout -> exit 2, no timeout-detected warning
      out_base = StringIO.new
      err_base = StringIO.new
      code_base = Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} --disable-gems -e 'sleep 2.0'", "--timeout", "0.5", "lib/all_timeout.rb"],
        stdout: out_base,
        stderr: err_base,
        root: dir
      )
      assert_equal 2, code_base
      assert_equal "", out_base.string
      assert_match(/Baseline test command failed \(timed out after 0\.5s\)/, err_base.string)
      refute_includes err_base.string, "Warning:"
    end
  end

  def test_option_validation_errors_return_2
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/a.rb", "true\n")

      # Mutually exclusive --base and --uncommitted must fail before loading missing config
      out = StringIO.new
      err = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--base", "main", "--uncommitted", "-c", "missing.yml", "--list"], stdout: out, stderr: err, root: dir)
      assert_equal "", out.string
      assert_match(/Cannot specify both --base and --uncommitted/, err.string)

      %w[0 -1 abc 1.5].each do |bad_jobs|
        out = StringIO.new
        err = StringIO.new
        assert_equal 2, Rbymtnts::CLI.run(["-j", bad_jobs, "--list"], stdout: out, stderr: err, root: dir)
        assert_equal "", out.string
        assert_match(/jobs must be an integer >= 1: #{Regexp.escape(bad_jobs)}/, err.string)
      end

      # Leading zero must parse as base 10, not octal
      out_oct = StringIO.new
      err_oct = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["-j", "08", "--list"], stdout: out_oct, stderr: err_oct, root: dir)
      assert_equal "", err_oct.string

      %w[0 -1 1e1000 abc].each do |bad_timeout|
        out = StringIO.new
        err = StringIO.new
        assert_equal 2, Rbymtnts::CLI.run(["--timeout", bad_timeout, "--list"], stdout: out, stderr: err, root: dir)
        assert_equal "", out.string
        assert_match(/timeout must be a positive number: #{Regexp.escape(bad_timeout)}/, err.string)
      end

      out_fmt = StringIO.new
      err_fmt = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--format", "yaml", "--list"], stdout: out_fmt, stderr: err_fmt, root: dir)
      assert_equal "", out_fmt.string
      assert_match(/format must be one of text, json/, err_fmt.string)

      # Mutually exclusive --list and --output-jsonl must fail before loading missing config
      out_list_jsonl = StringIO.new
      err_list_jsonl = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(
        ["--list", "--output-jsonl", "out.jsonl", "-c", "missing.yml"],
        stdout: out_list_jsonl,
        stderr: err_list_jsonl,
        root: dir
      )
      assert_equal "", out_list_jsonl.string
      assert_match(/Cannot specify both --list and --output-jsonl/, err_list_jsonl.string)
      refute File.exist?(File.join(dir, "out.jsonl"))

      # Empty or whitespace --output-jsonl fails with ConfigError
      ["", "   "].each do |bad_jsonl|
        out_bad = StringIO.new
        err_bad = StringIO.new
        assert_equal 2, Rbymtnts::CLI.run(
          ["--test-command", "ruby -e true", "--output-jsonl", bad_jsonl],
          stdout: out_bad,
          stderr: err_bad,
          root: dir
        )
        assert_equal "", out_bad.string
        assert_match(/output_jsonl must be a non-empty string/, err_bad.string)
      end

      # --show-ignored with text format (explicit or default, normal or --list) fails with EXIT_ERROR before loading config or touching files
      jsonl_path = File.join(dir, "untouched.jsonl")
      [
        ["--show-ignored", "-c", "missing.yml"],
        ["--show-ignored", "--format", "text", "-c", "missing.yml"],
        ["--list", "--show-ignored", "-c", "missing.yml"],
        ["--list", "--format", "text", "--show-ignored", "-c", "missing.yml"],
        ["--show-ignored", "--output-jsonl", jsonl_path, "--test-command", "ruby -e true"]
      ].each do |argv|
        out_si = StringIO.new
        err_si = StringIO.new
        assert_equal 2, Rbymtnts::CLI.run(argv, stdout: out_si, stderr: err_si, root: dir),
          "Expected EXIT_ERROR for #{argv.inspect}"
        assert_equal "", out_si.string
        assert_match(/--show-ignored is only supported with --format json/, err_si.string)
      end
      refute File.exist?(jsonl_path)

      # Invalid --format with --show-ignored reports format error first
      out_bad_fmt = StringIO.new
      err_bad_fmt = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--show-ignored", "--format", "yaml", "--list"], stdout: out_bad_fmt, stderr: err_bad_fmt, root: dir)
      assert_equal "", out_bad_fmt.string
      assert_match(/format must be one of text, json/, err_bad_fmt.string)
    end
  end

  def test_json_output_records_exit_info_and_optional_output_excerpts
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/cases.rb", <<~RUBY)
        class Cases
          def self.survived_flag
            true
          end

          def self.exit_code_flag
            true
          end

          def self.signal_flag
            true
          end

          def self.timeout_flag
            true
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        disabled_mutators:
          - method_body
      YAML
      write_file(dir, "check.rb", <<~'RUBY')
        require_relative "lib/cases"

        unless Cases.exit_code_flag
          $stdout.binmode
          $stderr.binmode
          $stdout.write("HEAD_OUT:" + ("あ" * 2000) + ":TAIL_OUT")
          $stderr.write(("HEAD_ERR:" + ("😀" * 1500)).b + "\xFF".b + ":TAIL_ERR".b)
          $stdout.flush
          $stderr.flush
          exit 7
        end

        unless Cases.signal_flag
          $stdout.write("BEFORE_KILL_OUT")
          $stderr.write("BEFORE_KILL_ERR")
          $stdout.flush
          $stderr.flush
          Process.kill("KILL", Process.pid)
        end

        unless Cases.timeout_flag
          $stdout.write("BEFORE_TIMEOUT_OUT")
          $stderr.write("BEFORE_TIMEOUT_ERR")
          $stdout.flush
          $stderr.flush
          sleep 5.0
        end

        $stdout.write("SURVIVED_OUT")
        $stderr.write("SURVIVED_ERR")
        exit 0
      RUBY

      test_cmd = "#{RbConfig.ruby} --disable-gems check.rb"

      # Default --format json: records exit_status & termsig, omits stdout_excerpt & stderr_excerpt
      out_default = StringIO.new
      err_default = StringIO.new
      code_default = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--timeout", "0.4", "--format", "json"],
        stdout: out_default,
        stderr: err_default,
        root: dir
      )
      assert_equal 1, code_default, "stderr: #{err_default.string}"
      parsed_default = JSON.parse(out_default.string)
      assert_equal(
        {"total" => 4, "killed" => 2, "survived" => 1, "timeout" => 1, "ignored" => 4, "score" => 75.0},
        parsed_default["summary"]
      )
      by_scope = parsed_default["mutations"].each_with_object({}) { |m, h| h[m["method_scope"]] = m }
      assert_equal ["survived", 0, nil], by_scope.fetch("Cases.survived_flag").values_at("status", "exit_status", "termsig")
      assert_equal ["killed", 7, nil], by_scope.fetch("Cases.exit_code_flag").values_at("status", "exit_status", "termsig")
      assert_equal ["killed", nil, Signal.list["KILL"]], by_scope.fetch("Cases.signal_flag").values_at("status", "exit_status", "termsig")
      assert_equal ["timeout", nil, Signal.list["TERM"]], by_scope.fetch("Cases.timeout_flag").values_at("status", "exit_status", "termsig")
      parsed_default["mutations"].each do |entry|
        assert entry.key?("exit_status")
        assert entry.key?("termsig")
        refute entry.key?("stdout_excerpt")
        refute entry.key?("stderr_excerpt")
      end

      # --include-output --format json: includes safely truncated UTF-8 excerpts without changing verdict/score/exit code
      out_inc = StringIO.new
      err_inc = StringIO.new
      code_inc = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--timeout", "0.4", "--format", "json", "--include-output"],
        stdout: out_inc,
        stderr: err_inc,
        root: dir
      )
      assert_equal 1, code_inc, "stderr: #{err_inc.string}"
      parsed_inc = JSON.parse(out_inc.string)
      assert_equal parsed_default["summary"], parsed_inc["summary"]
      inc_by_scope = parsed_inc["mutations"].each_with_object({}) { |m, h| h[m["method_scope"]] = m }

      assert_equal "SURVIVED_OUT", inc_by_scope.fetch("Cases.survived_flag")["stdout_excerpt"]
      assert_equal "SURVIVED_ERR", inc_by_scope.fetch("Cases.survived_flag")["stderr_excerpt"]

      exit_entry = inc_by_scope.fetch("Cases.exit_code_flag")
      assert_equal ["killed", 7, nil], exit_entry.values_at("status", "exit_status", "termsig")
      [
        [exit_entry["stdout_excerpt"], "HEAD_OUT:", ":TAIL_OUT"],
        [exit_entry["stderr_excerpt"], "HEAD_ERR:", ":TAIL_ERR"]
      ].each do |excerpt, head_tag, tail_tag|
        assert_equal Encoding::UTF_8, excerpt.encoding
        assert_predicate excerpt, :valid_encoding?
        assert_operator excerpt.bytesize, :<=, 4096
        assert excerpt.start_with?(head_tag)
        assert_includes excerpt, Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
        assert excerpt.end_with?(tail_tag)
      end
      refute_includes exit_entry["stdout_excerpt"], "\uFFFD"
      assert_includes exit_entry["stderr_excerpt"], "\uFFFD"

      assert_equal "BEFORE_KILL_OUT", inc_by_scope.fetch("Cases.signal_flag")["stdout_excerpt"]
      assert_equal "BEFORE_KILL_ERR", inc_by_scope.fetch("Cases.signal_flag")["stderr_excerpt"]
      assert_equal "BEFORE_TIMEOUT_OUT", inc_by_scope.fetch("Cases.timeout_flag")["stdout_excerpt"]
      assert_equal "BEFORE_TIMEOUT_ERR", inc_by_scope.fetch("Cases.timeout_flag")["stderr_excerpt"]

      # --include-output with --list --format json keeps list schema free of execution/output fields
      out_list = StringIO.new
      err_list = StringIO.new
      code_list = Rbymtnts::CLI.run(
        ["--list", "--format", "json", "--include-output"],
        stdout: out_list,
        stderr: err_list,
        root: dir
      )
      assert_equal 0, code_list, "stderr: #{err_list.string}"
      list_parsed = JSON.parse(out_list.string)
      list_parsed["mutations"].each do |entry|
        refute entry.key?("exit_status")
        refute entry.key?("termsig")
        refute entry.key?("stdout_excerpt")
        refute entry.key?("stderr_excerpt")
      end
    end
  end

  def test_json_output_includes_stable_mutation_ids_version_and_file_digests
    Dir.mktmpdir do |dir|
      flag_source = "def flag\n  true\nend\n"
      empty_source = "def noop\n  nil\nend\n"
      extra_source = "def extra\n  false\nend\n"
      excluded_source = "def ignored_file\n  true\nend\n"

      write_file(dir, "lib/flag.rb", flag_source)
      write_file(dir, "lib/empty.rb", empty_source)
      write_file(dir, "lib/excluded.rb", excluded_source)
      write_file(dir, ".rbymtnts.yml", "exclude:\n  - lib/excluded.rb\n")
      write_file(dir, "test_flag.rb", <<~RUBY)
        require_relative "lib/flag"
        exit(flag == true ? 0 : 1)
      RUBY
      test_cmd = "#{RbConfig.ruby} --disable-gems test_flag.rb"

      out_list = StringIO.new
      err_list = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json"], stdout: out_list, stderr: err_list, root: dir)
      assert_equal "", err_list.string
      list_parsed = JSON.parse(out_list.string)
      refute list_parsed.key?("rbymtnts_version")
      refute list_parsed.key?("file_digests")
      list_ids = list_parsed["mutations"].map { |m| m["id"] }
      refute_empty list_ids
      list_ids.each { |id| assert_match(/\A[0-9a-f]{64}\z/, id) }
      assert_equal list_ids.uniq.size, list_ids.size

      out_j1 = StringIO.new
      err_j1 = StringIO.new
      assert_equal(
        0,
        Rbymtnts::CLI.run(["--test-command", test_cmd, "-j", "1", "--timeout", "10", "--format", "json"], stdout: out_j1, stderr: err_j1, root: dir),
        "stderr: #{err_j1.string}"
      )
      j1_parsed = JSON.parse(out_j1.string)
      assert_equal Rbymtnts::VERSION, j1_parsed["rbymtnts_version"]
      assert_equal(
        {
          "lib/empty.rb" => Digest::SHA256.hexdigest(empty_source),
          "lib/flag.rb" => Digest::SHA256.hexdigest(flag_source)
        },
        j1_parsed["file_digests"]
      )
      assert_equal list_ids, j1_parsed["mutations"].map { |m| m["id"] }

      # Adding another file and running with -j 2 preserves lib/flag.rb ids
      write_file(dir, "lib/extra.rb", extra_source)
      out_j2 = StringIO.new
      err_j2 = StringIO.new
      assert_equal(
        1,
        Rbymtnts::CLI.run(["--test-command", test_cmd, "-j", "2", "--timeout", "10", "--format", "json"], stdout: out_j2, stderr: err_j2, root: dir),
        "stderr: #{err_j2.string}"
      )
      j2_parsed = JSON.parse(out_j2.string)
      assert_equal Rbymtnts::VERSION, j2_parsed["rbymtnts_version"]
      assert_equal(
        {
          "lib/empty.rb" => Digest::SHA256.hexdigest(empty_source),
          "lib/extra.rb" => Digest::SHA256.hexdigest(extra_source),
          "lib/flag.rb" => Digest::SHA256.hexdigest(flag_source)
        },
        j2_parsed["file_digests"]
      )
      j2_flag_ids = j2_parsed["mutations"].select { |m| m["file_path"] == "lib/flag.rb" }.map { |m| m["id"] }
      assert_equal list_ids, j2_flag_ids

      # 0 active mutations still outputs rbymtnts_version, file_digests, and null/configured timeout metadata
      out_zero = StringIO.new
      err_zero = StringIO.new
      assert_equal(
        0,
        Rbymtnts::CLI.run(["--test-command", test_cmd, "--format", "json", "lib/empty.rb"], stdout: out_zero, stderr: err_zero, root: dir),
        "stderr: #{err_zero.string}"
      )
      zero_parsed = JSON.parse(out_zero.string)
      assert_equal Rbymtnts::VERSION, zero_parsed["rbymtnts_version"]
      assert_nil zero_parsed["baseline_duration"]
      assert_nil zero_parsed["timeout_seconds"]
      assert_equal({"lib/empty.rb" => Digest::SHA256.hexdigest(empty_source)}, zero_parsed["file_digests"])
      assert_equal [], zero_parsed["mutations"]

      out_zero_to = StringIO.new
      err_zero_to = StringIO.new
      assert_equal(
        0,
        Rbymtnts::CLI.run(["--test-command", test_cmd, "--timeout", "10", "--format", "json", "lib/empty.rb"], stdout: out_zero_to, stderr: err_zero_to, root: dir),
        "stderr: #{err_zero_to.string}"
      )
      zero_to_parsed = JSON.parse(out_zero_to.string)
      assert_nil zero_to_parsed["baseline_duration"]
      assert_in_delta 10.0, zero_to_parsed["timeout_seconds"], 0.001
    end
  end

  def test_output_jsonl_sequential_and_parallel_with_text_json_and_include_output
    Dir.mktmpdir do |dir|
      sample_source = <<~RUBY
        class Sample
          def self.alpha
            true
          end

          def self.beta
            true
          end

          def self.untested
            true
          end
        end
      RUBY
      write_file(dir, "lib/sample.rb", sample_source)
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        disabled_mutators:
          - method_body
      YAML
      write_file(dir, "check.rb", <<~'RUBY')
        require_relative "lib/sample"

        unless Sample.alpha
          $stdout.write("ALPHA_LINE1\nALPHA_LINE2")
          $stderr.write("ALPHA_ERR1\nALPHA_ERR2")
          exit 5
        end

        unless Sample.beta
          $stdout.write("BETA_OUT")
          $stderr.write("BETA_ERR")
          Process.kill("KILL", Process.pid)
        end

        $stdout.write("OK_OUT")
        $stderr.write("OK_ERR")
        exit 0
      RUBY
      test_cmd = "#{RbConfig.ruby} --disable-gems check.rb"
      expected_digests = {"lib/sample.rb" => Digest::SHA256.hexdigest(sample_source)}

      # Sequential (-j 1) with default text stdout + --output-jsonl (no --include-output)
      seq_path = File.join(dir, "seq.jsonl")
      out_seq = StringIO.new
      err_seq = StringIO.new
      code_seq = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "-j", "1", "--timeout", "10", "--output-jsonl", "seq.jsonl"],
        stdout: out_seq,
        stderr: err_seq,
        root: dir
      )
      assert_equal 1, code_seq, "stderr: #{err_seq.string}"
      assert_includes out_seq.string, "Summary: total=3 killed=2 survived=1 timeout=0 ignored=3 score=66.67%"

      seq_raw = File.binread(seq_path)
      assert seq_raw.end_with?("\n")
      seq_records = seq_raw.lines.map { |line| JSON.parse(line) }
      assert_equal 5, seq_records.size
      assert_equal(
        {
          "type" => "header",
          "schema_version" => 1,
          "rbymtnts_version" => Rbymtnts::VERSION,
          "file_digests" => expected_digests
        },
        seq_records.first
      )

      seq_mutations = seq_records[1...-1]
      assert_equal 3, seq_mutations.size
      seq_mutations.each do |entry|
        assert_equal "mutation", entry["type"]
        assert_match(/\A[0-9a-f]{64}\z/, entry["id"])
        assert_equal "lib/sample.rb", entry["file_path"]
        assert_equal "boolean", entry["mutator"]
        assert_kind_of Float, entry["duration"]
        refute entry.key?("stdout_excerpt")
        refute entry.key?("stderr_excerpt")
      end
      seq_by_scope = seq_mutations.each_with_object({}) { |m, h| h[m["method_scope"]] = m }
      assert_equal ["killed", 5, nil], seq_by_scope.fetch("Sample.alpha").values_at("status", "exit_status", "termsig")
      assert_equal ["killed", nil, Signal.list["KILL"]], seq_by_scope.fetch("Sample.beta").values_at("status", "exit_status", "termsig")
      assert_equal ["survived", 0, nil], seq_by_scope.fetch("Sample.untested").values_at("status", "exit_status", "termsig")

      seq_summary = seq_records.last
      assert_equal "summary", seq_summary["type"]
      assert_equal 3, seq_summary["total"]
      assert_equal 2, seq_summary["killed"]
      assert_equal 1, seq_summary["survived"]
      assert_equal 0, seq_summary["timeout"]
      assert_equal 3, seq_summary["ignored"]
      assert_equal 66.67, seq_summary["score"]
      assert_kind_of Float, seq_summary["baseline_duration"]
      assert_in_delta 10.0, seq_summary["timeout_seconds"], 0.001

      # Parallel (-j 2) with --format json + --include-output + --output-jsonl
      par_path = File.join(dir, "par.jsonl")
      out_par = StringIO.new
      err_par = StringIO.new
      code_par = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "-j", "2", "--timeout", "10", "--format", "json", "--include-output", "--output-jsonl", par_path],
        stdout: out_par,
        stderr: err_par,
        root: dir
      )
      assert_equal 1, code_par, "stderr: #{err_par.string}"
      json_report = JSON.parse(out_par.string)

      par_raw = File.binread(par_path)
      assert par_raw.end_with?("\n")
      par_records = par_raw.lines.map { |line| JSON.parse(line) }
      assert_equal 5, par_records.size
      assert_equal(
        {
          "type" => "header",
          "schema_version" => 1,
          "rbymtnts_version" => json_report["rbymtnts_version"],
          "file_digests" => json_report["file_digests"]
        },
        par_records.first
      )

      par_mutations = par_records[1...-1]
      assert_equal json_report["mutations"].size, par_mutations.size
      par_by_id = par_mutations.each_with_object({}) { |m, h| h[m["id"]] = m }
      json_by_id = json_report["mutations"].each_with_object({}) { |m, h| h[m["id"]] = m }
      assert_equal json_by_id.keys.sort, par_by_id.keys.sort
      json_by_id.each do |id, expected_mutation|
        assert_equal({"type" => "mutation"}.merge(expected_mutation), par_by_id.fetch(id))
      end
      par_by_scope = par_mutations.each_with_object({}) { |m, h| h[m["method_scope"]] = m }
      assert_equal "ALPHA_LINE1\nALPHA_LINE2", par_by_scope.fetch("Sample.alpha")["stdout_excerpt"]
      assert_equal "ALPHA_ERR1\nALPHA_ERR2", par_by_scope.fetch("Sample.alpha")["stderr_excerpt"]

      par_summary = par_records.last
      assert_equal(
        {"type" => "summary"}
          .merge(json_report["summary"])
          .merge(
            "baseline_duration" => json_report["baseline_duration"],
            "timeout_seconds" => json_report["timeout_seconds"]
          ),
        par_summary
      )

      # --format text + --include-output + --output-jsonl includes excerpts in JSONL while keeping text stdout
      text_inc_path = File.join(dir, "text_inc.jsonl")
      out_text_inc = StringIO.new
      err_text_inc = StringIO.new
      code_text_inc = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "-j", "1", "--timeout", "10", "--include-output", "--output-jsonl", text_inc_path],
        stdout: out_text_inc,
        stderr: err_text_inc,
        root: dir
      )
      assert_equal 1, code_text_inc, "stderr: #{err_text_inc.string}"
      assert_includes out_text_inc.string, "SURVIVED [boolean]"
      text_inc_mutations = File.binread(text_inc_path).lines.map { |l| JSON.parse(l) }.select { |r| r["type"] == "mutation" }
      assert_equal 3, text_inc_mutations.size
      text_inc_mutations.each do |entry|
        assert entry.key?("stdout_excerpt")
        assert entry.key?("stderr_excerpt")
      end
    end
  end

  def test_sigint_during_jsonl_summary_keeps_the_normal_report_and_exit_status
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/flag.rb", "true\n")
      path = File.join(dir, "results.jsonl")
      out = StringIO.new
      err = StringIO.new
      code = at_jsonl_write(:write_summary, -> { Process.kill("INT", Process.pid) }) do
        Rbymtnts::CLI.run(["--test-command", "true", "--output-jsonl", path], stdout: out, stderr: err, root: dir)
      end

      assert_equal 1, code, err.string
      assert_includes out.string, "SURVIVED [boolean] lib/flag.rb:1"
      refute_includes err.string, "Interrupted"
      records = File.readlines(path).map { |line| JSON.parse(line) }
      assert_equal %w[header mutation summary], records.map { |record| record.fetch("type") }
      assert_equal 1, records.last.fetch("survived")
    end
  end

  def test_sigint_during_jsonl_close_keeps_the_normal_report_and_exit_status
    Dir.mktmpdir do |dir|
      project = File.join(dir, "project")
      write_file(project, "lib/flag.rb", "true\n")
      path = File.expand_path(File.join(dir, "results.jsonl"))
      out = StringIO.new
      err = StringIO.new
      close_signaled = false
      trace = TracePoint.new(:c_call) do |event|
        if event.method_id == :close && event.self.is_a?(File) && event.self.path == path
          close_signaled = true
          Process.kill("INT", Process.pid)
        end
      end
      code = trace.enable(target_thread: Thread.current) do
        Rbymtnts::CLI.run(["--test-command", "true", "--output-jsonl", path], stdout: out, stderr: err, root: project)
      end

      assert close_signaled
      assert_equal 1, code, err.string
      assert_includes out.string, "SURVIVED [boolean] lib/flag.rb:1"
      refute_includes err.string, "Interrupted"
      records = File.readlines(path).map { |line| JSON.parse(line) }
      assert_equal %w[header mutation summary], records.map { |record| record.fetch("type") }
      assert_equal 1, records.last.fetch("survived")
    end
  end

  def test_sigterm_during_jsonl_summary_does_not_mask_write_failure
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/empty.rb", "nil\n")
      path = File.join(dir, "results.jsonl")
      err = StringIO.new
      fail_write = -> {
        Process.kill("TERM", Process.pid)
        raise IOError, "summary write failed"
      }
      code = at_jsonl_write(:write_summary, fail_write) do
        Rbymtnts::CLI.run(["--test-command", "true", "--output-jsonl", path], stdout: StringIO.new, stderr: err, root: dir)
      end

      assert_equal 2, code
      assert_equal "Error: summary write failed\n", err.string
      assert_equal ["header"], File.readlines(path).map { |line| JSON.parse(line).fetch("type") }
    end
  end

  def test_output_jsonl_overwrite_empty_baseline_error_unwritable_and_list_rejection
    Dir.mktmpdir do |dir|
      flag_source = "def flag\n  true\nend\n"
      noop_source = "def noop\n  nil\nend\n"
      write_file(dir, "lib/flag.rb", flag_source)
      write_file(dir, "lib/noop.rb", noop_source)
      write_file(dir, "test_flag.rb", <<~RUBY)
        require_relative "lib/flag"
        exit(flag == true ? 0 : 1)
      RUBY
      test_cmd = "#{RbConfig.ruby} --disable-gems test_flag.rb"

      # 1. Existing file is overwritten ("wb") with no trailing leftover bytes
      overwrite_path = File.join(dir, "existing.jsonl")
      File.write(overwrite_path, "stale garbage line\n" * 100)
      out_ow = StringIO.new
      err_ow = StringIO.new
      code_ow = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--output-jsonl", overwrite_path, "lib/flag.rb"],
        stdout: out_ow,
        stderr: err_ow,
        root: dir
      )
      assert_equal 0, code_ow, "stderr: #{err_ow.string}"
      ow_records = File.binread(overwrite_path).lines.map { |l| JSON.parse(l) }
      assert_equal %w[header mutation mutation summary], ow_records.map { |r| r["type"] }

      # 2. mutations.empty? writes header + summary (both default timeout=nil and explicit timeout)
      empty_path = File.join(dir, "empty.jsonl")
      out_empty = StringIO.new
      err_empty = StringIO.new
      code_empty = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--output-jsonl", empty_path, "lib/noop.rb"],
        stdout: out_empty,
        stderr: err_empty,
        root: dir
      )
      assert_equal 0, code_empty, "stderr: #{err_empty.string}"
      empty_records = File.binread(empty_path).lines.map { |l| JSON.parse(l) }
      assert_equal 2, empty_records.size
      assert_equal(
        {
          "type" => "header",
          "schema_version" => 1,
          "rbymtnts_version" => Rbymtnts::VERSION,
          "file_digests" => {"lib/noop.rb" => Digest::SHA256.hexdigest(noop_source)}
        },
        empty_records[0]
      )
      assert_equal(
        {
          "type" => "summary",
          "total" => 0,
          "killed" => 0,
          "survived" => 0,
          "timeout" => 0,
          "ignored" => 0,
          "score" => 100.0,
          "baseline_duration" => nil,
          "timeout_seconds" => nil
        },
        empty_records[1]
      )

      empty_to_path = File.join(dir, "empty_timeout.jsonl")
      out_empty_to = StringIO.new
      err_empty_to = StringIO.new
      code_empty_to = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--timeout", "10", "--output-jsonl", empty_to_path, "lib/noop.rb"],
        stdout: out_empty_to,
        stderr: err_empty_to,
        root: dir
      )
      assert_equal 0, code_empty_to, "stderr: #{err_empty_to.string}"
      empty_to_records = File.binread(empty_to_path).lines.map { |l| JSON.parse(l) }
      assert_equal %w[header summary], empty_to_records.map { |r| r["type"] }
      assert_nil empty_to_records[1]["baseline_duration"]
      assert_in_delta 10.0, empty_to_records[1]["timeout_seconds"], 0.001

      # 3. BaselineError writes header only (no mutation, no summary)
      baseline_path = File.join(dir, "baseline.jsonl")
      out_base = StringIO.new
      err_base = StringIO.new
      code_base = Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} --disable-gems -e 'exit 1'", "--output-jsonl", baseline_path, "lib/flag.rb"],
        stdout: out_base,
        stderr: err_base,
        root: dir
      )
      assert_equal 2, code_base
      assert_equal "", out_base.string
      assert_match(/Baseline test command failed/, err_base.string)
      base_records = File.binread(baseline_path).lines.map { |l| JSON.parse(l) }
      assert_equal 1, base_records.size
      assert_equal(
        {
          "type" => "header",
          "schema_version" => 1,
          "rbymtnts_version" => Rbymtnts::VERSION,
          "file_digests" => {"lib/flag.rb" => Digest::SHA256.hexdigest(flag_source)}
        },
        base_records[0]
      )

      # 4. Unwritable paths fail before running test_command
      marker = File.join(dir, "ran.marker")
      marker_cmd = "#{RbConfig.ruby} --disable-gems -e 'File.write(#{marker.inspect}, \"ran\")'"
      missing_parent_path = File.join(dir, "no_such_dir", "out.jsonl")
      existing_dir_path = File.join(dir, "dir_as_output")
      FileUtils.mkdir_p(existing_dir_path)

      [missing_parent_path, existing_dir_path].each do |unwritable_path|
        out_uw = StringIO.new
        err_uw = StringIO.new
        code_uw = Rbymtnts::CLI.run(
          ["--test-command", marker_cmd, "--output-jsonl", unwritable_path, "lib/flag.rb"],
          stdout: out_uw,
          stderr: err_uw,
          root: dir
        )
        assert_equal 2, code_uw, "Expected exit 2 for unwritable path #{unwritable_path}"
        assert_equal "", out_uw.string
        assert_match(/Error:/, err_uw.string)
        refute File.exist?(marker), "test_command must not run when --output-jsonl path is unwritable"
      end

      # 5. --list with --output-jsonl fails with ConfigError without clobbering existing file or running tests
      preserved_path = File.join(dir, "preserved.jsonl")
      File.write(preserved_path, "keep me\n")
      out_list = StringIO.new
      err_list = StringIO.new
      code_list = Rbymtnts::CLI.run(
        ["--list", "--test-command", marker_cmd, "--output-jsonl", preserved_path, "lib/flag.rb"],
        stdout: out_list,
        stderr: err_list,
        root: dir
      )
      assert_equal 2, code_list
      assert_equal "", out_list.string
      assert_match(/Cannot specify both --list and --output-jsonl/, err_list.string)
      assert_equal "keep me\n", File.read(preserved_path)
      refute File.exist?(marker)
    end
  end

  def test_line_range_filtering_in_list_and_run_including_base_mode
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        write_file(dir, "lib/calc.rb", <<~RUBY)
          class Calc
            def self.alpha
              true
            end

            def self.beta
              false
            end
          end
        RUBY
        write_file(dir, "test_calc.rb", <<~RUBY)
          require_relative "lib/calc"
          abort unless Calc.alpha == true
        RUBY
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        test_cmd = "#{RbConfig.ruby} --disable-gems test_calc.rb"

        # Single line targeting line 3 (Calc.alpha): tested -> all killed (exit 0)
        out_single = StringIO.new
        err_single = StringIO.new
        code_single = Rbymtnts::CLI.run(
          ["--test-command", test_cmd, "--format", "json", "lib/calc.rb:3"],
          stdout: out_single,
          stderr: err_single,
          root: dir
        )
        assert_equal 0, code_single, "stderr: #{err_single.string}"
        parsed_single = JSON.parse(out_single.string)
        assert_equal 2, parsed_single.dig("summary", "total")
        assert_equal 2, parsed_single.dig("summary", "killed")
        assert_equal [3], parsed_single["mutations"].map { |m| m["start_line"] }.uniq

        # Multiple ranges (line 3 and line 7) in --list --format json
        out_multi = StringIO.new
        err_multi = StringIO.new
        code_multi = Rbymtnts::CLI.run(
          ["--list", "--format", "json", "lib/calc.rb:3", "lib/calc.rb:7-7"],
          stdout: out_multi,
          stderr: err_multi,
          root: dir
        )
        assert_equal 0, code_multi
        assert_equal "", err_multi.string
        parsed_multi = JSON.parse(out_multi.string)
        assert_equal [3, 7], parsed_multi["mutations"].map { |m| m["start_line"] }.uniq.sort

        # Full-file + range mix executes both methods -> beta survives (exit 1)
        out_mix = StringIO.new
        err_mix = StringIO.new
        code_mix = Rbymtnts::CLI.run(
          ["--test-command", test_cmd, "--format", "json", "lib/calc.rb:3", "lib/calc.rb"],
          stdout: out_mix,
          stderr: err_mix,
          root: dir
        )
        assert_equal 1, code_mix
        parsed_mix = JSON.parse(out_mix.string)
        assert_equal 4, parsed_mix.dig("summary", "total")
        assert_equal 2, parsed_mix.dig("summary", "survived")

        # --base intersection: modify line 7 only and add untracked file
        write_file(dir, "lib/calc.rb", <<~RUBY)
          class Calc
            def self.alpha
              true
            end

            def self.beta
              true
            end
          end
        RUBY
        write_file(dir, "lib/new_file.rb", "def a\n  true\nend\ndef b\n  false\nend\n")

        # Overlapping --base + range (line 7) -> only line 7 mutations
        out_ov = StringIO.new
        err_ov = StringIO.new
        code_ov = Rbymtnts::CLI.run(
          ["--list", "--format", "json", "--base", "main", "lib/calc.rb:6-8"],
          stdout: out_ov,
          stderr: err_ov,
          root: dir
        )
        assert_equal 0, code_ov
        assert_equal [7], JSON.parse(out_ov.string)["mutations"].map { |m| m["start_line"] }.uniq

        # Disjoint --base + range (line 3) -> 0 mutations, exit 0, baseline skipped
        out_dis = StringIO.new
        err_dis = StringIO.new
        code_dis = Rbymtnts::CLI.run(
          ["--test-command", "#{RbConfig.ruby} -e 'exit 1'", "--base", "main", "lib/calc.rb:3"],
          stdout: out_dis,
          stderr: err_dis,
          root: dir
        )
        assert_equal 0, code_dis
        assert_includes out_dis.string, "Summary: total=0"
        assert_equal "", err_dis.string

        # Untracked file with --base and line range -> only specified line
        out_untracked = StringIO.new
        err_untracked = StringIO.new
        code_untracked = Rbymtnts::CLI.run(
          ["--list", "--format", "json", "--base", "main", "lib/new_file.rb:5"],
          stdout: out_untracked,
          stderr: err_untracked,
          root: dir
        )
        assert_equal 0, code_untracked
        assert_equal [5], JSON.parse(out_untracked.string)["mutations"].map { |m| m["start_line"] }.uniq
      end
    end
  end

  def test_line_ranges_select_the_expected_mutation_ids_in_both_list_and_run
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        tracked = "lib/flags.rb"
        untracked = "lib/new.rb"
        write_file(dir, tracked, "nil\nfalse\ntrue\n")
        run_git!(dir, "add", tracked)
        run_git!(dir, "commit", "-m", "initial")
        write_file(dir, tracked, "true\nfalse\ntrue\n")
        write_file(dir, untracked, "true\nfalse\ntrue\n")

        # Derive the expected IDs from the fixture's byte offsets, independently of discovery.
        boolean_id = ->(path, from, to, replacement) {
          Digest::SHA256.hexdigest(["v1", path, "boolean", from, to, replacement].join("\0"))
        }
        first = boolean_id.call(tracked, 0, 4, "false")
        second = boolean_id.call(tracked, 5, 10, "true")
        third = boolean_id.call(tracked, 11, 15, "false")
        new_second = boolean_id.call(untracked, 5, 10, "true")
        [
          [["#{tracked}:2"], [second]],
          [["#{tracked}:2-3"], [second, third]],
          [["#{tracked}:1", "#{tracked}:3"], [first, third]],
          [["#{tracked}:1", tracked], [first, second, third]],
          [["--base", "main", "#{tracked}:1-2"], [first]],
          [["--base", "main", "#{tracked}:2"], []],
          [["--base", "main", "#{untracked}:2"], [new_second]],
          [["--uncommitted", "#{untracked}:2"], [new_second]]
        ].each do |targets, expected|
          [["--list"], ["--test-command", "true"]].each do |mode|
            args = ["--format", "json", *mode, *targets]
            out = StringIO.new
            err = StringIO.new
            code = Rbymtnts::CLI.run(args, stdout: out, stderr: err, root: dir)
            assert_equal (mode.first == "--list" || expected.empty?) ? 0 : 1, code, err.string
            ids = JSON.parse(out.string).fetch("mutations").map { |mutation| mutation.fetch("id") }
            assert_equal expected.sort, ids.sort, args.inspect
          end
        end
      end
    end
  end

  def test_only_ids_file_and_stdin_filtering_with_unmatched_warnings
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/pair.rb", <<~RUBY)
        class Pair
          def self.first_flag
            true
          end

          def self.second_flag
            false
          end
        end
      RUBY
      write_file(dir, "test_pair.rb", <<~RUBY)
        require_relative "lib/pair"
        abort unless Pair.first_flag == true
      RUBY
      test_cmd = "#{RbConfig.ruby} --disable-gems test_pair.rb"

      # Discover stable IDs via --list --format json
      out_all = StringIO.new
      err_all = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "lib/pair.rb"], stdout: out_all, stderr: err_all, root: dir)
      all_mutations = JSON.parse(out_all.string)["mutations"]
      first_bool = all_mutations.find { |m| m["method_scope"] == "Pair.first_flag" && m["mutator"] == "boolean" }
      second_bool = all_mutations.find { |m| m["method_scope"] == "Pair.second_flag" && m["mutator"] == "boolean" }
      unknown_id_1 = "1" * 64
      unknown_id_2 = "2" * 64

      # 1. File input with comment/blank lines + 1 unmatched ID in --list --format json
      ids_file = File.join(dir, "only.ids")
      File.write(ids_file, "\n \t# select first boolean only\n \t#{first_bool["id"]}\t \r\n#{unknown_id_1}\n")
      out_list = StringIO.new
      err_list = StringIO.new
      code_list = Rbymtnts::CLI.run(
        ["--list", "--format", "json", "--only-ids-file", "only.ids", "lib/pair.rb"],
        stdout: out_list,
        stderr: err_list,
        root: dir
      )
      assert_equal 0, code_list
      refute_includes out_list.string, "Warning:"
      parsed_list = JSON.parse(out_list.string)
      assert_equal [first_bool["id"]], parsed_list["mutations"].map { |m| m["id"] }
      assert_equal "Warning: 1 mutation ID from --only-ids-file did not match any active mutation.\n", err_list.string

      # 2. Normal execution with real file: only tested first_bool runs -> exit 0, no warning when all match
      File.write(ids_file, "#{first_bool["id"]}\n")
      out_run_ok = StringIO.new
      err_run_ok = StringIO.new
      code_run_ok = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--format", "json", "--only-ids-file", "only.ids", "lib/pair.rb"],
        stdout: out_run_ok,
        stderr: err_run_ok,
        root: dir
      )
      assert_equal 0, code_run_ok, "stderr: #{err_run_ok.string}"
      parsed_ok = JSON.parse(out_run_ok.string)
      assert_equal [first_bool["id"]], parsed_ok["mutations"].map { |m| m["id"] }
      assert_equal 1, parsed_ok.dig("summary", "killed")
      refute_includes err_run_ok.string, "Warning:"

      # 3. Stdin ('-') input with 1 survived ID + 2 unmatched IDs -> exit 1, plural warning on stderr, clean JSON stdout
      out_stdin = StringIO.new
      err_stdin = StringIO.new
      code_stdin = Rbymtnts::CLI.run(
        ["--test-command", test_cmd, "--format", "json", "--only-ids-file", "-", "lib/pair.rb"],
        stdin: StringIO.new("# rerun survived\n#{second_bool["id"]}\n#{unknown_id_1}\n#{unknown_id_2}\n"),
        stdout: out_stdin,
        stderr: err_stdin,
        root: dir
      )
      assert_equal 1, code_stdin
      parsed_stdin = JSON.parse(out_stdin.string)
      assert_equal [second_bool["id"]], parsed_stdin["mutations"].map { |m| m["id"] }
      assert_equal 1, parsed_stdin.dig("summary", "survived")
      refute_includes out_stdin.string, "Warning:"
      assert_equal(
        ["Warning: 2 mutation IDs from --only-ids-file did not match any active mutation.\n"],
        err_stdin.string.lines.grep(/^Warning:/)
      )

      # 4. Normal execution when 0 requested IDs match: skips baseline, exits 0, emits stderr warning, keeps JSON stdout clean
      out_zero = StringIO.new
      err_zero = StringIO.new
      code_zero = Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} -e 'exit 1'", "--format", "json", "--only-ids-file", "-", "lib/pair.rb"],
        stdin: StringIO.new("#{unknown_id_1}\n#{unknown_id_2}\n"),
        stdout: out_zero,
        stderr: err_zero,
        root: dir
      )
      assert_equal 0, code_zero
      parsed_zero = JSON.parse(out_zero.string)
      assert_equal 0, parsed_zero.dig("summary", "total")
      refute_includes out_zero.string, "Warning:"
      assert_equal(
        "Warning: 2 mutation IDs from --only-ids-file did not match any active mutation.\n",
        err_zero.string
      )

      # 5. Closed stderr must not turn a passing --list with unmatched IDs into an error
      closed_err = StringIO.new
      closed_err.close
      out_closed = StringIO.new
      code_closed = Rbymtnts::CLI.run(
        ["--list", "--format", "json", "--only-ids-file", "-", "lib/pair.rb"],
        stdin: StringIO.new("#{unknown_id_1}\n"),
        stdout: out_closed,
        stderr: closed_err,
        root: dir
      )
      assert_equal 0, code_closed
      assert_equal 0, JSON.parse(out_closed.string)["total"]
    end
  end

  def test_unmatched_id_warning_precedes_a_failing_baseline
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/flag.rb", "true\n")
      list = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json"], stdout: list, root: dir)
      matched = JSON.parse(list.string).fetch("mutations").first.fetch("id")
      out = StringIO.new
      err = StringIO.new
      code = Rbymtnts::CLI.run(
        ["--only-ids-file", "-", "--test-command", "false"],
        stdin: StringIO.new("#{matched}\n#{"f" * 64}\n"),
        stdout: out,
        stderr: err,
        root: dir
      )

      assert_equal 2, code
      assert_empty out.string
      assert_includes err.string, "Baseline test command failed (exited with status 1)"
      assert_equal "Warning: 1 mutation ID from --only-ids-file did not match any active mutation.\n", err.string.lines.first
      assert_equal 1, err.string.lines.grep(/^Warning:/).size
    end
  end

  def test_unmatched_id_warning_survives_list_write_failure_and_jsonl_failure_or_interrupt
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/flag.rb", "true\n")
      args = ["--only-ids-file", "-"]
      ids = "#{"f" * 64}\n"
      warning = "Warning: 1 mutation ID from --only-ids-file did not match any active mutation.\n"
      out = StringIO.new
      out.close
      err = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run([*args, "--list"], stdin: StringIO.new(ids), stdout: out, stderr: err, root: dir)
      assert_equal [warning], err.string.lines.grep(/^Warning:/)
      assert_includes err.string, "Error:"

      path = File.join(dir, "results.jsonl")
      [
        [-> { raise IOError, "header write failed" }, 2, "Error: header write failed"],
        [-> { Process.kill("INT", Process.pid) }, 130, "Interrupted (SIGINT)"]
      ].each do |action, status, message|
        out = StringIO.new
        err = StringIO.new
        code = at_jsonl_write(:write_header, action) do
          Rbymtnts::CLI.run(
            [*args, "--test-command", "true", "--output-jsonl", path],
            stdin: StringIO.new(ids), stdout: out, stderr: err, root: dir
          )
        end
        assert_equal status, code
        assert_empty out.string
        assert_equal [warning], err.string.lines.grep(/^Warning:/)
        assert_includes err.string, message
      end
    end
  end

  def test_line_range_and_only_ids_file_errors_return_exit_error
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/a.rb", "def a\n  true\nend\n")
      jsonl_path = File.join(dir, "should_not_exist.jsonl")

      # 1. YAML paths with :line notation
      write_file(dir, ".rbymtnts.yml", "test_command: ruby -e true\npaths:\n  - lib/a.rb:2\n")
      out = StringIO.new
      err = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--list"], stdout: out, stderr: err, root: dir)
      assert_equal "", out.string
      assert_match(/Line range syntax is not supported in configuration paths/, err.string)
      File.delete(File.join(dir, ".rbymtnts.yml"))

      # 2. Invalid line range formats, directories, and globs
      [
        "lib/a.rb:20-10",
        "lib/a.rb:0",
        "lib/a.rb:-1",
        "lib/a.rb:abc",
        "lib/a.rb:[1-5]",
        "lib:1",
        "lib/*.rb:1"
      ].each do |bad_path|
        out = StringIO.new
        err = StringIO.new
        assert_equal 2, Rbymtnts::CLI.run(["--list", bad_path], stdout: out, stderr: err, root: dir),
          "Expected EXIT_ERROR for #{bad_path}"
        assert_equal "", out.string
        assert_match(/\AError:/, err.string)
      end

      # 3. Missing, empty, directory, and malformed --only-ids-file (and JSONL untouched)
      [
        ["--test-command", "ruby -e true", "--output-jsonl", jsonl_path, "--only-ids-file", "missing.ids"],
        ["--test-command", "ruby -e true", "--output-jsonl", jsonl_path, "--only-ids-file", ""],
        ["--test-command", "ruby -e true", "--output-jsonl", jsonl_path, "--only-ids-file", "   "],
        ["--test-command", "ruby -e true", "--output-jsonl", jsonl_path, "--only-ids-file", "lib"]
      ].each do |argv|
        out = StringIO.new
        err = StringIO.new
        assert_equal 2, Rbymtnts::CLI.run(argv, stdout: out, stderr: err, root: dir)
        assert_equal "", out.string
        assert_match(/\AError:/, err.string)
        refute File.exist?(jsonl_path)
      end

      # 4. Invalid ID format in real file and stdin
      write_file(dir, "bad.ids", "NOT_A_VALID_SHA256\n")
      out_bad_file = StringIO.new
      err_bad_file = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--list", "--only-ids-file", "bad.ids", "lib/a.rb"], stdout: out_bad_file, stderr: err_bad_file, root: dir)
      assert_equal "", out_bad_file.string
      assert_match(/Invalid mutation ID at bad\.ids:1:/, err_bad_file.string)

      out_bad_stdin = StringIO.new
      err_bad_stdin = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(
        ["--list", "--only-ids-file", "-", "lib/a.rb"],
        stdin: StringIO.new("#{"A" * 64}\n"),
        stdout: out_bad_stdin,
        stderr: err_bad_stdin,
        root: dir
      )
      assert_equal "", out_bad_stdin.string
      assert_match(/Invalid mutation ID at -:1:/, err_bad_stdin.string)
    end
  end

  def test_interrupted_error_returns_signal_exit_status_without_error_prefix
    out = StringIO.new
    err = StringIO.new
    cli = Rbymtnts::CLI.new(stdout: out, stderr: err, root: Dir.pwd)

    cli.define_singleton_method(:execute) do |_config|
      raise Rbymtnts::InterruptedError.new("TERM")
    end

    code = cli.run(["--list"])
    assert_equal 128 + Signal.list["TERM"], code
    assert_equal "", out.string
    assert_equal "", err.string
  end

  def test_show_ignored_outputs_details_precedence_dedup_and_preserves_default_json
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/sample.rb", <<~RUBY)
        class Sample
          def self.active_flag
            true
          end

          def self.rule_and_inline
            true # rbymtnts:disable boolean -- should lose to config_ignore
          end

          def self.inline_with_reason
            true # rbymtnts:disable boolean -- intentionally true
          end

          def self.inline_no_reason
            # rbymtnts:disable-next-line boolean
            false
          end

          def self.block_disabled
            # rbymtnts:disable boolean -- block reason
            true
            # rbymtnts:enable boolean
          end

          def self.collision_active_wins_after_ignored
            1 # rbymtnts:disable numeric_literal -- numeric_boundary keeps 1->0 active
          end

          def self.collision_active_wins_before_ignored
            1 # rbymtnts:disable numeric_boundary -- numeric_literal keeps 1->0 active
          end

          def self.collision_both_ignored
            1 # rbymtnts:disable numeric_boundary -- boundary inline
          end
        end
      RUBY
      write_file(dir, "test_sample.rb", <<~RUBY)
        require_relative "lib/sample"
        abort unless Sample.active_flag == true
        abort unless Sample.collision_active_wins_after_ignored == 1
        abort unless Sample.collision_active_wins_before_ignored == 1
      RUBY
      test_cmd = "#{RbConfig.ruby} --disable-gems test_sample.rb"
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
        ignore:
          - method: Sample.rule_and_inline
            mutators:
              - boolean
          - path: lib/sample.rb
            method: Sample.rule_and_inline
          - method: Sample.collision_both_ignored
            mutators:
              - numeric_literal
      YAML

      # 1. Default JSON (--show-ignored omitted): no ignored_mutations key in --list or normal run
      out_list_default = StringIO.new
      err_list_default = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json"], stdout: out_list_default, stderr: err_list_default, root: dir)
      assert_equal "", err_list_default.string
      list_default = JSON.parse(out_list_default.string)
      refute list_default.key?("ignored_mutations")

      out_run_default = StringIO.new
      err_run_default = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json"], stdout: out_run_default, stderr: err_run_default, root: dir)
      run_default = JSON.parse(out_run_default.string)
      refute run_default.key?("ignored_mutations")

      # 2. --list --format json --show-ignored
      out_list = StringIO.new
      err_list = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: out_list, stderr: err_list, root: dir)
      assert_equal "", err_list.string
      list_json = JSON.parse(out_list.string)
      assert_equal list_default["total"], list_json["total"]
      assert_equal list_default["ignored"], list_json["ignored"]
      assert_equal list_default["mutations"], list_json["mutations"]
      assert_equal list_json["ignored"], list_json["ignored_mutations"].size

      # 3. --format json --show-ignored matches --list --format json --show-ignored
      out_run = StringIO.new
      err_run = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json", "--show-ignored"], stdout: out_run, stderr: err_run, root: dir)
      run_json = JSON.parse(out_run.string)
      assert_equal run_default["summary"], run_json["summary"]
      assert_equal run_json.dig("summary", "ignored"), run_json["ignored_mutations"].size
      assert_equal list_json["ignored_mutations"], run_json["ignored_mutations"]

      ignored = list_json["ignored_mutations"]
      find_ignored = ->(scope, mutator, replacement = nil) {
        ignored.select { |m| m["method_scope"] == scope && m["mutator"] == mutator && (replacement.nil? || m["replacement"] == replacement) }
      }

      # Every ignored entry has full mutation definition fields + valid 64-hex id
      ignored.each do |entry|
        assert_match(/\A[0-9a-f]{64}\z/, entry["id"])
        assert_equal "lib/sample.rb", entry["file_path"]
        assert_kind_of Integer, entry["start_line"]
        assert_kind_of Integer, entry["end_line"]
        assert_kind_of String, entry["original"]
        assert_kind_of String, entry["replacement"]
        assert_kind_of Array, entry["before_lines"]
        assert_kind_of Array, entry["after_lines"]
        assert entry.key?("ignore_source")
        assert entry.key?("ignore_reason")
      end

      # Precedence: disabled_mutator beats config_ignore (rule 1 matches all mutators on rule_and_inline)
      mb_rule = find_ignored.call("Sample.rule_and_inline", "method_body")
      assert_equal 1, mb_rule.size
      assert_equal "disabled_mutator", mb_rule.first["ignore_source"]
      assert_nil mb_rule.first["ignore_reason"]
      refute mb_rule.first.key?("ignore_rule_index")
      refute mb_rule.first.key?("directive_line")

      # Precedence: config_ignore (first matching rule index 0) beats rule 1 and inline_directive
      bool_rule = find_ignored.call("Sample.rule_and_inline", "boolean")
      assert_equal 1, bool_rule.size
      assert_equal "config_ignore", bool_rule.first["ignore_source"]
      assert_nil bool_rule.first["ignore_reason"]
      assert_equal 0, bool_rule.first["ignore_rule_index"]
      refute bool_rule.first.key?("directive_line")

      # Inline directive with reason
      inline_reason = find_ignored.call("Sample.inline_with_reason", "boolean")
      assert_equal 1, inline_reason.size
      assert_equal "inline_directive", inline_reason.first["ignore_source"]
      assert_equal "intentionally true", inline_reason.first["ignore_reason"]
      assert_equal 11, inline_reason.first["directive_line"]
      refute inline_reason.first.key?("ignore_rule_index")

      # disable-next-line without reason records comment's line (15) and null reason
      inline_no_reason = find_ignored.call("Sample.inline_no_reason", "boolean")
      assert_equal 1, inline_no_reason.size
      assert_equal "inline_directive", inline_no_reason.first["ignore_source"]
      assert_nil inline_no_reason.first["ignore_reason"]
      assert_equal 15, inline_no_reason.first["directive_line"]

      # Block disable records block opener line (20) and reason
      block_ignored = find_ignored.call("Sample.block_disabled", "boolean")
      assert_equal 1, block_ignored.size
      assert_equal "inline_directive", block_ignored.first["ignore_source"]
      assert_equal "block reason", block_ignored.first["ignore_reason"]
      assert_equal 20, block_ignored.first["directive_line"]

      # Collision 1: numeric_literal ignored, numeric_boundary active -> 1->0 is active, NOT in ignored_mutations
      assert_empty find_ignored.call("Sample.collision_active_wins_after_ignored", "numeric_literal")
      assert_empty find_ignored.call("Sample.collision_active_wins_after_ignored", "numeric_boundary")

      # Collision 2: numeric_literal active, numeric_boundary ignored -> 1->0 is active, only 1->2 is ignored
      assert_empty find_ignored.call("Sample.collision_active_wins_before_ignored", "numeric_literal")
      col2 = find_ignored.call("Sample.collision_active_wins_before_ignored", "numeric_boundary")
      assert_equal ["2"], col2.map { |m| m["replacement"] }
      assert_equal "inline_directive", col2.first["ignore_source"]
      assert_equal 30, col2.first["directive_line"]

      # Collision 3: both ignored -> 1->0 appears ONCE (first reached: numeric_literal via config_ignore rule 2), plus 1->2 via inline_directive
      col3_all = ignored.select { |m| m["method_scope"] == "Sample.collision_both_ignored" && m["mutator"] != "method_body" }
      assert_equal(
        [
          ["numeric_literal", "0", "config_ignore", nil, 2, nil],
          ["numeric_boundary", "2", "inline_directive", "boundary inline", nil, 34]
        ],
        col3_all.map { |m| [m["mutator"], m["replacement"], m["ignore_source"], m["ignore_reason"], m["ignore_rule_index"], m["directive_line"]] }
      )

      # 4. --show-ignored with line-range targeting filters both active and ignored mutations to the range
      out_range_plain = StringIO.new
      err_range_plain = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(
        ["--list", "--format", "json", "lib/sample.rb:2-12"],
        stdout: out_range_plain,
        stderr: err_range_plain,
        root: dir
      )
      range_plain = JSON.parse(out_range_plain.string)

      out_range_show = StringIO.new
      err_range_show = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(
        ["--list", "--format", "json", "--show-ignored", "lib/sample.rb:2-12"],
        stdout: out_range_show,
        stderr: err_range_show,
        root: dir
      )
      assert_equal "", err_range_show.string
      range_show = JSON.parse(out_range_show.string)
      assert_equal range_plain["total"], range_show["total"]
      assert_equal range_plain["ignored"], range_show["ignored"]
      assert_equal range_plain["mutations"], range_show["mutations"]
      assert_equal range_show["ignored"], range_show["ignored_mutations"].size
      assert(range_show["mutations"].all? { |m| m["start_line"] <= 12 && m["end_line"] >= 2 })
      assert(range_show["ignored_mutations"].all? { |m| m["start_line"] <= 12 && m["end_line"] >= 2 })
      assert_operator range_show["ignored"], :<, list_json["ignored"]

      # 5. --show-ignored with 0 active mutations (via --only-ids-file) still reports ignored_mutations
      out_zero_active = StringIO.new
      err_zero_active = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(
        ["--format", "json", "--show-ignored", "--only-ids-file", "-"],
        stdin: StringIO.new(""),
        stdout: out_zero_active,
        stderr: err_zero_active,
        root: dir
      )
      zero_active_json = JSON.parse(out_zero_active.string)
      assert_equal 0, zero_active_json.dig("summary", "total")
      assert_equal list_json["ignored"], zero_active_json.dig("summary", "ignored")
      assert_equal list_json["ignored_mutations"], zero_active_json["ignored_mutations"]

      # 6. --show-ignored with 0 ignored mutations outputs an empty ignored_mutations array
      write_file(dir, "lib/clean.rb", "def ok\n  true\nend\n")
      File.delete(File.join(dir, ".rbymtnts.yml"))
      out_zero_list = StringIO.new
      err_zero_list = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored", "lib/clean.rb"], stdout: out_zero_list, stderr: err_zero_list, root: dir)
      zero_list_json = JSON.parse(out_zero_list.string)
      assert_equal 0, zero_list_json["ignored"]
      assert_equal [], zero_list_json["ignored_mutations"]

      out_zero_run = StringIO.new
      err_zero_run = StringIO.new
      assert_equal 1, Rbymtnts::CLI.run(
        ["--test-command", "#{RbConfig.ruby} --disable-gems -e 'exit 0'", "--format", "json", "--show-ignored", "lib/clean.rb"],
        stdout: out_zero_run,
        stderr: err_zero_run,
        root: dir
      )
      zero_run_json = JSON.parse(out_zero_run.string)
      assert_equal 0, zero_run_json.dig("summary", "ignored")
      assert_equal [], zero_run_json["ignored_mutations"]
    end
  end

  def test_show_ignored_reports_heredoc_opener_directives_in_json
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/queries.rb", <<~'RUBY')
        class Queries
          def self.inline_heredoc(n)
            <<~EOS # rbymtnts:disable -- inline heredoc reason
              count=#{n + 1}
            EOS
          end

          def self.next_line_sql
            # rbymtnts:disable-next-line rails_ar_order, heredoc -- sql ordering fixed
            order(<<~SQL)
              created_at DESC
            SQL
          end

          def self.order(sql)
            sql
          end
        end
      RUBY
      write_file(dir, "test_queries.rb", <<~RUBY)
        require_relative "lib/queries"
        abort unless Queries.inline_heredoc(1) == "count=2\\n"
        abort unless Queries.next_line_sql == "created_at DESC\\n"
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} --disable-gems test_queries.rb"
        disabled_mutators:
          - method_body
      YAML

      out_list = StringIO.new
      err_list = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: out_list, stderr: err_list, root: dir)
      assert_equal "", err_list.string
      list_json = JSON.parse(out_list.string)

      out_run = StringIO.new
      err_run = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json", "--show-ignored"], stdout: out_run, stderr: err_run, root: dir)
      assert_equal "", err_run.string
      run_json = JSON.parse(out_run.string)

      assert_equal list_json["ignored_mutations"], run_json["ignored_mutations"]
      assert_equal 0, list_json["total"]

      inline_entries = list_json["ignored_mutations"].select { |m| m["method_scope"] == "Queries.inline_heredoc" && m["ignore_source"] == "inline_directive" }
      assert_equal %w[arithmetic heredoc numeric_boundary numeric_literal string_interpolation], inline_entries.map { |m| m["mutator"] }.uniq.sort
      inline_entries.each do |entry|
        assert_equal 3, entry["directive_line"]
        assert_equal "inline heredoc reason", entry["ignore_reason"]
      end

      sql_entries = list_json["ignored_mutations"].select { |m| m["method_scope"] == "Queries.next_line_sql" && m["ignore_source"] == "inline_directive" }
      assert_equal %w[heredoc rails_ar_order], sql_entries.map { |m| m["mutator"] }.sort
      sql_entries.each do |entry|
        assert_equal 9, entry["directive_line"]
        assert_equal "sql ordering fixed", entry["ignore_reason"]
      end
    end
  end

  def test_cli_applies_custom_controller_recognition_and_rails_controller_superclasses_config
    Dir.mktmpdir do |dir|
      write_file(dir, "app/controllers/api/v1/filters_controller.rb", <<~RUBY)
        class Api::V1::FiltersController < Api::BaseController
          before_action :require_user!
          layout :api
        end
      RUBY
      write_file(dir, "packs/web/billing_controller.rb", <<~RUBY)
        class BillingController < CustomWeb::Base
          before_action :require_merchant!
          layout :billing
        end
      RUBY
      write_file(dir, "lib/flow_controller.rb", <<~RUBY)
        class FlowController < BaseController
          before_action :prepare_flow
        end
      RUBY

      disabled_others = (Rbymtnts::Mutators::DEFAULT_NAMES - ["rails_callback_removal"])
        .map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        paths:
          - app/**/*.rb
          - packs/**/*.rb
          - lib/**/*.rb
        enabled_mutators:
          - symbol_literal
        disabled_mutators:
        #{disabled_others.chomp}
        rails_controller_superclasses:
          - CustomWeb::Base
      YAML

      out = StringIO.new
      err = StringIO.new
      code = Rbymtnts::CLI.run(["--list", "--format", "json"], stdout: out, stderr: err, root: dir)
      assert_equal 0, code
      assert_equal "", err.string

      listed = JSON.parse(out.string).fetch("mutations").map { |m| [m["file_path"], m["mutator"], m["original"]] }
      assert_equal(
        [
          ["app/controllers/api/v1/filters_controller.rb", "rails_callback_removal", "before_action :require_user!"],
          ["lib/flow_controller.rb", "symbol_literal", ":prepare_flow"],
          ["packs/web/billing_controller.rb", "rails_callback_removal", "before_action :require_merchant!"]
        ],
        listed
      )

      write_file(dir, ".rbymtnts.yml", "rails_controller_superclasses:\n  - not_a_constant\n")
      bad_out = StringIO.new
      bad_err = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--list"], stdout: bad_out, stderr: bad_err, root: dir)
      assert_match(/Invalid constant path in rails_controller_superclasses: "not_a_constant"/, bad_err.string)
    end
  end

  def test_cli_lists_and_runs_optional_rails_association_dependent_and_default_rails_normalizes_removal
    Dir.mktmpdir do |dir|
      write_file(dir, "support/ar_standin.rb", <<~RUBY)
        class ApplicationRecord
          def self.associations = (@associations ||= {})
          def self.normalizers = (@normalizers ||= {})

          def self.has_many(name, _scope = nil, **options)
            associations[name] = options
          end

          def self.normalizes(*names, with:, apply_to_nil: false)
            names.each { |name| normalizers[name] = [with, apply_to_nil] }
          end
        end

        module ActiveModel
          class Serializer
            def self.has_many(*) = nil
          end
        end
      RUBY

      write_file(dir, "app/models/account.rb", <<~RUBY)
        class Account < ApplicationRecord
          has_many :webhooks, dependent: :destroy, inverse_of: :account
          has_many :audit_logs, dependent: :nullify # rbymtnts:disable rails_association_dependent -- audit history stays
          normalizes :username, with: ->(u) { u.strip.downcase }
        end
      RUBY

      write_file(dir, "app/serializers/account_serializer.rb", <<~RUBY)
        class AccountSerializer < ActiveModel::Serializer
          has_many :webhooks, dependent: :destroy
        end
      RUBY

      write_file(dir, "check_account.rb", <<~RUBY)
        require_relative "support/ar_standin"
        require_relative "app/models/account"
        require_relative "app/serializers/account_serializer"

        abort unless Account.associations[:webhooks] == {dependent: :destroy, inverse_of: :account}
        fn, apply_to_nil = Account.normalizers.fetch(:username) { abort }
        abort unless fn.call("  Alice ") == "alice" && apply_to_nil == false
      RUBY

      default_out = StringIO.new
      default_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list"], stdout: default_out, stderr: default_err, root: dir)
      refute_includes default_out.string, "[rails_association_dependent]"
      assert_includes default_out.string, "[rails_normalizes_removal]"

      disabled_others = (Rbymtnts::Mutators::DEFAULT_NAMES - ["rails_normalizes_removal"]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{RbConfig.ruby} --disable-gems check_account.rb
        paths:
          - app/**/*.rb
        enabled_mutators:
          - rails_association_dependent
        disabled_mutators:
        #{disabled_others.chomp}
      YAML

      list_out = StringIO.new
      list_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: list_out, stderr: list_err, root: dir)
      assert_equal "", list_err.string
      parsed_list = JSON.parse(list_out.string)
      assert_equal 4, parsed_list["total"]
      assert_equal 5, parsed_list["ignored"]
      assert_equal(
        [
          ["app/models/account.rb", "rails_normalizes_removal", "normalizes :username, with: ->(u) { u.strip.downcase }", ""],
          ["app/models/account.rb", "rails_association_dependent", "dependent: :destroy, ", ""],
          ["app/models/account.rb", "rails_association_dependent", ":destroy", ":delete_all"],
          ["app/models/account.rb", "rails_association_dependent", ":destroy", ":nullify"]
        ],
        parsed_list.fetch("mutations").map { |m| [m["file_path"], m["mutator"], m["original"], m["replacement"]] }
      )

      run_out = StringIO.new
      run_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json"], stdout: run_out, stderr: run_err, root: dir), run_err.string
      summary = JSON.parse(run_out.string).fetch("summary")
      assert_equal({"total" => 4, "killed" => 4, "survived" => 0, "timeout" => 0, "ignored" => 5, "score" => 100.0}, summary)

      write_file(dir, "check_account.rb", <<~RUBY)
        require_relative "support/ar_standin"
        require_relative "app/models/account"

        abort unless Account.associations[:webhooks] == {dependent: :destroy, inverse_of: :account}
      RUBY
      surv_out = StringIO.new
      surv_err = StringIO.new
      assert_equal 1, Rbymtnts::CLI.run([], stdout: surv_out, stderr: surv_err, root: dir)
      assert_includes surv_out.string, "SURVIVED [rails_normalizes_removal] app/models/account.rb:4"
    end
  end

  def test_default_mutators_lists_and_runs_logical_side_removal_and_range_boundary
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/access_window.rb", <<~RUBY)
        class AccessWindow
          ALLOWED_CODES = 200..299
          OPEN_TAIL = (100..)

          def self.allowed?(json_request, authorized, code)
            skipped = json_request && authorized # rbymtnts:disable logical_side_removal -- covered below
            _ = skipped
            json_request && authorized && ALLOWED_CODES.cover?(code)
          end
        end
      RUBY

      write_file(dir, "check_window.rb", <<~RUBY)
        require_relative "lib/access_window"

        abort unless AccessWindow::OPEN_TAIL.cover?(500)
        abort unless AccessWindow.allowed?(true, true, 200)
        abort unless AccessWindow.allowed?(true, true, 299)
        abort if AccessWindow.allowed?(true, true, 300)
        abort if AccessWindow.allowed?(false, true, 200)
        abort if AccessWindow.allowed?(true, false, 200)
      RUBY

      default_out = StringIO.new
      default_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list"], stdout: default_out, stderr: default_err, root: dir)
      assert_includes default_out.string, "[logical_side_removal]"
      assert_includes default_out.string, "[range_boundary]"

      disabled_others = (Rbymtnts::Mutators::DEFAULT_NAMES - %w[logical_side_removal range_boundary]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{RbConfig.ruby} --disable-gems check_window.rb
        paths:
          - lib/**/*.rb
        disabled_mutators:
        #{disabled_others.chomp}
      YAML

      list_out = StringIO.new
      list_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: list_out, stderr: list_err, root: dir)
      assert_equal "", list_err.string
      parsed_list = JSON.parse(list_out.string)
      assert_equal 5, parsed_list["total"]
      assert_equal(
        [
          ["lib/access_window.rb", "range_boundary", "..", "..."],
          ["lib/access_window.rb", "logical_side_removal", "json_request && authorized && ALLOWED_CODES.cover?(code)", "json_request && authorized"],
          ["lib/access_window.rb", "logical_side_removal", "json_request && authorized && ALLOWED_CODES.cover?(code)", "ALLOWED_CODES.cover?(code)"],
          ["lib/access_window.rb", "logical_side_removal", "json_request && authorized", "json_request"],
          ["lib/access_window.rb", "logical_side_removal", "json_request && authorized", "authorized"]
        ],
        parsed_list.fetch("mutations").map { |m| [m["file_path"], m["mutator"], m["original"], m["replacement"]] }
      )

      run_out = StringIO.new
      run_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json"], stdout: run_out, stderr: run_err, root: dir), run_err.string
      summary = JSON.parse(run_out.string).fetch("summary")
      assert_equal 5, summary["total"]
      assert_equal 5, summary["killed"]
      assert_equal 0, summary["survived"]
      assert_equal 100.0, summary["score"]

      write_file(dir, "check_window.rb", <<~RUBY)
        require_relative "lib/access_window"

        abort unless AccessWindow.allowed?(true, true, 200)
        abort if AccessWindow.allowed?(true, true, 300)
        abort if AccessWindow.allowed?(false, true, 200)
      RUBY
      surv_out = StringIO.new
      surv_err = StringIO.new
      assert_equal 1, Rbymtnts::CLI.run([], stdout: surv_out, stderr: surv_err, root: dir)
      assert_includes surv_out.string, "SURVIVED [range_boundary] lib/access_window.rb:2"
      assert_includes surv_out.string, "SURVIVED [logical_side_removal] lib/access_window.rb:8"
    end
  end

  def test_default_mutators_lists_and_runs_rails_ar_order_and_rails_ar_query
    Dir.mktmpdir do |dir|
      write_file(dir, "support/relation_standin.rb", <<~RUBY)
        class RelationStandin
          def initialize(rows, default_filter: nil)
            @all_rows = rows
            @default_filter = default_filter
            @use_default = true
            @filters = []
            @distinct_flag = false
            @offset_val = 0
            @limit_val = nil
            @order_spec = nil
          end

          def unscoped
            dup_with { @use_default = false }
          end

          def where(cond = :__chain__)
            return WhereChain.new(self) if cond == :__chain__

            dup_with { @filters << [true, cond] }
          end

          def add_where_not(cond)
            dup_with { @filters << [false, cond] }
          end

          def includes(*) = self

          def distinct
            dup_with { @distinct_flag = true }
          end

          def offset(n)
            dup_with { @offset_val = n }
          end

          def limit(n)
            dup_with { @limit_val = n }
          end

          def order(spec)
            dup_with { @order_spec = spec }
          end

          def to_a
            list = @all_rows.dup
            list.select!(&@default_filter) if @use_default && @default_filter
            @filters.each do |positive, cond|
              list.select! do |row|
                matched = cond.all? { |k, v| row[k] == v }
                positive ? matched : !matched
              end
            end
            if @order_spec
              key, dir = @order_spec.first
              list = list.sort_by { |row| row.fetch(key) }
              list.reverse! if dir == :desc
            end
            list = list.uniq if @distinct_flag
            list = list.drop(@offset_val) if @offset_val > 0
            list = list.take(@limit_val) if @limit_val
            list
          end

          private

          def dup_with(&block)
            copy = dup
            copy.instance_variable_set(:@filters, @filters.dup)
            copy.instance_eval(&block)
            copy
          end

          class WhereChain
            def initialize(rel) = @rel = rel
            def not(cond) = @rel.add_where_not(cond)
          end
        end
      RUBY

      write_file(dir, "app/queries/timeline_query.rb", <<~RUBY)
        class TimelineQuery
          def self.recent(relation)
            _ignored = relation.order(score: :asc) # rbymtnts:disable rails_ar_order -- covered separately
            relation
              .offset(0) # rbymtnts:disable rails_ar_query -- baseline offset overridden below
              .unscoped
              .includes(:author)
              .where.not(muted: true)
              .order(id: :desc)
              .distinct
              .offset(1)
              .limit(2)
          end
        end
      RUBY

      write_file(dir, "check_timeline.rb", <<~RUBY)
        require_relative "support/relation_standin"
        require_relative "app/queries/timeline_query"

        rows = [
          {id: 1, muted: false, archived: true},
          {id: 2, muted: false, archived: false},
          {id: 3, muted: true, archived: false},
          {id: 4, muted: false, archived: false},
          {id: 4, muted: false, archived: false},
          {id: 5, muted: false, archived: true}
        ]
        rel = RelationStandin.new(rows, default_filter: ->(r) { !r[:archived] })
        ids = TimelineQuery.recent(rel).to_a.map { |r| r[:id] }
        abort unless ids == [4, 2]
      RUBY

      default_out = StringIO.new
      default_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list"], stdout: default_out, stderr: default_err, root: dir)
      assert_includes default_out.string, "[rails_ar_order]"
      assert_includes default_out.string, "[rails_ar_query]"

      disabled_others = (Rbymtnts::Mutators::DEFAULT_NAMES - %w[rails_ar_order rails_ar_query]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{RbConfig.ruby} --disable-gems check_timeline.rb
        paths:
          - app/**/*.rb
        disabled_mutators:
        #{disabled_others.chomp}
      YAML

      list_out = StringIO.new
      list_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: list_out, stderr: list_err, root: dir)
      assert_equal "", list_err.string
      parsed_list = JSON.parse(list_out.string)
      assert_equal 6, parsed_list["total"]
      assert_equal(
        [
          ["inline_directive", "rails_ar_order", ":asc", ":desc"],
          ["inline_directive", "rails_ar_query", ".offset(0)", ""]
        ],
        parsed_list.fetch("ignored_mutations")
          .select { |m| m["ignore_source"] == "inline_directive" }
          .map { |m| [m["ignore_source"], m["mutator"], m["original"], m["replacement"]] }
      )
      assert_equal(
        [
          ["app/queries/timeline_query.rb", "rails_ar_query", ".limit(2)", ""],
          ["app/queries/timeline_query.rb", "rails_ar_query", ".offset(1)", "#"],
          ["app/queries/timeline_query.rb", "rails_ar_query", ".distinct", "#"],
          ["app/queries/timeline_query.rb", "rails_ar_order", ":desc", ":asc"],
          ["app/queries/timeline_query.rb", "rails_ar_query", ".not", ""],
          ["app/queries/timeline_query.rb", "rails_ar_query", ".unscoped", "#"]
        ],
        parsed_list.fetch("mutations").map { |m| [m["file_path"], m["mutator"], m["original"], m["replacement"]] }
      )

      run_out = StringIO.new
      run_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json"], stdout: run_out, stderr: run_err, root: dir), run_err.string
      summary = JSON.parse(run_out.string).fetch("summary")
      assert_equal 6, summary["total"]
      assert_equal 6, summary["killed"]
      assert_equal 0, summary["survived"]
      assert_equal 100.0, summary["score"]

      write_file(dir, "check_timeline.rb", <<~RUBY)
        require_relative "support/relation_standin"
        require_relative "app/queries/timeline_query"

        rows = [
          {id: 2, muted: false, archived: false},
          {id: 4, muted: false, archived: false}
        ]
        rel = RelationStandin.new(rows, default_filter: ->(r) { !r[:archived] })
        abort if TimelineQuery.recent(rel).to_a.empty?
      RUBY
      surv_out = StringIO.new
      surv_err = StringIO.new
      assert_equal 1, Rbymtnts::CLI.run([], stdout: surv_out, stderr: surv_err, root: dir)
      assert_includes surv_out.string, "SURVIVED [rails_ar_order] app/queries/timeline_query.rb:9"
      assert_includes surv_out.string, "SURVIVED [rails_ar_query]"
    end
  end

  def test_default_mutators_lists_and_runs_rails_validation_option_and_rails_callback_option
    Dir.mktmpdir do |dir|
      write_file(dir, "support/rails_standin.rb", <<~RUBY)
        class ApplicationRecord
          def self.validations
            @validations ||= []
          end

          def self.callbacks
            @callbacks ||= []
          end

          def self.validates(*attrs, **opts)
            validations << [attrs, opts]
          end

          def self.before_validation(*names, **opts)
            callbacks << [names, opts]
          end
        end

        module Api
          class BaseController
            def self.before_actions
              @before_actions ||= []
            end

            def self.before_action(*names, **opts)
              before_actions << [names, opts]
            end
          end
        end
      RUBY

      write_file(dir, "app/models/membership.rb", <<~RUBY)
        require_relative "../../support/rails_standin"

        class Membership < ApplicationRecord
          validates :nickname, presence: true, if: :legacy? # rbymtnts:disable rails_validation_option -- legacy path
          validates :user_id, uniqueness: { scope: :team_id }, on: :create
          before_validation :assign_token, on: :create, unless: :imported?
        end
      RUBY

      write_file(dir, "app/controllers/api/memberships_controller.rb", <<~RUBY)
        require_relative "../../../support/rails_standin"

        class Api::MembershipsController < Api::BaseController
          before_action :audit_ping, only: :index # rbymtnts:disable rails_callback_option -- audit probe
          before_action :require_owner!, only: [:create, :destroy], if: :write_protected?
        end
      RUBY

      write_file(dir, "check_declarations.rb", <<~RUBY)
        require_relative "app/models/membership"
        require_relative "app/controllers/api/memberships_controller"

        v_attrs, v_opts = Membership.validations.fetch(1)
        abort unless v_attrs == [:user_id]
        abort unless v_opts == {uniqueness: {scope: :team_id}, on: :create}

        cb_names, cb_opts = Membership.callbacks.fetch(0)
        abort unless cb_names == [:assign_token]
        abort unless cb_opts == {on: :create, unless: :imported?}

        act_names, act_opts = Api::MembershipsController.before_actions.fetch(1)
        abort unless act_names == [:require_owner!]
        abort unless act_opts == {only: [:create, :destroy], if: :write_protected?}
      RUBY

      default_out = StringIO.new
      default_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list"], stdout: default_out, stderr: default_err, root: dir)
      assert_includes default_out.string, "[rails_validation_option]"
      assert_includes default_out.string, "[rails_callback_option]"

      disabled_others = (Rbymtnts::Mutators::DEFAULT_NAMES - %w[rails_validation_option rails_callback_option]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{RbConfig.ruby} --disable-gems check_declarations.rb
        paths:
          - app/**/*.rb
        disabled_mutators:
        #{disabled_others.chomp}
      YAML

      list_out = StringIO.new
      list_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: list_out, stderr: list_err, root: dir)
      assert_equal "", list_err.string
      parsed_list = JSON.parse(list_out.string)
      assert_equal 9, parsed_list["total"]
      assert_equal(
        [
          ["inline_directive", "rails_callback_option", ", only: :index", ""],
          ["inline_directive", "rails_callback_option", "only:", "except:"],
          ["inline_directive", "rails_validation_option", ", if: :legacy?", ""]
        ],
        parsed_list.fetch("ignored_mutations")
          .select { |m| m["ignore_source"] == "inline_directive" }
          .map { |m| [m["ignore_source"], m["mutator"], m["original"], m["replacement"]] }
      )
      assert_equal(
        [
          ["app/controllers/api/memberships_controller.rb", "rails_callback_option", "only: [:create, :destroy], ", ""],
          ["app/controllers/api/memberships_controller.rb", "rails_callback_option", "only:", "except:"],
          ["app/controllers/api/memberships_controller.rb", "rails_callback_option", ", if: :write_protected?", ""],
          ["app/models/membership.rb", "rails_validation_option", ", on: :create", ""],
          ["app/models/membership.rb", "rails_validation_option", ":create", ":update"],
          ["app/models/membership.rb", "rails_validation_option", "{ scope: :team_id }", "{}"],
          ["app/models/membership.rb", "rails_callback_option", "on: :create, ", ""],
          ["app/models/membership.rb", "rails_callback_option", ":create", ":update"],
          ["app/models/membership.rb", "rails_callback_option", ", unless: :imported?", ""]
        ],
        parsed_list.fetch("mutations").map { |m| [m["file_path"], m["mutator"], m["original"], m["replacement"]] }
      )

      run_out = StringIO.new
      run_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json"], stdout: run_out, stderr: run_err, root: dir), run_err.string
      summary = JSON.parse(run_out.string).fetch("summary")
      assert_equal 9, summary["total"]
      assert_equal 9, summary["killed"]
      assert_equal 0, summary["survived"]
      assert_equal 100.0, summary["score"]

      write_file(dir, "check_declarations.rb", <<~RUBY)
        require_relative "app/models/membership"
        require_relative "app/controllers/api/memberships_controller"

        abort if Membership.validations.empty?
        abort if Api::MembershipsController.before_actions.empty?
      RUBY
      surv_out = StringIO.new
      surv_err = StringIO.new
      assert_equal 1, Rbymtnts::CLI.run([], stdout: surv_out, stderr: surv_err, root: dir)
      assert_includes surv_out.string, "SURVIVED [rails_validation_option] app/models/membership.rb:5"
      assert_includes surv_out.string, "SURVIVED [rails_callback_option] app/controllers/api/memberships_controller.rb:5"
    end
  end

  def test_default_mutators_lists_and_runs_time_direction_and_rails_http_status
    Dir.mktmpdir do |dir|
      write_file(dir, "support/standin.rb", <<~RUBY)
        require "date"

        class Integer
          def days
            Duration.new(self * 86_400)
          end
        end

        class Duration
          ANCHOR = Time.utc(2026, 6, 15, 12, 0, 0)

          def initialize(seconds)
            @seconds = seconds
          end

          def ago
            ANCHOR - @seconds
          end

          def from_now
            ANCHOR + @seconds
          end
        end

        class Time
          def beginning_of_day
            Time.utc(year, month, day, 0, 0, 0)
          end

          def end_of_day
            Time.utc(year, month, day, 23, 59, 59)
          end
        end

        module ActiveSupport
          module Concern
          end
        end

        module Api
          class BaseController
            attr_reader :response

            def render(**opts)
              @response = [:render, opts[:status] || :ok]
            end

            def head(status, **opts)
              @response = [:head, status, opts]
            end

            def redirect_to(url, status: :found)
              @response = [:redirect, url, status]
            end
          end
        end
      RUBY

      write_file(dir, "app/services/token_window.rb", <<~RUBY)
        require_relative "../../support/standin"

        class TokenWindow
          def cutoff
            3.days.ago.beginning_of_day
          end

          def legacy_expiry
            1.days.from_now # rbymtnts:disable time_direction -- legacy window
          end
        end
      RUBY

      write_file(dir, "app/controllers/concerns/error_responses.rb", <<~RUBY)
        require_relative "../../../support/standin"

        module ErrorResponses
          extend ActiveSupport::Concern

          def render_denied
            render json: { error: "denied" }, status: :forbidden
          end
        end
      RUBY

      write_file(dir, "app/controllers/api/tokens_controller.rb", <<~RUBY)
        require_relative "../../../support/standin"
        require_relative "../concerns/error_responses"

        class Api::TokensController < Api::BaseController
          include ErrorResponses

          def create(valid:)
            return render json: { error: "invalid" }, status: :unprocessable_content unless valid

            render json: { token: "t1" }, status: :created
          end

          def destroy
            head :no_content
          end

          def archive
            redirect_to "/tokens", status: :see_other
          end

          def ping
            head :ok # rbymtnts:disable rails_http_status -- health check
          end
        end
      RUBY

      write_file(dir, "check_tokens.rb", <<~RUBY)
        require_relative "app/services/token_window"
        require_relative "app/controllers/api/tokens_controller"

        window = TokenWindow.new
        abort unless window.cutoff == Time.utc(2026, 6, 12, 0, 0, 0)

        ctrl = Api::TokensController.new
        ctrl.create(valid: true)
        abort unless ctrl.response == [:render, :created]

        ctrl.create(valid: false)
        abort unless ctrl.response == [:render, :unprocessable_content]

        ctrl.destroy
        abort unless ctrl.response == [:head, :no_content, {}]

        ctrl.archive
        abort unless ctrl.response == [:redirect, "/tokens", :see_other]

        ctrl.render_denied
        abort unless ctrl.response == [:render, :forbidden]
      RUBY

      default_out = StringIO.new
      default_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list"], stdout: default_out, stderr: default_err, root: dir)
      assert_includes default_out.string, "[time_direction]"
      assert_includes default_out.string, "[rails_http_status]"

      disabled_others = (Rbymtnts::Mutators::DEFAULT_NAMES - %w[time_direction rails_http_status]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{RbConfig.ruby} --disable-gems check_tokens.rb
        paths:
          - app/**/*.rb
        disabled_mutators:
        #{disabled_others.chomp}
      YAML

      list_out = StringIO.new
      list_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: list_out, stderr: list_err, root: dir)
      assert_equal "", list_err.string
      parsed_list = JSON.parse(list_out.string)
      assert_equal 7, parsed_list["total"]
      assert_equal(
        [
          ["inline_directive", "rails_http_status", ":ok", ":no_content"],
          ["inline_directive", "time_direction", "from_now", "ago"]
        ],
        parsed_list.fetch("ignored_mutations")
          .select { |m| m["ignore_source"] == "inline_directive" }
          .map { |m| [m["ignore_source"], m["mutator"], m["original"], m["replacement"]] }
      )
      assert_equal(
        [
          ["app/controllers/api/tokens_controller.rb", "rails_http_status", ":unprocessable_content", ":ok"],
          ["app/controllers/api/tokens_controller.rb", "rails_http_status", ":created", ":ok"],
          ["app/controllers/api/tokens_controller.rb", "rails_http_status", ":no_content", ":ok"],
          ["app/controllers/api/tokens_controller.rb", "rails_http_status", ":see_other", ":found"],
          ["app/controllers/concerns/error_responses.rb", "rails_http_status", ":forbidden", ":ok"],
          ["app/services/token_window.rb", "time_direction", "beginning_of_day", "end_of_day"],
          ["app/services/token_window.rb", "time_direction", "ago", "from_now"]
        ],
        parsed_list.fetch("mutations").map { |m| [m["file_path"], m["mutator"], m["original"], m["replacement"]] }
      )

      run_out = StringIO.new
      run_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--format", "json"], stdout: run_out, stderr: run_err, root: dir), run_err.string
      summary = JSON.parse(run_out.string).fetch("summary")
      assert_equal 7, summary["total"]
      assert_equal 7, summary["killed"]
      assert_equal 0, summary["survived"]
      assert_equal 100.0, summary["score"]

      write_file(dir, "check_tokens.rb", <<~RUBY)
        require_relative "app/services/token_window"
        require_relative "app/controllers/api/tokens_controller"

        window = TokenWindow.new
        abort unless window.cutoff.is_a?(Time)

        ctrl = Api::TokensController.new
        ctrl.create(valid: true)
        abort unless [:ok, :created].include?(ctrl.response[1])
      RUBY
      surv_out = StringIO.new
      surv_err = StringIO.new
      assert_equal 1, Rbymtnts::CLI.run([], stdout: surv_out, stderr: surv_err, root: dir)
      assert_includes surv_out.string, "SURVIVED [time_direction] app/services/token_window.rb:5"
      assert_includes surv_out.string, "SURVIVED [rails_http_status] app/controllers/api/tokens_controller.rb:10"
    end
  end

  def test_stdout_epipe_returns_141_without_error_or_timeout_warning
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/flag.rb", "def flag\n  true\nend\n")
      write_file(dir, "lib/looper.rb", <<~RUBY)
        class Looper
          def self.run(flag, delay)
            if flag
              _ = sleep(delay)
              :waited
            else
              :skipped
            end
          end
        end
      RUBY
      write_file(dir, "test_looper.rb", <<~RUBY)
        require_relative "lib/looper"
        abort unless Looper.run(true, 0.0) == :waited
        abort unless Looper.run(false, 2.0) == :skipped
      RUBY
      looper_cmd = "#{RbConfig.ruby} --disable-gems test_looper.rb"
      always_pass_cmd = "#{RbConfig.ruby} --disable-gems -e 'exit 0'"
      expected_epipe_exit = 128 + (Signal.list["PIPE"] || 13)

      [["--help"], ["--version"]].each do |argv|
        with_broken_pipe(sync: true) do |broken_out|
          err = StringIO.new
          code = Rbymtnts::CLI.run(argv, stdout: broken_out, stderr: err, root: dir)
          assert_equal expected_epipe_exit, code
          assert_equal "", err.string
        end
      end

      [["--list", "lib/flag.rb"], ["--list", "--format", "json", "lib/flag.rb"]].each do |argv|
        with_broken_pipe(sync: true) do |broken_out|
          err = StringIO.new
          code = Rbymtnts::CLI.run(argv, stdout: broken_out, stderr: err, root: dir)
          assert_equal expected_epipe_exit, code
          assert_equal "", err.string
        end
      end

      [
        ["--test-command", always_pass_cmd, "lib/flag.rb"],
        ["--test-command", always_pass_cmd, "--format", "json", "lib/flag.rb"]
      ].each do |argv|
        with_broken_pipe(sync: true) do |broken_out|
          err = StringIO.new
          code = Rbymtnts::CLI.run(argv, stdout: broken_out, stderr: err, root: dir)
          assert_equal expected_epipe_exit, code
          refute_includes err.string, "Error:"
        end
      end

      [
        ["--test-command", looper_cmd, "--timeout", "0.5", "lib/looper.rb"],
        ["--test-command", looper_cmd, "--timeout", "0.5", "--format", "json", "lib/looper.rb"]
      ].each do |argv|
        with_broken_pipe(sync: true) do |broken_out|
          err = StringIO.new
          code = Rbymtnts::CLI.run(argv, stdout: broken_out, stderr: err, root: dir)
          assert_equal expected_epipe_exit, code
          refute_includes err.string, "Error:"
          refute_includes err.string, "Warning:"
        end
      end

      # Small (< 8KB) writes to a buffered IO.pipe (sync = false) only surface EPIPE on flush.
      [["--version"], ["--list", "lib/flag.rb"]].each do |argv|
        with_broken_pipe(sync: false) do |buffered_out|
          err = StringIO.new
          code = Rbymtnts::CLI.run(argv, stdout: buffered_out, stderr: err, root: dir)
          assert_equal expected_epipe_exit, code
          assert_equal "", err.string
        end
      end

      # Non-IO _Output objects do not need #flush.
      written = +""
      minimal_out = Object.new
      minimal_out.define_singleton_method(:write) do |chunk|
        written << chunk.to_s
        chunk.to_s.bytesize
      end
      minimal_out.define_singleton_method(:puts) { |*| nil }
      minimal_err = StringIO.new
      assert_equal 0, Rbymtnts::CLI.run(["--version"], stdout: minimal_out, stderr: minimal_err, root: dir)
      assert_equal "rbymtnts #{Rbymtnts::VERSION}\n", written
      assert_equal "", minimal_err.string

      closed_out = StringIO.new
      closed_out.close
      closed_err = StringIO.new
      assert_equal 2, Rbymtnts::CLI.run(["--version"], stdout: closed_out, stderr: closed_err, root: dir)
      assert_includes closed_err.string, "Error:"
    end
  end

  def test_output_jsonl_epipe_returns_error_exit_2
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/flag.rb", "true\n")
      path = File.join(dir, "results.jsonl")
      err = StringIO.new
      code = at_jsonl_write(:write_summary, -> { raise Errno::EPIPE }) do
        Rbymtnts::CLI.run(
          ["--test-command", "#{RbConfig.ruby} --disable-gems -e 'exit 0'", "--output-jsonl", path],
          stdout: StringIO.new,
          stderr: err,
          root: dir
        )
      end

      assert_equal 2, code
      assert_includes err.string, "Error:"
    end
  end

  private

  def with_broken_pipe(sync:)
    r, w = IO.pipe
    r.close
    w.sync = sync
    yield w
  ensure
    begin
      w&.close unless w&.closed?
    rescue Errno::EPIPE
      nil
    end
  end

  def at_jsonl_write(method, action, &block)
    trace = TracePoint.new(:call) do |event|
      action.call if event.defined_class == Rbymtnts::Reporter::Jsonl && event.method_id == method
    end
    trace.enable(target_thread: Thread.current, &block)
  end

  def write_file(root, rel_path, content)
    full = File.join(root, rel_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end
end
