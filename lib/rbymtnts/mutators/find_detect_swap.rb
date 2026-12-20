# frozen_string_literal: true

module Rbymtnts
  module Mutators
    class FindDetectSwap
      include CallNameSwap

      NAME = "find_detect_swap"

      REPLACEMENTS = {
        find: "detect",
        detect: "find"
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
