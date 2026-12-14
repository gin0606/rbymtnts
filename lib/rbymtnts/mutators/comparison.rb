# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class Comparison
      include BinaryOperator

      NAME = "comparison"

      REPLACEMENTS = {
        :== => ["!="],
        :!= => ["=="],
        :< => ["<=", ">"],
        :<= => ["<"],
        :> => [">=", "<"],
        :>= => [">"]
      }.freeze

      def name
        NAME
      end

      def mutate(node)
        mutate_binary_call(node, REPLACEMENTS)
      end
    end
  end
end
