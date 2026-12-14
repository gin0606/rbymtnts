# frozen_string_literal: true

require "test_helper"
require "rbconfig"
require "tmpdir"

class TestCommandRunner < Minitest::Test
  def test_runs_successful_and_failing_commands_in_chdir
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new

      ok = runner.run("#{RbConfig.ruby} -e 'puts Dir.pwd; warn \"err\"'", chdir: dir, timeout: nil)
      assert_predicate ok, :success?
      refute_predicate ok, :timed_out?
      assert_equal 0, ok.exit_status
      assert_equal File.realpath(dir), File.realpath(ok.stdout.strip)
      assert_equal "err", ok.stderr.strip
      assert_operator ok.duration, :>=, 0.0

      fail_res = runner.run("#{RbConfig.ruby} -e 'exit 7'", chdir: dir, timeout: 5.0)
      refute_predicate fail_res, :success?
      refute_predicate fail_res, :timed_out?
      assert_equal 7, fail_res.exit_status
    end
  end

  def test_runs_under_bundler_unbundled_env
    Dir.mktmpdir do |dir|
      previous = ENV["BUNDLE_GEMFILE"]
      ENV["BUNDLE_GEMFILE"] = File.join(dir, "Gemfile")
      begin
        runner = Rbymtnts::CommandRunner.new
        res = runner.run(
          "#{RbConfig.ruby} -e 'puts ENV.key?(\"BUNDLE_GEMFILE\")'",
          chdir: dir,
          timeout: 5.0
        )

        assert_predicate res, :success?
        assert_equal "false", res.stdout.strip
      ensure
        ENV["BUNDLE_GEMFILE"] = previous
      end
    end
  end

  def test_records_termsig_when_process_is_terminated_by_signal
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new
      res = runner.run(
        "#{RbConfig.ruby} -e 'Process.kill(\"KILL\", Process.pid)'",
        chdir: dir,
        timeout: 5.0
      )

      refute_predicate res, :success?
      refute_predicate res, :timed_out?
      assert_nil res.exit_status
      assert_equal Signal.list["KILL"], res.termsig
    end
  end

  def test_handles_large_output_without_deadlock
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new
      res = runner.run(
        "#{RbConfig.ruby} -e 'print \"x\" * 200_000'",
        chdir: dir,
        timeout: 5.0
      )

      assert_predicate res, :success?
      assert_equal 200_000, res.stdout.bytesize
    end
  end

  def test_timeout_sends_sigterm_then_sigkill_to_entire_process_group
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "grandchild.pid")
      term_file = File.join(dir, "got_term.flag")
      script = File.join(dir, "spawn_stubborn.rb")
      child_code = "trap('TERM') { File.write(#{term_file.inspect}, 'TERM') }; File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30"
      File.write(script, <<~RUBY)
        trap("TERM") {}
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
        Process.wait(child)
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.15)
      result = runner.run("#{RbConfig.ruby} #{script}", chdir: dir, timeout: 0.8)

      assert_predicate result, :timed_out?
      refute_predicate result, :success?
      assert File.file?(pid_file), "Expected grandchild to have started before timeout"

      grandchild_pid = Integer(File.read(pid_file).strip)
      begin
        assert File.file?(term_file), "Expected SIGTERM to be sent to grandchild before SIGKILL"
        assert_equal "TERM", File.read(term_file)

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.5
        alive = true
        while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          begin
            Process.kill(0, grandchild_pid)
            sleep 0.02
          rescue Errno::ESRCH
            alive = false
            break
          rescue Errno::EPERM
            sleep 0.02
          end
        end

        refute alive, "Grandchild process #{grandchild_pid} must be killed with process group"
      ensure
        begin
          Process.kill("KILL", grandchild_pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end
    end
  end

  def test_timeout_stops_sigterm_responsive_process_before_full_grace
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new(kill_grace: 2.0)
      result = runner.run("#{RbConfig.ruby} -e 'sleep 30'", chdir: dir, timeout: 0.15)

      assert_predicate result, :timed_out?
      refute_predicate result, :success?
      assert_operator result.duration, :<, 1.5
    end
  end

  def test_passes_custom_env_and_overrides_existing_env_with_empty_string
    Dir.mktmpdir do |dir|
      previous = ENV["RBYMTNTS_TEST_OVERRIDE"]
      ENV["RBYMTNTS_TEST_OVERRIDE"] = "parent_value"
      begin
        runner = Rbymtnts::CommandRunner.new
        res = runner.run(
          "#{RbConfig.ruby} -e 'puts [ENV.key?(\"RBYMTNTS_TEST_OVERRIDE\"), ENV[\"RBYMTNTS_TEST_OVERRIDE\"].inspect, ENV[\"RBYMTNTS_CUSTOM\"]].join(\"|\")'",
          chdir: dir,
          timeout: 5.0,
          env: {"RBYMTNTS_TEST_OVERRIDE" => "", "RBYMTNTS_CUSTOM" => "worker-2"}
        )

        assert_predicate res, :success?
        assert_equal 'true|""|worker-2', res.stdout.strip
      ensure
        ENV["RBYMTNTS_TEST_OVERRIDE"] = previous
      end
    end
  end

  def test_cleans_up_lingering_grandchild_process_group_after_direct_child_exits
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "orphan.pid")
      script = File.join(dir, "spawn_orphan.rb")
      child_code = "File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30"
      File.write(script, <<~RUBY)
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
        Process.detach(child)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
        sleep 0.01 until File.file?(#{pid_file.inspect}) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.2)
      result = runner.run("#{RbConfig.ruby} #{script}", chdir: dir, timeout: 5.0)

      assert_predicate result, :success?
      assert File.file?(pid_file), "Expected grandchild to have started before direct child exited"

      grandchild_pid = Integer(File.read(pid_file).strip)
      begin
        refute process_alive?(grandchild_pid), "Lingering grandchild #{grandchild_pid} must be terminated on exit"
      ensure
        begin
          Process.kill("KILL", grandchild_pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end
    end
  end

  def test_timeout_gives_grandchild_grace_period_after_direct_child_exits_on_sigterm
    Dir.mktmpdir do |dir|
      ready_file = File.join(dir, "grandchild.ready")
      graceful_file = File.join(dir, "grandchild.graceful")
      script = File.join(dir, "spawn_graceful.rb")
      child_code = <<~RUBY
        trap("TERM") do
          sleep 0.08
          File.write(#{graceful_file.inspect}, "cleaned")
          exit 0
        end
        File.write(#{ready_file.inspect}, Process.pid.to_s)
        sleep 30
      RUBY
      File.write(script, <<~RUBY)
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
        Process.wait(child)
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.5)
      result = runner.run("#{RbConfig.ruby} #{script}", chdir: dir, timeout: 0.3)

      assert_predicate result, :timed_out?
      assert File.file?(ready_file), "Expected grandchild to start before timeout"
      assert File.file?(graceful_file), "Expected grandchild to finish graceful SIGTERM cleanup during kill_grace"
      assert_equal "cleaned", File.read(graceful_file)
    end
  end

  private

  def process_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end
end
