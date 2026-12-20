# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class MethodChainRemoval
      include ChainRemoval

      NAME = "method_chain_removal"
      TARGET_NAMES = %i[
        compact uniq flatten reverse sort
        strip lstrip rstrip chomp chop downcase upcase capitalize swapcase
        compact_blank squish presence
      ].freeze

      def name
        NAME
      end

      def mutate(node)
        record_chain_program(node) { |call| target_call?(call) } if node.is_a?(Prism::ProgramNode)
        return [] unless node.is_a?(Prism::CallNode)

        context = chain_context(node) { |call| target_call?(call) }
        return [] unless context

        mutate_chain_removal(node, context)
      end

      private

      def target_call?(call)
        return false unless CALL_OPERATORS.include?(call.call_operator_loc&.slice)
        return false unless call.arguments.nil? && call.block.nil? && TARGET_NAMES.include?(call.name)

        !(call.name == :squish && heredoc_receiver?(call.receiver))
      end

      def heredoc_receiver?(node)
        while node.is_a?(Prism::ParenthesesNode)
          body = node.body
          return false unless body.is_a?(Prism::StatementsNode) && body.body.size == 1

          node = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        end
        return false if node.nil? # rbymtnts:disable conditional, boolean -- Steep type narrowing (receiver is present for . / &. calls and size == 1 guarantees non-nil)

        heredoc_node?(node)
      end
    end
  end
end
