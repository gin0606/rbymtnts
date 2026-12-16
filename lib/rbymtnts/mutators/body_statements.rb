# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module BodyStatements
      private

      # Returns the statements written directly in a class, module or block body,
      # including those of its implicit begin/rescue/else/ensure clauses.
      def extract_body_statements(body)
        case body
        when Prism::StatementsNode
          body.body
        when Prism::BeginNode
          collect_begin_statements(body)
        else
          []
        end
      end

      def collect_begin_statements(begin_node)
        result = [] #: Array[Prism::Node]
        stmts = begin_node.statements
        result.concat(stmts.body) if stmts

        rescue_clause = begin_node.rescue_clause
        while rescue_clause
          rescue_stmts = rescue_clause.statements
          result.concat(rescue_stmts.body) if rescue_stmts
          rescue_clause = rescue_clause.subsequent
        end

        else_stmts = begin_node.else_clause&.statements
        result.concat(else_stmts.body) if else_stmts

        ensure_stmts = begin_node.ensure_clause&.statements
        result.concat(ensure_stmts.body) if ensure_stmts

        result
      end
    end
  end
end
