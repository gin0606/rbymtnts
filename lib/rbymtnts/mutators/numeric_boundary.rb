# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class NumericBoundary
      include NumericReplacement

      NAME = "numeric_boundary"

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::IntegerNode)

        location = node.location
        [node.value - 1, node.value + 1].map { |target| [location, numeric_replacement(location, target)] }
      end
    end
  end
end
