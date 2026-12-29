# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # For blocks over several tags. BlockBody takes those in a single tag.
    class ErbBlockBody
      include ErbContext
      include LexicalScope

      NAME = "erb_block_body"

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        return [] unless node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode)

        location = erb_template&.block_content(node)
        return [] unless location && lexical_index_for(node).safe_to_remove_from_template?(node, location)

        [[location, ""]]
      end
    end
  end
end
