# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module HeredocGuard
      private

      def contains_heredoc?(root)
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          return true if heredoc_node?(current)

          stack.concat(current.compact_child_nodes)
        end
        false
      end

      def heredoc_node?(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          !opening.nil? && opening.slice.start_with?("<<")
        else
          false
        end
      end
    end
  end
end
