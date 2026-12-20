# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module RescueRemoval
      include LayoutKeeping

      private

      def record_program_heredocs(program, node_class)
        nodes = Set.new.compare_by_identity #: Set[Prism::Node]
        spans = [] #: Array[[Integer, Integer]]
        stack = [program] #: Array[Prism::Node]

        while (current = stack.pop)
          nodes.add(current) if current.is_a?(node_class)
          span = heredoc_closing_span(current)
          spans << span if span
          stack.concat(current.compact_child_nodes)
        end

        @heredocs = spans
        @program_nodes = nodes
      end

      def program_heredocs_for(node)
        @program_nodes&.include?(node) ? @heredocs : nil
      end

      def heredoc_closing_span(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          return nil if opening.nil? || !opening.slice.start_with?("<<")

          closing = node.closing_loc
          return nil if closing.nil? # rbymtnts:disable conditional -- unclosed heredoc is unreachable on valid AST

          [closing.start_offset, closing.end_offset]
        end
      end

      def crosses_heredoc?(del_loc, owner_loc, heredocs)
        if heredocs
          start_offset = del_loc.start_offset
          end_offset = del_loc.end_offset
          heredocs.any? { |close_start, close_end| start_offset < close_end && end_offset > close_start }
        else
          del_loc.start_line != del_loc.end_line && heredoc_opened_before?(owner_loc, del_loc.start_offset)
        end
      end
    end
  end
end
