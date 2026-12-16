# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class HashElementRemoval
      include CollectionLiteral

      NAME = "hash_element_removal"

      def name
        NAME
      end

      def mutate(node)
        element_removals(node, Prism::HashNode)
      end
    end
  end
end
