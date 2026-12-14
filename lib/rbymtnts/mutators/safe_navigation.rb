# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class SafeNavigation
      NAME = "safe_navigation"

      def name
        NAME
      end

      def mutate(node)
        operator_loc = case node
        when Prism::CallNode, Prism::CallOperatorWriteNode,
             Prism::CallOrWriteNode, Prism::CallAndWriteNode
          node.call_operator_loc
        end

        return [] if operator_loc.nil? || operator_loc.slice != "&."

        [[operator_loc, "."]]
      end
    end
  end
end
