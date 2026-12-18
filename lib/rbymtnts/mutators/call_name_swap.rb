# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module CallNameSwap
      private

      def mutate_call_name(node, replacements)
        record_implicit_calls(node) if node.is_a?(Prism::ProgramNode)
        return [] unless node.is_a?(Prism::CallNode)

        targets = replacements[node.name]
        return [] unless targets

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (named CallNode always has message_loc)

        target_list = targets.is_a?(Array) ? targets : [targets]
        if implicit_shorthand_call?(node)
          return target_list.map { |replacement| [node.location, "#{node.name}: #{replacement}"] }
        end

        target_list.map { |replacement| [message_loc, replacement] }
      end

      def record_implicit_calls(program)
        calls = Set.new.compare_by_identity #: Set[Prism::Node]
        stack = [program] #: Array[Prism::Node]
        while (current = stack.pop)
          calls.add(current.value) if current.is_a?(Prism::ImplicitNode)
          stack.concat(current.compact_child_nodes)
        end
        @implicit_calls = calls
      end

      def implicit_shorthand_call?(node)
        @implicit_calls&.include?(node) || false
      end
    end
  end
end
