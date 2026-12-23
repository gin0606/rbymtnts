# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Remembers the heredocs of the whole program for its nodes of one class, because a heredoc opened
    # before a node can have its body inside that node.
    module ProgramHeredocs
      include HeredocGuard

      private

      def record_program_heredocs(program, node_class)
        nodes = subtree_nodes(program)
        @heredocs = heredoc_spans(nodes)
        @program_nodes = Set.new.compare_by_identity.merge(nodes.grep(node_class))
      end

      # nil unless the node belongs to the recorded program.
      def program_heredocs_for(node)
        @program_nodes&.include?(node) ? @heredocs : nil
      end
    end
  end
end
