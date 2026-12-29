# frozen_string_literal: true

require "test_helper"
require "digest"
require "json"
require "open3"
require "rbconfig"
require "shellwords"
require "stringio"
require "tmpdir"
require "fileutils"

class TestE2ECLI < Minitest::Test
  include GitTestHelper
  include ProcessTestHelper

  REPO_ROOT = File.expand_path("..", __dir__)
  EXE_PATH = File.join(REPO_ROOT, "exe/rbymtnts")

  def test_all_killed_exits_0_and_leaves_source_tree_untouched
    with_sample_project do |dir|
      before = snapshot_tree(dir)
      stdout, stderr, status = run_cli([], chdir: dir)
      after = snapshot_tree(dir)

      assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_progress_only_stderr(stderr, expected_total: 5, workers: 1)
      refute_includes stdout, "Running baseline"
      assert_includes stdout, "Summary: total=5 killed=5 survived=0 timeout=0 ignored=0 score=100.00%"
      assert_equal before, after, "Original working tree must not be modified"
    end
  end

  def test_survived_mutant_exits_1_with_diff_text_output
    with_sample_project(include_untested_flag: true) do |dir|
      before = snapshot_tree(dir)
      stdout, stderr, status = run_cli([], chdir: dir)
      after = snapshot_tree(dir)

      assert_equal 1, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_progress_only_stderr(stderr, expected_total: 7, workers: 1)
      refute_includes stdout, "Running baseline"
      assert_includes stdout, "SURVIVED [method_body] lib/sample.rb:"
      assert_includes stdout, "SURVIVED [boolean] lib/sample.rb:"
      assert_includes stdout, "  -  true"
      assert_includes stdout, "  +  false"
      assert_includes stdout, "survived=2"
      assert_equal before, after
    end
  end

  def test_timeout_mutant_exits_0_with_warning_and_respects_cli_timeout_override
    Dir.mktmpdir do |dir|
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
      write_file(dir, "test/looper_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "looper"

        class LooperTest < Minitest::Test
          def test_waited
            assert_equal :waited, Looper.run(true, 0.0)
          end

          def test_skipped
            assert_equal :skipped, Looper.run(false, 4.0)
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/looper_test.rb"
        timeout: 30
      YAML

      stdout, stderr, status = run_cli(["--timeout", "1.0"], chdir: dir)

      assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_progress_with_timeout_warning_stderr(stderr, expected_total: 3, workers: 1, expected_timeouts: 1)
      assert_includes stderr, "TIMEOUT"
      refute_includes stdout, "Running baseline"
      refute_includes stdout, "Warning:"
      assert_includes stdout, "TIMEOUT [conditional] lib/looper.rb:3"
      assert_includes stdout, "  -    if flag"
      assert_includes stdout, "  +    if true"
      assert_includes stdout, "Summary: total=3 killed=2 survived=0 timeout=1 ignored=0 score=100.00%"

      json_out, json_err, json_status = run_cli(["--timeout", "1.0", "--format", "json"], chdir: dir)
      assert_equal 0, json_status.exitstatus, "stderr: #{json_err}\nstdout: #{json_out}"
      assert_progress_with_timeout_warning_stderr(json_err, expected_total: 3, workers: 1, expected_timeouts: 1)
      refute_includes json_out, "Warning:"
      parsed = JSON.parse(json_out)
      assert_equal(
        {"total" => 3, "killed" => 2, "survived" => 0, "timeout" => 1, "ignored" => 0, "score" => 100.0},
        parsed["summary"]
      )
      assert_equal %w[killed timeout killed], parsed["mutations"].map { |m| m["status"] }
    end
  end

  def test_mixed_killed_survived_and_timeout_exits_1_with_66_67_score_and_warning
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/tri.rb", <<~RUBY)
        class Tri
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
      write_file(dir, "test/tri_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "tri"

        class TriTest < Minitest::Test
          def test_skipped
            assert_equal :skipped, Tri.run(false, 4.0)
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/tri_test.rb"
      YAML

      # 3 mutations: method_body -> killed, conditional true -> timeout, conditional false -> survived
      stdout, stderr, status = run_cli(["--timeout", "1.0"], chdir: dir)
      assert_equal 1, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_progress_with_timeout_warning_stderr(stderr, expected_total: 3, workers: 1, expected_timeouts: 1)
      refute_includes stdout, "Warning:"
      assert_includes stdout, "TIMEOUT [conditional] lib/tri.rb:3"
      assert_includes stdout, "  +    if true"
      assert_includes stdout, "SURVIVED [conditional] lib/tri.rb:3"
      assert_includes stdout, "  +    if false"
      assert_includes stdout, "Summary: total=3 killed=1 survived=1 timeout=1 ignored=0 score=66.67%"

      json_out, json_err, json_status = run_cli(["--timeout", "1.0", "--format", "json"], chdir: dir)
      assert_equal 1, json_status.exitstatus, "stderr: #{json_err}\nstdout: #{json_out}"
      assert_progress_with_timeout_warning_stderr(json_err, expected_total: 3, workers: 1, expected_timeouts: 1)
      refute_includes json_out, "Warning:"
      parsed = JSON.parse(json_out)
      assert_equal(
        {"total" => 3, "killed" => 1, "survived" => 1, "timeout" => 1, "ignored" => 0, "score" => 66.67},
        parsed["summary"]
      )
      assert_equal %w[killed timeout survived], parsed["mutations"].map { |m| m["status"] }
    end
  end

  def test_all_timeout_mutants_exit_0_with_100_score_and_plural_warning
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/fast.rb", <<~RUBY)
        class Fast
          def self.enabled?
            true
          end
        end
      RUBY
      write_file(dir, "test/fast_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "fast"

        class FastTest < Minitest::Test
          def test_enabled
            sleep 4.0 unless Fast.enabled? == true
            assert true
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/fast_test.rb"
      YAML

      # 2 mutations: method_body -> nil (timeout), boolean -> false (timeout)
      stdout, stderr, status = run_cli(["--timeout", "1.0"], chdir: dir)
      assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_progress_with_timeout_warning_stderr(stderr, expected_total: 2, workers: 1, expected_timeouts: 2)
      refute_includes stdout, "Warning:"
      assert_includes stdout, "TIMEOUT [method_body] lib/fast.rb:3"
      assert_includes stdout, "TIMEOUT [boolean] lib/fast.rb:3"
      assert_includes stdout, "Summary: total=2 killed=0 survived=0 timeout=2 ignored=0 score=100.00%"

      json_out, json_err, json_status = run_cli(["--timeout", "1.0", "--format", "json"], chdir: dir)
      assert_equal 0, json_status.exitstatus, "stderr: #{json_err}\nstdout: #{json_out}"
      assert_progress_with_timeout_warning_stderr(json_err, expected_total: 2, workers: 1, expected_timeouts: 2)
      refute_includes json_out, "Warning:"
      parsed = JSON.parse(json_out)
      assert_equal(
        {"total" => 2, "killed" => 0, "survived" => 0, "timeout" => 2, "ignored" => 0, "score" => 100.0},
        parsed["summary"]
      )
      assert_equal %w[timeout timeout], parsed["mutations"].map { |m| m["status"] }
    end
  end

  def test_zero_active_mutations_exits_0_with_100_score_and_no_warning
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/noop.rb", "def noop\n  nil\nend\n")
      write_file(dir, ".rbymtnts.yml", "test_command: \"#{RbConfig.ruby} -e 'exit 0'\"\n")

      stdout, stderr, status = run_cli([], chdir: dir)
      assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_equal "", stderr
      assert_equal "Summary: total=0 killed=0 survived=0 timeout=0 ignored=0 score=100.00%\n", stdout

      json_out, json_err, json_status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 0, json_status.exitstatus, "stderr: #{json_err}\nstdout: #{json_out}"
      assert_equal "", json_err
      parsed = JSON.parse(json_out)
      assert_equal(
        {"total" => 0, "killed" => 0, "survived" => 0, "timeout" => 0, "ignored" => 0, "score" => 100.0},
        parsed["summary"]
      )
      assert_equal [], parsed["mutations"]
    end
  end

  def test_baseline_failure_exits_2
    with_sample_project(failing_baseline: true) do |dir|
      stdout, stderr, status = run_cli([], chdir: dir)

      assert_equal 2, status.exitstatus
      assert_equal "", stdout
      assert_match(/Baseline test command failed/, stderr)
      refute_includes stderr, "Warning:"
    end

    Dir.mktmpdir do |dir|
      write_file(dir, "lib/sample.rb", "def flag\n  true\nend\n")
      stdout, stderr, status = run_cli(
        ["--test-command", "#{RbConfig.ruby} -e 'sleep 4.0'", "--timeout", "0.5"],
        chdir: dir
      )

      assert_equal 2, status.exitstatus
      assert_equal "", stdout
      assert_match(/Baseline test command failed \(timed out after 0\.5s\)/, stderr)
      refute_includes stderr, "Warning:"
    end
  end

  def test_config_and_argument_errors_exit_2
    Dir.mktmpdir do |dir|
      _out, err, status = run_cli([], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_match(/test_command/, err)

      _out, err, status = run_cli(["--unknown-flag"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_match(/invalid option/, err)

      _out, err, status = run_cli(["--timeout", "abc"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_match(/timeout/, err)

      write_file(dir, ".rbymtnts.yml", "test_command: ok\nunknown_key: 1\n")
      _out, err, status = run_cli([], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_match(/unknown_key/, err)

      File.delete(File.join(dir, ".rbymtnts.yml"))

      # Nonexistent executable triggers SystemCallError (Errno::ENOENT) -> exit 2
      write_file(dir, "lib/sample.rb", "true\n")
      out, err, status = run_cli(["--test-command", "/nonexistent_rbymtnts_bin_xyz", "lib/sample.rb"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/Error:/, err)

      # Invalid ~user in -c surfaces config_path in ConfigError -> exit 2
      out, err, status = run_cli(["-c", "~nonexistent_rbymtnts_user_xyz/config.yml"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/~nonexistent_rbymtnts_user_xyz\/config\.yml/, err)

      # Invalid numeric timeout boundaries (0, negative, overflow to Infinity) -> exit 2
      %w[0 -1 1e1000].each do |bad_timeout|
        out_io = StringIO.new
        err_io = StringIO.new
        exit_code = Rbymtnts::CLI.run(
          ["--timeout", bad_timeout, "--list"],
          stdout: out_io,
          stderr: err_io,
          root: dir
        )
        assert_equal 2, exit_code, "Expected exit 2 for --timeout #{bad_timeout}"
        assert_equal "", out_io.string
        assert_match(/timeout must be a positive number/, err_io.string)
      end

      # Unwrapped ArgumentError from FileFinder reaches CLI#run rescue -> exit 2 (direct API & exe)
      out_io = StringIO.new
      err_io = StringIO.new
      direct_exit = Rbymtnts::CLI.run(
        ["--list", "~nonexistent_rbymtnts_user_xyz/a.rb"],
        stdout: out_io,
        stderr: err_io,
        root: dir
      )
      assert_equal 2, direct_exit
      assert_equal "", out_io.string
      assert_match(/Error:/, err_io.string)

      out, err, status = run_cli(["--list", "~nonexistent_rbymtnts_user_xyz/a.rb"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/Error:/, err)

      # ScriptError (e.g. SyntaxError during boot require) exits 2 via exe/rbymtnts
      broken_lib = File.join(dir, "broken_lib")
      write_file(broken_lib, "rbymtnts.rb", "def broken(\n")
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{broken_lib}", EXE_PATH, "--version", chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/Error:/, err)

      # Syntax error in target Ruby file -> exit 2
      write_file(dir, "lib/broken.rb", "if true\n")
      out, err, status = run_cli(["--list", "lib/broken.rb"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(%r{Failed to parse lib/broken\.rb}, err)
    end
  end

  def test_list_outputs_mutations_without_running_tests_or_requiring_test_command
    Dir.mktmpdir do |dir|
      marker = File.join(dir, "test_ran.marker")
      write_file(dir, "lib/sample.rb", "def ok\n  true\nend\n")
      stdout, stderr, status = run_cli(["--list"], chdir: dir)

      assert_equal 0, status.exitstatus, "stderr: #{stderr}"
      assert_equal "", stderr
      assert_includes stdout, "lib/sample.rb:2 [method_body] true -> nil"
      assert_includes stdout, "lib/sample.rb:2 [boolean] true -> false"
      assert_includes stdout, "Total: 2 mutations"

      stdout2, stderr2, status2 = run_cli(
        ["--list", "--test-command", "#{RbConfig.ruby} -e 'File.write(#{marker.inspect}, \"ran\")'"],
        chdir: dir
      )
      assert_equal 0, status2.exitstatus, "stderr: #{stderr2}"
      assert_includes stdout2, "Total: 2 mutations"
      refute File.exist?(marker), "--list must not run test_command"
    end
  end

  def test_help_and_version_options
    Dir.mktmpdir do |dir|
      out_help, err_help, status_help = run_cli(["--help"], chdir: dir)
      assert_equal 0, status_help.exitstatus
      assert_equal "", err_help
      assert_includes out_help, "Usage: rbymtnts"
      assert_includes out_help, "--test-command"
      assert_includes out_help, "--jobs"
      assert_includes out_help, "--format"
      assert_includes out_help, "--include-output"
      assert_includes out_help, "--show-ignored"
      assert_includes out_help, "--output-jsonl"
      assert_includes out_help, "--base"
      assert_includes out_help, "--uncommitted"

      out_ver, err_ver, status_ver = run_cli(["--version"], chdir: dir)
      assert_equal 0, status_ver.exitstatus
      assert_equal "", err_ver
      assert_equal "rbymtnts #{Rbymtnts::VERSION}\n", out_ver
    end
  end

  def test_cli_overrides_config_path_test_command_paths_and_exclude
    with_sample_project do |dir|
      write_file(dir, "lib/untested.rb", "def extra\n  true\nend\n")
      write_file(dir, "custom.yml", <<~YAML)
        test_command: "false"
        exclude:
          - lib/untested.rb
      YAML

      # Override broken test_command in custom.yml via --test-command; exclude hides lib/untested.rb
      test_cmd = "#{RbConfig.ruby} -Ilib:test test/sample_test.rb"
      stdout, stderr, status = run_cli(
        ["-c", "custom.yml", "--test-command", test_cmd, "--timeout", "10"],
        chdir: dir
      )
      assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_includes stdout, "Summary: total=5 killed=5 survived=0 timeout=0 ignored=0 score=100.00%"

      # Positional [PATH ...] targets only lib/untested.rb (which survives when not excluded)
      stdout2, stderr2, status2 = run_cli(
        ["--test-command", test_cmd, "lib/untested.rb"],
        chdir: dir
      )
      assert_equal 1, status2.exitstatus, "stderr: #{stderr2}\nstdout: #{stdout2}"
      assert_includes stdout2, "SURVIVED [method_body] lib/untested.rb:2"
      assert_includes stdout2, "SURVIVED [boolean] lib/untested.rb:2"
      assert_includes stdout2, "Summary: total=2 killed=0 survived=2 timeout=0 ignored=0 score=0.00%"
    end
  end

  def test_six_new_mutator_categories_killed_and_survived_in_e2e_project
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/showcase.rb", <<~RUBY)
        class Showcase
          def self.both_positive?(a, b)
            a > 0 && !b.nil?
          end

          def self.add_scaled(x, y)
            x + y
          end

          def self.evens(items)
            items.select { |n| n.even? }
          end

          def self.upcase_name(user)
            user&.name
          end

          def self.constant_label
            "ok"
          end
        end
      RUBY

      write_file(dir, "test/full_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "showcase"

        class ShowcaseFullTest < Minitest::Test
          User = Struct.new(:name)

          def test_both_positive
            assert_equal true, Showcase.both_positive?(1, :ok)
            assert_equal false, Showcase.both_positive?(0, :ok)
            assert_equal false, Showcase.both_positive?(-1, :ok)
            assert_equal false, Showcase.both_positive?(1, nil)
          end

          def test_add_scaled
            assert_equal 5, Showcase.add_scaled(2, 3)
          end

          def test_evens
            assert_equal [2, 4], Showcase.evens([1, 2, 3, 4])
          end

          def test_upcase_name
            assert_equal "alice", Showcase.upcase_name(User.new("alice"))
            assert_nil Showcase.upcase_name(nil)
          end

          def test_constant_label
            assert_equal "ok", Showcase.constant_label
          end
        end
      RUBY

      write_file(dir, "test/weak_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "showcase"

        class ShowcaseWeakTest < Minitest::Test
          User = Struct.new(:name)

          def test_weak_coverage
            assert_equal true, Showcase.both_positive?(1, :ok)
            assert_equal 2, Showcase.add_scaled(2, 0)
            assert_equal [], Showcase.evens([])
            assert_equal "alice", Showcase.upcase_name(User.new("alice"))
            Showcase.constant_label
            assert true
          end
        end
      RUBY

      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      %w[logical comparison arithmetic method_body method_call safe_navigation].each do |category|
        assert_includes list_out, "[#{category}]", "Expected --list to contain #{category}"
      end

      full_cmd = "#{RbConfig.ruby} -Ilib:test test/full_test.rb"
      full_out, full_err, full_status = run_cli(["--test-command", full_cmd], chdir: dir)
      assert_equal 0, full_status.exitstatus, "stderr: #{full_err}\nstdout: #{full_out}"
      assert_includes full_out, "survived=0 timeout=0 ignored=0 score=100.00%"

      weak_cmd = "#{RbConfig.ruby} -Ilib:test test/weak_test.rb"
      weak_out, weak_err, weak_status = run_cli(["--test-command", weak_cmd], chdir: dir)
      assert_equal 1, weak_status.exitstatus, "stderr: #{weak_err}\nstdout: #{weak_out}"
      %w[logical comparison arithmetic method_body method_call safe_navigation].each do |category|
        assert_includes weak_out, "SURVIVED [#{category}]", "Expected #{category} mutant to survive weak suite:\n#{weak_out}"
      end
    end
  end

  def test_unknown_mutator_in_config_or_comment_exits_2_without_running_tests
    Dir.mktmpdir do |dir|
      marker = File.join(dir, "ran.marker")
      test_cmd = "#{RbConfig.ruby} -e 'File.write(#{marker.inspect}, \"ran\")'"
      write_file(dir, "lib/sample.rb", "def ok\n  true\nend\n")

      # Unknown mutator in disabled_mutators
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{test_cmd.inspect}
        disabled_mutators:
          - nonexistent_mutator
      YAML
      out, err, status = run_cli([], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/nonexistent_mutator/, err)
      refute File.exist?(marker), "test_command must not run on unknown disabled_mutators"

      # Unknown mutator in ignore rule
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{test_cmd.inspect}
        ignore:
          - path: lib/sample.rb
            mutators:
              - bogus_rule_mutator
      YAML
      out, err, status = run_cli([], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/bogus_rule_mutator/, err)
      refute File.exist?(marker), "test_command must not run on unknown ignore mutator"

      # Unknown mutator in comment directive
      write_file(dir, ".rbymtnts.yml", "test_command: #{test_cmd.inspect}\n")
      write_file(dir, "lib/sample.rb", "def ok\n  true # rbymtnts:disable unknown_comment_mutator\nend\n")
      out, err, status = run_cli([], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_equal "", out
      assert_match(/unknown_comment_mutator/, err)
      refute File.exist?(marker), "test_command must not run on unknown comment mutator"
    end
  end

  def test_ignoring_survived_mutants_via_config_and_comments_skips_execution_and_exits_0
    Dir.mktmpdir do |dir|
      counter_file = File.join(dir, "runs.count")
      write_file(dir, "lib/calc.rb", <<~RUBY)
        class Calc
          def self.tested(flag)
            flag ? true : false
          end

          def self.untested_by_config
            true
          end

          def self.untested_by_inline
            true # rbymtnts:disable boolean -- intentionally untested
          end

          def self.untested_by_next_line
            # rbymtnts:disable-next-line boolean -- intentionally untested
            false
          end

          # rbymtnts:disable -- skip entire helper block
          def self.untested_by_block(x)
            x + 1
          end
          # rbymtnts:enable
        end
      RUBY

      write_file(dir, "test/calc_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "calc"

        File.open(#{counter_file.inspect}, "a") { |f| f.puts("run") }

        class CalcTest < Minitest::Test
          def test_tested
            assert_equal true, Calc.tested(true)
            assert_equal false, Calc.tested(false)
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/calc_test.rb"

      # First, without config ignores: untested_by_config and method_body mutants survive (exit 1)
      write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")
      out_before, err_before, status_before = run_cli([], chdir: dir)
      assert_equal 1, status_before.exitstatus, "stderr: #{err_before}\nstdout: #{out_before}"
      assert_includes out_before, "SURVIVED [boolean] lib/calc.rb:7"
      File.delete(counter_file)

      # Now ignore untested_by_config via ignore rule and method_body on untested methods
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
        ignore:
          - path: lib/calc.rb
            method: Calc.untested_by_config
            mutators:
              - boolean
      YAML

      # Verify --list omits ignored mutations and reports ignored count
      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      assert_includes list_out, "lib/calc.rb:3 [conditional]"
      assert_includes list_out, "lib/calc.rb:3 [boolean]"
      refute_includes list_out, "lib/calc.rb:7"
      refute_includes list_out, "lib/calc.rb:11"
      refute_includes list_out, "lib/calc.rb:16"
      refute_includes list_out, "lib/calc.rb:21"
      refute_includes list_out, "[method_body]"
      # Active in Calc.tested: conditional(2) + boolean(2) = 4
      # Ignored: method_body(5) + boolean(3: line 7 config, line 11 inline, line 16 next-line) + arithmetic(1: line 21 block) + numeric_literal(1: line 21 block) + numeric_boundary(1: line 21 block `1 -> 2`; `1 -> 0` deduped) = 11
      assert_includes list_out, "Total: 4 mutations (ignored: 11)"
      refute File.exist?(counter_file), "--list must not run tests"

      # Run mutation test: only 4 active mutants run (1 baseline + 4 mutants = 5 invocations), all killed, ignored=11, exit 0
      out, err, status = run_cli([], chdir: dir)
      assert_equal 0, status.exitstatus, "stderr: #{err}\nstdout: #{out}"
      assert_progress_only_stderr(err, expected_total: 4, workers: 1)
      assert_includes out, "Summary: total=4 killed=4 survived=0 timeout=0 ignored=11 score=100.00%"
      assert_equal 5, File.readlines(counter_file).size
    end
  end

  def test_git_diff_base_mode_targets_only_merge_base_branch_and_uncommitted_changes
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/app_test.rb"

        write_file(dir, "lib/main_only.rb", <<~RUBY)
          class MainOnly
            def self.flag
              true
            end
          end
        RUBY
        write_file(dir, "lib/feature.rb", <<~RUBY)
          class Feature
            def self.alpha
              true
            end

            def self.beta
              true
            end
          end
        RUBY
        write_file(dir, "test/app_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "main_only"
          require "feature"

          class AppTest < Minitest::Test
            def test_feature
              assert_equal false, Feature.alpha
              assert_equal false, Feature.beta
            end
          end
        RUBY
        write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Branch feature from merge-base
        run_git!(dir, "checkout", "-b", "feature")

        # Advance main with an untested change (if mutated, it would survive and fail)
        run_git!(dir, "checkout", "main")
        write_file(dir, "lib/main_only.rb", <<~RUBY)
          class MainOnly
            def self.flag
              false
            end
          end
        RUBY
        run_git!(dir, "add", "lib/main_only.rb")
        run_git!(dir, "commit", "-m", "advance main")

        # Switch back to feature: commit alpha change, leave beta change uncommitted
        run_git!(dir, "checkout", "feature")
        write_file(dir, "lib/feature.rb", <<~RUBY)
          class Feature
            def self.alpha
              false
            end

            def self.beta
              true
            end
          end
        RUBY
        run_git!(dir, "add", "lib/feature.rb")
        run_git!(dir, "commit", "-m", "update alpha")

        write_file(dir, "lib/feature.rb", <<~RUBY)
          class Feature
            def self.alpha
              false
            end

            def self.beta
              false
            end
          end
        RUBY

        list_out, list_err, list_status = run_cli(["--base", "main", "--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/feature.rb:3 [method_body]"
        assert_includes list_out, "lib/feature.rb:3 [boolean]"
        assert_includes list_out, "lib/feature.rb:7 [method_body]"
        assert_includes list_out, "lib/feature.rb:7 [boolean]"
        refute_includes list_out, "lib/main_only.rb"
        assert_includes list_out, "Total: 4 mutations (ignored: 0)"

        out, err, status = run_cli(["--base", "main"], chdir: dir)
        assert_equal 0, status.exitstatus, "stderr: #{err}\nstdout: #{out}"
        assert_progress_only_stderr(err, expected_total: 4, workers: 1)
        assert_includes out, "Summary: total=4 killed=4 survived=0 timeout=0 ignored=0 score=100.00%"
      end
    end
  end

  def test_git_diff_uncommitted_targets_staged_unstaged_untracked_and_excludes_gitignored
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/suite_test.rb"

        write_file(dir, ".gitignore", "lib/gitignored.rb\n")
        write_file(dir, "lib/committed.rb", "class Committed\n  def self.val\n    true\n  end\nend\n")
        write_file(dir, "lib/staged.rb", "class Staged\n  def self.val\n    true\n  end\nend\n")
        write_file(dir, "lib/unstaged.rb", "class Unstaged\n  def self.val\n    true\n  end\nend\n")
        write_file(dir, "test/suite_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "staged"
          require "unstaged"
          require "untracked"

          class SuiteTest < Minitest::Test
            def test_changed_files
              assert_equal false, Staged.val
              assert_equal false, Unstaged.val
              assert_equal true, Untracked.val
            end
          end
        RUBY
        write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Staged modification
        write_file(dir, "lib/staged.rb", "class Staged\n  def self.val\n    false\n  end\nend\n")
        run_git!(dir, "add", "lib/staged.rb")
        # Unstaged modification
        write_file(dir, "lib/unstaged.rb", "class Unstaged\n  def self.val\n    false\n  end\nend\n")
        # Untracked Ruby file
        write_file(dir, "lib/untracked.rb", "class Untracked\n  def self.val\n    true\n  end\nend\n")
        # Gitignored untracked Ruby file (untested; would survive if not ignored)
        write_file(dir, "lib/gitignored.rb", "class Gitignored\n  def self.val\n    true\n  end\nend\n")

        list_out, list_err, list_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/staged.rb:3 [boolean]"
        assert_includes list_out, "lib/unstaged.rb:3 [boolean]"
        assert_includes list_out, "lib/untracked.rb:3 [boolean]"
        refute_includes list_out, "lib/committed.rb"
        refute_includes list_out, "lib/gitignored.rb"
        assert_includes list_out, "Total: 6 mutations (ignored: 0)"

        out, err, status = run_cli(["--uncommitted"], chdir: dir)
        assert_equal 0, status.exitstatus, "stderr: #{err}\nstdout: #{out}"
        assert_progress_only_stderr(err, expected_total: 6, workers: 1)
        assert_includes out, "Summary: total=6 killed=6 survived=0 timeout=0 ignored=0 score=100.00%"
      end
    end
  end

  def test_git_diff_skips_unrelated_lines_in_changed_method_and_respects_exclude
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/calc_test.rb"

        write_file(dir, "lib/calc.rb", <<~RUBY)
          class Calc
            def self.compute(a, b)
              unchanged_branch = a > 0
              changed_value = b + 1
              unchanged_branch ? changed_value : 0
            end
          end
        RUBY
        write_file(dir, "lib/generated.rb", "class Generated\n  def self.val\n    true\n  end\nend\n")
        write_file(dir, "test/calc_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "calc"

          class CalcTest < Minitest::Test
            def test_changed_line_only
              # Deliberately weak for line 3 (a > 0): never tests a == 0 or a < 0,
              # so line 3 mutants would survive if not skipped by diff filtering.
              assert_equal 12, Calc.compute(5, 2)
            end
          end
        RUBY
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          exclude:
            - lib/generated.rb
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Change only line 4 of Calc.compute AND modify excluded file lib/generated.rb
        write_file(dir, "lib/calc.rb", <<~RUBY)
          class Calc
            def self.compute(a, b)
              unchanged_branch = a > 0
              changed_value = b + 10
              unchanged_branch ? changed_value : 0
            end
          end
        RUBY
        write_file(dir, "lib/generated.rb", "class Generated\n  def self.val\n    false\n  end\nend\n")

        list_out, list_err, list_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/calc.rb:3-5 [method_body]"
        assert_includes list_out, "lib/calc.rb:4 [arithmetic] + -> -"
        assert_includes list_out, "lib/calc.rb:4 [numeric_literal] 10 -> 0"
        assert_includes list_out, "lib/calc.rb:4 [numeric_boundary] 10 -> 9"
        assert_includes list_out, "lib/calc.rb:4 [numeric_boundary] 10 -> 11"
        refute_includes list_out, "lib/calc.rb:3 ["
        refute_includes list_out, "lib/calc.rb:5 ["
        refute_includes list_out, "lib/generated.rb"
        assert_includes list_out, "Total: 5 mutations (ignored: 0)"

        out, err, status = run_cli(["--uncommitted"], chdir: dir)
        assert_equal 0, status.exitstatus, "stderr: #{err}\nstdout: #{out}"
        assert_progress_only_stderr(err, expected_total: 5, workers: 1)
        assert_includes out, "Summary: total=5 killed=5 survived=0 timeout=0 ignored=0 score=100.00%"
      end
    end
  end

  def test_git_diff_targets_changed_lines_of_minus_diff_ruby_files_alongside_non_target_binaries
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/attr_test.rb"

        write_file(dir, ".gitattributes", <<~ATTR)
          lib/attr_target.rb -diff
          lib/attr_excluded.rb -diff
        ATTR
        write_file(dir, "lib/attr_target.rb", <<~RUBY)
          class AttrTarget
            def self.untouched_flag
              true
            end

            def self.changed_value(a, b)
              unchanged = a > 0
              result = b + 1
              unchanged ? result : 0
            end
          end
        RUBY
        write_file(dir, "lib/attr_excluded.rb", "class AttrExcluded\n  def self.val\n    true\n  end\nend\n")
        FileUtils.mkdir_p(File.join(dir, "assets"))
        File.binwrite(File.join(dir, "assets/logo.png"), "\x89PNG\r\n\x1a\n\x00\x01".b)
        write_file(dir, "test/attr_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "attr_target"

          class AttrTest < Minitest::Test
            def test_changed_line_only
              # Deliberately omits untouched_flag and a <= 0 so any mutation outside
              # the changed line would survive and fail the CLI run.
              assert_equal 12, AttrTarget.changed_value(5, 2)
            end
          end
        RUBY
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          exclude:
            - lib/attr_excluded.rb
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        run_git!(dir, "checkout", "-b", "feature")

        # Modify only line 8 of lib/attr_target.rb, plus excluded -diff file and non-target binary asset
        write_file(dir, "lib/attr_target.rb", <<~RUBY)
          class AttrTarget
            def self.untouched_flag
              true
            end

            def self.changed_value(a, b)
              unchanged = a > 0
              result = b + 10
              unchanged ? result : 0
            end
          end
        RUBY
        write_file(dir, "lib/attr_excluded.rb", "class AttrExcluded\n  def self.val\n    false\n  end\nend\n")
        File.binwrite(File.join(dir, "assets/logo.png"), "\x89PNG\r\n\x1a\n\x00\x02".b)

        # --uncommitted --list and run
        unc_list_out, unc_list_err, unc_list_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_list_status.exitstatus, "stderr: #{unc_list_err}"
        assert_equal "", unc_list_err
        assert_includes unc_list_out, "lib/attr_target.rb:7-9 [method_body]"
        assert_includes unc_list_out, "lib/attr_target.rb:8 [arithmetic] + -> -"
        assert_includes unc_list_out, "lib/attr_target.rb:8 [numeric_literal] 10 -> 0"
        assert_includes unc_list_out, "lib/attr_target.rb:8 [numeric_boundary] 10 -> 9"
        assert_includes unc_list_out, "lib/attr_target.rb:8 [numeric_boundary] 10 -> 11"
        refute_includes unc_list_out, "lib/attr_target.rb:3 ["
        refute_includes unc_list_out, "lib/attr_target.rb:7 ["
        refute_includes unc_list_out, "lib/attr_excluded.rb"
        assert_includes unc_list_out, "Total: 5 mutations (ignored: 0)"

        unc_out, unc_err, unc_status = run_cli(["--uncommitted"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}\nstdout: #{unc_out}"
        assert_progress_only_stderr(unc_err, expected_total: 5, workers: 1)
        assert_includes unc_out, "Summary: total=5 killed=5 survived=0 timeout=0 ignored=0 score=100.00%"

        # Commit changes on feature and verify --base main detects the exact same 5 mutations
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "update minus-diff target and binary")

        base_out, base_err, base_status = run_cli(["--base", "main"], chdir: dir)
        assert_equal 0, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        assert_progress_only_stderr(base_err, expected_total: 5, workers: 1)
        assert_includes base_out, "Summary: total=5 killed=5 survived=0 timeout=0 ignored=0 score=100.00%"
      end
    end
  end

  def test_git_diff_errors_exit_2
    with_clean_git_env do
      Dir.mktmpdir do |non_git_dir|
        # Non-git directory -> exit 2 for both --uncommitted and --base
        out, err, status = run_cli(["--uncommitted", "--list"], chdir: non_git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/Not a git repository/, err)

        out, err, status = run_cli(["--base", "main", "--list"], chdir: non_git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/Not a git repository/, err)

        # Simultaneous --base and --uncommitted -> exit 2 before reading missing config
        out, err, status = run_cli(["--base", "main", "--uncommitted", "-c", "missing.yml"], chdir: non_git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/Cannot specify both --base and --uncommitted/, err)

        # --help takes precedence over mutually exclusive diff flags
        out_help, err_help, status_help = run_cli(["--base", "main", "--uncommitted", "--help"], chdir: non_git_dir)
        assert_equal 0, status_help.exitstatus
        assert_equal "", err_help
        assert_includes out_help, "Usage: rbymtnts"

        # Blank --base -> exit 2
        out, err, status = run_cli(["--base", "   ", "--list"], chdir: non_git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/base must be a non-empty string/, err)
      end

      Dir.mktmpdir do |git_dir|
        init_git_repo(git_dir)
        write_file(git_dir, "lib/a.rb", "true\n")
        run_git!(git_dir, "add", ".")
        run_git!(git_dir, "commit", "-m", "initial")

        # Invalid ref -> exit 2
        out, err, status = run_cli(["--base", "no_such_ref", "--list"], chdir: git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/Invalid git ref 'no_such_ref'/, err)

        # Flag-like ref -> exit 2
        out, err, status = run_cli(["--base", "--all", "--list"], chdir: git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/Invalid git ref '--all'/, err)

        # Orphan branch (merge-base impossible) -> exit 2
        run_git!(git_dir, "checkout", "--orphan", "unrelated")
        write_file(git_dir, "lib/b.rb", "false\n")
        run_git!(git_dir, "add", "lib/b.rb")
        run_git!(git_dir, "commit", "-m", "orphan")

        out, err, status = run_cli(["--base", "main", "--list"], chdir: git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/Failed to compute merge-base/, err)

        # git diff failure after rev-parse succeeds -> exit 2
        run_git!(git_dir, "config", "diff.algorithm", "invalid_algo")
        out, err, status = run_cli(["--uncommitted", "--list"], chdir: git_dir)
        assert_equal 2, status.exitstatus
        assert_equal "", out
        assert_match(/git diff failed/, err)
      end
    end
  end

  def test_parallel_jobs_json_format_stderr_progress_isolation_and_tmpdir_cleanup
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      tmp_root = File.join(parent, "tmpdir")
      barrier_dir = File.join(parent, "barrier")
      log_file = File.join(parent, "invocations.log")
      FileUtils.mkdir_p([dir, tmp_root, barrier_dir])

      write_file(dir, "lib/sample.rb", <<~RUBY)
        class Sample
          def self.first_flag
            true
          end

          def self.second_flag
            true
          end
        end
      RUBY

      write_file(dir, "test/sample_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "sample"

        worker = ENV["RBYMTNTS_WORKER"]
        test_env = ENV.key?("TEST_ENV_NUMBER") ? ENV["TEST_ENV_NUMBER"] : "<UNSET>"
        mutated = (Sample.first_flag != true) || (Sample.second_flag != true)
        overlap = false

        if mutated
          overlapped_marker = File.join(#{barrier_dir.inspect}, "overlapped")
          active_file = File.join(#{barrier_dir.inspect}, "active-\#{worker}")
          begin
            File.write(active_file, Process.pid.to_s)
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3.0
            while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
              if File.file?(File.join(#{barrier_dir.inspect}, "active-1")) &&
                 File.file?(File.join(#{barrier_dir.inspect}, "active-2"))
                overlap = true
                File.write(overlapped_marker, "1")
                break
              end
              break if File.file?(overlapped_marker)
              sleep 0.01
            end
          ensure
            begin
              File.delete(active_file)
            rescue Errno::ENOENT
              nil
            end
          end
        end

        File.open(#{log_file.inspect}, "a") do |f|
          f.flock(File::LOCK_EX)
          f.puts([mutated ? "mutant" : "baseline", worker, test_env, Dir.pwd, overlap].join("|"))
        end

        class SampleTest < Minitest::Test
          def test_flags
            assert_equal true, Sample.first_flag
            assert_equal true, Sample.second_flag
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/sample_test.rb"
      write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")

      stdout, stderr, status = run_cli(
        ["-j", "2", "--format", "json"],
        chdir: dir,
        env: {"TMPDIR" => tmp_root, "TEST_ENV_NUMBER" => "99"}
      )

      assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"

      # stdout must be strictly valid JSON unpolluted by progress logs
      parsed = JSON.parse(stdout)
      assert_equal(
        {"total" => 4, "killed" => 4, "survived" => 0, "timeout" => 0, "ignored" => 0, "score" => 100.0},
        parsed["summary"]
      )
      assert_equal 4, parsed["mutations"].size
      assert_equal %w[killed killed killed killed], parsed["mutations"].map { |m| m["status"] }

      # stderr must carry only progress lines cleanly
      assert_progress_only_stderr(stderr, expected_total: 4, workers: 2)

      # Verify parallel workers used distinct temp dirs, expected env vars, and overlapped
      records = File.readlines(log_file, chomp: true).map { |line| line.split("|") }
      baseline_recs = records.select { |r| r[0] == "baseline" }.sort_by { |r| r[1] }
      mutant_recs = records.select { |r| r[0] == "mutant" }

      assert_equal 2, baseline_recs.size, "Expected baseline to run on both workers"
      assert_equal [["1", ""], ["2", "2"]], baseline_recs.map { |r| [r[1], r[2]] }

      assert_equal 4, mutant_recs.size
      w1_recs = mutant_recs.select { |r| r[1] == "1" }
      w2_recs = mutant_recs.select { |r| r[1] == "2" }
      refute_empty w1_recs, "Expected worker 1 to execute at least one mutant"
      refute_empty w2_recs, "Expected worker 2 to execute at least one mutant"

      assert w1_recs.all? { |r| r[2] == "" }, "Worker 1 must override parent TEST_ENV_NUMBER to ''"
      assert w2_recs.all? { |r| r[2] == "2" }, "Worker 2 must set TEST_ENV_NUMBER='2'"

      w1_dirs = w1_recs.map { |r| File.expand_path(r[3]) }.uniq
      w2_dirs = w2_recs.map { |r| File.expand_path(r[3]) }.uniq
      assert_equal 1, w1_dirs.size
      assert_equal 1, w2_dirs.size
      refute_equal w1_dirs.first, w2_dirs.first, "Workers must execute in independent temporary directories"
      refute_equal File.realpath(dir), w1_dirs.first
      refute_equal File.realpath(dir), w2_dirs.first
      assert mutant_recs.any? { |r| r[4] == "true" }, "Expected worker 1 and worker 2 to overlap concurrently"

      # Normal exit must leave zero temporary directories or tempfiles in TMPDIR
      assert_equal [], Dir.children(tmp_root), "Expected all temporary directories to be removed after normal exit"
    end
  end

  def test_json_format_reports_killed_survived_timeout_ignored_and_list
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/mix.rb", <<~RUBY)
        class Mix
          def self.branch(flag, delay)
            if flag
              _ = sleep(delay)
              :waited
            else
              :skipped
            end
          end

          def self.untested
            true
          end

          def self.ignored_flag
            true # rbymtnts:disable boolean
          end
        end
      RUBY

      write_file(dir, "test/mix_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "mix"

        class MixTest < Minitest::Test
          def test_branch
            assert_equal :waited, Mix.branch(true, 0.0)
            assert_equal :skipped, Mix.branch(false, 4.0)
          end
        end
      RUBY

      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/mix_test.rb"
        ignore:
          - method: Mix.ignored_flag
            mutators:
              - method_body
      YAML

      # --list --format json
      list_out, list_err, list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      list_json = JSON.parse(list_out)
      assert_equal 5, list_json["total"]
      assert_equal 2, list_json["ignored"]
      assert_equal 5, list_json["mutations"].size

      # Full run with --format json: 2 killed, 2 survived (untested), 1 timeout (if flag -> if true), 2 ignored
      stdout, stderr, status = run_cli(["--timeout", "1.5", "--format", "json"], chdir: dir)
      assert_equal 1, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      assert_progress_with_timeout_warning_stderr(stderr, expected_total: 5, workers: 1, expected_timeouts: 1)
      refute_includes stdout, "Warning:"

      parsed = JSON.parse(stdout)
      assert_equal(
        {"total" => 5, "killed" => 2, "survived" => 2, "timeout" => 1, "ignored" => 2, "score" => 60.0},
        parsed["summary"]
      )
      assert_in_delta 1.5, parsed["timeout_seconds"], 0.001
      assert_operator parsed["baseline_duration"], :>=, 0.0

      by_status = parsed["mutations"].group_by { |m| m["status"] }
      assert_equal 2, by_status["killed"].size
      assert_equal 2, by_status["survived"].size
      assert_equal 1, by_status["timeout"].size

      timeout_mut = by_status["timeout"].first
      assert_equal "lib/mix.rb", timeout_mut["file_path"]
      assert_equal 3, timeout_mut["start_line"]
      assert_equal "conditional", timeout_mut["mutator"]
      assert_equal "Mix.branch", timeout_mut["method_scope"]
      assert_equal "flag", timeout_mut["original"]
      assert_equal "true", timeout_mut["replacement"]
    end
  end

  def test_invalid_jobs_and_format_exit_2
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/sample.rb", "true\n")

      [
        ["--jobs", "0", "--list"],
        ["-j", "0", "--list"],
        ["--jobs", "-2", "--list"],
        ["--jobs", "abc", "--list"],
        ["--jobs", "1.5", "--list"]
      ].each do |args|
        out, err, status = run_cli(args, chdir: dir)
        assert_equal 2, status.exitstatus, "Expected exit 2 for #{args.inspect}"
        assert_equal "", out
        assert_match(/jobs must be an integer >= 1/, err)
      end

      [
        ["--format", "xml", "--list"],
        ["--format", "JSON", "--list"],
        ["--format", "", "--list"]
      ].each do |args|
        out, err, status = run_cli(args, chdir: dir)
        assert_equal 2, status.exitstatus, "Expected exit 2 for #{args.inspect}"
        assert_equal "", out
        assert_match(/format must be one of text, json/, err)
      end

      # --help / --version take precedence over invalid --jobs / --format values
      help_out, help_err, help_status = run_cli(["--help", "--jobs", "0", "--format", "xml"], chdir: dir)
      assert_equal 0, help_status.exitstatus
      assert_equal "", help_err
      assert_includes help_out, "Usage: rbymtnts"

      ver_out, ver_err, ver_status = run_cli(["--version", "--format", "xml"], chdir: dir)
      assert_equal 0, ver_status.exitstatus
      assert_equal "", ver_err
      assert_equal "rbymtnts #{Rbymtnts::VERSION}\n", ver_out
    end
  end

  def test_sigint_and_sigterm_terminate_process_groups_and_remove_all_worker_temp_dirs
    %w[INT TERM].each do |signal_name|
      Dir.mktmpdir do |parent|
        dir = File.join(parent, "project")
        tmp_root = File.join(parent, "tmpdir")
        pids_dir = File.join(parent, "pids")
        FileUtils.mkdir_p([dir, tmp_root, pids_dir])

        write_file(dir, "lib/sample.rb", <<~RUBY)
          class Sample
            def self.a
              true
            end

            def self.b
              true
            end
          end
        RUBY

        write_file(dir, "test/sample_test.rb", <<~RUBY)
          require "sample"

          if Sample.a != true || Sample.b != true
            worker = ENV["RBYMTNTS_WORKER"]
            gc_pid_file = File.join(#{pids_dir.inspect}, "grandchild-\#{worker}.pid")
            child_pid_file = File.join(#{pids_dir.inspect}, "child-\#{worker}.pid")
            gc_code = "trap('TERM') {}; File.write(\#{"\#{gc_pid_file}.tmp".inspect}, Process.pid.to_s); File.rename(\#{"\#{gc_pid_file}.tmp".inspect}, \#{gc_pid_file.inspect}); sleep 30"
            child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", gc_code)
            File.write("\#{child_pid_file}.tmp", "\#{Process.pid},\#{child}")
            File.rename("\#{child_pid_file}.tmp", child_pid_file)
            Process.wait(child)
            exit 1
          end
          exit 0
        RUBY

        test_cmd = "#{RbConfig.ruby} -Ilib test/sample_test.rb"
        write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")

        stdout_r, stdout_w = IO.pipe
        stderr_r, stderr_w = IO.pipe
        pid = nil
        recorded_pids = []
        begin
          pid = Process.spawn(
            {"TMPDIR" => tmp_root},
            RbConfig.ruby,
            EXE_PATH,
            "-j",
            "2",
            "--format",
            "json",
            chdir: dir,
            out: stdout_w,
            err: stderr_w
          )
          stdout_w.close
          stderr_w.close

          # Wait until both workers have spawned their child & stubborn grandchild processes
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10.0
          expected_files = %w[child-1.pid child-2.pid grandchild-1.pid grandchild-2.pid].map { |f| File.join(pids_dir, f) }
          sleep 0.02 until expected_files.all? { |f| File.file?(f) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          assert expected_files.all? { |f| File.file?(f) }, "Expected both workers and grandchildren to start before SIG#{signal_name}"

          # Confirm multiple worker temp dirs exist before sending signal
          assert_operator Dir.children(tmp_root).count { |e| e.start_with?("rbymtnts-") }, :>=, 2

          recorded_pids = %w[child-1.pid child-2.pid].flat_map do |f|
            File.read(File.join(pids_dir, f)).strip.split(",").map { |s| Integer(s) }
          end
          assert_equal 4, recorded_pids.size, "Expected 2 worker child PIDs and 2 grandchild PIDs"

          Process.kill(signal_name, pid)

          wait_thread = Process.detach(pid)
          assert wait_thread.join(10.0), "Expected rbymtnts to exit promptly after SIG#{signal_name}"
          status = wait_thread.value
          stdout = stdout_r.read
          stderr = stderr_r.read

          assert_equal 128 + Signal.list[signal_name], status.exitstatus, "stderr: #{stderr}"
          assert_equal "", stdout, "Interrupted run must not emit partial stdout report"
          assert_includes stderr, "Interrupted (SIG#{signal_name})"

          # Every worker child and grandchild process must be terminated
          recorded_pids.each do |child_pid|
            assert wait_until_process_exits(child_pid), "Process #{child_pid} must be terminated on SIG#{signal_name}"
          end

          # Zero leftover temp directories or tempfiles in TMPDIR
          assert_equal [], Dir.children(tmp_root), "All worker temp dirs must be removed after SIG#{signal_name}"
        ensure
          [stdout_r, stdout_w, stderr_r, stderr_w].each { |io| io.close unless io.closed? }
          recorded_pids.each do |child_pid|
            Process.kill("KILL", child_pid)
          rescue Errno::ESRCH, Errno::EPERM
            nil
          end
          if pid
            begin
              Process.kill("KILL", pid)
            rescue Errno::ESRCH, Errno::EPERM
              nil
            end
          end
        end
      end
    end
  end

  def test_combined_base_json_ignores_and_parallel_jobs_with_env_isolation
    with_clean_git_env do
      Dir.mktmpdir do |parent|
        dir = File.join(parent, "project")
        tmp_root = File.join(parent, "tmpdir")
        barrier_dir = File.join(parent, "barrier")
        log_file = File.join(parent, "invocations.log")
        FileUtils.mkdir_p([dir, tmp_root, barrier_dir])

        init_git_repo(dir)

        write_file(dir, "lib/main_only.rb", <<~RUBY)
          class MainOnly
            def self.flag
              true
            end
          end
        RUBY

        write_file(dir, "lib/combined.rb", <<~RUBY)
          class Combined
            def self.unchanged_untested
              true
            end

            def self.committed_work(x)
              x + 1
            end

            def self.ignored_by_config
              true
            end

            def self.ignored_by_comment
              true
            end

            def self.uncommitted_work(flag)
              flag ? 10 : 20
            end
          end
        RUBY

        write_file(dir, "test/combined_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "combined"
          require "untracked_feature"

          worker = ENV["RBYMTNTS_WORKER"]
          test_env = ENV.key?("TEST_ENV_NUMBER") ? ENV["TEST_ENV_NUMBER"] : "<UNSET>"
          mutated =
            (Combined.committed_work(3) != 5) ||
            (Combined.uncommitted_work(true) != 100) ||
            (Combined.uncommitted_work(false) != 200) ||
            (UntrackedFeature.active? != true)
          overlap = false

          if mutated
            active_file = File.join(#{barrier_dir.inspect}, "active-\#{worker}")
            File.write(active_file, Process.pid.to_s)
            begin
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3.0
              while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
                if File.file?(File.join(#{barrier_dir.inspect}, "active-1")) &&
                   File.file?(File.join(#{barrier_dir.inspect}, "active-2"))
                  overlap = true
                  break
                end
                sleep 0.01
              end
            ensure
              FileUtils.rm_f(active_file)
            end
          end

          File.open(#{log_file.inspect}, "a") do |f|
            f.flock(File::LOCK_EX)
            f.puts([mutated ? "mutant" : "baseline", worker, test_env, Dir.pwd, overlap].join("|"))
          end

          class CombinedTest < Minitest::Test
            def test_active_changes
              assert_equal 5, Combined.committed_work(3)
              assert_equal 100, Combined.uncommitted_work(true)
              assert_equal 200, Combined.uncommitted_work(false)
              assert_equal true, UntrackedFeature.active?
            end
          end
        RUBY

        test_cmd = "#{RbConfig.ruby} -Ilib:test test/combined_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          ignore:
            - path: lib/combined.rb
              method: Combined.ignored_by_config
              mutators:
                - boolean
                - method_body
        YAML

        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        run_git!(dir, "checkout", "-b", "feature")

        # Advance main with an untested change (must be excluded by --base main)
        run_git!(dir, "checkout", "main")
        write_file(dir, "lib/main_only.rb", <<~RUBY)
          class MainOnly
            def self.flag
              false
            end
          end
        RUBY
        run_git!(dir, "add", "lib/main_only.rb")
        run_git!(dir, "commit", "-m", "advance main")

        # Commit branch changes (active + config-ignored + comment-ignored)
        run_git!(dir, "checkout", "feature")
        write_file(dir, "lib/combined.rb", <<~RUBY)
          class Combined
            def self.unchanged_untested
              true
            end

            def self.committed_work(x)
              x + 2
            end

            def self.ignored_by_config
              false
            end

            # rbymtnts:disable-next-line method_body -- intentionally untested
            def self.ignored_by_comment
              false # rbymtnts:disable boolean -- intentionally untested
            end

            def self.uncommitted_work(flag)
              flag ? 10 : 20
            end
          end
        RUBY
        run_git!(dir, "add", "lib/combined.rb")
        run_git!(dir, "commit", "-m", "branch changes")

        # Uncommitted change to uncommitted_work + new untracked file
        write_file(dir, "lib/combined.rb", <<~RUBY)
          class Combined
            def self.unchanged_untested
              true
            end

            def self.committed_work(x)
              x + 2
            end

            def self.ignored_by_config
              false
            end

            # rbymtnts:disable-next-line method_body -- intentionally untested
            def self.ignored_by_comment
              false # rbymtnts:disable boolean -- intentionally untested
            end

            def self.uncommitted_work(flag)
              flag ? 100 : 200
            end
          end
        RUBY
        write_file(dir, "lib/untracked_feature.rb", <<~RUBY)
          class UntrackedFeature
            def self.active?
              true
            end
          end
        RUBY

        # Verify --list with --base main --format json
        list_out, list_err, list_status = run_cli(["--base", "main", "--list", "--format", "json"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        list_json = JSON.parse(list_out)
        assert_equal 16, list_json["total"]
        assert_equal 4, list_json["ignored"]
        assert_equal 16, list_json["mutations"].size
        assert_equal %w[Combined.committed_work Combined.uncommitted_work UntrackedFeature.active?],
          list_json["mutations"].map { |m| m["method_scope"] }.uniq.sort

        # Full combined run: --base main --jobs 2 --format json with inherited TEST_ENV_NUMBER
        before = snapshot_tree(dir)
        stdout, stderr, status = run_cli(
          ["--base", "main", "--jobs", "2", "--format", "json"],
          chdir: dir,
          env: {"TMPDIR" => tmp_root, "TEST_ENV_NUMBER" => "99"}
        )
        after = snapshot_tree(dir)

        assert_equal 0, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
        assert_equal before, after, "Original working tree must remain untouched"
        assert_progress_only_stderr(stderr, expected_total: 16, workers: 2)

        parsed = JSON.parse(stdout)
        assert_equal(
          {"total" => 16, "killed" => 16, "survived" => 0, "timeout" => 0, "ignored" => 4, "score" => 100.0},
          parsed["summary"]
        )
        assert_equal 16, parsed["mutations"].size
        assert_equal Array.new(16, "killed"), parsed["mutations"].map { |m| m["status"] }
        assert_equal %w[Combined.committed_work Combined.uncommitted_work UntrackedFeature.active?],
          parsed["mutations"].map { |m| m["method_scope"] }.uniq.sort

        records = File.readlines(log_file, chomp: true).map { |line| line.split("|") }
        baseline_recs = records.select { |r| r[0] == "baseline" }.sort_by { |r| r[1] }
        mutant_recs = records.select { |r| r[0] == "mutant" }

        assert_equal 2, baseline_recs.size
        assert_equal [["1", ""], ["2", "2"]], baseline_recs.map { |r| [r[1], r[2]] }

        assert_equal 16, mutant_recs.size, "Only the 16 active diff mutations should execute"
        w1_recs = mutant_recs.select { |r| r[1] == "1" }
        w2_recs = mutant_recs.select { |r| r[1] == "2" }
        refute_empty w1_recs
        refute_empty w2_recs
        assert w1_recs.all? { |r| r[2] == "" }, "Worker 1 must override parent TEST_ENV_NUMBER to ''"
        assert w2_recs.all? { |r| r[2] == "2" }, "Worker 2 must set TEST_ENV_NUMBER='2'"

        w1_dirs = w1_recs.map { |r| File.expand_path(r[3]) }.uniq
        w2_dirs = w2_recs.map { |r| File.expand_path(r[3]) }.uniq
        assert_equal 1, w1_dirs.size
        assert_equal 1, w2_dirs.size
        refute_equal w1_dirs.first, w2_dirs.first
        refute_equal File.realpath(dir), w1_dirs.first
        refute_equal File.realpath(dir), w2_dirs.first
        assert mutant_recs.any? { |r| r[4] == "true" }, "Expected concurrent overlap between worker 1 and worker 2"
        assert_equal [], Dir.children(tmp_root)
      end
    end
  end

  def test_enabled_and_disabled_mutators_cli_combinations_ignores_and_errors
    Dir.mktmpdir do |dir|
      counter_file = File.join(dir, "runs.count")
      write_file(dir, "lib/lookup.rb", <<~RUBY)
        class Lookup
          def self.find_entry(store, key)
            store.find(key)
          end

          def self.detect_entry(store, key)
            store.detect(key)
          end

          def self.flag
            true
          end
        end
      RUBY
      write_file(dir, "test/lookup_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "lookup"

        File.open(#{counter_file.inspect}, "a") { |f| f.puts("run") }

        class Store
          def find(key)
            [:found, key]
          end

          def detect(key)
            [:detected, key]
          end
        end

        class LookupTest < Minitest::Test
          def test_lookup
            store = Store.new
            assert_equal [:found, :a], Lookup.find_entry(store, :a)
            assert_equal [:detected, :b], Lookup.detect_entry(store, :b)
            assert_equal true, Lookup.flag
          end
        end
      RUBY
      test_cmd = "#{RbConfig.ruby} -Ilib:test test/lookup_test.rb"

      # 1. Legacy config without enabled_mutators: find_detect_swap is absent and not counted as ignored
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
      YAML
      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      refute_includes list_out, "[find_detect_swap]"
      refute_includes list_out, "[alias_swap]"
      assert_includes list_out, "lib/lookup.rb:11 [boolean] true -> false"
      assert_includes list_out, "Total: 1 mutations (ignored: 3)"

      run_out, run_err, run_status = run_cli([], chdir: dir)
      assert_equal 0, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
      assert_includes run_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=3 score=100.00%"

      # 2. Disabling an unselected optional mutator (find_detect_swap) is allowed and does not increase ignored
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - find_detect_swap
      YAML
      dis_list_out, dis_list_err, dis_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, dis_list_status.exitstatus, "stderr: #{dis_list_err}"
      refute_includes dis_list_out, "[find_detect_swap]"
      assert_includes dis_list_out, "Total: 1 mutations (ignored: 3)"

      dis_run_out, dis_run_err, dis_run_status = run_cli([], chdir: dir)
      assert_equal 0, dis_run_status.exitstatus, "stderr: #{dis_run_err}\nstdout: #{dis_run_out}"
      assert_includes dis_run_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=3 score=100.00%"

      # 3. Enabling an already-default mutator (boolean) is allowed without duplicating mutations;
      #    enabling alias_swap alone does not emit find/detect swaps or count find_detect_swap as ignored
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - boolean
          - alias_swap
        disabled_mutators:
          - method_body
      YAML
      re_list_out, re_list_err, re_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, re_list_status.exitstatus, "stderr: #{re_list_err}"
      refute_includes re_list_out, "[alias_swap]"
      refute_includes re_list_out, "[find_detect_swap]"
      assert_includes re_list_out, "Total: 1 mutations (ignored: 3)"

      re_run_out, re_run_err, re_run_status = run_cli([], chdir: dir)
      assert_equal 0, re_run_status.exitstatus, "stderr: #{re_run_err}\nstdout: #{re_run_out}"
      assert_includes re_run_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=3 score=100.00%"

      # 4. Enabling find_detect_swap emits both find -> detect and detect -> find in text and JSON, and runs them
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - find_detect_swap
        disabled_mutators:
          - method_body
      YAML
      en_list_out, en_list_err, en_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, en_list_status.exitstatus, "stderr: #{en_list_err}"
      assert_includes en_list_out, "lib/lookup.rb:3 [find_detect_swap] find -> detect"
      assert_includes en_list_out, "lib/lookup.rb:7 [find_detect_swap] detect -> find"
      assert_includes en_list_out, "lib/lookup.rb:11 [boolean] true -> false"
      assert_includes en_list_out, "Total: 3 mutations (ignored: 3)"

      en_json_list_out, en_json_list_err, en_json_list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, en_json_list_status.exitstatus, "stderr: #{en_json_list_err}"
      en_json_list = JSON.parse(en_json_list_out)
      assert_equal 3, en_json_list["total"]
      assert_equal 3, en_json_list["ignored"]
      assert_equal(
        [["find_detect_swap", "find", "detect"], ["find_detect_swap", "detect", "find"], ["boolean", "true", "false"]],
        en_json_list["mutations"].map { |m| [m["mutator"], m["original"], m["replacement"]] }
      )

      en_json_run_out, en_json_run_err, en_json_run_status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 0, en_json_run_status.exitstatus, "stderr: #{en_json_run_err}\nstdout: #{en_json_run_out}"
      en_json_run = JSON.parse(en_json_run_out)
      assert_equal({"total" => 3, "killed" => 3, "survived" => 0, "timeout" => 0, "ignored" => 3, "score" => 100.0},
        en_json_run["summary"])
      assert_equal %w[killed killed killed], en_json_run["mutations"].map { |m| m["status"] }

      en_run_out, en_run_err, en_run_status = run_cli([], chdir: dir)
      assert_equal 0, en_run_status.exitstatus, "stderr: #{en_run_err}\nstdout: #{en_run_out}"
      assert_includes en_run_out, "Summary: total=3 killed=3 survived=0 timeout=0 ignored=3 score=100.00%"

      # 5. Ignore rule + inline comment work when find_detect_swap is enabled and skip test execution
      write_file(dir, "lib/lookup.rb", <<~RUBY)
        class Lookup
          def self.find_entry(store, key)
            store.find(key)
          end

          def self.detect_entry(store, key)
            store.detect(key) # rbymtnts:disable find_detect_swap -- skipped inline
          end

          def self.flag
            true
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - find_detect_swap
        disabled_mutators:
          - method_body
        ignore:
          - method: Lookup.find_entry
            mutators:
              - find_detect_swap
      YAML
      File.delete(counter_file) if File.exist?(counter_file)

      ign_list_out, ign_list_err, ign_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, ign_list_status.exitstatus, "stderr: #{ign_list_err}"
      refute_includes ign_list_out, "[find_detect_swap]"
      assert_includes ign_list_out, "Total: 1 mutations (ignored: 5)"
      refute File.exist?(counter_file)

      ign_run_out, ign_run_err, ign_run_status = run_cli([], chdir: dir)
      assert_equal 0, ign_run_status.exitstatus, "stderr: #{ign_run_err}\nstdout: #{ign_run_out}"
      assert_includes ign_run_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=5 score=100.00%"
      assert_equal 2, File.readlines(counter_file).size # baseline + 1 boolean mutant only

      # 6. Unknown name in enabled_mutators and same name in both enabled/disabled exit 2 without running tests
      [
        ["enabled_mutators:\n  - bogus_opt\n", /Unknown mutator\(s\) in enabled_mutators: bogus_opt/],
        [
          "enabled_mutators:\n  - find_detect_swap\ndisabled_mutators:\n  - find_detect_swap\n",
          /cannot be in both enabled_mutators and disabled_mutators: find_detect_swap/
        ],
        [
          "enabled_mutators:\n  - alias_swap\ndisabled_mutators:\n  - alias_swap\n",
          /cannot be in both enabled_mutators and disabled_mutators: alias_swap/
        ],
        [
          "enabled_mutators:\n  - boolean\ndisabled_mutators:\n  - boolean\n",
          /cannot be in both enabled_mutators and disabled_mutators: boolean/
        ]
      ].each do |snippet, pattern|
        File.delete(counter_file) if File.exist?(counter_file)
        write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n#{snippet}")

        err_list_out, err_list_err, err_list_status = run_cli(["--list"], chdir: dir)
        assert_equal 2, err_list_status.exitstatus
        assert_equal "", err_list_out
        assert_match pattern, err_list_err

        err_run_out, err_run_err, err_run_status = run_cli([], chdir: dir)
        assert_equal 2, err_run_status.exitstatus
        assert_equal "", err_run_out
        assert_match pattern, err_run_err
        refute File.exist?(counter_file), "test_command must not run on invalid mutator config"
      end
    end
  end

  def test_cli_settings_matrix_for_method_call_map_alias_swap_and_cardinality_swap
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/collection_helper.rb", <<~RUBY)
        class CollectionHelper
          OPTIONS = [[:a, "alpha"], [:b, "beta"]].freeze

          def self.declare(allowed:)
            @allowed = allowed
          end

          def self.allowed
            @allowed
          end

          declare allowed: OPTIONS.map(&:last)

          def self.pick(store)
            store.select { |x| x > 0 }
          end

          def self.size_of(bag)
            bag.count
          end
        end
      RUBY

      write_file(dir, "test/collection_helper_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "collection_helper"

        class CustomStore
          def select(&block)
            [:selected, block.call(1)]
          end

          def filter(&block)
            [:filtered, block.call(1)]
          end

          def reject(&block)
            [:rejected, block.call(1)]
          end
        end

        class CustomBag
          def count = 1
          def size = 2
          def length = 3
        end

        class CollectionHelperTest < Minitest::Test
          def test_all
            assert_equal %w[alpha beta], CollectionHelper.allowed
            assert_equal [:selected, true], CollectionHelper.pick(CustomStore.new)
            assert_equal 1, CollectionHelper.size_of(CustomBag.new)
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/collection_helper_test.rb"

      # 1. Default config: method_call mutates OPTIONS.map(&:last) -> each and select -> reject;
      #    neither alias_swap nor cardinality_swap is emitted or counted in ignored. The ignored count
      #    includes the 9 candidates of the disabled array mutators on OPTIONS and the disabled block_body.
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - block_body
          - comparison
          - numeric_boundary
          - string_literal
          - array_element_removal
          - collection_empty
      YAML
      def_list_out, def_list_err, def_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, def_list_status.exitstatus, "stderr: #{def_list_err}"
      assert_includes def_list_out, "lib/collection_helper.rb:12 [method_call] map -> each"
      assert_includes def_list_out, "lib/collection_helper.rb:15 [method_call] select -> reject"
      refute_includes def_list_out, "[alias_swap]"
      refute_includes def_list_out, "[cardinality_swap]"
      assert_includes def_list_out, "Total: 2 mutations (ignored: 20)"

      def_run_out, def_run_err, def_run_status = run_cli([], chdir: dir)
      assert_equal 0, def_run_status.exitstatus, "stderr: #{def_run_err}\nstdout: #{def_run_out}"
      assert_includes def_run_out, "Summary: total=2 killed=2 survived=0 timeout=0 ignored=20 score=100.00%"

      # 2. enabled_mutators: [alias_swap] emits alias_swap (map -> collect, select -> filter), not cardinality_swap
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - alias_swap
        disabled_mutators:
          - method_body
          - block_body
          - comparison
          - numeric_boundary
          - string_literal
          - array_element_removal
          - collection_empty
      YAML
      alias_list_out, alias_list_err, alias_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, alias_list_status.exitstatus, "stderr: #{alias_list_err}"
      assert_includes alias_list_out, "lib/collection_helper.rb:12 [method_call] map -> each"
      assert_includes alias_list_out, "lib/collection_helper.rb:12 [alias_swap] map -> collect"
      assert_includes alias_list_out, "lib/collection_helper.rb:15 [method_call] select -> reject"
      assert_includes alias_list_out, "lib/collection_helper.rb:15 [alias_swap] select -> filter"
      refute_includes alias_list_out, "[cardinality_swap]"
      assert_includes alias_list_out, "Total: 4 mutations (ignored: 20)"

      # 3. enabled_mutators: [cardinality_swap] emits count -> size and count -> length, not alias_swap
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - cardinality_swap
        disabled_mutators:
          - method_body
          - block_body
          - comparison
          - numeric_boundary
          - string_literal
          - array_element_removal
          - collection_empty
      YAML
      card_list_out, card_list_err, card_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, card_list_status.exitstatus, "stderr: #{card_list_err}"
      assert_includes card_list_out, "lib/collection_helper.rb:19 [cardinality_swap] count -> size"
      assert_includes card_list_out, "lib/collection_helper.rb:19 [cardinality_swap] count -> length"
      refute_includes card_list_out, "[alias_swap]"
      assert_includes card_list_out, "Total: 4 mutations (ignored: 20)"

      card_run_out, card_run_err, card_run_status = run_cli([], chdir: dir)
      assert_equal 0, card_run_status.exitstatus, "stderr: #{card_run_err}\nstdout: #{card_run_out}"
      assert_includes card_run_out, "Summary: total=4 killed=4 survived=0 timeout=0 ignored=20 score=100.00%"

      # 4. enabled_mutators: [alias_swap, cardinality_swap] enables both; overlap config fails with exit 2
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - alias_swap
          - cardinality_swap
        disabled_mutators:
          - method_body
          - block_body
          - comparison
          - numeric_boundary
          - string_literal
          - array_element_removal
          - collection_empty
      YAML
      both_list_out, both_list_err, both_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, both_list_status.exitstatus, "stderr: #{both_list_err}"
      assert_includes both_list_out, "[method_call]"
      assert_includes both_list_out, "[alias_swap]"
      assert_includes both_list_out, "[cardinality_swap]"
      assert_includes both_list_out, "Total: 6 mutations (ignored: 20)"

      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - cardinality_swap
        disabled_mutators:
          - cardinality_swap
      YAML
      err_out, err_err, err_status = run_cli(["--list"], chdir: dir)
      assert_equal 2, err_status.exitstatus
      assert_equal "", err_out
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: cardinality_swap/, err_err)
    end
  end

  def test_statement_removal_diff_mode_inline_directives_and_unselected_optional_mutators
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        write_file(dir, "lib/poster.rb", <<~RUBY)
          class Poster
            def self.post(log, items, id)
              log.push(:initial)
              :ok
            end
          end
        RUBY
        write_file(dir, "test/poster_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "poster"

          class PosterTest < Minitest::Test
            def test_post
              log = []
              assert_equal :ok, Poster.post(log, [1, 2], 7)
              assert_includes log, :initial
              assert_includes log, 7
            end
          end
        RUBY
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{RbConfig.ruby} -Ilib:test test/poster_test.rb"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # Add a committed branch change including an unselected optional mutator target (find_detect_swap)
        run_git!(dir, "checkout", "-b", "feature")
        write_file(dir, "lib/poster.rb", <<~RUBY)
          class Poster
            def self.post(log, items, id)
              log.push(:initial)
              log.push(id)
              log.push(:ignored_inline) # rbymtnts:disable statement_removal -- intentional audit
              items.find(&:even?) # rbymtnts:disable statement_removal -- find_detect_swap target in diff must stay unselected
              :ok
            end
          end
        RUBY
        run_git!(dir, "add", "lib/poster.rb")
        run_git!(dir, "commit", "-m", "add id push")

        # --base main extracts only the added statement_removal lines (and counts inline-ignored separately; no find_detect_swap)
        base_list_out, base_list_err, base_list_status = run_cli(["--base", "main", "--list", "--format", "json"], chdir: dir)
        assert_equal 0, base_list_status.exitstatus, "stderr: #{base_list_err}"
        assert_equal "", base_list_err
        base_list = JSON.parse(base_list_out)
        assert_equal 1, base_list["total"]
        # Ignored: method_body (spans changed lines) + 2 inline-disabled statement_removal = 3; find_detect_swap is NOT counted
        assert_equal 3, base_list["ignored"]
        assert_equal ["statement_removal"], base_list["mutations"].map { |m| m["mutator"] }
        assert_equal ["log.push(id)"], base_list["mutations"].map { |m| m["original"] }

        # Uncommitted change on a new line is extracted by --uncommitted without touching committed lines
        write_file(dir, "lib/poster.rb", <<~RUBY)
          class Poster
            def self.post(log, items, id)
              log.push(:initial)
              log.push(id)
              log.push(:ignored_inline) # rbymtnts:disable statement_removal -- intentional audit
              log << :uncommitted_note
              items.find(&:even?) # rbymtnts:disable statement_removal -- find_detect_swap target in diff must stay unselected
              :ok
            end
          end
        RUBY

        unc_list_out, unc_list_err, unc_list_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_list_status.exitstatus, "stderr: #{unc_list_err}"
        assert_equal "", unc_list_err
        assert_includes unc_list_out, "lib/poster.rb:6 [statement_removal] log << :uncommitted_note -> "
        refute_includes unc_list_out, "log.push(:initial)"
        refute_includes unc_list_out, "log.push(id)"
        refute_includes unc_list_out, "find_detect_swap"
        refute_includes unc_list_out, "alias_swap"
        assert_includes unc_list_out, "Total: 1 mutations (ignored: 1)"

        # Running --base main with uncommitted untested `log << :uncommitted_note` kills `log.push(id)` and lets `log << :uncommitted_note` survive
        run_out, run_err, run_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        parsed = JSON.parse(run_out)
        by_original = parsed["mutations"].each_with_object({}) { |m, map| map[m["original"]] = m["status"] }
        assert_equal({"log.push(id)" => "killed", "log << :uncommitted_note" => "survived"}, by_original)
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_numeric_boundary_config_directives_diff_mode_and_unselected_optional_mutators
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        write_file(dir, "lib/quota.rb", <<~RUBY)
          class Quota
            BASE_LIMIT = 1

            def self.ignored_method(arr)
              arr[0]
            end

            def self.eligible?(n, items)
              n < 10
            end
          end
        RUBY
        write_file(dir, "test/quota_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "quota"

          class QuotaTest < Minitest::Test
            def test_quota
              assert_equal 1, Quota::BASE_LIMIT
              assert_equal true, Quota.eligible?(9, [1, 2])
              assert_equal false, Quota.eligible?(10, [1, 2])
              assert_equal :a, Quota.ignored_method([:a, :b])
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/quota_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - comparison
          ignore:
            - path: lib/quota.rb
              method: Quota.ignored_method
              mutators:
                - numeric_boundary
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config (numeric_boundary active, numeric_literal active):
        #    BASE_LIMIT = 1 -> numeric_literal(0) + numeric_boundary(2) (shared 0 deduped)
        #    eligible? n < 10 -> numeric_literal(0) + numeric_boundary(9, 11)
        #    ignored_method arr[0] -> 2 ignored via ignore rule
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/quota.rb:2 [numeric_literal] 1 -> 0"
        assert_includes list_out, "lib/quota.rb:2 [numeric_boundary] 1 -> 2"
        assert_includes list_out, "lib/quota.rb:9 [numeric_literal] 10 -> 0"
        assert_includes list_out, "lib/quota.rb:9 [numeric_boundary] 10 -> 9"
        assert_includes list_out, "lib/quota.rb:9 [numeric_boundary] 10 -> 11"
        refute_includes list_out, "lib/quota.rb:5"
        assert_includes list_out, "Total: 5 mutations (ignored: 6)"

        # 2. Explicit enabled_mutators: [numeric_boundary] + disabled_mutators: [numeric_literal]
        #    BASE_LIMIT = 1 now produces BOTH 0 and 2 from numeric_boundary
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - numeric_boundary
          disabled_mutators:
            - method_body
            - comparison
            - numeric_literal
          ignore:
            - path: lib/quota.rb
              method: Quota.ignored_method
              mutators:
                - numeric_boundary
        YAML
        no_lit_out, no_lit_err, no_lit_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, no_lit_status.exitstatus, "stderr: #{no_lit_err}"
        no_lit_json = JSON.parse(no_lit_out)
        assert_equal(
          [
            ["numeric_boundary", "1", "0"],
            ["numeric_boundary", "1", "2"],
            ["numeric_boundary", "10", "9"],
            ["numeric_boundary", "10", "11"]
          ],
          no_lit_json["mutations"].map { |m| [m["mutator"], m["original"], m["replacement"]] }
        )
        # Ignored: method_body(2) + comparison(2) + numeric_boundary on line 5 (2) + numeric_literal on line 9 `10 -> 0` (1) = 7
        # (`1 -> 0` is active via numeric_boundary, so not counted as ignored)
        assert_equal 7, no_lit_json["ignored"]

        # 3. disabled_mutators: [numeric_boundary] leaves numeric_literal active
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - comparison
            - numeric_boundary
        YAML
        no_bnd_out, no_bnd_err, no_bnd_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, no_bnd_status.exitstatus, "stderr: #{no_bnd_err}"
        no_bnd_json = JSON.parse(no_bnd_out)
        assert_equal(
          [["numeric_literal", "1", "0"], ["numeric_literal", "10", "0"]],
          no_bnd_json["mutations"].map { |m| [m["mutator"], m["original"], m["replacement"]] }
        )
        assert_equal 9, no_bnd_json["ignored"]

        # 4. Branch change + uncommitted change: verify --base, --uncommitted, inline directive, text/JSON run, and unselected optional mutator exclusion
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - comparison
            - numeric_literal
          ignore:
            - path: lib/quota.rb
              method: Quota.ignored_method
              mutators:
                - numeric_boundary
        YAML
        run_git!(dir, "checkout", "-b", "feature")
        write_file(dir, "lib/quota.rb", <<~RUBY)
          class Quota
            BASE_LIMIT = 1

            def self.ignored_method(arr)
              arr[0]
            end

            def self.eligible?(n, items)
              items.find(&:even?) # rbymtnts:disable statement_removal -- find_detect_swap target must remain unselected
              _ignored = 5 # rbymtnts:disable numeric_boundary -- intentional
              n < 10
            end
          end
        RUBY
        run_git!(dir, "add", ".rbymtnts.yml", "lib/quota.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        # Uncommitted line with untested boundary `0`
        write_file(dir, "lib/quota.rb", <<~RUBY)
          class Quota
            BASE_LIMIT = 1

            def self.ignored_method(arr)
              arr[0]
            end

            def self.eligible?(n, items)
              items.find(&:even?) # rbymtnts:disable statement_removal -- find_detect_swap target must remain unselected
              _ignored = 5 # rbymtnts:disable numeric_boundary -- intentional
              _untested = 0
              n < 10
            end
          end
        RUBY

        # --uncommitted --list extracts only line 11 (`0 -> -1`, `0 -> 1`) and excludes unselected find_detect_swap
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "lib/quota.rb:11 [numeric_boundary] 0 -> -1"
        assert_includes unc_out, "lib/quota.rb:11 [numeric_boundary] 0 -> 1"
        refute_includes unc_out, "find_detect_swap"
        refute_includes unc_out, "alias_swap"
        refute_includes unc_out, "BASE_LIMIT"
        assert_includes unc_out, "Total: 2 mutations (ignored: 1)"

        # --base main --format json runs line 11 (`0 -> -1`, `0 -> 1` survive) and ignores inline line 10 + method_body + statement_removal + numeric_literal; find_detect_swap is NOT counted
        run_json_out, run_json_err, run_json_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, run_json_status.exitstatus, "stderr: #{run_json_err}\nstdout: #{run_json_out}"
        parsed = JSON.parse(run_json_out)
        assert_equal(
          [["numeric_boundary", "0", "-1", "survived"], ["numeric_boundary", "0", "1", "survived"]],
          parsed["mutations"].map { |m| [m["mutator"], m["original"], m["replacement"], m["status"]] }
        )
        # Ignored: method_body(1) + statement_removal(1) + numeric_literal(1: line 10 `5->0`) + numeric_boundary(2: line 10 `5->4`,`5->6`) = 5; find_detect_swap NOT counted
        assert_equal 5, parsed.dig("summary", "ignored")

        # Text run output reports SURVIVED [numeric_boundary]
        run_text_out, run_text_err, run_text_status = run_cli(["--uncommitted"], chdir: dir)
        assert_equal 1, run_text_status.exitstatus, "stderr: #{run_text_err}\nstdout: #{run_text_out}"
        assert_includes run_text_out, "SURVIVED [numeric_boundary] lib/quota.rb:11"
        assert_includes run_text_out, "Summary: total=2 killed=0 survived=2 timeout=0 ignored=1 score=0.00%"
      end
    end
  end

  def test_visibility_removal_config_directives_diff_mode_and_unselected_by_default
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        write_file(dir, "lib/account.rb", <<~RUBY)
          class Account
            def self.build; new; end
            private_class_method :build

            def balance; :balance; end
            def pin; :pin; end
            private :balance, :pin
          end
        RUBY
        write_file(dir, "lib/legacy/vault.rb", <<~RUBY)
          class Vault
            private
            def secret; :secret; end
          end
        RUBY
        write_file(dir, "test/account_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "account"
          require "legacy/vault"

          class AccountTest < Minitest::Test
            def test_visibility
              refute Account.respond_to?(:build)
              account = Account.send(:build)
              refute account.respond_to?(:balance)
              assert_equal :balance, account.send(:balance)
              assert_equal :pin, account.send(:pin)
              assert_equal :secret, Vault.new.send(:secret)
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/account_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: visibility_removal is neither generated nor counted in ignored (method_body only)
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        refute_includes def_out, "[visibility_removal]"
        assert_includes def_out, "Total: 0 mutations (ignored: 4)"

        # 2. enabled_mutators + path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - visibility_removal
          disabled_mutators:
            - method_body
          ignore:
            - path: lib/legacy
              mutators:
                - visibility_removal
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/account.rb:3 [visibility_removal] private_class_method :build -> "
        assert_includes list_out, "lib/account.rb:7 [visibility_removal] :balance, -> "
        assert_includes list_out, "lib/account.rb:7 [visibility_removal] , :pin -> "
        refute_includes list_out, "lib/legacy/vault.rb"
        # Ignored: method_body(4) + visibility_removal in lib/legacy(1) = 5
        assert_includes list_out, "Total: 3 mutations (ignored: 5)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [3, "visibility_removal", nil, ["  "]],
            [7, "visibility_removal", nil, ["  private :pin"]],
            [7, "visibility_removal", nil, ["  private :balance"]]
          ],
          list_json["mutations"].map { |m| [m["start_line"], m["mutator"], m["method_scope"], m["after_lines"]] }
        )
        assert_equal 5, list_json["ignored"]

        # 3. Run (text): build and balance removals are killed, pin removal survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 3, workers: 1)
        assert_includes run_out, "SURVIVED [visibility_removal] lib/account.rb:7"
        assert_includes run_out, "Summary: total=3 killed=2 survived=1 timeout=0 ignored=5 score=66.67%"

        # 4. Branch change and uncommitted change with an inline directive
        run_git!(dir, "checkout", "-b", "feature")
        write_file(dir, "lib/account.rb", <<~RUBY)
          class Account
            def self.build; new; end
            private_class_method :build

            def balance; :balance; end
            def pin; :pin; end
            private :balance, :pin
            protected # rbymtnts:disable visibility_removal -- kept for subclasses
            public
            def summary; :summary; end
          end
        RUBY
        run_git!(dir, "add", ".rbymtnts.yml", "lib/account.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/account.rb", <<~RUBY)
          class Account
            def self.build; new; end
            private_class_method :build

            def balance; :balance; end
            def pin; :pin; end
            private :balance, :pin
            protected # rbymtnts:disable visibility_removal -- kept for subclasses
            public
            def summary; :summary; end
            private
            def helper; :helper; end
          end
        RUBY

        # --uncommitted --list extracts only the new `private` on line 11
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "lib/account.rb:11 [visibility_removal] private -> "
        # Ignored: method_body for `def helper` on line 12
        assert_includes unc_out, "Total: 1 mutations (ignored: 1)"

        # --base main --format json runs lines 8-12: `public` and `private` removals survive; inline `protected` is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [[9, "public", "survived"], [11, "private", "survived"]],
          parsed["mutations"].map { |m| [m["start_line"], m["original"], m["status"]] }
        )
        # Ignored: visibility_removal inline(1) + method_body for summary and helper(2) = 3
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  CONCERN_STUB_PATH = File.expand_path("fixtures/active_support/concern.rb", __dir__)

  def test_concern_block_declarations_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        trackable_source = <<~RUBY
          module Labeling
            def label; "label"; end
          end

          module Trackable
            extend ActiveSupport::Concern

            included do
              include Labeling
              attr_accessor :tag
              alias_method :title, :label
              private :secret
            end

            class_methods do
              attr_reader :registry
              private
              def build; new; end
            end

            def secret; :secret; end
          end
        RUBY
        write_file(dir, "lib/trackable.rb", trackable_source)
        write_file(dir, "lib/item.rb", <<~RUBY)
          class Item
            include Trackable
          end
        RUBY
        # Not loaded by the test: its concern-block mutations are only listed or ignored
        write_file(dir, "lib/legacy/auditing.rb", <<~RUBY)
          module Auditing
            extend ActiveSupport::Concern
            included do
              include Comparable
            end
          end
        RUBY
        write_file(dir, "support/active_support/concern.rb", File.read(CONCERN_STUB_PATH))
        write_file(dir, "test/item_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "active_support/concern"
          require "trackable"
          require "item"

          class ItemTest < Minitest::Test
            def test_item
              item = Item.new
              assert_kind_of Labeling, item
              item.tag = :t
              assert_equal :t, item.tag
              assert_equal "label", item.title
              refute item.respond_to?(:secret)
              refute Item.respond_to?(:build)
              assert_instance_of Item, Item.send(:build)
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:support:test test/item_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: declarations inside included/class_methods are generated; visibility_removal is not
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        [
          "lib/trackable.rb:6 [mixin_removal] extend ActiveSupport::Concern -> ",
          "lib/trackable.rb:9 [mixin_removal] include Labeling -> ",
          "lib/trackable.rb:10 [attr_accessor] attr_accessor :tag -> ",
          "lib/trackable.rb:10 [attr_accessor] attr_accessor -> attr_reader",
          "lib/trackable.rb:10 [attr_accessor] attr_accessor -> attr_writer",
          "lib/trackable.rb:11 [declaration_removal] alias_method :title, :label -> ",
          "lib/trackable.rb:16 [attr_accessor] attr_reader :registry -> ",
          "lib/item.rb:2 [mixin_removal] include Trackable -> ",
          "lib/legacy/auditing.rb:2 [mixin_removal] extend ActiveSupport::Concern -> ",
          "lib/legacy/auditing.rb:4 [mixin_removal] include Comparable -> "
        ].each { |line| assert_includes def_out, line }
        refute_includes def_out, "[visibility_removal]"
        # Generated: the 10 above + string_literal "label"; ignored: method_body for label/build/secret
        assert_includes def_out, "Total: 11 mutations (ignored: 3)"

        # 2. enabled_mutators, disabled_mutators and a path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - visibility_removal
          disabled_mutators:
            - method_body
            - declaration_removal
          ignore:
            - path: lib/item.rb
              mutators:
                - mixin_removal
            - path: lib/legacy
              mutators:
                - mixin_removal
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/trackable.rb:12 [visibility_removal] private :secret -> "
        assert_includes list_out, "lib/trackable.rb:17 [visibility_removal] private -> "
        refute_includes list_out, "[declaration_removal]"
        refute_includes list_out, "lib/item.rb"
        refute_includes list_out, "lib/legacy"
        # Ignored: method_body(3) + declaration_removal(1) + mixin_removal in lib/item.rb(1) and lib/legacy(2) = 7
        assert_includes list_out, "Total: 9 mutations (ignored: 7)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        concern_entries = list_json["mutations"].select { |m| [9, 12, 16, 17].include?(m["start_line"]) }
        assert_equal(
          [
            [9, "mixin_removal", nil, ["    "]],
            [16, "attr_accessor", nil, ["    "]],
            [12, "visibility_removal", nil, ["    "]],
            [17, "visibility_removal", nil, ["    "]]
          ],
          concern_entries.map { |m| [m["start_line"], m["mutator"], m["method_scope"], m["after_lines"]] }
        )
        assert_equal 9, list_json["mutations"].size
        assert_equal 7, list_json["ignored"]

        # 3. Run (text): only the untested class-level attr_reader survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 9, workers: 1)
        assert_includes run_out, "SURVIVED [attr_accessor] lib/trackable.rb:16"
        assert_includes run_out, "Summary: total=9 killed=8 survived=1 timeout=0 ignored=7 score=88.89%"

        # 4. Branch change (re-enabling declaration_removal) and uncommitted change with an inline directive
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = trackable_source.sub(
          "    private :secret\n",
          <<~RUBY.gsub(/^/, "    ")
            private :secret
            attr_writer :note # rbymtnts:disable attr_accessor -- assigned by callers
            include Enumerable
            alias_method :heading, :label
            protected :label
          RUBY
        )
        write_file(dir, "lib/trackable.rb", branch_source)
        write_file(dir, ".rbymtnts.yml", File.read(File.join(dir, ".rbymtnts.yml")).sub("  - declaration_removal\n", ""))
        run_git!(dir, "add", ".rbymtnts.yml", "lib/trackable.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/trackable.rb", branch_source.sub("    attr_reader :registry\n", "    attr_reader :registry\n    attr_writer :level\n"))

        # --uncommitted --list extracts only the new class_methods line 21
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "lib/trackable.rb:21 [attr_accessor] attr_writer :level -> "
        assert_includes unc_out, "Total: 1 mutations (ignored: 0)"

        # --base main --format json runs lines 13-16 and 21: the inline-disabled attr_writer is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            [14, "mixin_removal", "include Enumerable", "survived"],
            [15, "declaration_removal", "alias_method :heading, :label", "survived"],
            [21, "attr_accessor", "attr_writer :level", "survived"],
            [16, "visibility_removal", "protected :label", "survived"]
          ],
          parsed["mutations"].map { |m| [m["start_line"], m["mutator"], m["original"], m["status"]] }
        )
        assert_equal 1, parsed.dig("summary", "ignored")
      end
    end
  end

  ACTIVE_RECORD_STUB_PATH = File.expand_path("fixtures/active_record/base.rb", __dir__)

  def test_rails_validation_removal_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        user_source = <<~RUBY
          class User < ApplicationRecord
            include Trackable
            attr_accessor :name, :email, :note

            validates :name, presence: true
            validates_presence_of :email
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
        write_file(dir, "app/models/user.rb", user_source)
        write_file(dir, "app/models/concerns/trackable.rb", trackable_source)
        write_file(dir, "app/models/application_record.rb", "class ApplicationRecord < ActiveRecord::Base\nend\n")
        # Not loaded by the test: its validation is only listed or ignored
        write_file(dir, "app/models/legacy/audit.rb", "class Audit < ApplicationRecord\n  validates :reason, presence: true\nend\n")
        # Same-name DSL outside a model: never mutated by rails_validation_removal
        write_file(dir, "lib/rule.rb", "class Rule\n  def self.validates(*) = nil\n  validates :plain, presence: true\nend\n")
        write_file(dir, "support/active_record/base.rb", File.read(ACTIVE_RECORD_STUB_PATH))
        write_file(dir, "support/active_support/concern.rb", File.read(CONCERN_STUB_PATH))
        write_file(dir, "test/user_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "active_support/concern"
          require "active_record/base"
          require "application_record"
          require "concerns/trackable"
          require "user"

          class UserTest < Minitest::Test
            VALID = {name: "Ann", email: "ann@example.com", note: "n"}.freeze

            def test_user
              assert User.new(**VALID).valid?
              refute User.new(**VALID, name: "").valid?
              refute User.new(**VALID, note: "").valid?
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Iapp/models:support:test test/user_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - boolean
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: validations in models and concern included blocks are generated
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        [
          "app/models/user.rb:5 [rails_validation_removal] validates :name, presence: true -> ",
          "app/models/user.rb:6 [rails_validation_removal] validates_presence_of :email -> ",
          "app/models/concerns/trackable.rb:5 [rails_validation_removal] validates :note, presence: true -> ",
          "app/models/legacy/audit.rb:2 [rails_validation_removal] validates :reason, presence: true -> "
        ].each { |line| assert_includes def_out, line }
        refute_includes def_out, "lib/rule.rb"
        # Generated: the 4 above + superclass_removal(3) + include Trackable(1) + attr_accessor(3) + extend ActiveSupport::Concern(1);
        # ignored: boolean on the 3 `presence: true` in models and concerns and the one in lib/rule.rb
        assert_includes def_out, "Total: 12 mutations (ignored: 4)"

        # 2. disabled_mutators drops it and counts its candidates as ignored
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - boolean
            - rails_validation_removal
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        refute_includes dis_out, "[rails_validation_removal]"
        assert_includes dis_out, "Total: 8 mutations (ignored: 8)"

        # 3. enabled_mutators and a path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - rails_validation_removal
          disabled_mutators:
            - method_body
            - boolean
          ignore:
            - path: app/models/legacy
              mutators:
                - rails_validation_removal
                - superclass_removal
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        refute_includes list_out, "app/models/legacy"
        # Ignored: boolean(4) + rails_validation_removal and superclass_removal in app/models/legacy(2)
        assert_includes list_out, "Total: 10 mutations (ignored: 6)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            ["app/models/concerns/trackable.rb", 5, nil, ["    "]],
            ["app/models/user.rb", 5, nil, ["  "]],
            ["app/models/user.rb", 6, nil, ["  "]]
          ],
          list_json["mutations"].select { |m| m["mutator"] == "rails_validation_removal" }
            .map { |m| [m["file_path"], m["start_line"], m["method_scope"], m["after_lines"]] }
        )
        assert_equal 10, list_json["mutations"].size
        assert_equal 6, list_json["ignored"]

        # 4. Run (text): only the untested email validation survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 10, workers: 1)
        assert_includes run_out, "SURVIVED [rails_validation_removal] app/models/user.rb:6"
        assert_includes run_out, "Summary: total=10 killed=9 survived=1 timeout=0 ignored=6 score=90.00%"

        # 5. Branch change with an inline directive, and an uncommitted change in the concern
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = user_source.sub("  validates_presence_of :email\n", <<~RUBY.gsub(/^/, "  "))
          validates_presence_of :email
          validates! :email, presence: true # rbymtnts:disable rails_validation_removal -- checked by request specs
          validates_each :note do |record, attribute, value|
            record.errors.add(attribute, :too_long) if value.to_s.size > 3
          end
        RUBY
        write_file(dir, "app/models/user.rb", branch_source)
        run_git!(dir, "add", "app/models/user.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "app/models/concerns/trackable.rb", trackable_source.sub("    validates :note, presence: true\n", "    validates :note, presence: true\n    validates :email, presence: true\n"))

        # --uncommitted --list extracts only the new included line 6
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "app/models/concerns/trackable.rb:6 [rails_validation_removal] validates :email, presence: true -> "
        assert_includes unc_out, "Total: 1 mutations (ignored: 1)"

        # --base main --format json runs the branch and uncommitted lines; the inline-disabled validates! is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["app/models/concerns/trackable.rb", 6, "validates :email, presence: true", "survived"],
            ["app/models/user.rb", 8, "validates_each :note do |record, attribute, value|", "survived"]
          ],
          parsed["mutations"].select { |m| m["mutator"] == "rails_validation_removal" }
            .map { |m| [m["file_path"], m["start_line"], m["original"].lines.first.chomp, m["status"]] }
        )
        # Ignored: the inline-disabled validates!(1) + boolean on the new `presence: true` lines(2)
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  ACTION_CONTROLLER_STUB_PATH = File.expand_path("fixtures/action_controller/base.rb", __dir__)

  def test_rails_callback_removal_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        controller_source = <<~RUBY
          class PostsController < ApplicationController
            before_action :set_locale
            after_action :stamp
          end
        RUBY
        trackable_source = <<~RUBY
          module Trackable
            extend ActiveSupport::Concern

            included do
              after_create_commit :announce
            end
          end
        RUBY
        write_file(dir, "app/controllers/posts_controller.rb", controller_source)
        write_file(dir, "app/models/user.rb", "class User < ApplicationRecord\n  before_save :strip_name\n  after_save :log_save\nend\n")
        write_file(dir, "app/models/concerns/trackable.rb", trackable_source)
        # Not loaded by the test: its callback is only listed or ignored
        write_file(dir, "app/models/legacy/audit.rb", "class Audit < ApplicationRecord\n  after_save :archive\nend\n")
        # Same-name DSL outside a controller or model: never mutated by rails_callback_removal
        write_file(dir, "lib/hook.rb", "class Hook\n  before_action :plain_action\n  before_save :plain_save\nend\n")
        # The callback methods live outside the mutated paths, so only the declarations are mutated
        write_file(dir, "support/app_hooks.rb", <<~RUBY)
          class PostsController
            def index = render(plain: "index \#{@locale}")

            private

            def set_locale = @locale = "en"

            def stamp = headers["X-Stamp"] = "1"

            def authenticate = nil
          end

          class User
            include Trackable
            attr_accessor :name

            def strip_name = self.name = name.strip

            def log_save = AUDIT << [:saved, name]

            def announce = AUDIT << [:announced, name]

            def touch_owner = nil
          end
        RUBY
        write_file(dir, "support/application_controller.rb", "class ApplicationController < ActionController::Base\nend\n")
        write_file(dir, "support/application_record.rb", "class ApplicationRecord < ActiveRecord::Base\nend\n")
        write_file(dir, "support/action_controller/base.rb", File.read(ACTION_CONTROLLER_STUB_PATH))
        write_file(dir, "support/active_record/base.rb", File.read(ACTIVE_RECORD_STUB_PATH))
        write_file(dir, "support/active_support/concern.rb", File.read(CONCERN_STUB_PATH))
        write_file(dir, "test/app_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "action_controller/base"
          require "active_support/concern"
          require "active_record/base"
          require "application_controller"
          require "application_record"
          require "posts_controller"
          require "concerns/trackable"
          require "user"
          require "app_hooks"
          AUDIT = []

          class AppTest < Minitest::Test
            def test_index
              assert_equal "index en", PostsController.new.process(:index).body
            end

            def test_user_save
              user = User.new(name: " Ann ")
              assert user.save
              assert_equal "Ann", user.name
              assert_equal [[:saved, "Ann"], [:announced, "Ann"]], AUDIT
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Iapp/controllers:app/models:support:test test/app_test.rb"
        write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: callbacks in controllers, models and concern included blocks are generated
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        [
          "app/controllers/posts_controller.rb:2 [rails_callback_removal] before_action :set_locale -> ",
          "app/controllers/posts_controller.rb:3 [rails_callback_removal] after_action :stamp -> ",
          "app/models/user.rb:2 [rails_callback_removal] before_save :strip_name -> ",
          "app/models/user.rb:3 [rails_callback_removal] after_save :log_save -> ",
          "app/models/concerns/trackable.rb:5 [rails_callback_removal] after_create_commit :announce -> ",
          "app/models/legacy/audit.rb:2 [rails_callback_removal] after_save :archive -> "
        ].each { |line| assert_includes def_out, line }
        refute_includes def_out, "lib/hook.rb"
        # Generated: the 6 above + superclass_removal(3) + extend ActiveSupport::Concern(1)
        assert_includes def_out, "Total: 10 mutations (ignored: 0)"

        # 2. disabled_mutators drops it and counts its candidates as ignored
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - rails_callback_removal
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        refute_includes dis_out, "[rails_callback_removal]"
        assert_includes dis_out, "Total: 4 mutations (ignored: 6)"

        # 3. enabled_mutators and a path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - rails_callback_removal
          ignore:
            - path: app/models/legacy
              mutators:
                - rails_callback_removal
                - superclass_removal
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        refute_includes list_out, "app/models/legacy"
        assert_includes list_out, "Total: 8 mutations (ignored: 2)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            ["app/controllers/posts_controller.rb", 2, nil, ["  "]],
            ["app/controllers/posts_controller.rb", 3, nil, ["  "]],
            ["app/models/concerns/trackable.rb", 5, nil, ["    "]],
            ["app/models/user.rb", 2, nil, ["  "]],
            ["app/models/user.rb", 3, nil, ["  "]]
          ],
          list_json["mutations"].select { |m| m["mutator"] == "rails_callback_removal" }
            .map { |m| [m["file_path"], m["start_line"], m["method_scope"], m["after_lines"]] }
        )
        assert_equal 8, list_json["mutations"].size
        assert_equal 2, list_json["ignored"]

        # 4. Run (text): only the untested after_action survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 8, workers: 1)
        assert_includes run_out, "SURVIVED [rails_callback_removal] app/controllers/posts_controller.rb:3"
        assert_includes run_out, "Summary: total=8 killed=7 survived=1 timeout=0 ignored=2 score=87.50%"

        # 5. Branch change with an inline directive, and an uncommitted change in the concern
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = controller_source.sub("  after_action :stamp\n", <<~RUBY.gsub(/^/, "  "))
          after_action :stamp
          prepend_before_action :authenticate # rbymtnts:disable rails_callback_removal -- checked by request specs
          around_action do |controller, action|
            action.call
          end
        RUBY
        write_file(dir, "app/controllers/posts_controller.rb", branch_source)
        run_git!(dir, "add", "app/controllers/posts_controller.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "app/models/concerns/trackable.rb", trackable_source.sub("    after_create_commit :announce\n", "    after_create_commit :announce\n    after_save :touch_owner\n"))

        # --uncommitted --list extracts only the new included line 6
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "app/models/concerns/trackable.rb:6 [rails_callback_removal] after_save :touch_owner -> "
        assert_includes unc_out, "Total: 1 mutations (ignored: 0)"

        # --base main --format json runs the branch and uncommitted lines; the inline-disabled prepend_before_action is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["app/controllers/posts_controller.rb", 5, "around_action do |controller, action|", "survived"],
            ["app/models/concerns/trackable.rb", 6, "after_save :touch_owner", "survived"]
          ],
          parsed["mutations"].select { |m| m["mutator"] == "rails_callback_removal" }
            .map { |m| [m["file_path"], m["start_line"], m["original"].lines.first.chomp, m["status"]] }
        )
        assert_equal 1, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_rails_scope_removal_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        post_source = <<~RUBY
          class Post < ApplicationRecord
            scope :published, -> { where(published: true) }
            scope :titled, ->(title) { where(title:) }
          end
        RUBY
        ordered_source = <<~RUBY
          module Ordered
            extend ActiveSupport::Concern

            included do
              default_scope { order(:position) }
            end
          end
        RUBY
        write_file(dir, "app/models/post.rb", post_source)
        write_file(dir, "app/models/concerns/ordered.rb", ordered_source)
        # Not loaded by the test: its scope is only listed or ignored
        write_file(dir, "app/models/legacy/archive.rb", "class Archive < ApplicationRecord\n  scope :old, -> { all }\nend\n")
        # Same-name DSL outside a model: never mutated by rails_scope_removal
        write_file(dir, "lib/finder.rb", "class Finder\n  scope :plain, -> { all }\n  default_scope { all }\nend\n")
        write_file(dir, "support/app_hooks.rb", "class Post\n  include Ordered\n  attr_accessor :title, :published, :position\nend\n")
        write_file(dir, "support/application_record.rb", "class ApplicationRecord < ActiveRecord::Base\nend\n")
        write_file(dir, "support/active_record/base.rb", File.read(ACTIVE_RECORD_STUB_PATH))
        write_file(dir, "support/active_support/concern.rb", File.read(CONCERN_STUB_PATH))
        write_file(dir, "test/app_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "active_support/concern"
          require "active_record/base"
          require "application_record"
          require "post"
          require "concerns/ordered"
          require "app_hooks"

          class AppTest < Minitest::Test
            def test_published_in_position_order
              [["b", true, 2], ["a", true, 1], ["c", false, 0]].each do |title, published, position|
                assert Post.new(title:, published:, position:).save
              end
              assert_equal %w[a b], Post.published.map(&:title)
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Iapp/models:support:test test/app_test.rb"
        write_file(dir, ".rbymtnts.yml", "test_command: \"#{test_cmd}\"\n")
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: scopes in models and default scopes in concern included blocks are generated
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        [
          "app/models/post.rb:2 [rails_scope_removal] scope :published, -> { where(published: true) } -> ",
          "app/models/post.rb:3 [rails_scope_removal] scope :titled, ->(title) { where(title:) } -> ",
          "app/models/concerns/ordered.rb:5 [rails_scope_removal] default_scope { order(:position) } -> ",
          "app/models/legacy/archive.rb:2 [rails_scope_removal] scope :old, -> { all } -> "
        ].each { |line| assert_includes def_out, line }
        refute_includes def_out, "lib/finder.rb"
        # Generated: the 4 above + superclass_removal(2) + extend ActiveSupport::Concern(1) + boolean `true`(1)
        assert_includes def_out, "Total: 8 mutations (ignored: 0)"

        # 2. disabled_mutators drops it and counts its candidates as ignored
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - rails_scope_removal
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        refute_includes dis_out, "[rails_scope_removal]"
        assert_includes dis_out, "Total: 4 mutations (ignored: 4)"

        # 3. enabled_mutators and a path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - rails_scope_removal
          ignore:
            - path: app/models/legacy
              mutators:
                - rails_scope_removal
                - superclass_removal
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        refute_includes list_out, "app/models/legacy"
        assert_includes list_out, "Total: 6 mutations (ignored: 2)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            ["app/models/concerns/ordered.rb", 5, nil, ["    "]],
            ["app/models/post.rb", 2, nil, ["  "]],
            ["app/models/post.rb", 3, nil, ["  "]]
          ],
          list_json["mutations"].select { |m| m["mutator"] == "rails_scope_removal" }
            .map { |m| [m["file_path"], m["start_line"], m["method_scope"], m["after_lines"]] }
        )
        assert_equal 6, list_json["mutations"].size
        assert_equal 2, list_json["ignored"]

        # 4. Run (text): only the unused scope survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 6, workers: 1)
        assert_includes run_out, "SURVIVED [rails_scope_removal] app/models/post.rb:3"
        assert_includes run_out, "Summary: total=6 killed=5 survived=1 timeout=0 ignored=2 score=83.33%"

        # 5. Branch change with an inline directive, and an uncommitted change in the concern
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = post_source.sub("  scope :titled, ->(title) { where(title:) }\n", <<~RUBY.gsub(/^/, "  "))
          scope :titled, ->(title) { where(title:) }
          scope :draft, -> { where(published: nil) } # rbymtnts:disable rails_scope_removal -- checked by model specs
          scope :labeled, -> { all } do
            def labels = map(&:title)
          end
        RUBY
        write_file(dir, "app/models/post.rb", branch_source)
        run_git!(dir, "add", "app/models/post.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "app/models/concerns/ordered.rb", ordered_source.sub("    default_scope { order(:position) }\n", "    default_scope { order(:position) }\n    scope :positioned, ->(position) { where(position:) }\n"))

        # --uncommitted --list extracts only the new included line 6
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "app/models/concerns/ordered.rb:6 [rails_scope_removal] scope :positioned, ->(position) { where(position:) } -> "
        assert_includes unc_out, "Total: 1 mutations (ignored: 0)"

        # --base main --format json runs the branch and uncommitted lines; the inline-disabled scope is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["app/models/concerns/ordered.rb", 6, "scope :positioned, ->(position) { where(position:) }", "survived"],
            ["app/models/post.rb", 5, "scope :labeled, -> { all } do", "survived"]
          ],
          parsed["mutations"].select { |m| m["mutator"] == "rails_scope_removal" }
            .map { |m| [m["file_path"], m["start_line"], m["original"].lines.first.chomp, m["status"]] }
        )
        assert_equal 1, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_rails_persistence_config_directives_diff_mode_and_unselected_by_default
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        signup_source = <<~RUBY
          class Signup
            def self.call(user)
              user.save!
              user
            end

            def self.rename(user, name) = user&.update!(name:)
          end
        RUBY
        write_file(dir, "lib/signup.rb", signup_source)
        write_file(dir, "lib/legacy/import.rb", <<~RUBY)
          class Import
            def self.call(user) = User.find_or_create_by!(name: user.name)
          end
        RUBY
        write_file(dir, "support/active_record/base.rb", File.read(ACTIVE_RECORD_STUB_PATH))
        write_file(dir, "test/signup_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "active_record/base"
          require "signup"
          require "legacy/import"

          class User < ActiveRecord::Base
            attr_accessor :name

            validates :name, presence: true
          end

          class SignupTest < Minitest::Test
            def test_rejects_invalid_user
              assert_raises(ActiveRecord::RecordInvalid) { Signup.call(User.new) }
            end

            def test_renames_and_imports
              user = Signup.call(User.new(name: "ann"))
              Signup.rename(user, "bob")
              assert_equal "bob", user.name
              assert_equal "bob", Import.call(user).name
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:support test/signup_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - statement_removal
            - safe_navigation
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: rails_persistence is neither generated nor counted in ignored
        # (ignored: method_body for the 3 defs + statement_removal for `user.save!` + safe_navigation for `user&.`)
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        refute_includes def_out, "[rails_persistence]"
        assert_includes def_out, "Total: 0 mutations (ignored: 5)"

        # 2. enabled_mutators + path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - rails_persistence
          disabled_mutators:
            - method_body
            - statement_removal
            - safe_navigation
          ignore:
            - path: lib/legacy
              mutators:
                - rails_persistence
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/signup.rb:3 [rails_persistence] save! -> save"
        assert_includes list_out, "lib/signup.rb:7 [rails_persistence] update! -> update"
        refute_includes list_out, "lib/legacy/import.rb"
        # Ignored: the 5 default candidates + rails_persistence in lib/legacy(1) = 6
        assert_includes list_out, "Total: 2 mutations (ignored: 6)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [3, "rails_persistence", "Signup.call", "save!", "save", ["    user.save"]],
            [7, "rails_persistence", "Signup.rename", "update!", "update", ["  def self.rename(user, name) = user&.update(name:)"]]
          ],
          list_json["mutations"].map { |m| [m["start_line"], m["mutator"], m["method_scope"], m["original"], m["replacement"], m["after_lines"]] }
        )
        assert_equal 6, list_json["ignored"]

        # 3. Run (text): the invalid-record test kills save!, the success-only test lets update! survive
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 2, workers: 1)
        assert_includes run_out, "SURVIVED [rails_persistence] lib/signup.rb:7"
        assert_includes run_out, "Summary: total=2 killed=1 survived=1 timeout=0 ignored=6 score=50.00%"

        # 4. Branch change with an inline directive, and an uncommitted change
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = signup_source.sub(
          /^end\n\z/,
          "  def self.close(user) = user.destroy! # rbymtnts:disable rails_persistence -- closing is best effort\nend\n"
        )
        write_file(dir, "lib/signup.rb", branch_source)
        run_git!(dir, "add", ".rbymtnts.yml", "lib/signup.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/signup.rb", branch_source.sub(/^end\n\z/, "  def self.register(name) = User.create!(name:)\nend\n"))

        # --uncommitted --list extracts only the new create! on line 9
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "lib/signup.rb:9 [rails_persistence] create! -> create"
        # Ignored: method_body for `def self.register` on line 9
        assert_includes unc_out, "Total: 1 mutations (ignored: 1)"

        # --base main --format json runs lines 8-9: create! survives; the inline-disabled destroy! is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [[9, "create!", "survived"]],
          parsed["mutations"].map { |m| [m["start_line"], m["original"], m["status"]] }
        )
        # Ignored: rails_persistence inline(1) + method_body for close and register(2) = 3
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_case_branch_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        kind_source = <<~RUBY
          class Kind
            def self.label(x)
              case x
              when :a, :b then :ab
              when :c then :c
              else :other
              end
            end

            def self.size(x)
              case x
              when :s then :small
              end
            end
          end
        RUBY
        write_file(dir, "lib/kind.rb", kind_source)
        write_file(dir, "test/kind_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "kind"

          class KindTest < Minitest::Test
            def test_kind
              assert_equal :ab, Kind.label(:a)
              assert_equal :c, Kind.label(:c)
              assert_equal :other, Kind.label(:z)
              assert_equal :small, Kind.size(:s)
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/kind_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: clauses and conditions are removed one at a time, and the only clause's body becomes nil
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        assert_equal "", def_err
        assert_equal <<~TEXT, def_out
          lib/kind.rb:4 [case_branch] when :a, :b then :ab -> 
          lib/kind.rb:4 [case_branch] :a, -> 
          lib/kind.rb:4 [case_branch] , :b -> 
          lib/kind.rb:5 [case_branch] when :c then :c -> 
          lib/kind.rb:12 [case_branch] :small -> nil
          Total: 5 mutations (ignored: 2)
        TEXT

        # Run (text): only the condition :b, which no test passes, survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 5, workers: 1)
        assert_includes run_out, "SURVIVED [case_branch] lib/kind.rb:4\n  -    when :a, :b then :ab\n  +    when :a then :ab\n"
        assert_includes run_out, "Summary: total=5 killed=4 survived=1 timeout=0 ignored=2 score=80.00%"

        # 2. disabled_mutators drops case_branch and counts its candidates as ignored: method_body(2) + 5
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - case_branch
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        assert_equal "Total: 0 mutations (ignored: 7)\n", dis_out

        # 3. enabled_mutators and an ignore rule for one method: JSON list and run
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - case_branch
          disabled_mutators:
            - method_body
          ignore:
            - path: lib/kind.rb
              method: Kind.size
              mutators:
                - case_branch
        YAML
        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [4, "Kind.label", "when :a, :b then :ab", "", ["    "]],
            [4, "Kind.label", ":a, ", "", ["    when :b then :ab"]],
            [4, "Kind.label", ", :b", "", ["    when :a then :ab"]],
            [5, "Kind.label", "when :c then :c", "", ["    "]]
          ],
          list_json["mutations"].map { |m| [m["start_line"], m["method_scope"], m["original"], m["replacement"], m["after_lines"]] }
        )
        assert_equal ["case_branch"], list_json["mutations"].map { |m| m["mutator"] }.uniq
        assert_equal 3, list_json["ignored"]

        run_json_out, run_json_err, run_json_status = run_cli(["--format", "json"], chdir: dir)
        assert_equal 1, run_json_status.exitstatus, "stderr: #{run_json_err}\nstdout: #{run_json_out}"
        run_json = JSON.parse(run_json_out)
        assert_equal %w[killed killed survived killed], run_json["mutations"].map { |m| m["status"] }
        assert_equal 3, run_json.dig("summary", "ignored")

        # 4. Branch change with an inline directive, and an uncommitted condition added to a clause
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = kind_source.sub(/^end\n\z/, <<~RUBY)

            def self.tone(x)
              case x
              when :red then :warm # rbymtnts:disable case_branch -- the theme tests check the colors
              when :blue then :cool
              end
            end
          end
        RUBY
        write_file(dir, "lib/kind.rb", branch_source)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "add tone")

        write_file(dir, "lib/kind.rb", branch_source.sub("when :c then :c", "when :c, :d then :c"))

        # --uncommitted --list extracts only line 5 (method_body of label is disabled, so counted as ignored)
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_equal <<~TEXT, unc_out
          lib/kind.rb:5 [case_branch] when :c, :d then :c -> 
          lib/kind.rb:5 [case_branch] :c, -> 
          lib/kind.rb:5 [case_branch] , :d -> 
          Total: 3 mutations (ignored: 1)
        TEXT

        # --base main --format json runs the branch and uncommitted lines; the directive-disabled clause is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["case_branch", 5, "when :c, :d then :c", "killed"],
            ["case_branch", 5, ":c, ", "killed"],
            ["case_branch", 5, ", :d", "survived"],
            ["case_branch", 19, "when :blue then :cool", "survived"]
          ],
          parsed["mutations"].map { |m| [m["mutator"], m["start_line"], m["original"], m["status"]] }
        )
        # Ignored: inline directive(1) + disabled method_body on changed methods(2) = 3
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_rescue_body_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        store_source = <<~RUBY
          class Store
            def self.fetch(data, key)
              Integer(data.fetch(key))
            rescue KeyError
              :missing
            rescue TypeError => e
              raise ArgumentError, e.message
            end

            def self.parse(text) = Integer(text) rescue :invalid
          end
        RUBY
        write_file(dir, "lib/store.rb", store_source)
        write_file(dir, "test/store_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "store"

          class StoreTest < Minitest::Test
            def test_store
              assert_equal 1, Store.fetch({a: "1"}, :a)
              assert_equal :missing, Store.fetch({}, :a)
              assert_equal :invalid, Store.parse("x")
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/store_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: each rescue body and the modifier's fallback becomes nil on its own
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        assert_equal "", def_err
        assert_equal <<~TEXT, def_out
          lib/store.rb:5 [rescue_body] :missing -> nil
          lib/store.rb:7 [rescue_body] raise ArgumentError, e.message -> nil
          lib/store.rb:10 [rescue_body] :invalid -> nil
          Total: 3 mutations (ignored: 2)
        TEXT

        # Run (text): only the TypeError clause, whose exception no test raises, survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 3, workers: 1)
        assert_includes run_out, "SURVIVED [rescue_body] lib/store.rb:7\n  -    raise ArgumentError, e.message\n  +    nil\n"
        assert_includes run_out, "Summary: total=3 killed=2 survived=1 timeout=0 ignored=2 score=66.67%"

        # 2. disabled_mutators drops rescue_body and counts its candidates as ignored: method_body(2) + 3
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - rescue_body
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        assert_equal "Total: 0 mutations (ignored: 5)\n", dis_out

        # 3. enabled_mutators and an ignore rule for one method: JSON list and run
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - rescue_body
          disabled_mutators:
            - method_body
          ignore:
            - path: lib/store.rb
              method: Store.parse
              mutators:
                - rescue_body
        YAML
        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [5, "Store.fetch", ":missing", "nil", ["    nil"]],
            [7, "Store.fetch", "raise ArgumentError, e.message", "nil", ["    nil"]]
          ],
          list_json["mutations"].map { |m| [m["start_line"], m["method_scope"], m["original"], m["replacement"], m["after_lines"]] }
        )
        assert_equal ["rescue_body"], list_json["mutations"].map { |m| m["mutator"] }.uniq
        assert_equal 3, list_json["ignored"]

        run_json_out, run_json_err, run_json_status = run_cli(["--format", "json"], chdir: dir)
        assert_equal 1, run_json_status.exitstatus, "stderr: #{run_json_err}\nstdout: #{run_json_out}"
        run_json = JSON.parse(run_json_out)
        assert_equal %w[killed survived], run_json["mutations"].map { |m| m["status"] }
        assert_equal 3, run_json.dig("summary", "ignored")

        # 4. Branch change with an inline directive, and an uncommitted change to a rescue body
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = store_source.sub(/^end\n\z/, <<~RUBY)

            def self.load(path)
              File.read(path)
            rescue Errno::ENOENT
              :none # rbymtnts:disable rescue_body -- a missing file is expected
            rescue IOError
              :unreadable
            end
          end
        RUBY
        write_file(dir, "lib/store.rb", branch_source)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "add load")

        write_file(dir, "lib/store.rb", branch_source.sub("    :missing\n", "    :missing # absent key\n"))

        # --uncommitted --list extracts only line 5 (method_body of fetch is disabled, so counted as ignored)
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_equal <<~TEXT, unc_out
          lib/store.rb:5 [rescue_body] :missing -> nil
          Total: 1 mutations (ignored: 1)
        TEXT

        # --base main --format json runs the branch and uncommitted lines; the directive-disabled body is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["rescue_body", 5, ":missing", "killed"],
            ["rescue_body", 17, ":unreadable", "survived"]
          ],
          parsed["mutations"].map { |m| [m["mutator"], m["start_line"], m["original"], m["status"]] }
        )
        # Ignored: inline directive(1) + disabled method_body on changed methods(2) = 3
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_regexp_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        format_source = <<~'RUBY'
          class Format
            def self.code?(text)
              /\A\d+\z/.match?(text)
            end

            def self.name?(text) = /^[a-z]+$/i.match?(text)
          end
        RUBY
        write_file(dir, "lib/format.rb", format_source)
        write_file(dir, "test/format_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "format"

          class FormatTest < Minitest::Test
            def test_format
              assert Format.code?("123")
              refute Format.code?("x123")
              refute Format.code?("")
              assert Format.name?("Ab")
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/format_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: each anchor and quantifier, and the flag of the pattern with letters
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        assert_equal "", def_err
        assert_equal <<~'TEXT', def_out
          lib/format.rb:3 [regexp] \A -> 
          lib/format.rb:3 [regexp] + -> *
          lib/format.rb:3 [regexp] \z -> 
          lib/format.rb:6 [regexp] ^ -> 
          lib/format.rb:6 [regexp] + -> *
          lib/format.rb:6 [regexp] $ -> 
          lib/format.rb:6 [regexp] /i -> /
          Total: 7 mutations (ignored: 2)
        TEXT

        # Run (text): the checks catch a leading character, empty input and another case, and nothing else
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 7, workers: 1)
        assert_includes run_out, "SURVIVED [regexp] lib/format.rb:3\n  -    /\\A\\d+\\z/.match?(text)\n  +    /\\A\\d+/.match?(text)\n"
        assert_includes run_out, "SURVIVED [regexp] lib/format.rb:6\n  -  def self.name?(text) = /^[a-z]+$/i.match?(text)\n  +  def self.name?(text) = /[a-z]+$/i.match?(text)\n"
        assert_includes run_out, "Summary: total=7 killed=3 survived=4 timeout=0 ignored=2 score=42.86%"

        # 2. disabled_mutators drops regexp and counts its candidates as ignored: method_body(2) + 7
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - regexp
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        assert_equal "Total: 0 mutations (ignored: 9)\n", dis_out

        # 3. enabled_mutators and an ignore rule for one method: JSON list and run
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - regexp
          disabled_mutators:
            - method_body
          ignore:
            - path: lib/format.rb
              method: Format.name?
              mutators:
                - regexp
        YAML
        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [3, "Format.code?", "\\A", "", ['    /\d+\z/.match?(text)']],
            [3, "Format.code?", "+", "*", ['    /\A\d*\z/.match?(text)']],
            [3, "Format.code?", "\\z", "", ['    /\A\d+/.match?(text)']]
          ],
          list_json["mutations"].map { |m| [m["start_line"], m["method_scope"], m["original"], m["replacement"], m["after_lines"]] }
        )
        assert_equal ["regexp"], list_json["mutations"].map { |m| m["mutator"] }.uniq
        assert_equal 6, list_json["ignored"]

        run_json_out, run_json_err, run_json_status = run_cli(["--format", "json"], chdir: dir)
        assert_equal 1, run_json_status.exitstatus, "stderr: #{run_json_err}\nstdout: #{run_json_out}"
        run_json = JSON.parse(run_json_out)
        assert_equal %w[killed killed survived], run_json["mutations"].map { |m| m["status"] }
        assert_equal 6, run_json.dig("summary", "ignored")

        # 4. Branch change with an inline directive, and an uncommitted change to a pattern
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = format_source.sub(/^end\n\z/, <<~'RUBY')

            WORD = /\A[a-z]+\z/ # rbymtnts:disable regexp -- shared with the client

            def self.slug?(text) = %r{\A[a-z-]*\z}.match?(text)
          end
        RUBY
        write_file(dir, "lib/format.rb", branch_source)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "add slug?")

        write_file(dir, "lib/format.rb", branch_source.sub('/\A\d+\z/', '/\A\d+\z/m'))

        # --uncommitted --list extracts only line 3 (method_body of code? is disabled, so counted as ignored)
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_equal <<~'TEXT', unc_out
          lib/format.rb:3 [regexp] \A -> 
          lib/format.rb:3 [regexp] + -> *
          lib/format.rb:3 [regexp] \z -> 
          Total: 3 mutations (ignored: 1)
        TEXT

        # --base main --format json runs the branch and uncommitted lines; the directive-disabled pattern is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["regexp", 3, "\\A", "killed"],
            ["regexp", 3, "+", "killed"],
            ["regexp", 3, "\\z", "survived"],
            ["regexp", 10, "\\A", "survived"],
            ["regexp", 10, "*", "survived"],
            ["regexp", 10, "\\z", "survived"],
            ["regexp", 10, "}", "survived"]
          ],
          parsed["mutations"].map { |m| [m["mutator"], m["start_line"], m["original"], m["status"]] }
        )
        # Ignored: inline directive(3 + the flag) + disabled method_body on changed methods(2) = 6
        assert_equal 6, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_collection_mutators_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        catalog_source = <<~RUBY
          class Catalog
            def self.codes
              [:a, :b]
            end

            def self.limits
              {min: :low, max: :high}
            end

            def self.tags
              %w[new]
            end
          end
        RUBY
        write_file(dir, "lib/catalog.rb", catalog_source)
        write_file(dir, "test/catalog_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "catalog"

          class CatalogTest < Minitest::Test
            def test_catalog
              assert_equal [:a, :b], Catalog.codes
              assert_equal({min: :low, max: :high}, Catalog.limits)
              assert_kind_of Array, Catalog.tags
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/catalog_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: elements of the two-element literals are removed one at a time, and every literal is emptied
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        assert_equal "", def_err
        assert_equal <<~TEXT, def_out
          lib/catalog.rb:3 [array_element_removal] :a, -> 
          lib/catalog.rb:3 [array_element_removal] , :b -> 
          lib/catalog.rb:3 [collection_empty] [:a, :b] -> []
          lib/catalog.rb:7 [hash_element_removal] min: :low, -> 
          lib/catalog.rb:7 [hash_element_removal] , max: :high -> 
          lib/catalog.rb:7 [collection_empty] {min: :low, max: :high} -> {}
          lib/catalog.rb:11 [collection_empty] %w[new] -> %w[]
          Total: 7 mutations (ignored: 3)
        TEXT

        # Run (text): only the emptied tags, whose content no test checks, survive
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 7, workers: 1)
        assert_includes run_out, "SURVIVED [collection_empty] lib/catalog.rb:11\n  -    %w[new]\n  +    %w[]\n"
        assert_includes run_out, "Summary: total=7 killed=6 survived=1 timeout=0 ignored=3 score=85.71%"

        # 2. disabled_mutators drops all three and counts their candidates as ignored: method_body(3) + 2 + 2 + 3
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - array_element_removal
            - hash_element_removal
            - collection_empty
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        assert_equal "Total: 0 mutations (ignored: 10)\n", dis_out

        # 3. enabled_mutators and ignore rules for one mutator each: JSON list and run
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - array_element_removal
            - hash_element_removal
            - collection_empty
          disabled_mutators:
            - method_body
          ignore:
            - method: Catalog.tags
              mutators:
                - collection_empty
            - path: lib/catalog.rb
              method: Catalog.limits
              mutators:
                - hash_element_removal
        YAML
        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            ["array_element_removal", 3, "Catalog.codes", ":a, ", "", ["    [:b]"]],
            ["array_element_removal", 3, "Catalog.codes", ", :b", "", ["    [:a]"]],
            ["collection_empty", 3, "Catalog.codes", "[:a, :b]", "[]", ["    []"]],
            ["collection_empty", 7, "Catalog.limits", "{min: :low, max: :high}", "{}", ["    {}"]]
          ],
          list_json["mutations"].map { |m| [m["mutator"], m["start_line"], m["method_scope"], m["original"], m["replacement"], m["after_lines"]] }
        )
        assert_equal 6, list_json["ignored"]

        run_json_out, run_json_err, run_json_status = run_cli(["--format", "json"], chdir: dir)
        assert_equal 0, run_json_status.exitstatus, "stderr: #{run_json_err}\nstdout: #{run_json_out}"
        run_json = JSON.parse(run_json_out)
        assert_equal ["killed"] * 4, run_json["mutations"].map { |m| m["status"] }
        assert_equal 6, run_json.dig("summary", "ignored")

        # 4. Branch change with directives, and an uncommitted element added to the tags
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = catalog_source.sub(/^end\n\z/, <<~RUBY)

            def self.sizes
              [:s, :m] # rbymtnts:disable array_element_removal -- the order is checked by the caller
            end

            # rbymtnts:disable collection_empty
            def self.units
              {kg: :mass, m: :length}
            end
            # rbymtnts:enable collection_empty
          end
        RUBY
        write_file(dir, "lib/catalog.rb", branch_source)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/catalog.rb", branch_source.sub("%w[new]", "%w[new old]"))

        # --uncommitted --list extracts only line 11 (method_body of tags is disabled, so counted as ignored)
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_equal <<~TEXT, unc_out
          lib/catalog.rb:11 [array_element_removal] new -> 
          lib/catalog.rb:11 [array_element_removal] old -> 
          lib/catalog.rb:11 [collection_empty] %w[new old] -> %w[]
          Total: 3 mutations (ignored: 1)
        TEXT

        # --base main --format json runs the branch and uncommitted lines; directive-disabled mutations are ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            ["array_element_removal", 11, "new ", "survived"],
            ["array_element_removal", 11, " old", "survived"],
            ["collection_empty", 11, "%w[new old]", "survived"],
            ["collection_empty", 15, "[:s, :m]", "survived"],
            ["hash_element_removal", 20, "kg: :mass, ", "survived"],
            ["hash_element_removal", 20, ", m: :length", "survived"]
          ],
          parsed["mutations"].map { |m| [m["mutator"], m["start_line"], m["original"], m["status"]] }
        )
        # Ignored: inline directive(2) + block directive(1) + disabled method_body on changed methods(3) = 6
        assert_equal 6, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_string_interpolation_and_heredoc_config_directives_diff_mode_and_output_formats
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        mailer_source = <<~RUBY
          class Mailer
            def self.subject(name)
              "Hello, \#{name}!"
            end

            def self.body(name, count)
              <<~TEXT
                Dear \#{name},
                you have \#{count} messages.
              TEXT
            end

            def self.footer
              <<~TEXT
                Regards
              TEXT
            end

            def self.line_count(text)
              text.lines.size
            end
          end
        RUBY
        write_file(dir, "lib/mailer.rb", mailer_source)
        write_file(dir, "test/mailer_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "mailer"

          class MailerTest < Minitest::Test
            def test_messages
              assert_equal "Hello, Ann!", Mailer.subject("Ann")
              assert_equal "Dear Ann,\\nyou have 2 messages.\\n", Mailer.body("Ann", 2)
              assert_kind_of String, Mailer.footer
              assert_equal 2, Mailer.line_count("a\\nb\\n")
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib:test test/mailer_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: each interpolation and the interpolated string are emptied to `#{}`, and heredoc bodies are emptied
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        assert_equal "", def_err
        assert_equal <<~TEXT, def_out
          lib/mailer.rb:3 [string_interpolation] \#{name} -> \#{}
          lib/mailer.rb:3 [string_interpolation] "Hello, \#{name}!" -> "\#{}"
          lib/mailer.rb:8 [string_interpolation] \#{name} -> \#{}
          lib/mailer.rb:9 [string_interpolation] \#{count} -> \#{}
          lib/mailer.rb:8-10 [heredoc] Dear \#{name}, you have \#{count} messages. -> 
          lib/mailer.rb:15-16 [heredoc] Regards -> 
          Total: 6 mutations (ignored: 4)
        TEXT

        # Run (text): only the footer, whose content no test checks, survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 6, workers: 1)
        assert_includes run_out, "SURVIVED [heredoc] lib/mailer.rb:15-16\n  -      Regards\n  -    TEXT\n  +    TEXT\n"
        assert_includes run_out, "Summary: total=6 killed=5 survived=1 timeout=0 ignored=4 score=83.33%"

        # 2. disabled_mutators drops both and counts their candidates as ignored: method_body(4) + string_interpolation(4) + heredoc(2),
        #    without the unselected opt-in cardinality_swap candidates of `text.lines.size`
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - string_interpolation
            - heredoc
        YAML
        dis_out, dis_err, dis_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, dis_status.exitstatus, "stderr: #{dis_err}"
        assert_equal "Total: 0 mutations (ignored: 10)\n", dis_out

        # 3. enabled_mutators and an ignore rule for the footer: JSON list and run
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - string_interpolation
            - heredoc
          disabled_mutators:
            - method_body
          ignore:
            - method: Mailer.footer
              mutators:
                - heredoc
        YAML
        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            ["string_interpolation", 3, 3, "Mailer.subject", "\#{name}", "\#{}"],
            ["string_interpolation", 3, 3, "Mailer.subject", "\"Hello, \#{name}!\"", "\"\#{}\""],
            ["string_interpolation", 8, 8, "Mailer.body", "\#{name}", "\#{}"],
            ["string_interpolation", 9, 9, "Mailer.body", "\#{count}", "\#{}"],
            ["heredoc", 8, 10, "Mailer.body", "      Dear \#{name},\n      you have \#{count} messages.\n", ""]
          ],
          list_json["mutations"].map { |m| [m["mutator"], m["start_line"], m["end_line"], m["method_scope"], m["original"], m["replacement"]] }
        )
        assert_equal 5, list_json["ignored"]

        run_json_out, run_json_err, run_json_status = run_cli(["--format", "json"], chdir: dir)
        assert_equal 0, run_json_status.exitstatus, "stderr: #{run_json_err}\nstdout: #{run_json_out}"
        run_json = JSON.parse(run_json_out)
        assert_equal ["killed"] * 5, run_json["mutations"].map { |m| m["status"] }
        assert_equal 5, run_json.dig("summary", "ignored")

        # 4. Branch change with directives, and an uncommitted change inside a heredoc body
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
        YAML
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = mailer_source.sub("  def self.line_count(text)\n", <<~RUBY.gsub(/^(?=.)/, "  "))
          def self.signature(name)
            "-- \#{name}" # rbymtnts:disable string_interpolation -- checked by the template specs
          end

          # rbymtnts:disable heredoc, string_interpolation
          def self.legal
            <<~TEXT
              Copyright \#{Time.now.year}
            TEXT
          end
          # rbymtnts:enable heredoc, string_interpolation

          def self.line_count(text)
        RUBY
        write_file(dir, "lib/mailer.rb", branch_source)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/mailer.rb", branch_source.sub("      Regards\n", "      Regards\n      Ann\n"))

        # --uncommitted --list extracts only the heredoc whose body gained a line (method_body is disabled, so counted as ignored)
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_equal "lib/mailer.rb:15-17 [heredoc] Regards Ann -> \nTotal: 1 mutations (ignored: 1)\n", unc_out

        # --base main --format json runs the branch and uncommitted lines; directive-disabled mutations are ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [["heredoc", 15, "survived"]],
          parsed["mutations"].map { |m| [m["mutator"], m["start_line"], m["status"]] }
        )
        # Ignored: inline directive(2) + block around the heredoc(heredoc 1 + string_interpolation 1) + disabled method_body on changed methods(3) = 7
        assert_equal 7, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_argument_mutators_config_directives_diff_mode_and_unselected_by_default
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        mailer_source = <<~RUBY
          module Mailer
            def self.compose(to, subject = "none", body: "") = [to, subject, body]

            def self.welcome(name)
              compose(name, "Welcome", body: "Hi")
            end
          end
        RUBY
        write_file(dir, "lib/mailer.rb", mailer_source)
        write_file(dir, "lib/legacy/notice.rb", <<~RUBY)
          module Notice
            def self.call(to, subject) = Mailer.compose(to, subject)
          end
        RUBY
        write_file(dir, "test/mailer_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "mailer"
          require "legacy/notice"

          class MailerTest < Minitest::Test
            def test_welcome_addresses_the_recipient
              to, subject, = Mailer.welcome("ann")
              assert_equal ["ann", "Welcome"], [to, subject]
            end

            def test_notice_passes_recipient_and_subject
              assert_equal ["bob", "Hey", ""], Notice.call("bob", "Hey")
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib test/mailer_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - default_argument
            - string_literal
            - array_element_removal
            - collection_empty
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: neither argument mutator is generated nor counted in ignored
        # (ignored: method_body for the 3 defs + default_argument for the 2 defaults + string_literal for "none", "Welcome" and "Hi"
        # + array_element_removal(3) and collection_empty(1) for the returned array)
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        refute_includes def_out, "[argument_"
        assert_includes def_out, "Total: 0 mutations (ignored: 12)"

        # 2. enabled_mutators + path ignore rule for one of them: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - argument_removal
            - argument_swap
          disabled_mutators:
            - method_body
            - default_argument
            - string_literal
            - array_element_removal
            - collection_empty
          ignore:
            - path: lib/legacy
              mutators:
                - argument_swap
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/mailer.rb:5 [argument_removal] name, -> "
        assert_includes list_out, "lib/mailer.rb:5 [argument_swap] name, \"Welcome\" -> \"Welcome\", name"
        assert_includes list_out, "lib/legacy/notice.rb:2 [argument_removal] to, -> "
        refute_includes list_out, "lib/legacy/notice.rb:2 [argument_swap]"
        # Ignored: the 12 default candidates + argument_swap in lib/legacy(1) = 13
        assert_includes list_out, "Total: 6 mutations (ignored: 13)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [2, "argument_removal", "Notice.call", ["  def self.call(to, subject) = Mailer.compose(subject)"]],
            [2, "argument_removal", "Notice.call", ["  def self.call(to, subject) = Mailer.compose(to)"]],
            [5, "argument_removal", "Mailer.welcome", ["    compose(\"Welcome\", body: \"Hi\")"]],
            [5, "argument_removal", "Mailer.welcome", ["    compose(name, body: \"Hi\")"]],
            [5, "argument_removal", "Mailer.welcome", ["    compose(name, \"Welcome\")"]],
            [5, "argument_swap", "Mailer.welcome", ["    compose(\"Welcome\", name, body: \"Hi\")"]]
          ].sort,
          list_json["mutations"].map { |m| [m["start_line"], m["mutator"], m["method_scope"], m["after_lines"]] }.sort
        )
        assert_equal 13, list_json["ignored"]

        # 3. Run (text): the tests check the recipient and subject of welcome, so dropping its body survives
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 6, workers: 1)
        assert_includes run_out, "SURVIVED [argument_removal] lib/mailer.rb:5"
        assert_includes run_out, "    compose(name, \"Welcome\")"
        assert_includes run_out, "Summary: total=6 killed=5 survived=1 timeout=0 ignored=13 score=83.33%"

        # 4. Branch change with an inline directive, and an uncommitted change
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = mailer_source.sub(
          /^end\n\z/,
          "  def self.remind(name) = compose(name, \"Reminder\") # rbymtnts:disable argument_swap -- order is checked by the caller\nend\n"
        )
        write_file(dir, "lib/mailer.rb", branch_source)
        run_git!(dir, "add", ".rbymtnts.yml", "lib/mailer.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/mailer.rb", branch_source.sub(/^end\n\z/, "  def self.farewell(name) = compose(name, \"Bye\")\nend\n"))

        # --uncommitted --list extracts only the new line 8
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "lib/mailer.rb:8 [argument_removal] name, -> "
        assert_includes unc_out, "lib/mailer.rb:8 [argument_removal] , \"Bye\" -> "
        assert_includes unc_out, "lib/mailer.rb:8 [argument_swap] name, \"Bye\" -> \"Bye\", name"
        # Ignored: method_body for farewell + string_literal for "Bye"
        assert_includes unc_out, "Total: 3 mutations (ignored: 2)"

        # --base main --format json runs lines 7-8; the inline-disabled swap on line 7 is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            [7, "argument_removal", "name, ", "survived"],
            [7, "argument_removal", ", \"Reminder\"", "survived"],
            [8, "argument_removal", "name, ", "survived"],
            [8, "argument_removal", ", \"Bye\"", "survived"],
            [8, "argument_swap", "name, \"Bye\"", "survived"]
          ],
          parsed["mutations"].map { |m| [m["start_line"], m["mutator"], m["original"], m["status"]] }
        )
        # Ignored: argument_swap inline(1) + method_body(2) + string_literal(2) = 5
        assert_equal 5, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_symbol_literal_config_directives_diff_mode_and_unselected_by_default
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)

        order_source = <<~RUBY
          module Order
            def self.status(paid) = paid ? :paid : :pending

            def self.kind = :retail
          end
        RUBY
        write_file(dir, "lib/order.rb", order_source)
        write_file(dir, "lib/legacy/flag.rb", <<~RUBY)
          module Flag
            def self.value = :on
          end
        RUBY
        write_file(dir, "test/order_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "order"
          require "legacy/flag"

          class OrderTest < Minitest::Test
            def test_status
              assert_equal :paid, Order.status(true)
              assert_kind_of Symbol, Order.status(false)
            end

            def test_flag
              assert_equal :on, Flag.value
            end
          end
        RUBY
        test_cmd = "#{RbConfig.ruby} -Ilib test/order_test.rb"
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          disabled_mutators:
            - method_body
            - conditional
        YAML
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        # 1. Default config: symbol_literal is neither generated nor counted in ignored
        # (ignored: method_body for the 3 defs + conditional true/false for the ternary)
        def_out, def_err, def_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, def_status.exitstatus, "stderr: #{def_err}"
        refute_includes def_out, "[symbol_literal]"
        assert_includes def_out, "Total: 0 mutations (ignored: 5)"

        # 2. enabled_mutators + path ignore rule: text and JSON list
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          test_command: "#{test_cmd}"
          enabled_mutators:
            - symbol_literal
          disabled_mutators:
            - method_body
            - conditional
          ignore:
            - path: lib/legacy
              mutators:
                - symbol_literal
        YAML
        list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
        assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
        assert_equal "", list_err
        assert_includes list_out, "lib/order.rb:2 [symbol_literal] :paid -> :__rbymtnts__"
        assert_includes list_out, "lib/order.rb:2 [symbol_literal] :pending -> :__rbymtnts__"
        assert_includes list_out, "lib/order.rb:4 [symbol_literal] :retail -> :__rbymtnts__"
        refute_includes list_out, "lib/legacy/flag.rb"
        # Ignored: the 5 default candidates + symbol_literal in lib/legacy(1) = 6
        assert_includes list_out, "Total: 3 mutations (ignored: 6)"

        json_out, json_err, json_status = run_cli(["--list", "--format", "json"], chdir: dir)
        assert_equal 0, json_status.exitstatus, "stderr: #{json_err}"
        list_json = JSON.parse(json_out)
        assert_equal(
          [
            [2, "symbol_literal", "Order.status", ":paid", ["  def self.status(paid) = paid ? :__rbymtnts__ : :pending"]],
            [2, "symbol_literal", "Order.status", ":pending", ["  def self.status(paid) = paid ? :paid : :__rbymtnts__"]],
            [4, "symbol_literal", "Order.kind", ":retail", ["  def self.kind = :__rbymtnts__"]]
          ],
          list_json["mutations"].map { |m| [m["start_line"], m["mutator"], m["method_scope"], m["original"], m["after_lines"]] }
        )
        assert_equal 6, list_json["ignored"]

        # 3. Run (text): the value of status(true) is compared, while status(false) is only checked to be
        # a Symbol and kind is not checked, so those two survive
        run_out, run_err, run_status = run_cli([], chdir: dir)
        assert_equal 1, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
        assert_progress_only_stderr(run_err, expected_total: 3, workers: 1)
        assert_includes run_out, "SURVIVED [symbol_literal] lib/order.rb:2"
        assert_includes run_out, "SURVIVED [symbol_literal] lib/order.rb:4"
        assert_includes run_out, "Summary: total=3 killed=1 survived=2 timeout=0 ignored=6 score=33.33%"

        # 4. Branch change with an inline directive, and an uncommitted change
        run_git!(dir, "checkout", "-b", "feature")
        branch_source = order_source.sub(
          /^end\n\z/,
          "  def self.channel = :web # rbymtnts:disable symbol_literal -- any channel is accepted\nend\n"
        )
        write_file(dir, "lib/order.rb", branch_source)
        run_git!(dir, "add", ".rbymtnts.yml", "lib/order.rb")
        run_git!(dir, "commit", "-m", "add branch lines")

        write_file(dir, "lib/order.rb", branch_source.sub(/^end\n\z/, "  def self.region = %s(east)\nend\n"))

        # --uncommitted --list extracts only the new line 6
        unc_out, unc_err, unc_status = run_cli(["--uncommitted", "--list"], chdir: dir)
        assert_equal 0, unc_status.exitstatus, "stderr: #{unc_err}"
        assert_includes unc_out, "lib/order.rb:6 [symbol_literal] %s(east) -> %s(__rbymtnts__)"
        # Ignored: method_body for region
        assert_includes unc_out, "Total: 1 mutations (ignored: 1)"

        # --base main --format json runs lines 5-6; the inline-disabled symbol on line 5 is ignored
        base_out, base_err, base_status = run_cli(["--base", "main", "--format", "json"], chdir: dir)
        assert_equal 1, base_status.exitstatus, "stderr: #{base_err}\nstdout: #{base_out}"
        parsed = JSON.parse(base_out)
        assert_equal(
          [
            [6, "symbol_literal", "%s(east)", ["  def self.region = %s(__rbymtnts__)"], "survived"]
          ],
          parsed["mutations"].map { |m| [m["start_line"], m["mutator"], m["original"], m["after_lines"], m["status"]] }
        )
        # Ignored: symbol_literal inline(1) + method_body(2)
        assert_equal 3, parsed.dig("summary", "ignored")
      end
    end
  end

  def test_json_exit_info_and_include_output_via_exe_subprocess
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/probe.rb", <<~RUBY)
        class Probe
          def self.fail_code
            true
          end

          def self.fail_signal
            true
          end

          def self.fail_timeout
            true
          end
        end
      RUBY
      write_file(dir, "check.rb", <<~RUBY)
        require_relative "lib/probe"

        unless Probe.fail_code
          $stdout.write("LOAD_ERR:" + ("あ" * 2000) + ":RSPEC_FAILURE")
          $stderr.write("STDERR_HEAD:" + ("😀" * 1500) + ":STDERR_TAIL")
          exit 2
        end

        unless Probe.fail_signal
          $stdout.write("SIG_OUT")
          $stdout.flush
          Process.kill("KILL", Process.pid)
        end

        sleep 4.0 unless Probe.fail_timeout
        exit 0
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} --disable-gems check.rb"
        disabled_mutators:
          - method_body
      YAML

      out_list, err_list, status_list = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_list.exitstatus, "stderr: #{err_list}\nstdout: #{out_list}"
      assert_equal "", err_list
      parsed_list = JSON.parse(out_list)
      refute parsed_list.key?("rbymtnts_version")
      refute parsed_list.key?("file_digests")
      list_ids = parsed_list["mutations"].map { |m| m["id"] }
      assert_equal 3, list_ids.size
      list_ids.each { |id| assert_match(/\A[0-9a-f]{64}\z/, id) }

      # All detected (2 killed + 1 timeout) -> exit 0, score 100.0
      out_default, err_default, status_default = run_cli(["--timeout", "0.5", "--format", "json"], chdir: dir)
      assert_equal 0, status_default.exitstatus, "stderr: #{err_default}\nstdout: #{out_default}"
      parsed_default = JSON.parse(out_default)
      assert_equal Rbymtnts::VERSION, parsed_default["rbymtnts_version"]
      assert_equal(
        {"lib/probe.rb" => Digest::SHA256.hexdigest(File.binread(File.join(dir, "lib/probe.rb")))},
        parsed_default["file_digests"]
      )
      assert_equal list_ids, parsed_default["mutations"].map { |m| m["id"] }
      assert_equal(
        {"total" => 3, "killed" => 2, "survived" => 0, "timeout" => 1, "ignored" => 3, "score" => 100.0},
        parsed_default["summary"]
      )
      by_scope = parsed_default["mutations"].each_with_object({}) { |m, h| h[m["method_scope"]] = m }
      assert_equal ["killed", 2, nil], by_scope.fetch("Probe.fail_code").values_at("status", "exit_status", "termsig")
      assert_equal ["killed", nil, Signal.list["KILL"]], by_scope.fetch("Probe.fail_signal").values_at("status", "exit_status", "termsig")
      assert_equal ["timeout", nil, Signal.list["TERM"]], by_scope.fetch("Probe.fail_timeout").values_at("status", "exit_status", "termsig")
      parsed_default["mutations"].each do |entry|
        refute entry.key?("stdout_excerpt")
        refute entry.key?("stderr_excerpt")
      end

      out_inc, err_inc, status_inc = run_cli(["--timeout", "0.5", "--format", "json", "--include-output"], chdir: dir)
      assert_equal 0, status_inc.exitstatus, "stderr: #{err_inc}\nstdout: #{out_inc}"
      parsed_inc = JSON.parse(out_inc)
      assert_equal parsed_default["summary"], parsed_inc["summary"]
      inc_by_scope = parsed_inc["mutations"].each_with_object({}) { |m, h| h[m["method_scope"]] = m }
      fail_code = inc_by_scope.fetch("Probe.fail_code")
      assert_operator fail_code["stdout_excerpt"].bytesize, :<=, 4096
      assert fail_code["stdout_excerpt"].start_with?("LOAD_ERR:")
      assert_includes fail_code["stdout_excerpt"], Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
      assert fail_code["stdout_excerpt"].end_with?(":RSPEC_FAILURE")
      assert_operator fail_code["stderr_excerpt"].bytesize, :<=, 4096
      assert fail_code["stderr_excerpt"].start_with?("STDERR_HEAD:")
      assert fail_code["stderr_excerpt"].end_with?(":STDERR_TAIL")
      assert_equal "SIG_OUT", inc_by_scope.fetch("Probe.fail_signal")["stdout_excerpt"]
      assert_equal "", inc_by_scope.fetch("Probe.fail_signal")["stderr_excerpt"]
      assert_equal "", inc_by_scope.fetch("Probe.fail_timeout")["stdout_excerpt"]
      assert_equal "", inc_by_scope.fetch("Probe.fail_timeout")["stderr_excerpt"]
    end
  end

  def test_local_vendor_bundle_resolves_via_test_command_without_modifying_original_tree
    Dir.mktmpdir do |tmp_root|
      fake_home = File.join(tmp_root, "home")
      dir = File.join(tmp_root, "app")
      FileUtils.mkdir_p(fake_home)
      FileUtils.mkdir_p(dir)
      isolated_env = {"HOME" => fake_home}
      ruby_cmd = Shellwords.escape(RbConfig.ruby)
      bundle_exec_test = "#{ruby_cmd} -S bundle exec #{ruby_cmd} test/calc_test.rb"

      build_local_gem(dir, "vendor_only_dep", "0.1.0", "module VendorOnlyDep; def self.scale(x); x * 2; end; end\n", env: isolated_env)
      build_local_gem(dir, "prod_only_dep", "0.1.0", "module ProdOnlyDep; end\n", env: isolated_env)

      write_file(dir, "Gemfile", <<~GEMFILE)
        source "https://rubygems.org"
        gem "vendor_only_dep", "0.1.0"
        group :production do
          gem "prod_only_dep", "0.1.0"
        end
      GEMFILE

      write_file(dir, "lib/calc.rb", <<~RUBY)
        require "vendor_only_dep"

        class Calc
          def self.compute(a, b)
            VendorOnlyDep.scale(a + b)
          end
        end
      RUBY

      write_file(dir, "test/calc_test.rb", <<~RUBY)
        $LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
        require "calc"

        raise "expected 10" unless Calc.compute(2, 3) == 10
        raise "expected 0" unless Calc.compute(0, 0) == 0
      RUBY

      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: #{bundle_exec_test}
        paths:
          - lib/calc.rb
      YAML

      bundle_cmd = [RbConfig.ruby, "-S", "bundle"]
      run_unbundled_cmd!([*bundle_cmd, "config", "set", "--local", "path", "vendor/bundle"], chdir: dir, env: isolated_env)
      run_unbundled_cmd!([*bundle_cmd, "config", "set", "--local", "without", "production"], chdir: dir, env: isolated_env)
      run_unbundled_cmd!([*bundle_cmd, "install", "--local"], chdir: dir, env: isolated_env)

      before = snapshot_tree(dir)

      _out, fail_err, fail_status = run_cli([], chdir: dir, env: isolated_env)
      assert_equal 2, fail_status.exitstatus, "stderr: #{fail_err}"
      assert_includes fail_err, "vendor_only_dep"

      vendor_bundle_dir = File.join(dir, "vendor/bundle")
      dot_bundle_dir = File.join(dir, ".bundle")
      begin
        set_tree_writable(vendor_bundle_dir, writable: false)
        set_tree_writable(dot_bundle_dir, writable: false)
        test_cmd = 'BUNDLE_PATH="${APP_ROOT:?Set APP_ROOT to the project root}/vendor/bundle" ' \
          "BUNDLE_WITHOUT=production #{bundle_exec_test}"
        out, err, status = run_cli(
          ["-j", "2", "--test-command", test_cmd],
          chdir: dir,
          env: isolated_env.merge("APP_ROOT" => dir)
        )
        assert_equal 0, status.exitstatus, "stderr: #{err}\nstdout: #{out}"
        assert_includes out, "Summary: total=3 killed=3 survived=0 timeout=0 ignored=0 score=100.00%"
      ensure
        begin
          set_tree_writable(vendor_bundle_dir, writable: true)
        ensure
          set_tree_writable(dot_bundle_dir, writable: true)
        end
      end

      assert_equal before, snapshot_tree(dir), "Original vendor/bundle and .bundle/config must remain unchanged"
    end
  end

  def test_output_jsonl_preserves_completed_mutations_on_sigint_and_sigterm
    [
      {signal: "INT", jobs: 1},
      {signal: "TERM", jobs: 2}
    ].each do |scenario|
      signal_name = scenario[:signal]
      jobs = scenario[:jobs]

      Dir.mktmpdir do |dir|
        target_source = <<~RUBY
          class Target
            def self.fast_one
              true
            end

            def self.slow_one
              true
            end

            def self.slow_two
              true
            end
          end
        RUBY
        write_file(dir, "lib/target.rb", target_source)
        write_file(dir, ".rbymtnts.yml", <<~YAML)
          disabled_mutators:
            - method_body
        YAML

        ready_marker = File.join(dir, "slow_started.marker")
        jsonl_path = File.join(dir, "results.jsonl")
        write_file(dir, "check.rb", <<~RUBY)
          require_relative "lib/target"

          exit 1 unless Target.fast_one

          if !Target.slow_one || !Target.slow_two
            File.write(#{ready_marker.inspect}, Process.pid.to_s)
            sleep 15.0
            exit 1
          end

          exit 0
        RUBY

        test_cmd = "#{RbConfig.ruby} --disable-gems check.rb"
        out_r, out_w = IO.pipe
        err_r, err_w = IO.pipe
        pid = nil
        wait_thread = nil

        begin
          pid = Process.spawn(
            RbConfig.ruby,
            EXE_PATH,
            "--test-command",
            test_cmd,
            "-j",
            jobs.to_s,
            "--timeout",
            "20",
            "--output-jsonl",
            jsonl_path,
            chdir: dir,
            in: File::NULL,
            out: out_w,
            err: err_w
          )
          wait_thread = Process.detach(pid)
          out_w.close
          err_w.close

          stdout_thread = Thread.new { out_r.read }
          stderr_thread = Thread.new { err_r.read }

          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10.0
          ready = false
          while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
            if File.exist?(ready_marker) && File.exist?(jsonl_path)
              content = File.binread(jsonl_path)
              parsed_so_far = content.lines.select { |l| l.end_with?("\n") }.map { |l| JSON.parse(l) }
              if parsed_so_far.any? { |r| r["type"] == "mutation" && r["method_scope"] == "Target.fast_one" }
                ready = true
                break
              end
            end
            sleep 0.02
          end

          assert ready, "Expected fast_one mutation to flush to JSONL and slow mutation to start before SIG#{signal_name}"

          Process.kill(signal_name, pid)
          assert wait_thread.join(10.0), "CLI process must exit promptly after SIG#{signal_name}"
          status = wait_thread.value
          stdout_text = stdout_thread.value
          stderr_text = stderr_thread.value

          assert_equal(
            128 + Signal.list.fetch(signal_name),
            status.exitstatus,
            "stderr: #{stderr_text}\nstdout: #{stdout_text}"
          )
          assert_equal "", stdout_text

          raw = File.binread(jsonl_path)
          assert raw.end_with?("\n"), "JSONL file must end with a newline after SIG#{signal_name}"
          records = raw.lines.map { |line| JSON.parse(line) }

          assert_equal(
            {
              "type" => "header",
              "schema_version" => 1,
              "rbymtnts_version" => Rbymtnts::VERSION,
              "file_digests" => {"lib/target.rb" => Digest::SHA256.hexdigest(target_source)}
            },
            records.first
          )
          refute records.any? { |r| r["type"] == "summary" }, "Interrupted run must not emit summary"

          mutation_records = records[1..]
          assert_equal ["Target.fast_one"], mutation_records.map { |r| r["method_scope"] }
          fast_record = mutation_records.first
          assert_equal "mutation", fast_record["type"]
          assert_match(/\A[0-9a-f]{64}\z/, fast_record["id"])
          assert_equal "lib/target.rb", fast_record["file_path"]
          assert_equal "boolean", fast_record["mutator"]
          assert_equal "killed", fast_record["status"]
          assert_equal 1, fast_record["exit_status"]
          assert_nil fast_record["termsig"]
          assert_kind_of Float, fast_record["duration"]
        ensure
          if pid && wait_thread&.alive?
            begin
              Process.kill("KILL", pid)
            rescue Errno::ESRCH
              nil
            end
            wait_thread.join(2.0)
          end
          [out_r, out_w, err_r, err_w].each { |io| io.close unless io.closed? }
        end
      end
    end
  end

  def test_e2e_line_range_and_only_ids_file_via_stdin_and_errors
    with_sample_project(include_untested_flag: true) do |dir|
      # 1. List only lines 1-8 (Sample.classify, excluding untested_flag on lines 10-12)
      list_out, list_err, list_status = run_cli(["--list", "--format", "json", "lib/sample.rb:1-8"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      listed = JSON.parse(list_out)["mutations"]
      assert listed.any?
      assert_equal ["Sample.classify"], listed.map { |m| m["method_scope"] }.uniq

      # 2. Re-run one specific mutation ID via real subprocess stdin ('--only-ids-file -') plus an unmatched ID
      picked = listed.first
      unmatched_id = "f" * 64
      stdin_payload = "# pinpoint rerun\n#{picked["id"]}\n#{unmatched_id}\n"
      run_out, run_err, run_status = Open3.capture3(
        RbConfig.ruby,
        EXE_PATH,
        "--format",
        "json",
        "--only-ids-file",
        "-",
        "lib/sample.rb:1-8",
        chdir: dir,
        stdin_data: stdin_payload
      )
      assert_equal 0, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
      parsed_run = JSON.parse(run_out)
      assert_equal [picked["id"]], parsed_run["mutations"].map { |m| m["id"] }
      assert_equal 1, parsed_run.dig("summary", "killed")
      assert_includes run_err, "Warning: 1 mutation ID from --only-ids-file did not match any active mutation."

      # 3. Invalid line range and invalid stdin ID exit with status 2
      bad_range_out, bad_range_err, bad_range_status = run_cli(["--list", "lib/sample.rb:10-5"], chdir: dir)
      assert_equal 2, bad_range_status.exitstatus
      assert_equal "", bad_range_out
      assert_match(/Error:.*start line > end line/, bad_range_err)

      bad_stdin_out, bad_stdin_err, bad_stdin_status = Open3.capture3(
        RbConfig.ruby,
        EXE_PATH,
        "--list",
        "--only-ids-file",
        "-",
        chdir: dir,
        stdin_data: "not-a-valid-id\n"
      )
      assert_equal 2, bad_stdin_status.exitstatus
      assert_equal "", bad_stdin_out
      assert_match(/Error:.*Invalid mutation ID at -:1:/, bad_stdin_err)
    end
  end

  def test_e2e_show_ignored_and_concern_method_scope
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/trackable.rb", <<~RUBY)
        module Trackable
          extend ActiveSupport::Concern

          included do
            def tracked?
              true
            end

            def self.dynamic_class_helper
              true
            end
          end

          class_methods do
            def track_label
              "v1" # rbymtnts:disable string_literal -- constant tag
            end

            def active_class_flag
              true
            end
          end
        end
      RUBY
      write_file(dir, "lib/item.rb", <<~RUBY)
        class Item
          include Trackable
        end
      RUBY
      write_file(dir, "support/active_support/concern.rb", File.read(CONCERN_STUB_PATH))
      write_file(dir, "test/item_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "active_support/concern"
        require "trackable"
        require "item"

        class ItemTest < Minitest::Test
          def test_item
            assert_equal true, Item.new.tracked?
            assert_equal true, Item.dynamic_class_helper
            assert_equal "v1", Item.track_label
            assert_equal true, Item.active_class_flag
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:support:test test/item_test.rb"
        disabled_mutators:
          - mixin_removal
        ignore:
          - method: Trackable#tracked?
          - method: Trackable.track_label
            mutators:
              - method_body
      YAML

      # 1. --show-ignored with text format is rejected with exit 2
      out_err, err_err, status_err = run_cli(["--show-ignored"], chdir: dir)
      assert_equal 2, status_err.exitstatus
      assert_equal "", out_err
      assert_match(/--show-ignored is only supported with --format json/, err_err)

      out_lerr, err_lerr, status_lerr = run_cli(["--list", "--show-ignored"], chdir: dir)
      assert_equal 2, status_lerr.exitstatus
      assert_equal "", out_lerr
      assert_match(/--show-ignored is only supported with --format json/, err_lerr)

      # 2. Without --show-ignored, JSON omits ignored_mutations
      out_plain, err_plain, status_plain = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_plain.exitstatus, "stderr: #{err_plain}"
      plain_json = JSON.parse(out_plain)
      refute plain_json.key?("ignored_mutations")

      # 3. --list --format json --show-ignored
      out_list, err_list, status_list = run_cli(["--list", "--format", "json", "--show-ignored"], chdir: dir)
      assert_equal 0, status_list.exitstatus, "stderr: #{err_list}"
      assert_equal "", err_list
      list_json = JSON.parse(out_list)
      assert_equal list_json["ignored"], list_json["ignored_mutations"].size

      # Active mutations include included `def self.dynamic_class_helper` (method_scope: nil) and `Trackable.active_class_flag`
      assert_equal(
        [
          ["method_body", nil],
          ["boolean", nil],
          ["method_body", "Trackable.active_class_flag"],
          ["boolean", "Trackable.active_class_flag"]
        ],
        list_json["mutations"].map { |m| [m["mutator"], m["method_scope"]] }
      )

      # Ignored mutations match disabled_mutator, config_ignore (rules 0 & 1), and inline_directive with reason
      assert_equal(
        [
          ["lib/item.rb", "mixin_removal", nil, "disabled_mutator", nil, nil, nil],
          ["lib/trackable.rb", "mixin_removal", nil, "disabled_mutator", nil, nil, nil],
          ["lib/trackable.rb", "method_body", "Trackable#tracked?", "config_ignore", nil, 0, nil],
          ["lib/trackable.rb", "boolean", "Trackable#tracked?", "config_ignore", nil, 0, nil],
          ["lib/trackable.rb", "method_body", "Trackable.track_label", "config_ignore", nil, 1, nil],
          ["lib/trackable.rb", "string_literal", "Trackable.track_label", "inline_directive", "constant tag", nil, 16]
        ],
        list_json["ignored_mutations"].map do |m|
          [m["file_path"], m["mutator"], m["method_scope"], m["ignore_source"], m["ignore_reason"], m["ignore_rule_index"], m["directive_line"]]
        end
      )

      # 4. Full execution --format json --show-ignored
      out_run, err_run, status_run = run_cli(["--format", "json", "--show-ignored"], chdir: dir)
      assert_equal 0, status_run.exitstatus, "stderr: #{err_run}\nstdout: #{out_run}"
      run_json = JSON.parse(out_run)
      assert_equal 4, run_json.dig("summary", "total")
      assert_equal 4, run_json.dig("summary", "killed")
      assert_equal 6, run_json.dig("summary", "ignored")
      assert_equal list_json["ignored_mutations"], run_json["ignored_mutations"]
    end
  end

  def test_promoted_default_mutators_and_optional_rails_association_dependent_via_cli_subprocess
    Dir.mktmpdir do |dir|
      write_file(dir, "app/models/account.rb", <<~RUBY)
        class Account < ApplicationRecord
          has_many :tokens, dependent: :destroy
          normalizes :handle, with: ->(h) { h.strip }
          validates :handle, uniqueness: { scope: :domain }, on: :create
          before_validation :prepare_handle, on: :create

          def self.recent_active(rel, ready, allowed)
            return [] unless ready && allowed && (1..5).cover?(2)

            rel.unscoped.where.not(revoked: true).order(id: :desc).limit(3)
          end
        end
      RUBY

      write_file(dir, "app/controllers/api/tokens_controller.rb", <<~RUBY)
        class Api::TokensController < Api::BaseController
          before_action :require_scope!, only: :create

          def create
            render json: { expires_at: 3.days.from_now }, status: :created
          end
        end
      RUBY

      out_list, err_list, status_list = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_list.exitstatus, "stderr: #{err_list}\nstdout: #{out_list}"
      assert_equal "", err_list
      default_json = JSON.parse(out_list)
      assert_equal 0, default_json["ignored"]
      default_mutator_set = default_json.fetch("mutations").map { |m| m["mutator"] }.uniq

      promoted_nine = %w[
        logical_side_removal
        range_boundary
        time_direction
        rails_normalizes_removal
        rails_ar_order
        rails_ar_query
        rails_validation_option
        rails_callback_option
        rails_http_status
      ]
      promoted_nine.each do |name|
        assert_includes default_mutator_set, name
      end
      refute_includes default_mutator_set, "rails_association_dependent"

      disabled_unrelated = (Rbymtnts::Mutators::DEFAULT_NAMES - promoted_nine).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        enabled_mutators:
          - rails_association_dependent
        disabled_mutators:
        #{disabled_unrelated.chomp}
      YAML

      out_opt, err_opt, status_opt = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_opt.exitstatus, "stderr: #{err_opt}\nstdout: #{out_opt}"
      opt_json = JSON.parse(out_opt)
      opt_mutator_set = opt_json.fetch("mutations").map { |m| m["mutator"] }.uniq
      assert_equal (promoted_nine + ["rails_association_dependent"]).sort, opt_mutator_set.sort
    end
  end

  def test_lexical_scope_relaxation_and_guards_via_cli
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/classifier.rb", <<~RUBY)
        class Classifier
          def self.label(code)
            result = nil
            case code
            when 1 then result = :one
            when 2 then result = :two
            end
            result
          end

          def self.combine(a, b)
            [a, b]
          end

          def self.pick(a, items)
            [
              combine(a, (x = 1; x + 2)),
              combine(y = 1, y),
              combine(items.map { z }, z = 1)
            ]
          end

          def self.z
            9
          end
        end
      RUBY

      write_file(dir, "test/classifier_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "classifier"

        class ClassifierTest < Minitest::Test
          def test_label
            assert_equal :one, Classifier.label(1)
            assert_equal :two, Classifier.label(2)
            assert_nil Classifier.label(3)
          end

          def test_pick
            assert_equal [[10, 3], [1, 1], [[9], 1]], Classifier.pick(10, [1])
          end
        end
      RUBY

      disabled = (Rbymtnts::Mutators::DEFAULT_NAMES - %w[case_branch]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/classifier_test.rb"
        enabled_mutators:
          - argument_swap
        disabled_mutators:
        #{disabled.chomp}
      YAML

      list_out, list_err, list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}\nstdout: #{list_out}"
      muts = JSON.parse(list_out).fetch("mutations")
      assert_equal(
        [
          ["case_branch", "when 1 then result = :one"],
          ["case_branch", "when 2 then result = :two"],
          ["argument_swap", "a, (x = 1; x + 2)"]
        ],
        muts.map { |m| [m["mutator"], m["original"]] }
      )

      run_out, run_err, run_status = run_cli([], chdir: dir)
      assert_equal 0, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
      assert_match(/Summary: total=3 killed=3 survived=0 timeout=0 ignored=\d+ score=100\.00%/, run_out)
    end
  end

  def test_enclosing_block_implicit_parameter_unification_via_cli
    Dir.mktmpdir do |dir|
      if RUBY_VERSION >= "3.4"
        write_file(dir, "lib/mapper.rb", <<~RUBY)
          class Mapper
            def self.build(items, pairs, log)
              a = items.map { log.push(it); { id: it } }
              b = items.map { { id: it } }
              c = pairs.map { log.push(_1); { a: _1, b: _2 } }
              d = items.map { log.push(it); [1].each { log.push(it) }; :ok }
              [a, b, c, d]
            end
          end
        RUBY

        write_file(dir, "test/mapper_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "mapper"

          class MapperTest < Minitest::Test
            def test_build
              log = []
              result = Mapper.build([10], [[1, 2]], log)
              assert_equal [[{ id: 10 }], [{ id: 10 }], [{ a: 1, b: 2 }], [:ok]], result
              assert_equal [10, 1, 10, 1], log
            end
          end
        RUBY
      else
        write_file(dir, "lib/mapper.rb", <<~RUBY)
          class Mapper
            def self.build(items, pairs, log)
              a = items.map { log.push(_1); { id: _1 } }
              b = items.map { { id: _1 } }
              c = pairs.map { log.push(_1); { a: _1, b: _2 } }
              [a, b, c]
            end
          end
        RUBY

        write_file(dir, "test/mapper_test.rb", <<~RUBY)
          require "minitest/autorun"
          require "mapper"

          class MapperTest < Minitest::Test
            def test_build
              log = []
              result = Mapper.build([10], [[1, 2]], log)
              assert_equal [[{ id: 10 }], [{ id: 10 }], [{ a: 1, b: 2 }]], result
              assert_equal [10, 1], log
            end
          end
        RUBY
      end

      disabled = (Rbymtnts::Mutators::DEFAULT_NAMES - %w[hash_element_removal collection_empty statement_removal]).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/mapper_test.rb"
        disabled_mutators:
        #{disabled.chomp}
      YAML

      list_out, list_err, list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}\nstdout: #{list_out}"
      muts = JSON.parse(list_out).fetch("mutations")

      if RUBY_VERSION >= "3.4"
        assert_equal(
          [
            ["statement_removal", "log.push(it)"],
            ["statement_removal", "log.push(_1)"],
            ["statement_removal", "[1].each { log.push(it) }"],
            ["collection_empty", "{ id: it }"],
            ["hash_element_removal", "a: _1, "],
            ["collection_empty", "[1]"],
            ["collection_empty", "[a, b, c, d]"]
          ],
          muts.map { |m| [m["mutator"], m["original"]] }
        )
        expected_total = 7
      else
        assert_equal(
          [
            ["statement_removal", "log.push(_1)"],
            ["statement_removal", "log.push(_1)"],
            ["collection_empty", "{ id: _1 }"],
            ["hash_element_removal", "a: _1, "],
            ["collection_empty", "[a, b, c]"]
          ],
          muts.map { |m| [m["mutator"], m["original"]] }
        )
        expected_total = 5
      end

      run_out, run_err, run_status = run_cli([], chdir: dir)
      assert_equal 0, run_status.exitstatus, "stderr: #{run_err}\nstdout: #{run_out}"
      assert_match(/Summary: total=#{expected_total} killed=#{expected_total} survived=0 timeout=0 ignored=\d+ score=100\.00%/, run_out)
    end
  end

  def test_cli_default_block_body_list_json_ignore_directives_and_execution
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/notifier.rb", <<~RUBY)
        class Notifier
          def self.broadcast(items, log)
            items.each { |item| log << item }
          end

          def self.audited(items, log)
            items.each { |item| log << item } # rbymtnts:disable block_body -- covered elsewhere
          end

          def self.skipped_by_rule(items, log)
            items.each { |item| log << item }
          end

          def self.untested_side_effect(items, log)
            items.each { |item| log << item }
            items.size
          end
        end
      RUBY

      write_file(dir, "test/notifier_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "notifier"

        class NotifierTest < Minitest::Test
          def test_broadcast_records_items
            log = []
            Notifier.broadcast([:a, :b], log)
            assert_equal [:a, :b], log
          end

          def test_untested_side_effect_checks_only_return_value
            log = []
            assert_equal 2, Notifier.untested_side_effect([:a, :b], log)
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/notifier_test.rb"

      # 1. Default config enables block_body without enabled_mutators, applies ignore method: and inline directive,
      #    kills tested side-effect block, and detects surviving untested side-effect block
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - statement_removal
        ignore:
          - method: Notifier.skipped_by_rule
            mutators:
              - block_body
      YAML

      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      assert_includes list_out, "lib/notifier.rb:3 [block_body] log << item -> nil"
      assert_includes list_out, "lib/notifier.rb:15 [block_body] log << item -> nil"
      assert_includes list_out, "Total: 2 mutations (ignored: 7)"

      json_list_out, json_list_err, json_list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, json_list_status.exitstatus, "stderr: #{json_list_err}"
      json_list = JSON.parse(json_list_out)
      assert_equal 2, json_list["total"]
      assert_equal 7, json_list["ignored"]
      assert_equal(
        [
          ["Notifier.broadcast", "block_body", "log << item", "nil"],
          ["Notifier.untested_side_effect", "block_body", "log << item", "nil"]
        ],
        json_list["mutations"].map { |m| [m["method_scope"], m["mutator"], m["original"], m["replacement"]] }
      )

      json_run_out, json_run_err, json_run_status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 1, json_run_status.exitstatus, "stderr: #{json_run_err}\nstdout: #{json_run_out}"
      json_run = JSON.parse(json_run_out)
      assert_equal(
        {"total" => 2, "killed" => 1, "survived" => 1, "timeout" => 0, "ignored" => 7, "score" => 50.0},
        json_run["summary"]
      )
      assert_equal(
        [["Notifier.broadcast", "killed"], ["Notifier.untested_side_effect", "survived"]],
        json_run["mutations"].map { |m| [m["method_scope"], m["status"]] }
      )

      # 2. Disabling block_body suppresses all block_body mutations
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - block_body
          - statement_removal
      YAML
      dis_list_out, dis_list_err, dis_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, dis_list_status.exitstatus, "stderr: #{dis_list_err}"
      refute_includes dis_list_out, "[block_body]"
      assert_includes dis_list_out, "Total: 0 mutations (ignored: 9)"

      # 3. Ignoring the untested method results in 100% kill score and exit 0
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - statement_removal
        ignore:
          - method: Notifier.skipped_by_rule
            mutators:
              - block_body
          - method: Notifier.untested_side_effect
            mutators:
              - block_body
      YAML
      pass_out, pass_err, pass_status = run_cli([], chdir: dir)
      assert_equal 0, pass_status.exitstatus, "stderr: #{pass_err}\nstdout: #{pass_out}"
      assert_includes pass_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=8 score=100.00%"
    end
  end

  def test_cli_default_default_argument_list_json_ignore_directives_and_execution
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/formatter.rb", <<~RUBY)
        class Formatter
          def self.format(value, prefix: "[info]")
            "\#{prefix} \#{value}"
          end

          def self.audited(value = "anon") # rbymtnts:disable default_argument -- covered via integration
            value
          end

          def self.skipped_by_rule(value = "skip")
            value
          end

          def self.untested_default(value = "fallback")
            value
          end
        end
      RUBY

      write_file(dir, "test/formatter_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "formatter"

        class FormatterTest < Minitest::Test
          def test_format_uses_default_prefix
            assert_equal "[info] ok", Formatter.format("ok")
          end

          def test_untested_default_always_passes_value
            assert_equal "custom", Formatter.untested_default("custom")
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/formatter_test.rb"

      # 1. Default config enables default_argument without enabled_mutators, applies ignore method: and inline directive,
      #    kills tested omitted-argument path, and detects surviving untested default
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - string_literal
          - string_interpolation
        ignore:
          - method: Formatter.skipped_by_rule
            mutators:
              - default_argument
      YAML

      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      assert_includes list_out, 'lib/formatter.rb:2 [default_argument] "[info]" -> '
      assert_includes list_out, 'lib/formatter.rb:14 [default_argument] = "fallback" -> '
      assert_includes list_out, "Total: 2 mutations (ignored: 13)"

      json_list_out, json_list_err, json_list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, json_list_status.exitstatus, "stderr: #{json_list_err}"
      json_list = JSON.parse(json_list_out)
      assert_equal 2, json_list["total"]
      assert_equal 13, json_list["ignored"]
      assert_equal(
        [
          ["Formatter.format", "default_argument", ' "[info]"', ""],
          ["Formatter.untested_default", "default_argument", ' = "fallback"', ""]
        ],
        json_list["mutations"].map { |m| [m["method_scope"], m["mutator"], m["original"], m["replacement"]] }
      )

      json_run_out, json_run_err, json_run_status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 1, json_run_status.exitstatus, "stderr: #{json_run_err}\nstdout: #{json_run_out}"
      json_run = JSON.parse(json_run_out)
      assert_equal(
        {"total" => 2, "killed" => 1, "survived" => 1, "timeout" => 0, "ignored" => 13, "score" => 50.0},
        json_run["summary"]
      )
      assert_equal(
        [["Formatter.format", "killed"], ["Formatter.untested_default", "survived"]],
        json_run["mutations"].map { |m| [m["method_scope"], m["status"]] }
      )

      # 2. Disabling default_argument suppresses all default_argument mutations
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - default_argument
          - string_literal
          - string_interpolation
      YAML
      dis_list_out, dis_list_err, dis_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, dis_list_status.exitstatus, "stderr: #{dis_list_err}"
      refute_includes dis_list_out, "[default_argument]"
      assert_includes dis_list_out, "Total: 0 mutations (ignored: 15)"

      # 3. Ignoring the untested method results in 100% kill score and exit 0
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - string_literal
          - string_interpolation
        ignore:
          - method: Formatter.skipped_by_rule
            mutators:
              - default_argument
          - method: Formatter.untested_default
            mutators:
              - default_argument
      YAML
      pass_out, pass_err, pass_status = run_cli([], chdir: dir)
      assert_equal 0, pass_status.exitstatus, "stderr: #{pass_err}\nstdout: #{pass_out}"
      assert_includes pass_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=14 score=100.00%"
    end
  end

  def test_cli_optional_method_chain_removal_list_json_ignore_directives_and_execution
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/normalizer.rb", <<~RUBY)
        class Normalizer
          def self.clean(value)
            value.strip
          end

          def self.audited(value)
            value.strip # rbymtnts:disable method_chain_removal -- verified via integration
          end

          def self.skipped_by_rule(value)
            value.downcase
          end

          def self.untested_chain(items)
            items.compact
          end
        end
      RUBY

      write_file(dir, "test/normalizer_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "normalizer"

        class NormalizerTest < Minitest::Test
          def test_clean_trims_whitespace
            assert_equal "ok", Normalizer.clean("  ok  ")
          end

          def test_untested_chain_only_passes_compact_input
            assert_equal [1, 2], Normalizer.untested_chain([1, 2])
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/normalizer_test.rb"

      # 1. Default config without enabled_mutators omits method_chain_removal and does not count it as ignored
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
      YAML
      def_list_out, def_list_err, def_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, def_list_status.exitstatus, "stderr: #{def_list_err}"
      assert_equal "", def_list_err
      refute_includes def_list_out, "[method_chain_removal]"
      assert_includes def_list_out, "Total: 0 mutations (ignored: 4)"

      # 2. Enabling method_chain_removal exposes it in --list / --format json, applies ignore method: and inline directive,
      #    kills tested chain removal, and detects surviving untested chain removal
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - method_chain_removal
        disabled_mutators:
          - method_body
        ignore:
          - method: Normalizer.skipped_by_rule
            mutators:
              - method_chain_removal
      YAML

      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      assert_includes list_out, "lib/normalizer.rb:3 [method_chain_removal] .strip -> "
      assert_includes list_out, "lib/normalizer.rb:15 [method_chain_removal] .compact -> "
      assert_includes list_out, "Total: 2 mutations (ignored: 6)"

      json_list_out, json_list_err, json_list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, json_list_status.exitstatus, "stderr: #{json_list_err}"
      json_list = JSON.parse(json_list_out)
      assert_equal 2, json_list["total"]
      assert_equal 6, json_list["ignored"]
      assert_equal(
        [
          ["Normalizer.clean", "method_chain_removal", ".strip", ""],
          ["Normalizer.untested_chain", "method_chain_removal", ".compact", ""]
        ],
        json_list["mutations"].map { |m| [m["method_scope"], m["mutator"], m["original"], m["replacement"]] }
      )

      json_run_out, json_run_err, json_run_status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 1, json_run_status.exitstatus, "stderr: #{json_run_err}\nstdout: #{json_run_out}"
      json_run = JSON.parse(json_run_out)
      assert_equal(
        {"total" => 2, "killed" => 1, "survived" => 1, "timeout" => 0, "ignored" => 6, "score" => 50.0},
        json_run["summary"]
      )
      assert_equal(
        [["Normalizer.clean", "killed"], ["Normalizer.untested_chain", "survived"]],
        json_run["mutations"].map { |m| [m["method_scope"], m["status"]] }
      )

      # 3. Ignoring the untested method results in 100% kill score and exit 0
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        enabled_mutators:
          - method_chain_removal
        disabled_mutators:
          - method_body
        ignore:
          - method: Normalizer.skipped_by_rule
            mutators:
              - method_chain_removal
          - method: Normalizer.untested_chain
            mutators:
              - method_chain_removal
      YAML
      pass_out, pass_err, pass_status = run_cli([], chdir: dir)
      assert_equal 0, pass_status.exitstatus, "stderr: #{pass_err}\nstdout: #{pass_out}"
      assert_includes pass_out, "Summary: total=1 killed=1 survived=0 timeout=0 ignored=7 score=100.00%"
    end
  end

  def test_cli_default_rescue_removal_mutators_list_json_scopes_directives_and_execution
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/resilient.rb", <<~RUBY)
        class Resilient
          def self.fetch(kind)
            case kind
            when :zero then raise ZeroDivisionError
            when :arg then raise ArgumentError
            end
            :ok
          rescue ZeroDivisionError, ArgumentError
            :fallback
          end

          def self.disabled_by_comment
            raise ZeroDivisionError
          rescue ZeroDivisionError, ArgumentError # rbymtnts:disable rescue_exception_removal, rescue_clause_removal -- intentional
            nil
          end

          def self.tested_swallow(flag)
            raise ArgumentError if flag
            :ok
          rescue ArgumentError
            nil
          end

          def self.untested_swallow(flag)
            raise ArgumentError if flag
            :ok
          rescue ArgumentError
          end
        end
      RUBY

      write_file(dir, "lib/boot.rb", <<~RUBY)
        module Boot
          :boot
        rescue LoadError, NameError
          nil
        end
      RUBY

      write_file(dir, "test/resilient_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "resilient"
        require "boot"

        class ResilientTest < Minitest::Test
          def test_fetch_catches_both_errors
            assert_equal :ok, Resilient.fetch(:none)
            assert_equal :fallback, Resilient.fetch(:zero)
            assert_equal :fallback, Resilient.fetch(:arg)
          end

          def test_tested_swallow_catches_argument_error
            assert_equal :ok, Resilient.tested_swallow(false)
            assert_nil Resilient.tested_swallow(true)
          end

          def test_untested_swallow_never_raises
            assert_equal :ok, Resilient.untested_swallow(false)
          end
        end
      RUBY

      test_cmd = "#{RbConfig.ruby} -Ilib:test test/resilient_test.rb"

      # 1. Default config enables both rescue_exception_removal and rescue_clause_removal (non-target rescue_body clauses only),
      #    exposing method_scope: nil for module body and method_scope for methods, and applying inline directives
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - rescue_body
          - case_branch
          - conditional
          - statement_removal
      YAML

      list_out, list_err, list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, list_status.exitstatus, "stderr: #{list_err}"
      assert_equal "", list_err
      assert_includes list_out, "[rescue_exception_removal]"
      assert_includes list_out, "[rescue_clause_removal]"
      refute_includes list_out, "lib/resilient.rb:14"

      json_list_out, json_list_err, json_list_status = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, json_list_status.exitstatus, "stderr: #{json_list_err}"
      json_list = JSON.parse(json_list_out)
      assert_equal 7, json_list["total"]
      assert_equal 16, json_list["ignored"]
      assert_equal(
        [
          ["lib/boot.rb", nil, "rescue_clause_removal", 3],
          ["lib/boot.rb", nil, "rescue_exception_removal", 3],
          ["lib/boot.rb", nil, "rescue_exception_removal", 3],
          ["lib/resilient.rb", "Resilient.fetch", "rescue_exception_removal", 8],
          ["lib/resilient.rb", "Resilient.fetch", "rescue_exception_removal", 8],
          ["lib/resilient.rb", "Resilient.tested_swallow", "rescue_clause_removal", 21],
          ["lib/resilient.rb", "Resilient.untested_swallow", "rescue_clause_removal", 28]
        ],
        json_list["mutations"].map { |m| [m["file_path"], m["method_scope"], m["mutator"], m["start_line"]] }
      )

      # 2. Disabling both suppresses them completely
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - rescue_body
          - rescue_exception_removal
          - rescue_clause_removal
          - case_branch
          - conditional
          - statement_removal
      YAML
      dis_list_out, dis_list_err, dis_list_status = run_cli(["--list"], chdir: dir)
      assert_equal 0, dis_list_status.exitstatus, "stderr: #{dis_list_err}"
      refute_includes dis_list_out, "[rescue_exception_removal]"
      refute_includes dis_list_out, "[rescue_clause_removal]"
      assert_includes dis_list_out, "Total: 0 mutations (ignored: 23)"

      # 3. Run against Resilient (3 killed + 1 survived), ignoring module-level boot rescue
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - rescue_body
          - case_branch
          - conditional
          - statement_removal
        ignore:
          - path: lib/boot.rb
      YAML
      json_run_out, json_run_err, json_run_status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 1, json_run_status.exitstatus, "stderr: #{json_run_err}\nstdout: #{json_run_out}"
      json_run = JSON.parse(json_run_out)
      assert_equal(
        {"total" => 4, "killed" => 3, "survived" => 1, "timeout" => 0, "ignored" => 19, "score" => 75.0},
        json_run["summary"]
      )
      assert_equal(
        [
          ["Resilient.fetch", "rescue_exception_removal", "killed"],
          ["Resilient.fetch", "rescue_exception_removal", "killed"],
          ["Resilient.tested_swallow", "rescue_clause_removal", "killed"],
          ["Resilient.untested_swallow", "rescue_clause_removal", "survived"]
        ],
        json_run["mutations"].map { |m| [m["method_scope"], m["mutator"], m["status"]] }
      )

      # 4. Ignoring Resilient.untested_swallow achieves 100% kill score and exit 0
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{test_cmd}"
        disabled_mutators:
          - method_body
          - rescue_body
          - case_branch
          - conditional
          - statement_removal
        ignore:
          - path: lib/boot.rb
          - method: Resilient.untested_swallow
            mutators:
              - rescue_clause_removal
      YAML
      pass_out, pass_err, pass_status = run_cli([], chdir: dir)
      assert_equal 0, pass_status.exitstatus, "stderr: #{pass_err}\nstdout: #{pass_out}"
      assert_includes pass_out, "Summary: total=3 killed=3 survived=0 timeout=0 ignored=20 score=100.00%"
    end
  end

  def test_promoted_second_wave_default_mutators_and_optional_mutators_via_cli_subprocess
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/pipeline.rb", <<~RUBY)
        class Pipeline
          def self.process(items, prefix = "item")
            normalized = items.compact.find { |x| x.strip == prefix }
            items.each { |x| log(x) }
            normalized
          rescue KeyError, IndexError
            :handled
          rescue ArgumentError
            nil
          end
        end
      RUBY

      out_list, err_list, status_list = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_list.exitstatus, "stderr: #{err_list}\nstdout: #{out_list}"
      assert_equal "", err_list
      default_json = JSON.parse(out_list)
      assert_equal 0, default_json["ignored"]
      default_mutator_set = default_json.fetch("mutations").map { |m| m["mutator"] }.uniq

      promoted_four = %w[block_body default_argument rescue_exception_removal rescue_clause_removal]
      retained_optional = %w[find_detect_swap method_chain_removal]
      promoted_four.each { |name| assert_includes default_mutator_set, name }
      retained_optional.each { |name| refute_includes default_mutator_set, name }

      # Rescue clause with substantive body (:handled) is covered by rescue_body, while nil clause is covered by rescue_clause_removal
      clause_lines = default_json.fetch("mutations").select { |m| m["mutator"] == "rescue_clause_removal" }.map { |m| m["start_line"] }
      body_lines = default_json.fetch("mutations").select { |m| m["mutator"] == "rescue_body" }.map { |m| m["start_line"] }
      assert_equal [8], clause_lines
      assert_equal [7], body_lines

      disabled_unrelated = (Rbymtnts::Mutators::DEFAULT_NAMES - promoted_four).map { |name| "  - #{name}\n" }.join
      write_file(dir, ".rbymtnts.yml", <<~YAML)
        enabled_mutators:
          - find_detect_swap
          - method_chain_removal
        disabled_mutators:
        #{disabled_unrelated.chomp}
      YAML

      out_opt, err_opt, status_opt = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_opt.exitstatus, "stderr: #{err_opt}\nstdout: #{out_opt}"
      opt_mutator_set = JSON.parse(out_opt).fetch("mutations").map { |m| m["mutator"] }.uniq
      assert_equal (promoted_four + retained_optional).sort, opt_mutator_set.sort

      write_file(dir, ".rbymtnts.yml", <<~YAML)
        disabled_mutators:
        #{Rbymtnts::Mutators::DEFAULT_NAMES.map { |name| "  - #{name}\n" }.join.chomp}
      YAML
      out_dis, err_dis, status_dis = run_cli(["--list", "--format", "json"], chdir: dir)
      assert_equal 0, status_dis.exitstatus, "stderr: #{err_dis}\nstdout: #{out_dis}"
      assert_empty JSON.parse(out_dis).fetch("mutations")
    end
  end

  def test_test_commands_run_the_matching_test_file_for_each_source_file
    Dir.mktmpdir do |dir|
      write_file(dir, "lib/alpha.rb", "def alpha = true\n")
      write_file(dir, "lib/nested/two words.rb", "def beta = true\n")
      write_file(dir, "lib/untested.rb", "def gamma = true\n")
      write_file(dir, "checks/alpha_check.rb", "require './lib/alpha'\nabort('alpha') unless alpha == true\n")
      write_file(dir, "checks/nested/two words_check.rb", "require './lib/nested/two words'\nabort('beta') unless beta == true\n")
      write_file(dir, "checks/all.rb", "Dir['./lib/**/*.rb'].each { |f| require f }\n")
      ruby = Shellwords.escape(RbConfig.ruby)
      rules = <<~YAML
        test_commands:
          - path: lib/**/*.rb
            test_file: checks/%{name}_check.rb
            test_command: #{ruby} %{test_file}
      YAML
      write_file(dir, ".rbymtnts.yml", "jobs: 2\ntest_command: #{ruby} checks/all.rb\n#{rules}")

      stdout, stderr, status = run_cli(["--format", "json"], chdir: dir)
      assert_equal 1, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      report = JSON.parse(stdout)
      statuses = report.fetch("mutations").group_by { |m| m["file_path"] }.transform_values { |ms| ms.map { |m| m["status"] }.uniq }
      assert_equal(
        {"lib/alpha.rb" => ["killed"], "lib/nested/two words.rb" => ["killed"], "lib/untested.rb" => ["survived"]},
        statuses
      )
      assert_equal(
        ["#{ruby} checks/alpha_check.rb", "#{ruby} checks/nested/two\\ words_check.rb", "#{ruby} checks/all.rb"],
        report.fetch("test_commands").map { |item| item["test_command"] }
      )
      assert_includes stderr, "Baseline passed for 3 test commands (slowest: "

      write_file(dir, ".rbymtnts.yml", rules)
      stdout, stderr, status = run_cli([], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_empty stdout
      assert_match(/\AError: No test_commands rule applies to these files .*:\n  lib\/untested\.rb\n\z/, stderr)

      write_file(dir, "checks/alpha_check.rb", "abort('broken spec')\n")
      _stdout, stderr, status = run_cli(["lib/alpha.rb"], chdir: dir)
      assert_equal 2, status.exitstatus
      assert_includes stderr, "Baseline test command failed (exited with status 1): #{ruby} checks/alpha_check.rb\nbroken spec"
    end
  end

  def test_erb_template_given_as_a_path_is_mutated_and_tested
    Dir.mktmpdir do |dir|
      template = <<~ERB
        <h1><%= title %></h1>
        <% if admin && items.any? -%>
          <p>Näyttö</p>
        <% end -%>
        <% items.each do |item| -%>
          <li><%= item + 1 %></li>
        <% end -%>
      ERB
      write_file(dir, "app/views/list.html.erb", template)
      write_file(dir, "test/list_test.rb", <<~RUBY)
        require "erb"
        require "minitest/autorun"

        class ListTest < Minitest::Test
          def test_items
            template = File.read("app/views/list.html.erb", encoding: "UTF-8")
            html = ERB.new(template, trim_mode: "-").result_with_hash(title: "List", admin: true, items: [1, 2])
            assert_includes html, "  <li>2</li>\\n  <li>3</li>\\n"
          end
        end
      RUBY
      before = snapshot_tree(dir)

      stdout, stderr, status = run_cli(
        ["--test-command", "#{RbConfig.ruby} test/list_test.rb", "--format", "json", "app/views/list.html.erb"], chdir: dir
      )

      assert_equal 1, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      result = JSON.parse(stdout)
      condition = "<% if admin && items.any? -%>"
      expected = [
        ["survived", "erb_output_removal", 1, "<h1><%=  %></h1>"],
        ["survived", "conditional", 2, condition.sub("admin && items.any?", "true")],
        ["survived", "conditional", 2, condition.sub("admin && items.any?", "false")],
        ["survived", "logical", 2, condition.sub("&&", "||")],
        ["survived", "logical_side_removal", 2, condition.sub("admin && ", "")],
        ["survived", "logical_side_removal", 2, condition.sub(" && items.any?", "")],
        ["survived", "method_call", 2, condition.sub("any?", "all?")],
        ["killed", "statement_removal", 5, "<%  -%>"],
        ["killed", "erb_block_body", 5, "<% items.each do |item| -%><% end -%>"],
        ["killed", "arithmetic", 6, "  <li><%= item - 1 %></li>"],
        ["killed", "numeric_literal", 6, "  <li><%= item + 0 %></li>"],
        ["killed", "numeric_boundary", 6, "  <li><%= item + 2 %></li>"],
        ["killed", "erb_output_removal", 6, "  <li><%=  %></li>"]
      ]
      actual = result["mutations"].map { |m| [m["status"], m["mutator"], m["start_line"], m["after_lines"].join("\n")] }
      assert_equal expected.sort, actual.sort
      assert_equal [nil], result["mutations"].map { |m| m["method_scope"] }.uniq
      assert_equal before, snapshot_tree(dir)
    end
  end

  def test_erb_templates_are_found_wherever_ruby_files_are
    with_clean_git_env do
      Dir.mktmpdir do |dir|
        init_git_repo(dir)
        ruby = "A = 1\nB = 2\nC = 3\n"
        erb = "<p>1</p>\n<%= 2 %>\n<%= 3 %>\n"
        ruby_files = %w[app/models/user.rb lib/parser.rb lib/skip/a.rb node_modules/a.rb elsewhere/a.rb]
        erb_files = %w[
          app/views/show.html.erb app/views/minus.html.erb app/views/same.html.erb app/views/legacy/old.html.erb
          app/views/.hidden.erb app/assets/a.js.erb lib/mail.erb lib/skip/a.erb node_modules/a.erb config/database.yml.erb
          elsewhere/a.erb
        ]
        ruby_files.each { |path| write_file(dir, path, ruby) }
        erb_files.each { |path| write_file(dir, path, erb) }
        write_file(dir, "app/views/show.html.haml", "= 1\n")
        write_file(dir, "app/assets/a.js", "1\n")
        File.symlink("show.html.erb", File.join(dir, "app/views/link.html.erb"))
        File.symlink("../../elsewhere", File.join(dir, "app/views/linked"))
        write_file(dir, ".gitignore", "app/views/ignored.html.erb\n")
        write_file(dir, ".gitattributes", "app/views/minus.html.erb -diff\n")
        config = <<~YAML
          exclude: [app/views/legacy]
          copy_exclude: [lib/skip]
          disabled_mutators: [#{(Rbymtnts::Mutators::NAMES - %w[numeric_literal]).join(", ")}]
        YAML
        write_file(dir, ".rbymtnts.yml", config)
        run_git!(dir, "add", ".")
        run_git!(dir, "commit", "-m", "initial")

        targets = ->(*args) do
          stdout, stderr, status = run_cli(["--list", "--format", "json", *args], chdir: dir)
          assert_equal 0, status.exitstatus, stderr
          JSON.parse(stdout)["mutations"].map { |m| [m["file_path"], m["start_line"]] }.sort
            .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
        end
        app = {
          "app/assets/a.js.erb" => [2, 3],
          "app/models/user.rb" => [1, 2, 3],
          "app/views/minus.html.erb" => [2, 3],
          "app/views/same.html.erb" => [2, 3],
          "app/views/show.html.erb" => [2, 3]
        }
        lib = {"lib/mail.erb" => [2, 3], "lib/parser.rb" => [1, 2, 3]}

        assert_equal app.merge(lib), targets.call
        assert_equal app, targets.call("app")
        assert_equal app.slice("app/views/minus.html.erb", "app/views/same.html.erb", "app/views/show.html.erb"), targets.call("app/views")
        assert_equal({"app/views/show.html.erb" => [3]}, targets.call("app/views/show.html.erb:3-9"))
        write_file(dir, ".rbymtnts.yml", "#{config}paths: [app]\n")
        assert_equal app, targets.call
        write_file(dir, ".rbymtnts.yml", config)
        assert_empty targets.call("--uncommitted")

        run_git!(dir, "checkout", "-b", "feature")
        committed = %w[app/views/minus.html.erb app/views/legacy/old.html.erb lib/skip/a.erb config/database.yml.erb]
        committed.each { |path| write_file(dir, path, erb.sub("3", "4")) }
        write_file(dir, "lib/parser.rb", ruby.sub("1", "4"))
        run_git!(dir, "commit", "-am", "feature")
        assert_empty targets.call("--uncommitted")

        write_file(dir, "app/views/show.html.erb", erb.sub("<p>1", "<p>4").sub("<%= 2", "<%= 4"))
        write_file(dir, "app/views/legacy/old.html.erb", erb.sub("2", "4"))
        write_file(dir, "app/models/user.rb", ruby.sub("2", "4"))
        run_git!(dir, "add", "app/models/user.rb")
        %w[app/views/new.html.erb app/views/ignored.html.erb app/views/legacy/new.html.erb config/new.yml.erb].each do |path|
          write_file(dir, path, erb)
        end
        uncommitted = {
          "app/models/user.rb" => [2],
          "app/views/new.html.erb" => [2, 3],
          "app/views/show.html.erb" => [2]
        }
        committed = {"app/views/minus.html.erb" => [3], "lib/parser.rb" => [1]}
        assert_equal uncommitted, targets.call("--uncommitted")
        assert_equal uncommitted.merge(committed), targets.call("--base", "main")
        assert_equal({"app/views/new.html.erb" => [3]}, targets.call("--base", "main", "app/views/new.html.erb:3", "app/views/same.html.erb"))

        write_file(dir, "app/views/minus.html.erb", erb.sub("2", "5").sub("3", "4"))
        assert_equal uncommitted.merge("app/views/minus.html.erb" => [2]), targets.call("--uncommitted")
      end
    end
  end

  def test_run_without_paths_tests_ruby_files_and_erb_templates
    Dir.mktmpdir do |dir|
      write_file(dir, "app/models/cart.rb", <<~RUBY)
        class Cart
          def total = 2 * 3

          def discount = 10 - 1
        end
      RUBY
      write_file(dir, "app/views/cart.html.erb", <<~ERB)
        <p><%= cart.total + 1 %></p>
        <p><%= cart.discount %></p>
      ERB
      write_file(dir, "test/cart_test.rb", <<~RUBY)
        require "erb"
        require "minitest/autorun"
        require_relative "../app/models/cart"

        class CartTest < Minitest::Test
          def test_total
            assert_equal 6, Cart.new.total
          end

          def test_view
            html = ERB.new(File.read("app/views/cart.html.erb")).result_with_hash(cart: Cart.new)
            assert_includes html, "<p>7</p>"
          end
        end
      RUBY
      write_file(dir, ".rbymtnts.yml", "test_command: #{RbConfig.ruby} test/cart_test.rb\n")
      before = snapshot_tree(dir)

      stdout, stderr, status = run_cli([], chdir: dir)

      assert_equal 1, status.exitstatus, "stderr: #{stderr}\nstdout: #{stdout}"
      statuses = stderr.scan(/^\[\d+\/\d+\] (\w+) (\S+) /).group_by(&:last).transform_values { |pairs| pairs.map(&:first).uniq }
      assert_equal({
        "app/models/cart.rb:2" => ["KILLED"],
        "app/models/cart.rb:4" => ["SURVIVED"],
        "app/views/cart.html.erb:1" => ["KILLED"],
        "app/views/cart.html.erb:2" => ["SURVIVED"]
      }, statuses)
      assert_includes stdout, <<~DIFF
        SURVIVED [erb_output_removal] app/views/cart.html.erb:2
          -<p><%= cart.discount %></p>
          +<p><%=  %></p>
      DIFF
      assert_equal before, snapshot_tree(dir)
    end
  end

  def test_disabling_erb_output_removal_leaves_no_removal_of_a_whole_output
    Dir.mktmpdir do |dir|
      write_file(dir, "app/list.erb", <<~ERB)
        <%= a %>
        <%= (b) %>
        <%= ((c(1))) %>
        <%= d do %>x<% end %>
        <%= e(<<~T) %>
        <% if x %><%= f %><% end %>
        <%= g; h %>
      ERB
      template = File.read(File.join(dir, "app/list.erb")).sub("<%= e(<<~T) %>", "<%= e(<<~T)\n  y\nT\n%>")
      write_file(dir, "app/list.erb", template)
      whole = [1, 2, 3, 4, 5, 9]
      removals = lambda do |config|
        write_file(dir, ".rbymtnts.yml", config)
        stdout, stderr, status = run_cli(["--list", "--format", "json", "app/list.erb"], chdir: dir)
        assert_equal 0, status.exitstatus, stderr
        JSON.parse(stdout)["mutations"].select { |m| m["replacement"] == "" && %w[erb_output_removal statement_removal].include?(m["mutator"]) }
          .map { |m| [m["start_line"], m["mutator"], m["original"]] }
      end

      several = [[10, "statement_removal", "g"], [10, "statement_removal", "h"]]
      assert_equal several, removals.call("disabled_mutators: [erb_output_removal]\n")
      enabled = removals.call("disabled_mutators: []\n")
      assert_equal several, enabled.select { |_, mutator, _| mutator == "statement_removal" }
      assert_equal whole, enabled.select { |_, mutator, _| mutator == "erb_output_removal" }.map(&:first).sort
    end
  end

  def test_invalid_erb_template_exits_2_with_its_path_and_line
    Dir.mktmpdir do |dir|
      write_file(dir, "app/views/list.html.erb", "<ul>\n<% items.each do |item| %>\n  <li></li>\n<% end %>\n<% end %>\n</ul>\n")

      stdout, stderr, status = run_cli(["--list", "app/views/list.html.erb"], chdir: dir)

      assert_equal 2, status.exitstatus
      assert_equal "", stdout
      assert_match(%r{Failed to parse app/views/list\.html\.erb: line 5: }, stderr)
    end
  end

  def test_erb_directives_ignore_mutations_and_are_reported_with_their_lines
    Dir.mktmpdir do |dir|
      template = <<~ERB
        <h1><%= title %></h1> <%# rbymtnts:disable erb_output_removal -- décor %>
        <%# rbymtnts:disable %>
        <p><%= 1 %></p>
        <%# rbymtnts:enable %>
        <%= foo(
          2, # rbymtnts:disable numeric_literal -- same
          3
        ) %>
        <%# rbymtnts:disable-next-line -- list %>
        <% items.each do |item| %>
          <li><%= item %></li>
        <% end %>
      ERB
      write_file(dir, "app/list.html.erb", template)
      mutators = %w[numeric_literal erb_output_removal erb_block_body]
      write_file(dir, ".rbymtnts.yml", "disabled_mutators: [#{(Rbymtnts::Mutators::NAMES - mutators).join(", ")}]\n")

      stdout, stderr, status = run_cli(["--list", "--format", "json", "--show-ignored", "app/list.html.erb"], chdir: dir)

      assert_equal 0, status.exitstatus, stderr
      result = JSON.parse(stdout)
      assert_equal [
        [5, "erb_output_removal"],
        [7, "numeric_literal"],
        [11, "erb_output_removal"]
      ], result["mutations"].map { |m| [m["start_line"], m["mutator"]] }.sort
      ignored = result["ignored_mutations"].select { |m| mutators.include?(m["mutator"]) }
      assert_equal [
        [1, "erb_output_removal", "inline_directive", "décor", 1],
        [3, "erb_output_removal", "inline_directive", nil, 2],
        [3, "numeric_literal", "inline_directive", nil, 2],
        [6, "numeric_literal", "inline_directive", "same", 6],
        [10, "erb_block_body", "inline_directive", "list", 9]
      ], ignored.map { |m| [m["start_line"], m["mutator"], m["ignore_source"], m["ignore_reason"], m["directive_line"]] }.sort_by { |m| m.first(2) }
    end
  end

  def test_misplaced_erb_directive_exits_2_with_its_path_and_line_without_running_tests
    Dir.mktmpdir do |dir|
      write_file(dir, ".rbymtnts.yml", "test_command: #{"#{RbConfig.ruby} -e 'File.write(\"ran\", \"\")'".inspect}\n")
      {
        "<p>\n<%= foo # rbymtnts:disable %>\n" => [2, "use <%# rbymtnts:... %>"],
        "\n<% if foo # rbymtnts:disable %>a<% end %>\n" => [2, "use <%# rbymtnts:... %>"],
        "<%#\n  note\n  rbymtnts:disable\n%>\n" => [3, "single line"],
        "<%# rbymtnts:enable %></p>\n" => [1, "rbymtnts:enable must be on its own line"],
        "<%# rbymtnts:disabled %>\n" => [1, "Unknown rbymtnts directive 'disabled'"],
        "\n<%# rbymtnts:disable foo %>\n" => [2, "Unknown mutator(s) in directive: foo"]
      }.each do |template, (line, message)|
        write_file(dir, "app/a.html.erb", "#{template}<%= bar %>\n")

        stdout, stderr, status = run_cli(["app/a.html.erb"], chdir: dir)

        assert_equal 2, status.exitstatus, template
        assert_equal "", stdout
        assert_includes stderr, "app/a.html.erb:#{line}: "
        assert_includes stderr, message
        refute_path_exists File.join(dir, "ran")
      end

      write_file(dir, "app/a.html.erb", "<%= bar # note %>\n")
      stdout, stderr, status = run_cli(["--list", "app/a.html.erb"], chdir: dir)
      assert_equal 0, status.exitstatus, stderr
      assert_includes stdout, "Total: 1 mutations"
    end
  end

  def test_closed_stdout_pipe_exits_141_with_empty_stderr
    Dir.mktmpdir do |dir|
      body = (1..250).map { |i| "  def m#{i}; true; end" }.join("\n")
      write_file(dir, "lib/many.rb", "class Many\n#{body}\nend\n")

      list_err, list_status = run_cli_with_closed_stdout(["--list", "lib/many.rb"], chdir: dir)
      assert_equal 141, list_status.exitstatus
      assert_equal "", list_err

      [["--version"], ["--help"]].each do |argv|
        err, status = run_cli_with_closed_stdout(argv, chdir: dir)
        assert_equal 141, status.exitstatus
        assert_equal "", err
      end
    end
  end

  private

  def run_cli(args, chdir:, env: {})
    Open3.capture3(env, RbConfig.ruby, EXE_PATH, *args, chdir: chdir)
  end

  def run_cli_with_closed_stdout(args, chdir:, env: {})
    r_out, w_out = IO.pipe
    r_err, w_err = IO.pipe
    r_out.close
    pid = Process.spawn(env, RbConfig.ruby, EXE_PATH, *args, chdir: chdir, out: w_out, err: w_err)
    w_out.close
    w_err.close
    stderr = r_err.read
    _, status = Process.wait2(pid)
    [stderr, status]
  ensure
    r_out&.close unless r_out&.closed?
    w_out&.close unless w_out&.closed?
    r_err&.close unless r_err&.closed?
    w_err&.close unless w_err&.closed?
  end

  def assert_progress_only_stderr(stderr, expected_total:, workers:)
    lines = stderr.lines.map(&:chomp)
    assert_equal 2 + expected_total, lines.size, "Unexpected stderr lines:\n#{stderr}"
    assert_progress_lines(lines, expected_total: expected_total, workers: workers)
  end

  def assert_progress_with_timeout_warning_stderr(stderr, expected_total:, workers:, expected_timeouts:)
    lines = stderr.lines.map(&:chomp)
    assert_equal 3 + expected_total, lines.size, "Unexpected stderr lines:\n#{stderr}"
    assert_progress_lines(lines[0...(2 + expected_total)], expected_total: expected_total, workers: workers)
    expected_noun = (expected_timeouts == 1) ? "1 mutation timed out and was" : "#{expected_timeouts} mutations timed out and were"
    assert_equal(
      "Warning: #{expected_noun} counted as detected. " \
      "If unexpected, re-run with a higher --timeout to check for surviving mutations.",
      lines.last
    )
  end

  def assert_progress_lines(lines, expected_total:, workers:)
    assert_equal "Running baseline...", lines[0]
    worker_label = (workers == 1) ? "1 worker" : "#{workers} workers"
    mutation_label = (expected_total == 1) ? "1 mutation" : "#{expected_total} mutations"
    assert_match(
      /\ABaseline passed in \d+\.\d{2}s \(timeout: \d+\.\d{2}s\)\. Running #{Regexp.escape(mutation_label)} with #{Regexp.escape(worker_label)}\.\.\.\z/,
      lines[1]
    )
    lines[2..].each_with_index do |line, idx|
      assert_match(
        /\A\[#{idx + 1}\/#{expected_total}\] (KILLED|SURVIVED|TIMEOUT) \S+ \([a-z_]+\) \d+\.\d{2}s\z/,
        line
      )
    end
  end

  def with_sample_project(include_untested_flag: false, failing_baseline: false)
    Dir.mktmpdir do |dir|
      extra_method = if include_untested_flag
        <<~RUBY

          def self.untested_flag
            true
          end
        RUBY
      else
        ""
      end

      write_file(dir, "lib/sample.rb", <<~RUBY)
        class Sample
          def self.classify(flag)
            if flag
              true
            else
              false
            end
          end
        #{extra_method}end
      RUBY

      write_file(dir, "test/sample_test.rb", <<~RUBY)
        require "minitest/autorun"
        require "sample"

        class SampleTest < Minitest::Test
          def test_classify_true
            assert_equal true, Sample.classify(true)
          end

          def test_classify_false
            assert_equal false, Sample.classify(false)
          end
          #{"def test_broken; flunk 'baseline broken'; end" if failing_baseline}
        end
      RUBY

      write_file(dir, ".rbymtnts.yml", <<~YAML)
        test_command: "#{RbConfig.ruby} -Ilib:test test/sample_test.rb"
      YAML

      yield dir
    end
  end

  def write_file(root, rel_path, content)
    full = File.join(root, rel_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end

  def snapshot_tree(root)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: root)
      .reject { |entry| entry.end_with?("/.", "/..") || entry == "." || entry == ".." }
      .sort
      .each_with_object({}) do |rel, map|
        full = File.join(root, rel)
        map[rel] = File.directory?(full) ? :dir : File.binread(full)
      end
  end

  def build_local_gem(project_dir, name, version, lib_code, env: {})
    cache_dir = File.join(project_dir, "vendor/cache")
    FileUtils.mkdir_p(cache_dir)
    Dir.mktmpdir do |src_dir|
      write_file(src_dir, "lib/#{name}.rb", lib_code)
      write_file(src_dir, "#{name}.gemspec", <<~GEMSPEC)
        Gem::Specification.new do |s|
          s.name = "#{name}"
          s.version = "#{version}"
          s.summary = "Local test gem #{name}"
          s.authors = ["Test"]
          s.files = ["lib/#{name}.rb"]
        end
      GEMSPEC
      run_unbundled_cmd!([RbConfig.ruby, "-S", "gem", "build", "#{name}.gemspec"], chdir: src_dir, env: env)
      FileUtils.cp(File.join(src_dir, "#{name}-#{version}.gem"), cache_dir)
    end
  end

  def run_unbundled_cmd!(cmd, chdir:, env: {})
    out, err, status = Bundler.with_unbundled_env { Open3.capture3(env, *cmd, chdir: chdir) }
    assert status.success?, "Command failed (#{status.exitstatus}): #{cmd.join(" ")}\nstdout: #{out}\nstderr: #{err}"
  end

  def set_tree_writable(root, writable:)
    return unless File.exist?(root)

    paths = [root] + Dir.glob("**/*", File::FNM_DOTMATCH, base: root)
      .reject { |entry| entry.end_with?("/.", "/..") || entry == "." || entry == ".." }
      .map { |rel| File.join(root, rel) }
    ordered = writable ? paths.sort_by(&:length) : paths.sort_by { |p| -p.length }
    ordered.each do |path|
      mode = File.stat(path).mode & 0o777
      new_mode = writable ? (mode | 0o200) : (mode & ~0o222)
      File.chmod(new_mode, path)
    end
  end
end
