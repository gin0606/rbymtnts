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
                --include-output             Include truncated stdout/stderr excerpts in JSON output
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
      argv = ["--help", "--version", "--jobs", "0", "--format", "invalid"]
      original_argv = argv.dup

      code = Rbymtnts::CLI.run(argv, stdout: out, stderr: err, root: dir)

      assert_equal 0, code
      assert_equal original_argv, argv
      assert_equal "", err.string
      assert_equal expected_help, out.string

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

  private

  def write_file(root, rel_path, content)
    full = File.join(root, rel_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end
end
