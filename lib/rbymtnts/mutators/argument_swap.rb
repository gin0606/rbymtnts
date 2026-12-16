# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class ArgumentSwap
      include ArgumentList

      NAME = "argument_swap"

      def name
        NAME
      end

      def mutate(node)
        list = argument_list(node)
        return [] unless list

        items = list.fetch(0)
        positions = items.each_index.select { |index| swappable?(items.fetch(index)) }
        positions.combination(2).filter_map { |pair| swap(node.location, list, pair.fetch(0), pair.fetch(1)) }
      end

      private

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

      def swap(location, list, first_index, second_index)
        items = list.fetch(0)
        first = items.fetch(first_index).location
        second = items.fetch(second_index).location
        # The Generator drops a swap of the same text as unchanged source, but not once parentheses
        # are added around arguments written without them.
        return nil if first.slice.b == second.slice.b
        # Moving a local variable definition past the arguments that read it (or the reverse) turns
        # those reads into method calls.
        return nil if (first_index..second_index).any? { |index| declares_local?(items.fetch(index)) }

        text = second.slice + slice(location, first.end_offset, second.start_offset) + first.slice
        rewrite(location, list, first.start_offset, second.end_offset, text)
      end
    end
  end
end
