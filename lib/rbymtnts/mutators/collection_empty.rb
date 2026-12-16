# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class CollectionEmpty
      include CollectionLiteral

      NAME = "collection_empty"

      def name
        NAME
      end

      def mutate(node)
        emptying(node)
      end
    end
  end
end
