# frozen_string_literal: true

require "bundler"
require "tempfile"

module Rbymtnts
  class CommandRunner
    DEFAULT_KILL_GRACE = 1.0
    POLL_INTERVAL = 0.02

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

    def initialize(kill_grace: DEFAULT_KILL_GRACE)
      @kill_grace = kill_grace.to_f
    end

    def run(command, chdir:, timeout: nil, env: {})
      Tempfile.create("rbymtnts-out-") do |out_file|
        Tempfile.create("rbymtnts-err-") do |err_file|
          execute(command, chdir: chdir, timeout: timeout, env: env, out_file: out_file, err_file: err_file)
        end
      end
    end

    private

    def execute(command, chdir:, timeout:, env:, out_file:, err_file:)
      start_time = monotonic_time
      timed_out = false

      pid, wait_thread = Bundler.with_unbundled_env do
        spawned_pid = Kernel.spawn(
          env,
          command,
          chdir: chdir,
          pgroup: true,
          in: File::NULL,
          out: out_file,
          err: err_file
        )
        [spawned_pid, Process.detach(spawned_pid)]
      end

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
      end

      duration = monotonic_time - start_time
      Result.new(
        exit_status: status&.exitstatus,
        termsig: status&.termsig,
        timed_out: timed_out,
        duration: duration,
        stdout: read_tempfile(out_file),
        stderr: read_tempfile(err_file)
      )
    end

    def terminate_process_group(pid, wait_thread)
      signal_group("TERM", pid)
      deadline = monotonic_time + @kill_grace
      wait_thread.join(@kill_grace)

      while group_alive?(pid)
        remaining = deadline - monotonic_time
        break if remaining <= 0

        sleep([remaining, POLL_INTERVAL].min)
      end

      signal_group("KILL", pid)
      wait_thread.join
    end

    def signal_group(signal, pid)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def group_alive?(pid)
      Process.kill(0, -pid)
      true
    rescue Errno::ESRCH, Errno::EPERM
      false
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
