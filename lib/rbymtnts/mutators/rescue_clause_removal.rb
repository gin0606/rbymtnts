# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RescueClauseRemoval
      include RescueRemoval

      NAME = "rescue_clause_removal"
      RERAISE_METHODS = %i[raise fail].freeze

      def name
        NAME
      end

      def mutate(node)
        if node.is_a?(Prism::ProgramNode)
          record_lexical_scope(node)
          record_program_heredocs(node, Prism::BeginNode)
          return []
        end
        return [] unless node.is_a?(Prism::BeginNode)

        clauses = target_clauses(node)
        return [] if clauses.empty?

        index = lexical_index_for(node)
        heredocs = program_heredocs_for(node)
        clauses.filter_map { |clause| remove_clause(clause, index, heredocs) }
      end

      private

      def target_clauses(begin_node)
        return [] if begin_node.statements.nil?

        clause = begin_node.rescue_clause
        return [] unless clause
        return [] if begin_node.else_clause && clause.subsequent.nil?

        clauses = [] #: Array[Prism::RescueNode]
        while clause
          clauses << clause
          clause = clause.subsequent
        end
        clauses
      end

      def remove_clause(clause, index, heredocs)
        subsequent = clause.subsequent
        return nil if subsequent.nil? && bare_reraise?(clause)
        return nil if clause_contains_heredoc?(clause)

        start_seq = index.lex_enter(clause)
        end_seq = subsequent ? index.lex_enter(subsequent) : index.lex_exit(clause)
        return nil unless index.safe_to_remove_range?(clause, start_seq, end_seq)

        result = keep_layout(clause.location, clause_parts(clause), "")
        return nil unless result

        del_loc = result.fetch(0)
        return nil if crosses_heredoc?(del_loc, clause.location, heredocs)

        result
      end

      def bare_reraise?(clause)
        statements = clause.statements
        return false unless statements && statements.body.size == 1

        stmt = statements.body.fetch(0)
        stmt.is_a?(Prism::CallNode) &&
          RERAISE_METHODS.include?(stmt.name) &&
          stmt.receiver.nil? &&
          stmt.arguments.nil? &&
          stmt.block.nil?
      end

      def clause_contains_heredoc?(clause)
        [*clause.exceptions, clause.reference, clause.statements].compact.any? { |child| contains_heredoc?(child) }
      end

      def clause_parts(clause)
        parts = [clause.keyword_loc] #: Array[Prism::Location]
        clause.exceptions.each { |exception| parts << exception.location }
        operator_loc = clause.operator_loc
        parts << operator_loc if operator_loc
        reference = clause.reference
        parts << reference.location if reference
        then_loc = clause.then_keyword_loc
        parts << then_loc if then_loc
        clause.statements&.body&.each { |stmt| parts << stmt.location }
        parts
      end
    end
  end
end
