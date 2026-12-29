# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class ErbOutputRemoval
      include ErbContext
      include HeredocGuard
      include LexicalScope

      NAME = "erb_output_removal"

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        template = erb_template
        return [] unless template && node.is_a?(Prism::StatementsNode)

        node.body.filter_map do |statement|
          next unless template.output?(statement)

          location = location_with_heredocs(statement)
          next unless location && lexical_index_for(statement).safe_to_remove_from_template?(statement, location)

          [location, ""]
        end
      end

      private

      # The bodies of heredocs can go on after the statement. The line break after the last one is kept.
      # nil if there is more code on the line before them.
      def location_with_heredocs(statement)
        location = statement.location
        heredocs_end = collect_heredocs(statement).map(&:last).max
        return location unless heredocs_end && heredocs_end > location.end_offset

        with_heredocs = location.copy(length: heredocs_end - location.start_offset)
        removed = with_heredocs.slice.b
        rest_of_line = removed.byteslice(location.length..).to_s[/.*/n].to_s
        with_heredocs.copy(length: removed.chomp.bytesize) unless rest_of_line.match?(CODE)
      end
    end
  end
end
