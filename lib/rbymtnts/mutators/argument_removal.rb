# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class ArgumentRemoval
      include ArgumentList

      NAME = "argument_removal"

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        list = argument_list(node)
        return [] unless list

        items = list.fetch(0)
        shared = implicit_reads_shared(items.map { |item| implicit_parameter_reads(item) })
        mutations = [] #: Array[[Prism::Location, String]]
        items.each_index do |index|
          next unless removable?(items.fetch(index), node) && shared.fetch(index)

          mutation = remove_argument(node, list, index)
          mutations << mutation if mutation
        end
        mutations
      end

      private

      def removable?(item, context_node)
        case item
        when Prism::SplatNode, Prism::AssocSplatNode, Prism::BlockArgumentNode, Prism::ForwardingArgumentsNode
          false
        else
          heredoc_free?(item) && lexical_safe_to_remove?(item, context_node: context_node)
        end
      end
    end
  end
end
