# frozen_string_literal: true

module Rbymtnts
  # Runs parallel workers and stops all of them when one fails.
  class WorkerGroup
    # on_abort is called at most once and must make running workers finish soon without raising.
    def initialize(on_abort:)
      @on_abort = on_abort
      @mutex = Mutex.new
      @error = nil #: Exception?
      @interruption = nil #: InterruptedError?
      @aborted = false
    end

    # Yields each worker index in its own thread and returns or raises only after every thread has ended.
    # Errors raised by a worker are kept for raise_failure, except those that end its thread, such as SecurityError.
    def run(worker_count)
      threads = [] #: Array[Thread]
      joined = false
      begin
        worker_count.times do |index|
          threads << QuietThread.start { work { yield index } }
        end
        threads.each(&:join)
        joined = true
      ensure
        unless joined
          abort_workers
          # join would raise the exception that ended the thread.
          threads.each { |thread| sleep(CommandRunner::POLL_INTERVAL) while thread.alive? }
        end
      end
    end

    # Workers check this before they take more work.
    def stopping?
      @mutex.synchronize { @aborted || !@interruption.nil? }
    end

    def raise_failure
      failure = @mutex.synchronize { @error || @interruption }
      raise failure if failure
    end

    private

    def work
      finished = false
      yield
      finished = true
    rescue InterruptedError => e
      # Whoever interrupted the worker is already stopping the running commands.
      @mutex.synchronize { @interruption ||= e }
      finished = true
    rescue StandardError, ScriptError => e
      @mutex.synchronize { @error ||= e }
    ensure
      abort_workers unless finished
    end

    def abort_workers
      first = @mutex.synchronize do
        next false if @aborted

        @aborted = true
      end
      @on_abort.call if first
    end
  end
end
