# frozen_string_literal: true

module Rbymtnts
  module Mutators
    class CardinalitySwap
      include CallNameSwap

      NAME = "cardinality_swap"

      REPLACEMENTS = {
        count: %w[size length].freeze,
        size: %w[count length].freeze,
        length: %w[count size].freeze
      }.freeze

      def name
        NAME
      end

      def mutate(node)
        mutate_call_name(node, REPLACEMENTS)
      end
    end
  end
end
