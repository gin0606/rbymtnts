# frozen_string_literal: true

require "test_helper"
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
      assert_includes out_surv.string, "SURVIVED [boolean] lib/flag.rb:2"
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
