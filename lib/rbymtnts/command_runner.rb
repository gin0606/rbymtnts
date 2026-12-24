# frozen_string_literal: true

require "bundler"
require "tempfile"

module Rbymtnts
  class CommandRunner
    DEFAULT_KILL_GRACE = 1.0
    DEFAULT_KILL_WAIT = 1.0
    POLL_INTERVAL = 0.02 # rbymtnts:disable numeric_literal -- internal process-group polling cadence
    SPAWN_MUTEX = Mutex.new

    class Result
      attr_reader :exit_status, :termsig, :timed_out, :duration, :stdout, :stderr

      def initialize(exit_status:, timed_out:, duration:, stdout:, stderr:, termsig: nil)
        @exit_status = exit_status
        @termsig = termsig
        @timed_out = timed_out
        @duration = duration
        @stdout = stdout
        @stderr = stderr
      end

      def timed_out?
        @timed_out
      end

      def success?
        !@timed_out && @exit_status == 0
      end
    end

    def initialize(kill_grace: DEFAULT_KILL_GRACE, kill_wait: DEFAULT_KILL_WAIT)
      @kill_grace = kill_grace.to_f
      @kill_wait = kill_wait.to_f
      @mutex = Mutex.new
      @active_processes = {} #: Hash[Integer, Process::Waiter]
      @cancelled = false
      @force_kill = false
      @cancel_signal = nil #: String?
    end

    def reset_cancellation
      @mutex.synchronize do
        @cancelled = false
        @force_kill = false
        @cancel_signal = nil
      end
    end

    def cancel(signal_name: "INT", force: false)
      snapshot = @mutex.synchronize do
        @cancelled = true
        @cancel_signal ||= signal_name
        @force_kill = true if force
        @active_processes.dup
      end
      terminate_process_groups(snapshot, force: force)
    end

    def cancelled?
      @mutex.synchronize { @cancelled }
    end

    def run(command, chdir:, timeout: nil, env: {})
      check_cancelled!
      Tempfile.create("rbymtnts-out-") do |out_file| # rbymtnts:disable string_literal -- internal tempfile prefix
        Tempfile.create("rbymtnts-err-") do |err_file| # rbymtnts:disable string_literal -- internal tempfile prefix
          execute(command, chdir: chdir, timeout: timeout, env: env, out_file: out_file, err_file: err_file)
        end
      end
    end

    private

    def execute(command, chdir:, timeout:, env:, out_file:, err_file:)
      start_time = monotonic_time
      timed_out = false

      pid, wait_thread = spawn_process(command, chdir: chdir, env: env, out_file: out_file, err_file: err_file)

      terminated = false
      begin
        finished = wait_thread.join(timeout)
        if finished.nil?
          timed_out = true
          terminate_process_group(pid, wait_thread)
          terminated = true
        end
        status = wait_thread.value
      ensure
        if !terminated && (wait_thread.alive? || group_alive?(pid))
          terminate_process_group(pid, wait_thread)
        end
        @mutex.synchronize { @active_processes.delete(pid) }
      end

      check_cancelled!

      duration = monotonic_time - start_time
      Result.new(
        exit_status: status&.exitstatus, # rbymtnts:disable safe_navigation -- defensive nil guard (Process::Waiter#value can be nil if already reaped)
        termsig: status&.termsig, # rbymtnts:disable safe_navigation -- defensive nil guard (Process::Waiter#value can be nil if already reaped)
        timed_out: timed_out,
        duration: duration,
        stdout: read_tempfile(out_file),
        stderr: read_tempfile(err_file)
      )
    end

    def spawn_process(command, chdir:, env:, out_file:, err_file:)
      pid = 0
      wait_thread = nil #: Process::Waiter?
      cancelled_signal = nil #: String?
      force = false # rbymtnts:disable boolean -- concurrent cancel-during-spawn race window

      SPAWN_MUTEX.synchronize do
        check_cancelled!
        spawned_pid, detached = Bundler.with_unbundled_env do
          child_pid = Kernel.spawn(
            env,
            command,
            chdir: chdir,
            pgroup: true,
            in: File::NULL,
            out: out_file,
            err: err_file
          )
          [child_pid, detach_process(child_pid)]
        end
        pid = spawned_pid
        wait_thread = detached
        @mutex.synchronize do
          @active_processes[pid] = detached
          # rbymtnts:disable conditional, logical, string_literal -- concurrent cancel-during-spawn race window
          if @cancelled
            cancelled_signal = @cancel_signal || "INT"
            force = @force_kill
          end
          # rbymtnts:enable conditional, logical, string_literal
        end
      end

      # rbymtnts:disable conditional -- concurrent cancel-during-spawn race window and Steep wait_thread narrowing
      if cancelled_signal
        begin
          terminate_process_groups({pid => wait_thread}, force: force) if wait_thread
        ensure
          @mutex.synchronize { @active_processes.delete(pid) }
        end
        raise InterruptedError.new(cancelled_signal)
      end

      raise ExecutionError, "Failed to detach spawned process" unless wait_thread # rbymtnts:disable string_literal -- Steep wait_thread narrowing guard
      # rbymtnts:enable conditional
      [pid, wait_thread]
    end

    # Until Process.detach returns, neither the timeout nor cancel can reach the process.
    def detach_process(pid)
      wait_thread = Process.detach(pid)
    ensure
      kill_undetached_process_group(pid) unless wait_thread
    end

    def kill_undetached_process_group(pid)
      signal_group("KILL", pid)
      send_signal("KILL", pid) # The process may have left its group.
      begin
        Process.waitpid(pid)
      rescue Errno::ECHILD
        nil # Raising here would replace the error from Process.detach.
      end
      wait_until(monotonic_time + @kill_wait) { !group_alive?(pid) }
    end

    def check_cancelled!
      signal_name = @mutex.synchronize { @cancelled ? (@cancel_signal || "INT") : nil } # rbymtnts:disable string_literal -- defensive runtime fallback (@cancel_signal is set whenever @cancelled is true)
      raise InterruptedError.new(signal_name) if signal_name
    end

    def force_kill?
      @mutex.synchronize { @force_kill }
    end

    def terminate_process_group(pid, wait_thread)
      terminate_process_groups({pid => wait_thread}, force: false)
    end

    def terminate_process_groups(processes, force:)
      unless force
        processes.each_key { |pid| signal_group("TERM", pid) }
        deadline = monotonic_time + @kill_grace
        processes.each_value { |wt| wt.join(@kill_grace) } if processes.size == 1 # rbymtnts:disable conditional, numeric_literal -- false branch equivalent: wait_for_groups_exit handles 1-process case identically
        wait_for_groups_exit(processes, deadline, interrupt_on_force: true)
      end

      processes.each do |pid, wt|
        signal_group("KILL", pid) if wt.alive? || group_alive?(pid) # rbymtnts:disable conditional -- true branch equivalent: SIGKILL on exited group is ignored via ESRCH
      end
      processes.each_value(&:join)
      wait_for_groups_exit(processes, monotonic_time + @kill_wait)
    end

    def wait_for_groups_exit(processes, deadline, interrupt_on_force: false)
      wait_until(deadline) { !any_group_alive?(processes) || (interrupt_on_force && force_kill?) }
    end

    def wait_until(deadline)
      until yield
        remaining = deadline - monotonic_time
        break if remaining <= 0 # rbymtnts:disable comparison -- monotonic remaining == 0.0 loops once more cleanly

        sleep([remaining, POLL_INTERVAL].min)
      end
    end

    def any_group_alive?(processes)
      processes.any? { |pid, wt| wt.alive? || group_alive?(pid) }
    end

    def signal_group(signal, pid)
      send_signal(signal, -pid)
    end

    def send_signal(signal, target)
      Process.kill(signal, target)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def group_alive?(pid)
      Process.kill(0, -pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def read_tempfile(file)
      file.rewind
      file.read.force_encoding(Encoding::UTF_8).scrub
    end
  end
end
