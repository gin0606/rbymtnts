# frozen_string_literal: true

module Rbymtnts
  module Mutators
    class MethodCall
      include CallNameSwap

      NAME = "method_call"

      REPLACEMENTS = {
        select: "reject",
        filter: "reject",
        reject: "select",
        map: "each",
        any?: "all?",
        all?: "any?",
        first: "last",
        last: "first",
        blank?: "present?",
        present?: "blank?"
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
