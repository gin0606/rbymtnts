# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsArQuery
      include ChainRemoval

      NAME = "rails_ar_query"

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        record_chain_program(node) { |call| target_call?(call) } if node.is_a?(Prism::ProgramNode)
        return [] unless node.is_a?(Prism::CallNode)

        context = chain_context(node) { |call| target_call?(call) }
        return [] unless context

        where_not_call?(node) ? mutate_where_not(node, context) : mutate_ar_chain_removal(node, context)
      end

      private

      def target_call?(call)
        return false unless CALL_OPERATORS.include?(call.call_operator_loc&.slice) && call.block.nil?

        where_not_call?(call) || chain_removal_call?(call)
      end

      def where_not_call?(call)
        return false unless call.name == :not && !call.arguments.nil?

        where_call = call.receiver
        where_call.is_a?(Prism::CallNode) &&
          where_call.name == :where &&
          where_call.arguments.nil? &&
          where_call.block.nil?
      end

      def chain_removal_call?(call)
        case call.name
        when :unscoped
          call.arguments.nil?
        when :distinct
          call.arguments.nil? || single_positional_argument?(call.arguments)
        when :limit, :offset
          single_positional_argument?(call.arguments)
        else
          false
        end
      end

      def single_positional_argument?(arguments)
        return false if arguments.nil?

        items = arguments.arguments
        return false unless items.size == 1

        first = items.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        return false if first.nil? # rbymtnts:disable conditional, boolean -- Steep type narrowing (size == 1 guarantees non-nil element)

        positional_argument?(first)
      end

      def positional_argument?(node)
        !node.is_a?(Prism::KeywordHashNode) &&
          !node.is_a?(Prism::SplatNode) &&
          !node.is_a?(Prism::ForwardingArgumentsNode)
      end

      def mutate_where_not(node, context)
        where_call = node.receiver
        return [] unless where_call.is_a?(Prism::CallNode) # rbymtnts:disable conditional -- Steep type narrowing (guaranteed by where_not_call?)

        where_msg = where_call.message_loc
        not_msg = node.message_loc
        return [] unless where_msg && not_msg # rbymtnts:disable conditional, logical, logical_side_removal -- Steep type narrowing (named CallNode always has message_loc)

        del_loc, rep = where_not_removal_target(node.location, where_msg, not_msg)
        return [] if heredoc_crossed?(del_loc, context.heredoc_lines)

        valid_where_not?(node, del_loc, rep.b, context) ? [[del_loc, rep]] : []
      end

      def where_not_removal_target(location, where_msg, not_msg)
        gap_loc = span(location, where_msg.end_offset, not_msg.end_offset)
        if gap_loc.slice.start_with?("\r", "\n")
          [span(location, where_msg.start_offset, not_msg.end_offset), where_msg.slice]
        else
          [gap_loc, ""]
        end
      end

      def mutate_ar_chain_removal(node, context)
        arguments = node.arguments
        return [] if arguments && !removable_call_arguments?(node, arguments)

        mutate_chain_removal(node, context)
      end

      def removable_call_arguments?(call_node, arguments)
        !contains_heredoc?(arguments) && lexical_safe_to_remove?(arguments, context_node: call_node)
      end

      def valid_where_not?(node, del_loc, rep_bytes, context)
        target = mutated_spine_target(context, del_loc, rep_bytes)
        base = context.base_offset
        target.is_a?(Prism::CallNode) &&
          target.name == :where &&
          target.location.start_offset == node.location.start_offset - base &&
          target.location.end_offset == node.location.end_offset - base - del_loc.length + rep_bytes.bytesize
      end
    end
  end
end
