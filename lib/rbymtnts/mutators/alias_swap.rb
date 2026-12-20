# frozen_string_literal: true

module Rbymtnts
  module Mutators
    class AliasSwap
      include CallNameSwap

      NAME = "alias_swap"

      REPLACEMENTS = {
        map: "collect",
        collect: "map",
        select: "filter",
        filter: "select"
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
