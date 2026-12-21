# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module CallNameSwap
      include LexicalScope

      private

      def mutate_call_name(node, replacements)
        if node.is_a?(Prism::ProgramNode)
          record_implicit_calls(node)
          record_lexical_scope(node)
          return []
        end
        return [] unless node.is_a?(Prism::CallNode)

        targets = replacements[node.name]
        return [] unless targets

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (named CallNode always has message_loc)

        target_list = targets.is_a?(Array) ? targets : [targets]
        shorthand = implicit_shorthand_call?(node)
        shadowable = shadowable_call?(node)

        target_list.map do |replacement|
          qualified = (shadowable && lexical_local_variable_defined?(node, replacement.to_sym)) ? "self.#{replacement}" : replacement
          if shorthand
            [node.location, "#{node.name}: #{qualified}"]
          else
            [message_loc, qualified]
          end
        end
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

      def shadowable_call?(node)
        node.receiver.nil? &&
          node.opening_loc.nil? &&
          !(node.arguments.nil? && node.block.is_a?(Prism::BlockNode))
      end
    end
  end
end
