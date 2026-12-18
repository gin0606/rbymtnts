# frozen_string_literal: true

require "json"

module Rbymtnts
  module Reporter
    class Json
      def self.serialize_summary(summary)
        {
          "total" => summary.total,
          "killed" => summary.killed,
          "survived" => summary.survived,
          "timeout" => summary.timeout,
          "ignored" => summary.ignored,
          "score" => summary.score
        }
      end

      def self.serialize_file_digests(file_digests)
        file_digests.transform_keys { |path| Mutation.utf8_display(path) }
      end

      def self.serialize_result(result)
        data = serialize_mutation(result.mutation).merge(
          "status" => result.status.to_s,
          "duration" => result.duration,
          "exit_status" => result.exit_status,
          "termsig" => result.termsig
        )
        data["stdout_excerpt"] = result.stdout_excerpt unless result.stdout_excerpt.nil?
        data["stderr_excerpt"] = result.stderr_excerpt unless result.stderr_excerpt.nil?
        data
      end

      def self.serialize_mutation(mutation)
        {
          "id" => mutation.id,
          "file_path" => Mutation.utf8_display(mutation.file_path),
          "start_line" => mutation.start_line,
          "end_line" => mutation.end_line,
          "mutator" => mutation.mutator,
          "method_scope" => mutation.method_scope,
          "original" => mutation.original,
          "replacement" => mutation.replacement,
          "before_lines" => mutation.before_lines,
          "after_lines" => mutation.after_lines
        }
      end

      def format(run_result)
        payload = {
          "rbymtnts_version" => Rbymtnts::VERSION,
          "summary" => self.class.serialize_summary(run_result.summary),
          "baseline_duration" => run_result.baseline_duration,
          "timeout_seconds" => run_result.timeout,
          "file_digests" => self.class.serialize_file_digests(run_result.file_digests),
          "mutations" => run_result.results.map { |result| self.class.serialize_result(result) }
        }
        "#{JSON.pretty_generate(payload)}\n"
      end

      def format_list(mutations, ignored_count: 0)
        payload = {
          "total" => mutations.size,
          "ignored" => ignored_count,
          "mutations" => mutations.map { |mutation| self.class.serialize_mutation(mutation) }
        }
        "#{JSON.pretty_generate(payload)}\n"
      end
    end
  end
end
