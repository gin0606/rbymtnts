# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Checks where a node ends up when the source around it is mutated and parsed again. A spine is
    # the path from the root to a node, with the index of the child to take and the number of
    # children at each step.
    module AstSpine
      private

      # Yields a parent before its children, but siblings in no particular order.
      def each_node_with_spine(root)
        stack = [[root, []]] #: Array[[Prism::Node, AstSpine::spine]]
        while (entry = stack.pop)
          node, spine = entry
          yield node, spine

          children = node.compact_child_nodes
          children.each_with_index { |child, index| stack << [child, [*spine, [index, children.size]]] }
        end
      end

      # Returns the node at the spine after the replacement, or nil if the mutated source does not
      # parse or its tree has a different number of children along the spine. Prism returns a tree
      # even for invalid source, so the tree alone does not tell whether it parsed.
      def node_after_replacement(source_bytes, spine, start_offset, end_offset, replacement_bytes)
        mutated = Mutation.replace_bytes(source_bytes, start_offset, end_offset, replacement_bytes)
        parsed = Prism.parse(mutated, version: Generator::PRISM_VERSION)
        node_at_spine(parsed.value, spine) if parsed.success?
      end

      def node_at_spine(root, spine)
        spine.reduce(root) do |node, (index, count)|
          children = node.compact_child_nodes
          return nil unless children.size == count

          children.fetch(index)
        end
      end
    end
  end
end
