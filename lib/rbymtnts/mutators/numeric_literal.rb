# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class NumericLiteral
      include NumericReplacement

      NAME = "numeric_literal"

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
    end
  end
end
