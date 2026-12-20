# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RescueExceptionRemoval
      include RescueRemoval

      NAME = "rescue_exception_removal"

      def name
        NAME
      end

      def mutate(node)
        if node.is_a?(Prism::ProgramNode)
          record_lexical_scope(node)
          record_program_heredocs(node, Prism::RescueNode)
          return []
        end
        return [] unless node.is_a?(Prism::RescueNode)

        exceptions = node.exceptions
        return [] if exceptions.size < 2

        index = lexical_index_for(node)
        source_bytes = node.location.source_lines.join.b
        heredocs = program_heredocs_for(node)

        exceptions.each_with_index.filter_map do |exception, idx|
          next if contains_heredoc?(exception)
          next unless index.safe_to_remove?(exception)

          select_valid_candidate(node, idx, source_bytes, heredocs)
        end
      end

      private

      def select_valid_candidate(node, idx, source_bytes, heredocs)
        removal_candidates(node, idx).find do |del_loc, replacement|
          next false if crosses_heredoc?(del_loc, node.location, heredocs)

          valid_exception_removal?(node, idx, del_loc, replacement, source_bytes)
        end
      end

      def removal_candidates(node, idx)
        exceptions = node.exceptions
        if idx == 0
          first_exception_candidates(node, exceptions.fetch(0).location, exceptions.fetch(1).location)
        elsif idx < exceptions.size - 1
          middle_exception_candidates(node.location, exceptions.fetch(idx).location, exceptions.fetch(idx + 1).location)
        else
          last_exception_candidates(node.location, exceptions.fetch(idx - 1).location, exceptions.fetch(idx).location)
        end
      end

      def first_exception_candidates(node, item, following)
        location = node.location
        comma = separator_comma(location, item.end_offset, following.start_offset)
        return [] unless comma

        after_comma = slice(location, comma + 1, following.start_offset).b
        return [] unless CLAUSE_GAP.match?(after_comma)

        needs_space = node.keyword_loc.end_offset == item.start_offset
        candidates = [] #: Array[[Prism::Location, String]]
        if after_comma.include?("\n") && item.start_line == item.end_line && node.keyword_loc.end_line == item.start_line
          candidates << [span(location, item.start_offset, comma + 1), needs_space ? " \\" : "\\"]
        end
        candidates << [span(location, item.start_offset, following.start_offset), needs_space ? " " : ""]
        candidates
      end

      def middle_exception_candidates(location, item, following)
        comma = separator_comma(location, item.end_offset, following.start_offset)
        return [] unless comma

        after_comma = slice(location, comma + 1, following.start_offset).b
        end_offset = comma + 1 + after_comma[SPACES].to_s.bytesize
        [[span(location, item.start_offset, end_offset), ""]]
      end

      def last_exception_candidates(location, previous, item)
        gap = slice(location, previous.end_offset, item.start_offset).b
        return [] unless CLAUSE_GAP.match?(gap)

        del_loc = span(location, previous.end_offset, item.end_offset)
        if line_ends_after?(location, item.end_offset)
          rep = source_text(location, kept_gap(gap) + line_breaks(item))
          return [[del_loc, rep]]
        end

        [[del_loc, ""], [del_loc, " "]]
      end

      def valid_exception_removal?(node, removed_index, del_loc, replacement, source_bytes)
        mutated = Mutation.replace_bytes(source_bytes, del_loc.start_offset, del_loc.end_offset, replacement.b)
        parsed = Prism.parse(mutated, version: Generator::PRISM_VERSION)
        return false unless parsed.success?

        target = find_rescue_at(parsed.value, node.keyword_loc.start_offset)
        return false unless target

        expected_exceptions = node.exceptions.each_with_index.filter_map { |ex, idx| node_signature(ex) unless idx == removed_index }
        target.exceptions.map { |ex| node_signature(ex) } == expected_exceptions &&
          node_signature(target.reference) == node_signature(node.reference) &&
          statements_signature(target.statements) == statements_signature(node.statements)
      end

      def find_rescue_at(root, keyword_start_offset)
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          return current if current.is_a?(Prism::RescueNode) && current.keyword_loc.start_offset == keyword_start_offset

          stack.concat(current.compact_child_nodes)
        end
        nil
      end

      def node_signature(node)
        node ? [node.class, node.slice.b] : nil
      end

      def statements_signature(statements)
        return nil unless statements

        statements.body.map { |stmt| node_signature(stmt) }
      end
    end
  end
end
