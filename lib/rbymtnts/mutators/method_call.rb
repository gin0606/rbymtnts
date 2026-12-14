# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class MethodCall
      NAME = "method_call"

      REPLACEMENTS = {
        select: "reject",
        filter: "reject",
        reject: "select",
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
        return [] unless node.is_a?(Prism::CallNode)

        replacement = REPLACEMENTS[node.name]
        return [] unless replacement

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (named CallNode always has message_loc)

        [[message_loc, replacement]]
      end
    end
  end
end
