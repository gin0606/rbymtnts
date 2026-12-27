# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class ArgumentSwap
      include ArgumentList
      include NodeUnwrapping

      NAME = "argument_swap"
      # Receiverless calls that do the same for each name given, so tests cannot notice the order of the
      # names except through the return value or the definition order. Calls are recognized by name and
      # form only.
      NAME_LISTING_CALLS = %i[
        attr attr_reader attr_writer attr_accessor private public protected module_function
        private_class_method public_class_method private_constant public_constant
      ].freeze

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        list = argument_list(node)
        return [] unless list

        items = list.fetch(0)
        positions = items.each_index.select { |index| swappable?(items.fetch(index)) }
        lists_names = lists_names?(node, items)
        names = positions.select { |index| lists_names && literal_name?(items.fetch(index)) }
        positions.combination(2).filter_map do |pair|
          swap(node, list, pair.fetch(0), pair.fetch(1)) unless (pair - names).empty?
        end
      end

      private

      # `delegate` is Active Support's only with `to:`; another method of that name may use the positions.
      def lists_names?(node, items)
        return false unless node.is_a?(Prism::CallNode) && node.receiver.nil?

        NAME_LISTING_CALLS.include?(node.name) || (node.name == :delegate && items.any? { |item| target_keyword?(item) })
      end

      def target_keyword?(item)
        return false unless item.is_a?(Prism::AssocNode)

        key = item.key
        key.is_a?(Prism::SymbolNode) && key.unescaped == "to"
      end

      def literal_name?(item)
        case (name = unwrap_parentheses(item))
        when Prism::SymbolNode, Prism::StringNode
          true
        when Prism::InterpolatedStringNode
          # Adjacent literals (`"a" "b"`) are parsed as one even without interpolation.
          name.parts.all?(Prism::StringNode)
        else
          false
        end
      end

      # Positional arguments, including an explicit hash (`{a: 1}`); keyword arguments, splats,
      # block arguments and `...` keep their places.
      def swappable?(item)
        case item
        when Prism::AssocNode, Prism::AssocSplatNode, Prism::SplatNode, Prism::BlockArgumentNode, Prism::ForwardingArgumentsNode
          false
        else
          heredoc_free?(item)
        end
      end

      def swap(node, list, first_index, second_index)
        location = node.location
        items = list.fetch(0)
        first = items.fetch(first_index).location
        second = items.fetch(second_index).location
        # The Generator drops a swap of the same text as unchanged source, but not once parentheses
        # are added around arguments written without them.
        return nil if first.slice.b == second.slice.b
        return nil unless lexical_safe_to_swap?(items, first_index, second_index, context_node: node)

        text = second.slice + slice(location, first.end_offset, second.start_offset) + first.slice
        rewrite(location, list, first.start_offset, second.end_offset, text)
      end
    end
  end
end
