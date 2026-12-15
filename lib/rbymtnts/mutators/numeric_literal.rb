# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class NumericLiteral
      NAME = "numeric_literal"
      PRECEDING_WORD_BYTE = /\A[A-Za-z0-9_]\z/n

      def name
        NAME
      end

      def mutate(node)
        case node
        when Prism::IntegerNode, Prism::FloatNode
          return [] if node.value.zero?

          location = node.location
          replacement = needs_leading_space?(location) ? " 0" : "0"
          [[location, replacement]]
        else
          []
        end
      end

      private

      def needs_leading_space?(location)
        return false if location.start_offset == 0

        prev_byte = location.copy(start_offset: location.start_offset - 1, length: 1).slice.b
        PRECEDING_WORD_BYTE.match?(prev_byte)
      end
    end
  end
end
