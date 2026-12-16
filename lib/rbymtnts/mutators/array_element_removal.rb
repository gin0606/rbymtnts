# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class ArrayElementRemoval
      include CollectionLiteral

      NAME = "array_element_removal"

      def name
        NAME
      end

      def mutate(node)
        element_removals(node, Prism::ArrayNode)
      end
    end
  end
end
