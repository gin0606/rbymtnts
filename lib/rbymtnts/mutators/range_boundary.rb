# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RangeBoundary
      NAME = "range_boundary"

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::RangeNode)
        return [] if node.right.nil?

        operator_loc = node.operator_loc
        replacement = if node.exclude_end?
          following_dot?(operator_loc) ? ".. " : ".."
        else
          "..."
        end

        [[operator_loc, replacement]]
      end

      private

      def following_dot?(location)
        location.copy(start_offset: location.end_offset, length: 1).slice.b == "."
      end
    end
  end
end
