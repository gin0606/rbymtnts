# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class AliasSwap
      NAME = "alias_swap"

      REPLACEMENTS = {
        find: "detect",
        detect: "find"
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

        if node.variable_call? && node.location.end_offset != message_loc.end_offset
          return [[node.location, "#{node.name}: #{replacement}"]]
        end

        [[message_loc, replacement]]
      end
    end
  end
end
