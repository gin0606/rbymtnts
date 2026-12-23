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
        digests = {} #: Hash[String, String]
        file_digests.each do |path, digest|
          key = Mutation.utf8_display(path)
          if digests.key?(key)
            raise ExecutionError, "Multiple file paths map to the same UTF-8 file_digests key: #{key.inspect}"
          end
          digests[key] = digest
        end
        digests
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

      def self.serialize_ignored(ignored)
        data = serialize_mutation(ignored.mutation).merge(
          "ignore_source" => ignored.source,
          "ignore_reason" => ignored.reason
        )
        data["ignore_rule_index"] = ignored.rule_index unless ignored.rule_index.nil?
        data["directive_line"] = ignored.directive_line unless ignored.directive_line.nil?
        data
      end

      # Empty unless the run used test_commands rules.
      def self.serialize_test_commands(run_result)
        test_commands = run_result.test_commands
        return {} if test_commands.nil?

        {
          "test_commands" => test_commands.map do |item|
            {
              "test_command" => Mutation.utf8_display(item.test_command),
              "file_paths" => item.file_paths.map { |path| Mutation.utf8_display(path) },
              "baseline_duration" => item.baseline_duration,
              "timeout_seconds" => item.timeout
            }
          end
        }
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
          **self.class.serialize_test_commands(run_result),
          "file_digests" => self.class.serialize_file_digests(run_result.file_digests),
          "mutations" => run_result.results.map { |result| self.class.serialize_result(result) }
        }
        unless run_result.ignored_mutations.nil?
          payload["ignored_mutations"] = run_result.ignored_mutations.map { |ignored| self.class.serialize_ignored(ignored) }
        end
        "#{JSON.pretty_generate(payload)}\n"
      end

      def format_list(mutations, ignored_count: nil, ignored_mutations: nil)
        resolved_ignored = IgnoredMutation.resolve_count(ignored_count, ignored_mutations)

        payload = {
          "total" => mutations.size,
          "ignored" => resolved_ignored,
          "mutations" => mutations.map { |mutation| self.class.serialize_mutation(mutation) }
        }
        unless ignored_mutations.nil?
          payload["ignored_mutations"] = ignored_mutations.map { |ignored| self.class.serialize_ignored(ignored) }
        end
        "#{JSON.pretty_generate(payload)}\n"
      end
    end
  end
end
