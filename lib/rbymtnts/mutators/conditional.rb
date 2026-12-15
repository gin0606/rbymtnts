# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class Conditional
      include HeredocGuard

      NAME = "conditional"
      PRECEDING_ADJACENT_BYTE = /\A[A-Za-z0-9_]\z/n
      FOLLOWING_ADJACENT_BYTE = /\A[A-Za-z0-9_?]\z/n

      def name
        NAME
      end

      def mutate(node)
        case node
        when Prism::IfNode, Prism::UnlessNode
          candidates_for(node.predicate)
        else
          []
        end
      end

      private

      def candidates_for(predicate)
        return [] if contains_heredoc?(predicate)

        loc = predicate.location
        wrap = adjacent_before?(loc) || adjacent_after?(loc)
        current_bool = boolean_literal_value(predicate)

        [true, false].filter_map do |target|
          next if current_bool == target

          replacement = wrap ? "(#{target})" : target.to_s
          [loc, replacement]
        end
      end

      def adjacent_before?(loc)
        return false if loc.start_offset == 0

        prev_byte = loc.copy(start_offset: loc.start_offset - 1, length: 1).slice.b
        PRECEDING_ADJACENT_BYTE.match?(prev_byte)
      end

      def adjacent_after?(loc)
        next_byte = loc.copy(start_offset: loc.end_offset, length: 1).slice.b
        FOLLOWING_ADJACENT_BYTE.match?(next_byte)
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
