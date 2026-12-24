# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class TestCommandRunner < Minitest::Test
  include ProcessTestHelper

  def test_runs_successful_and_failing_commands_in_chdir
    assert_equal 1.0, Rbymtnts::CommandRunner::DEFAULT_KILL_GRACE
    assert_equal 1.0, Rbymtnts::CommandRunner::DEFAULT_KILL_WAIT

    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new(kill_grace: 2.0)

      ok = runner.run("#{RbConfig.ruby} -e 'puts Dir.pwd; warn \"err\"'", chdir: dir, timeout: nil)
      assert_predicate ok, :success?
      refute_predicate ok, :timed_out?
      assert_equal 0, ok.exit_status
      assert_equal File.realpath(dir), File.realpath(ok.stdout.strip)
      assert_equal "err", ok.stderr.strip
      assert_operator ok.duration, :>=, 0.0
      assert_operator ok.duration, :<, 1.5, "Fast exit must not wait kill_grace"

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

  def test_unbundled_env_strips_inherited_bundle_path_and_preserves_custom_env
    Dir.mktmpdir do |dir|
      lib_dir = File.expand_path("../lib", __dir__)
      script = <<~'RUBY'
        require "rbconfig"
        require "rbymtnts/command_runner"
        cmd = %(#{RbConfig.ruby} -e 'puts [ENV.key?("BUNDLE_PATH"), ENV["APP_ROOT"]].join(":")')
        res = Rbymtnts::CommandRunner.new.run(cmd, chdir: ARGV[0], timeout: 5.0)
        abort res.stderr unless res.success?
        puts res.stdout
      RUBY
      out, err, status = Bundler.with_unbundled_env do
        Open3.capture3(
          {"BUNDLE_PATH" => File.join(dir, "vendor/bundle"), "APP_ROOT" => dir},
          RbConfig.ruby,
          "-I#{lib_dir}",
          "-e",
          script,
          dir
        )
      end

      assert_predicate status, :success?, "stderr: #{err}\nstdout: #{out}"
      assert_equal "false:#{dir}", out.strip
    end
  end

  def test_records_termsig_when_process_is_terminated_by_signal
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "kill_self.rb"), "Process.kill(\"KILL\", Process.pid)\n")
      runner = Rbymtnts::CommandRunner.new
      res = runner.run(
        "#{RbConfig.ruby} kill_self.rb",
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
      child_code = "trap('TERM') { File.write(#{term_file.inspect}, 'TERM') }; File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 4"
      File.write(script, <<~RUBY)
        trap("TERM") {}
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
        Process.wait(child)
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.15)
      result = runner.run("#{RbConfig.ruby} #{script}", chdir: dir, timeout: 0.8)

      assert_predicate result, :timed_out?
      refute_predicate result, :success?
      assert_operator result.duration, :<, 2.5, "Stubborn grandchild must be terminated via SIGKILL, not natural sleep exit"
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
      result = runner.run("#{RbConfig.ruby} -e 'sleep 4'", chdir: dir, timeout: 0.15)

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
      child_code = "trap('TERM') {}; File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 4"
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
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.5
        sleep 0.02 while process_alive?(grandchild_pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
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
        sleep 4
      RUBY
      File.write(script, <<~RUBY)
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
        Process.wait(child)
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0)
      result = runner.run("#{RbConfig.ruby} #{script}", chdir: dir, timeout: 2.0)

      assert_predicate result, :timed_out?
      assert File.file?(ready_file), "Expected grandchild to start before timeout"
      assert File.file?(graceful_file), "Expected grandchild to finish graceful SIGTERM cleanup during kill_grace"
      assert_equal "cleaned", File.read(graceful_file)
    end
  end

  def test_cancel_terminates_active_process_groups_and_reset_allows_reuse
    Dir.mktmpdir do |dir|
      pid_files = [File.join(dir, "p1.pid"), File.join(dir, "p2.pid")]
      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.30)

      threads = pid_files.map do |pf|
        Thread.new do
          runner.run(
            "#{RbConfig.ruby} -e 'trap(\"TERM\") {}; File.write(#{"#{pf}.tmp".inspect}, Process.pid.to_s); File.rename(#{"#{pf}.tmp".inspect}, #{pf.inspect}); sleep 4'",
            chdir: dir,
            timeout: 10.0
          )
        rescue Rbymtnts::InterruptedError => e
          e
        end
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.02 until pid_files.all? { |pf| File.file?(pf) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert pid_files.all? { |pf| File.file?(pf) }, "Expected both child processes to start"

      pids = pid_files.map { |pf| Integer(File.read(pf).strip) }
      cancel_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      runner.cancel(signal_name: "TERM")
      cancel_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - cancel_started
      results = threads.map(&:value)

      assert_operator cancel_elapsed, :<, 0.52, "Cancelling 2 stubborn processes must share kill_grace in parallel"
      assert_predicate runner, :cancelled?
      results.each do |res|
        assert_instance_of Rbymtnts::InterruptedError, res
        assert_equal "TERM", res.signal_name
        assert_equal 128 + Signal.list["TERM"], res.exit_status
      end
      pids.each do |pid|
        assert wait_until_process_exits(pid), "Cancelled process #{pid} must be terminated"
      end

      # Calling run while cancelled immediately raises without spawning
      err = assert_raises(Rbymtnts::InterruptedError) do
        runner.run("#{RbConfig.ruby} -e 'exit 0'", chdir: dir, timeout: 5.0)
      end
      assert_equal "TERM", err.signal_name

      # Reset clears cancellation so runner can be reused
      runner.reset_cancellation
      refute_predicate runner, :cancelled?
      ok = runner.run("#{RbConfig.ruby} -e 'puts :reused'", chdir: dir, timeout: 5.0)
      assert_predicate ok, :success?
      assert_equal "reused", ok.stdout.strip
    end
  end

  def test_force_cancel_skips_kill_grace_for_stubborn_process
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "stubborn.pid")
      runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0)

      thread = Thread.new do
        runner.run(
          "exec #{RbConfig.ruby} -e 'trap(\"TERM\") {}; File.write(#{"#{pid_file}.tmp".inspect}, Process.pid.to_s); File.rename(#{"#{pid_file}.tmp".inspect}, #{pid_file.inspect}); sleep 4'",
          chdir: dir,
          timeout: 10.0
        )
      rescue Rbymtnts::InterruptedError => e
        e
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.02 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert File.file?(pid_file), "Expected stubborn process to start"

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      graceful_thread = Thread.new { runner.cancel(signal_name: "INT", force: false) }
      sleep 0.05
      runner.cancel(signal_name: "INT", force: true)
      graceful_thread.join
      res = thread.value
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_instance_of Rbymtnts::InterruptedError, res
      assert_equal "INT", res.signal_name
      assert_operator elapsed, :<, 2.0, "Second force cancel should bypass 5s kill_grace"
      assert wait_until_process_exits(Integer(File.read(pid_file).strip)), "Force-cancelled process must be terminated"
    end
  end

  def test_repeated_cancel_keeps_first_signal
    runner = Rbymtnts::CommandRunner.new
    runner.cancel(signal_name: "INT")
    runner.cancel(signal_name: "TERM", force: true)

    err = assert_raises(Rbymtnts::InterruptedError) { runner.run("exit 0", chdir: Dir.pwd) }
    assert_equal "INT", err.signal_name
  end

  def test_default_cancel_allows_graceful_sigterm_cleanup_across_mixed_processes
    Dir.mktmpdir do |dir|
      fast_ready = File.join(dir, "fast.ready")
      slow_ready = File.join(dir, "slow.ready")
      slow_cleaned = File.join(dir, "slow.cleaned")
      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.5)

      fast_thread = Thread.new do
        runner.run(
          "#{RbConfig.ruby} -e 'File.write(#{fast_ready.inspect}, Process.pid.to_s); sleep 4'",
          chdir: dir,
          timeout: 5.0
        )
      rescue Rbymtnts::InterruptedError => e
        e
      end

      slow_code = <<~RUBY
        trap("TERM") do
          sleep 0.1
          File.write(#{slow_cleaned.inspect}, "cleaned")
          exit 0
        end
        File.write(#{slow_ready.inspect}, Process.pid.to_s)
        sleep 4
      RUBY
      slow_script = File.join(dir, "slow.rb")
      File.write(slow_script, slow_code)
      slow_thread = Thread.new do
        runner.run("#{RbConfig.ruby} #{slow_script}", chdir: dir, timeout: 5.0)
      rescue Rbymtnts::InterruptedError => e
        e
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.02 until (File.file?(fast_ready) && File.file?(slow_ready)) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert File.file?(fast_ready) && File.file?(slow_ready)

      runner.cancel
      fast_err = fast_thread.value
      slow_err = slow_thread.value
      assert_instance_of Rbymtnts::InterruptedError, fast_err
      assert_instance_of Rbymtnts::InterruptedError, slow_err
      assert_equal "INT", fast_err.signal_name
      assert_equal "INT", slow_err.signal_name
      assert File.file?(slow_cleaned), "Default cancel must send SIGTERM and wait for all groups during kill_grace"
      assert_equal "cleaned", File.read(slow_cleaned)

      # After force cancel + reset_cancellation, graceful cancel on 2 processes must still wait kill_grace in wait_for_groups_exit
      runner.cancel(signal_name: "INT", force: true)
      runner.reset_cancellation
      reused_fast_ready = File.join(dir, "reused_fast.ready")
      reused_ready = File.join(dir, "reused.ready")
      reused_cleaned = File.join(dir, "reused.cleaned")
      reused_script = File.join(dir, "reused.rb")
      File.write(reused_script, <<~RUBY)
        trap("TERM") do
          sleep 0.1
          File.write(#{reused_cleaned.inspect}, "reused_cleaned")
          exit 0
        end
        File.write(#{reused_ready.inspect}, Process.pid.to_s)
        sleep 4
      RUBY
      reused_fast_thread = Thread.new do
        runner.run(
          "#{RbConfig.ruby} -e 'File.write(#{reused_fast_ready.inspect}, Process.pid.to_s); sleep 4'",
          chdir: dir,
          timeout: 5.0
        )
      rescue Rbymtnts::InterruptedError => e
        e
      end
      reused_thread = Thread.new do
        runner.run("#{RbConfig.ruby} #{reused_script}", chdir: dir, timeout: 5.0)
      rescue Rbymtnts::InterruptedError => e
        e
      end
      deadline2 = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.02 until (File.file?(reused_fast_ready) && File.file?(reused_ready)) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline2
      assert File.file?(reused_fast_ready) && File.file?(reused_ready)

      runner.cancel(signal_name: "TERM", force: false)
      assert_instance_of Rbymtnts::InterruptedError, reused_fast_thread.value
      assert_instance_of Rbymtnts::InterruptedError, reused_thread.value
      assert File.file?(reused_cleaned), "reset_cancellation must clear @force_kill so subsequent cancel respects kill_grace"
      assert_equal "reused_cleaned", File.read(reused_cleaned)
    end
  end

  def test_concurrent_runs_preserve_unbundled_env_without_corrupting_parent_env
    Dir.mktmpdir do |dir|
      previous = ENV["BUNDLE_GEMFILE"]
      sentinel = File.join(dir, "Gemfile")
      ENV["BUNDLE_GEMFILE"] = sentinel
      begin
        runner = Rbymtnts::CommandRunner.new
        threads = 6.times.map do |i|
          Thread.new do
            runner.run(
              "#{RbConfig.ruby} -e 'puts [ENV.key?(\"BUNDLE_GEMFILE\"), ENV[\"RBYMTNTS_WORKER\"]].join(\":\")'",
              chdir: dir,
              timeout: 5.0,
              env: {"RBYMTNTS_WORKER" => (i + 1).to_s}
            )
          end
        end

        results = threads.map(&:value)
        results.each_with_index do |res, i|
          assert_predicate res, :success?
          assert_equal "false:#{i + 1}", res.stdout.strip
        end
        assert_equal sentinel, ENV["BUNDLE_GEMFILE"]
      ensure
        ENV["BUNDLE_GEMFILE"] = previous
      end
    end
  end

  def test_cancel_returns_before_kill_grace_when_multiple_processes_exit_on_sigterm
    Dir.mktmpdir do |dir|
      pid_files = [File.join(dir, "fast1.pid"), File.join(dir, "fast2.pid")]
      runner = Rbymtnts::CommandRunner.new(kill_grace: 2.0)

      threads = pid_files.map do |pf|
        Thread.new do
          runner.run(
            "#{RbConfig.ruby} -e 'File.write(#{"#{pf}.tmp".inspect}, Process.pid.to_s); File.rename(#{"#{pf}.tmp".inspect}, #{pf.inspect}); sleep 4'",
            chdir: dir,
            timeout: 10.0
          )
        rescue Rbymtnts::InterruptedError => e
          e
        end
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.02 until pid_files.all? { |pf| File.file?(pf) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert pid_files.all? { |pf| File.file?(pf) }, "Expected both child processes to start"

      cancel_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      runner.cancel(signal_name: "TERM", force: false)
      cancel_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - cancel_started
      results = threads.map(&:value)

      assert_operator cancel_elapsed, :<, 1.5, "Graceful cancel of responsive processes must not sleep full kill_grace"
      results.each do |res|
        assert_instance_of Rbymtnts::InterruptedError, res
        assert_equal "TERM", res.signal_name
      end
    end
  end

  def test_force_cancel_interrupts_grace_wait_for_multiple_stubborn_processes
    Dir.mktmpdir do |dir|
      pid_files = [File.join(dir, "stubborn1.pid"), File.join(dir, "stubborn2.pid")]
      runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0)

      threads = pid_files.map do |pf|
        Thread.new do
          runner.run(
            "#{RbConfig.ruby} -e 'trap(\"TERM\") {}; File.write(#{"#{pf}.tmp".inspect}, Process.pid.to_s); File.rename(#{"#{pf}.tmp".inspect}, #{pf.inspect}); sleep 4'",
            chdir: dir,
            timeout: 10.0
          )
        rescue Rbymtnts::InterruptedError => e
          e
        end
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.02 until pid_files.all? { |pf| File.file?(pf) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert pid_files.all? { |pf| File.file?(pf) }, "Expected both stubborn processes to start"

      pids = pid_files.map { |pf| Integer(File.read(pf).strip) }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      graceful_thread = Thread.new { runner.cancel(signal_name: "INT", force: false) }
      sleep 0.05
      runner.cancel(signal_name: "INT", force: true)
      graceful_thread.join
      results = threads.map(&:value)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_operator elapsed, :<, 2.0, "Force cancel must interrupt multi-process grace wait"
      results.each do |res|
        assert_instance_of Rbymtnts::InterruptedError, res
        assert_equal "INT", res.signal_name
      end
      pids.each do |pid|
        assert wait_until_process_exits(pid), "Force-cancelled process #{pid} must be terminated"
      end
    end
  end

  def test_sigkill_waits_for_lingering_grandchild_group_to_exit
    Dir.mktmpdir do |dir|
      # Normal SIGTERM -> SIGKILL path when direct child exits before stubborn grandchild
      pid_file = File.join(dir, "orphan_normal.pid")
      script = File.join(dir, "spawn_orphan_normal.rb")
      child_code = "trap('TERM') {}; File.write(#{"#{pid_file}.tmp".inspect}, \"\#{Process.pid}:\#{Process.getpgrp}\"); File.rename(#{"#{pid_file}.tmp".inspect}, #{pid_file.inspect}); sleep 4"
      File.write(script, <<~RUBY)
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
        Process.detach(child)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
        sleep 0.01 until File.file?(#{pid_file.inspect}) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.05)
      result = runner.run("#{RbConfig.ruby} #{script}", chdir: dir, timeout: 5.0)
      assert_predicate result, :success?
      assert File.file?(pid_file)

      grandchild_pid, pgid = File.read(pid_file).strip.split(":").map { |v| Integer(v) }
      begin
        refute process_group_alive?(pgid), "Lingering grandchild process group must be gone when run returns after SIGKILL"
        refute process_alive?(grandchild_pid), "Lingering grandchild must be gone when run returns after SIGKILL"
      ensure
        begin
          Process.kill("KILL", -pgid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
        wait_until_process_exits(grandchild_pid)
      end

      # force: true immediate SIGKILL path when direct child exits before stubborn grandchild
      force_pid_file = File.join(dir, "orphan_force.pid")
      force_script = File.join(dir, "spawn_orphan_force.rb")
      force_child_code = "trap('TERM') {}; File.write(#{"#{force_pid_file}.tmp".inspect}, \"\#{Process.pid}:\#{Process.getpgrp}\"); File.rename(#{"#{force_pid_file}.tmp".inspect}, #{force_pid_file.inspect}); sleep 4"
      File.write(force_script, <<~RUBY)
        child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{force_child_code.inspect})
        Process.detach(child)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
        sleep 0.01 until File.file?(#{force_pid_file.inspect}) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      RUBY

      force_runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0)
      run_thread = Thread.new do
        force_runner.run("#{RbConfig.ruby} #{force_script}", chdir: dir, timeout: 10.0)
      rescue Rbymtnts::InterruptedError => e
        e
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.01 until File.file?(force_pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert File.file?(force_pid_file)

      force_gc_pid, force_pgid = File.read(force_pid_file).strip.split(":").map { |v| Integer(v) }
      # Wait until direct child (process group leader) has exited while grandchild still holds the group
      assert wait_until_process_exits(force_pgid, timeout: 2.0), "Expected direct child to exit before force cancel"
      assert process_group_alive?(force_pgid), "Expected grandchild to keep process group alive before force cancel"

      begin
        force_runner.cancel(signal_name: "INT", force: true)
        refute process_group_alive?(force_pgid), "Lingering grandchild process group must be gone when force cancel returns"
        refute process_alive?(force_gc_pid), "Lingering grandchild must be gone when force cancel returns"
        assert_instance_of Rbymtnts::InterruptedError, run_thread.value
      ensure
        run_thread.join
        begin
          Process.kill("KILL", -force_pgid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
        wait_until_process_exits(force_gc_pid)
      end
    end
  end

  def test_sigkill_wait_returns_within_kill_wait_when_group_remains_alive
    Dir.mktmpdir do |dir|
      # Normal SIGTERM -> SIGKILL path with a process group that keeps reporting alive at the OS boundary
      normal_runner = Rbymtnts::CommandRunner.new(kill_grace: 0.05, kill_wait: 0.25)
      with_process_kill_override(lambda { |original_kill, signal, *pids|
        next 0 if signal == 0 && pids.size == 1 && pids[0].is_a?(Integer) && pids[0] < 0

        original_kill.call(signal, *pids)
      }) do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = normal_runner.run("#{RbConfig.ruby} -e 'exit 0'", chdir: dir, timeout: 5.0)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        assert_predicate result, :success?
        assert_operator elapsed, :>=, 0.27, "Normal path must wait kill_grace and kill_wait after SIGKILL"
        assert_operator elapsed, :<, 0.75, "Normal path must honor kill_wait bound instead of waiting indefinitely or DEFAULT_KILL_WAIT"
      end

      # force: true path with a process group that keeps reporting alive (must wait kill_wait, not skip on force_kill?, and bound total wait)
      force_runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0, kill_wait: 0.15)
      ready_file = File.join(dir, "bounded_force.ready")
      ready_tmp = "#{ready_file}.tmp"

      with_process_kill_override(lambda { |original_kill, signal, *pids|
        next 0 if signal == 0 && pids.size == 1 && pids[0].is_a?(Integer) && pids[0] < 0

        original_kill.call(signal, *pids)
      }) do
        run_thread = Thread.new do
          force_runner.run(
            "#{RbConfig.ruby} -e 'File.write(#{ready_tmp.inspect}, Process.pid.to_s); File.rename(#{ready_tmp.inspect}, #{ready_file.inspect}); exit 0'",
            chdir: dir,
            timeout: 10.0
          )
        rescue Rbymtnts::InterruptedError => e
          e
        end

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
        sleep 0.01 until File.file?(ready_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        assert File.file?(ready_file)
        child_pid = Integer(File.read(ready_file).strip)
        assert wait_until_process_exits(child_pid, timeout: 2.0)

        cancel_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        force_runner.cancel(signal_name: "INT", force: true)
        cancel_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - cancel_started
        run_res = run_thread.value
        total_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - cancel_started

        assert_instance_of Rbymtnts::InterruptedError, run_res
        assert_operator cancel_elapsed, :>=, 0.13, "Force SIGKILL must still wait kill_wait for lingering group"
        assert_operator cancel_elapsed, :<, 0.75, "Force SIGKILL must return once kill_wait elapses"
        assert_operator total_elapsed, :<, 0.85, "Grace wait on run thread must break on force_kill? and bound SIGKILL wait"
      end
    end
  end

  def test_sigkill_joins_direct_child_even_when_kill_wait_is_zero
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "direct_zero_wait.pid")
      pid_tmp = "#{pid_file}.tmp"
      runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0, kill_wait: 0)

      run_thread = Thread.new do
        runner.run(
          "exec #{RbConfig.ruby} -e 'trap(\"TERM\") {}; File.write(#{pid_tmp.inspect}, Process.pid.to_s); File.rename(#{pid_tmp.inspect}, #{pid_file.inspect}); sleep 4'",
          chdir: dir,
          timeout: 10.0
        )
      rescue Rbymtnts::InterruptedError => e
        e
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
      sleep 0.01 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      assert File.file?(pid_file)
      child_pid = Integer(File.read(pid_file).strip)

      begin
        runner.cancel(signal_name: "INT", force: true)
        refute process_alive?(child_pid), "Direct child must already be reaped on return even when kill_wait is 0"
        assert_instance_of Rbymtnts::InterruptedError, run_thread.value
      ensure
        run_thread.join
        begin
          Process.kill("KILL", child_pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
        wait_until_process_exits(child_pid)
      end
    end
  end

  def test_sigkill_waits_through_transient_eperm_until_group_exits
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.02, kill_wait: 0.5)
      eperm_probes = 0
      seen_kill = false

      with_process_kill_override(lambda { |original_kill, signal, *pids|
        if pids.size == 1 && pids[0].is_a?(Integer) && pids[0] < 0
          if signal == "KILL"
            seen_kill = true
          elsif signal == 0
            if !seen_kill || eperm_probes < 3
              eperm_probes += 1 if seen_kill
              raise Errno::EPERM
            end
            raise Errno::ESRCH
          end
        end
        original_kill.call(signal, *pids)
      }) do
        result = runner.run("#{RbConfig.ruby} -e 'exit 0'", chdir: dir, timeout: 5.0)
        assert_predicate result, :success?
        assert seen_kill, "Expected transient EPERM to trigger SIGKILL escalation"
        assert_equal 3, eperm_probes, "Expected SIGKILL wait to continue polling through transient EPERM until ESRCH"
      end
    end
  end

  def test_timeout_terminates_group_only_once_when_group_remains_alive
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.05, kill_wait: 0.05)
      sent_signals = []

      with_process_kill_override(lambda { |original_kill, signal, *pids|
        next 0 if signal == 0

        sent_signals << signal
        original_kill.call(signal, *pids)
      }) do
        result = runner.run("#{RbConfig.ruby} -e 'sleep 4'", chdir: dir, timeout: 0.1)
        assert_predicate result, :timed_out?
      end

      assert_equal %w[TERM KILL], sent_signals
    end
  end

  # The OS may reuse the ID of a group that has already exited.
  def test_finished_process_group_is_never_signaled
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new
      sent_signals = []

      with_process_kill_override(lambda { |original_kill, signal, *pids|
        sent_signals << signal unless signal == 0
        original_kill.call(signal, *pids)
      }) do
        assert_predicate runner.run("exit 0", chdir: dir, timeout: 5.0), :success?
        runner.cancel
      end

      assert_empty sent_signals
    end
  end

  def test_aborted_run_waits_for_direct_child_that_left_its_process_group
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "left_group.pid")
      pid_tmp = "#{pid_file}.tmp"
      script = File.join(dir, "leave_group.rb")
      File.write(script, <<~RUBY)
        Process.setpgid(0, #{Process.getpgrp})
        File.write(#{pid_tmp.inspect}, Process.pid.to_s)
        File.rename(#{pid_tmp.inspect}, #{pid_file.inspect})
        sleep 0.5
      RUBY

      runner = Rbymtnts::CommandRunner.new(kill_grace: 0.01, kill_wait: 0.01)
      run_thread = Thread.new { runner.run("exec #{RbConfig.ruby} #{script}", chdir: dir, timeout: 10.0) }
      begin
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
        sleep 0.01 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        assert File.file?(pid_file), "Expected direct child to leave its process group"
        child_pid = Integer(File.read(pid_file))
        refute process_group_alive?(child_pid), "Expected the original process group to be empty"

        run_thread.kill
        run_thread.join
        refute process_alive?(child_pid), "Aborted run must not return while the direct child is running"
      ensure
        run_thread.kill
        run_thread.join
      end
    end
  end

  def test_failed_detach_kills_and_reaps_spawned_process_group
    [ThreadError, SecurityError].each do |error_class|
      Dir.mktmpdir do |dir|
        pid_file = File.join(dir, "grandchild.pid")
        script = File.join(dir, "spawn_stubborn.rb")
        child_code = "trap('TERM') {}; File.write(#{"#{pid_file}.tmp".inspect}, Process.pid.to_s); File.rename(#{"#{pid_file}.tmp".inspect}, #{pid_file.inspect}); sleep 30"
        File.write(script, <<~RUBY)
          child = Process.spawn(#{RbConfig.ruby.inspect}, "-e", #{child_code.inspect})
          Process.wait(child)
        RUBY

        runner = Rbymtnts::CommandRunner.new
        detach_error = error_class.new("simulated detach failure")
        child_pid = nil
        begin
          raised = with_process_detach_override(lambda { |pid|
            child_pid = pid
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
            sleep 0.01 until File.file?(pid_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            raise detach_error
          }) do
            assert_raises(error_class) { runner.run("exec #{RbConfig.ruby} #{script}", chdir: dir, timeout: 10.0) }
          end
          assert_same detach_error, raised
          assert File.file?(pid_file), "Expected grandchild to start before Process.detach fails"

          refute process_alive?(child_pid), "Direct child must be gone when run raises"
          refute process_alive?(Integer(File.read(pid_file))), "Stubborn grandchild must be gone when run raises"
          assert_raises(Errno::ECHILD) { Process.waitpid(child_pid, Process::WNOHANG) }

          assert_predicate runner.run("exit 0", chdir: dir, timeout: 5.0), :success?
        ensure
          kill_and_reap(child_pid) if child_pid
        end
      end
    end
  end

  def test_failed_detach_sends_only_sigkill_and_waits_kill_wait_when_group_remains_alive
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new(kill_grace: 5.0, kill_wait: 0.2)
      sent_signals = []
      failed_at = nil
      child_pid = nil

      begin
        with_process_kill_override(lambda { |original_kill, signal, *pids|
          next 0 if signal == 0

          sent_signals << signal
          original_kill.call(signal, *pids)
        }) do
          with_process_detach_override(lambda { |pid|
            child_pid = pid
            failed_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            raise ThreadError, "simulated detach failure"
          }) do
            assert_raises(ThreadError) { runner.run("sleep 30", chdir: dir, timeout: 10.0) }
          end
        end
      ensure
        kill_and_reap(child_pid) if child_pid
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - failed_at

      assert_equal %w[KILL], sent_signals.uniq
      assert_operator elapsed, :>=, 0.2, "Must wait kill_wait for the group to exit"
      assert_operator elapsed, :<, 0.95, "Must not wait longer than kill_wait"
    end
  end

  def test_failed_detach_kills_direct_child_that_left_its_process_group
    Dir.mktmpdir do |dir|
      ready_file = File.join(dir, "left_group.ready")
      script = File.join(dir, "leave_group.rb")
      File.write(script, <<~RUBY)
        Process.setpgid(0, #{Process.getpgrp})
        File.write(#{ready_file.inspect}, "")
        sleep 10
      RUBY

      runner = Rbymtnts::CommandRunner.new
      child_pid = nil
      failed_at = nil
      begin
        with_process_detach_override(lambda { |pid|
          child_pid = pid
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5.0
          sleep 0.01 until File.file?(ready_file) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          failed_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          raise ThreadError, "simulated detach failure"
        }) do
          assert_raises(ThreadError) { runner.run("exec #{RbConfig.ruby} #{script}", chdir: dir, timeout: 10.0) }
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - failed_at

        assert File.file?(ready_file), "Expected direct child to leave its process group"
        assert_operator elapsed, :<, 5.0, "Must not wait for the direct child to exit by itself"
        assert_raises(Errno::ECHILD) { Process.waitpid(child_pid, Process::WNOHANG) }
      ensure
        kill_and_reap(child_pid) if child_pid
      end
    end
  end

  def test_failed_detach_raises_the_original_error_without_waiting_when_process_is_already_reaped
    Dir.mktmpdir do |dir|
      runner = Rbymtnts::CommandRunner.new(kill_wait: 10.0)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      with_process_detach_override(lambda { |pid|
        Process.waitpid(pid)
        raise ThreadError, "simulated detach failure"
      }) do
        assert_raises(ThreadError) { runner.run("exit 0", chdir: dir, timeout: 5.0) }
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_operator elapsed, :<, 5.0, "Must not wait kill_wait once the group has exited"
    end
  end

  private

  def with_process_detach_override(replacement)
    original_detach = Process.method(:detach)
    Process.singleton_class.send(:remove_method, :detach)
    Process.define_singleton_method(:detach) { |pid| replacement.call(pid) }
    yield
  ensure
    Process.singleton_class.send(:remove_method, :detach)
    Process.define_singleton_method(:detach, original_detach)
  end

  def kill_and_reap(pid)
    [-pid, pid].each do |target|
      Process.kill("KILL", target)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
    Process.waitpid(pid)
  rescue Errno::ECHILD
    nil
  end

  def with_process_kill_override(wrapper)
    original_kill = Process.method(:kill)
    Process.singleton_class.send(:remove_method, :kill)
    Process.define_singleton_method(:kill) do |*args|
      wrapper.call(original_kill, *args)
    end
    yield
  ensure
    if original_kill
      Process.singleton_class.send(:remove_method, :kill) if Process.singleton_class.method_defined?(:kill, false)
      Process.define_singleton_method(:kill, original_kill)
    end
  end

  def process_group_alive?(pgid)
    Process.kill(0, -pgid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end
end
