# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module NodeUnwrapping
      private

      # Returns the expression inside parentheses that hold a single statement. Parentheses that are
      # empty or hold several statements are returned as they are.
      def unwrap_parentheses(node)
        while node.is_a?(Prism::ParenthesesNode)
          body = node.body
          # Prism puts the receiver of `def (receiver).name` directly in the parentheses.
          inner = body.is_a?(Prism::StatementsNode) ? sole_element(body.body) : body
          return node unless inner

          node = inner
        end
        node
      end

      def sole_element(nodes)
        case nodes
        in [sole] then sole
        else nil
        end
      end
    end
  end
end
