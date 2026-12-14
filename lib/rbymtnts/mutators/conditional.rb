# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class Conditional
      NAME = "conditional"

      def name
        NAME
      end

      def mutate(node)
        case node
        when Prism::IfNode
          after_loc = node.if_keyword_loc.nil? ? node.then_keyword_loc : nil # rbymtnts:disable conditional -- true branch wraps adjacent then_keyword_loc on if/elsif; v1 only wraps ternary ?
          candidates_for(node.predicate, before_loc: node.if_keyword_loc, after_loc: after_loc)
        when Prism::UnlessNode
          candidates_for(node.predicate, before_loc: node.keyword_loc, after_loc: nil)
        else
          []
        end
      end

      private

      def candidates_for(predicate, before_loc:, after_loc:)
        return [] if contains_heredoc?(predicate)

        loc = predicate.location
        adjacent_before = !before_loc.nil? && before_loc.end_offset == loc.start_offset
        adjacent_after = !after_loc.nil? && after_loc.start_offset == loc.end_offset
        wrap = adjacent_before || adjacent_after
        current_bool = boolean_literal_value(predicate)

        [true, false].filter_map do |target|
          next if current_bool == target

          replacement = wrap ? "(#{target})" : target.to_s
          [loc, replacement]
        end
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
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          !opening.nil? && opening.slice.start_with?("<<")
        else
          false
        end
      end

      def boolean_literal_value(node)
        case node
        when Prism::TrueNode
          true
        when Prism::FalseNode
          false
        when Prism::ParenthesesNode
          body = node.body
          if body.is_a?(Prism::StatementsNode) && body.body.size == 1
            first = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
            first ? boolean_literal_value(first) : nil # rbymtnts:disable conditional -- invariant guard (size == 1 guarantees non-nil element)
          end
        end
      end
    end
  end
end
