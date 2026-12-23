# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module HeredocGuard
      private

      def collect_heredocs(root)
        heredoc_spans(subtree_nodes(root))
      end

      def subtree_nodes(root)
        nodes = [root] #: Array[Prism::Node]
        nodes.each { |node| nodes.concat(node.compact_child_nodes) }
      end

      def heredoc_spans(nodes)
        nodes.filter_map do |node|
          locations = heredoc_locations(node)
          next unless locations

          opening, closing = locations
          [opening.start_offset, closing.start_offset, closing.end_offset]
        end
      end

      # A deletion never starts or ends at or inside a terminator, so it either contains the start of
      # the terminator or leaves the heredoc intact.
      def deletes_heredoc_closing?(location, heredocs)
        heredocs.any? { |_, close_start, _| close_start.between?(location.start_offset, location.end_offset) }
      end

      def contains_heredoc?(root)
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          return true if heredoc_node?(current)

          stack.concat(current.compact_child_nodes)
        end
        false
      end

      def heredoc_node?(node)
        !heredoc_locations(node).nil?
      end

      def heredoc_locations(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          return nil if opening.nil? || !opening.slice.start_with?("<<")

          # Source that parses has no unclosed heredoc.
          closing = node.closing_loc #: Prism::Location
          [opening, closing]
        end
      end
    end
  end
end
