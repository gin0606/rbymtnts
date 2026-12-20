# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Replaces each `rescue` clause body and `rescue` modifier fallback with `nil` per scope start
    # node so mutation order and `method_scope` attribution follow each enclosing scope.
    class RescueBody
      include LayoutKeeping

      NAME = "rescue_body"

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        roots = scope_roots(node)
        return [] if roots.empty?

        index = lexical_index_for(node)
        return_clauses = return_rescue_clauses(node)
        nodes = roots.flat_map { |root| scope_nodes(root) }
        mutations = nodes.filter_map do |current|
          case current
          when Prism::RescueNode
            clause_to_nil(current, index, return_clauses.include?(current) ? node : nil)
          when Prism::RescueModifierNode
            fallback_to_nil(current, index)
          end
        end
        mutations.sort_by { |location, _| location.start_offset }
      end

      private

      def scope_roots(node)
        case node
        when Prism::ProgramNode
          [node.statements]
        when Prism::DefNode, Prism::BlockNode, Prism::LambdaNode
          [node.parameters, node.body].compact
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          [node.body].compact
        else
          []
        end
      end

      def scope_nodes(root)
        nodes = [] #: Array[Prism::Node]
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          next if current.is_a?(Prism::BlockNode) || current.is_a?(Prism::LambdaNode)

          nodes << current
          LexicalScope::Index.each_same_scope_child(current) { |child| stack << child }
        end
        nodes
      end

      def return_rescue_clauses(node)
        clause = return_begin_for(node)&.rescue_clause
        return [] unless clause

        clauses = [clause]
        clauses << clause while (clause = clause.subsequent)
        clauses
      end

      def return_begin_for(node)
        current = case node
        when Prism::DefNode, Prism::BlockNode, Prism::LambdaNode
          node.body
        end

        loop do
          case current
          when Prism::BeginNode
            return current
          when Prism::StatementsNode
            current = current.body.last
          when Prism::ParenthesesNode
            current = current.body
          else
            return nil
          end
        end
      end

      def clause_to_nil(clause, index, return_scope)
        statements = clause.statements
        return nil if statements.nil? || equivalent_nil_body?(statements.body, return_scope) || !removable?(statements, index)

        keep_layout(statements.location, statements.body.map(&:location), "nil")
      end

      def fallback_to_nil(modifier, index)
        fallback = modifier.rescue_expression
        return nil if nil_only?([fallback]) || !removable?(fallback, index)

        location = fallback.location
        [location, source_text(location, line_breaks(location) + "nil")]
      end

      def equivalent_nil_body?(statements, return_scope)
        return true if nil_only?(statements)
        return false unless return_scope

        nil_exit?(statements.fetch(-1), return_scope) && nil_only?(statements.take(statements.size - 1))
      end

      def nil_exit?(node, scope)
        arguments = case node
        when Prism::ReturnNode
          return false if scope.is_a?(Prism::BlockNode)

          node.arguments
        when Prism::NextNode
          node.arguments
        else
          return false
        end

        return true if arguments.nil?
        return false unless arguments.arguments.size == 1

        nil_only?(arguments.arguments)
      end

      def nil_only?(statements)
        stack = statements.dup
        while (current = stack.pop)
          case current
          when Prism::NilNode
            next
          when Prism::ParenthesesNode
            body = current.body
            stack << body if body
          when Prism::StatementsNode
            stack.concat(current.body)
          else
            return false
          end
        end
        true
      end

      def removable?(node, index)
        heredoc_free?(node) && index.safe_to_remove?(node)
      end
    end
  end
end
