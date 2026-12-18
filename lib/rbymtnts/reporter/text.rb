# frozen_string_literal: true

module Rbymtnts
  module Reporter
    class Text
      def format(run_result)
        sections = [] #: Array[String]

        run_result.unresolved_results.each do |result|
          sections << format_unresolved(result)
        end

        sections << format_summary(run_result.summary)
        "#{sections.join("\n\n")}\n"
      end

      def format_list(mutations, ignored_count: nil, ignored_mutations: nil)
        resolved_ignored = IgnoredMutation.resolve_count(ignored_count, ignored_mutations)
        lines = mutations.map do |mutation|
          original = single_line(mutation.original)
          replacement = single_line(mutation.replacement)
          "#{mutation.location_label} [#{mutation.mutator}] #{original} -> #{replacement}"
        end
        lines << "Total: #{mutations.size} mutations (ignored: #{resolved_ignored})"
        "#{lines.join("\n")}\n"
      end

      private

      def format_unresolved(result)
        mutation = result.mutation
        label = result.timeout? ? "TIMEOUT" : "SURVIVED"
        lines = ["#{label} [#{mutation.mutator}] #{mutation.location_label}"]
        mutation.before_lines.each { |line| lines << "  -#{line}" }
        mutation.after_lines.each { |line| lines << "  +#{line}" }
        lines.join("\n")
      end

      def format_summary(summary)
        sprintf(
          "Summary: total=%d killed=%d survived=%d timeout=%d ignored=%d score=%.2f%%",
          summary.total,
          summary.killed,
          summary.survived,
          summary.timeout,
          summary.ignored,
          summary.score
        )
      end

      def single_line(text)
        text.gsub(/\s+/, " ").strip
      end
    end
  end
end
