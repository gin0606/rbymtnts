# frozen_string_literal: true

module Rbymtnts
  module Reporter
    class Progress
      def initialize(io)
        @io = io
        @mutex = Mutex.new
      end

      def baseline_started
        emit("Running baseline...")
      end

      def baseline_finished(duration:, timeout:, total_mutations:, workers:)
        mutation_label = (total_mutations == 1) ? "1 mutation" : "#{total_mutations} mutations"
        worker_label = (workers == 1) ? "1 worker" : "#{workers} workers"
        emit(sprintf(
          "Baseline passed in %.2fs (timeout: %.2fs). Running %s with %s...",
          duration,
          timeout,
          mutation_label,
          worker_label
        ))
      end

      def mutation_finished(completed:, total:, result:)
        label = result.status.to_s.upcase
        emit(sprintf(
          "[%d/%d] %s %s (%s) %.2fs",
          completed,
          total,
          label,
          result.mutation.location_label,
          result.mutation.mutator,
          result.duration
        ))
      end

      def interrupted(signal_name)
        emit("Interrupted (SIG#{signal_name}), stopping workers and cleaning up...")
      end

      private

      def emit(line)
        @mutex.synchronize do
          io = @io
          io.write("#{line}\n")
          case io
          when IO
            io.flush
          end
        end
      rescue IOError, SystemCallError
        nil
      end
    end
  end
end
