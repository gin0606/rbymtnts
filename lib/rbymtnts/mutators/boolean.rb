# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class Boolean
      NAME = "boolean"

      def name
        NAME
      end

      def mutate(node)
        case node
        when Prism::TrueNode
          [[node.location, "false"]]
        when Prism::FalseNode
          [[node.location, "true"]]
        else
          []
        end
      end
    end
  end
end
