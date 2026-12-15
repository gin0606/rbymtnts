# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module CallNameSwap
      private

      def mutate_call_name(node, replacements)
        return [] unless node.is_a?(Prism::CallNode)

        targets = replacements[node.name]
        return [] unless targets

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (named CallNode always has message_loc)

        target_list = targets.is_a?(Array) ? targets : [targets]
        if node.variable_call? && node.location.end_offset != message_loc.end_offset
          return target_list.map { |replacement| [node.location, "#{node.name}: #{replacement}"] }
        end

        target_list.map { |replacement| [message_loc, replacement] }
      end
    end
  end
end
