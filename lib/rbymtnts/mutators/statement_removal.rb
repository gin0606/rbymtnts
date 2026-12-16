# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class StatementRemoval
      NAME = "statement_removal"
      NUMBERED_PARAM_NAME = /\A_[1-9]\z/

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::DefNode)

        heredocs = collect_heredocs(node)
        outer_line = outer_heredoc_line(node)
        mutations = [] #: Array[[Prism::Location, String]]
        stack = [] #: Array[[Prism::Node, bool, bool, Symbol?]]
        push_body(stack, node.body, value_used: true, implicit_params: nil)
        push_expr(stack, node.parameters, implicit_params: nil)

        while (entry = stack.pop)
          current, value_used, allow_direct_removal, implicit_params = entry
          case current
          when Prism::StatementsNode
            push_statements(
              stack,
              current,
              value_used: value_used,
              allow_direct_removal: allow_direct_removal,
              implicit_params: implicit_params
            )
          when Prism::DefNode
            push_expr(stack, current.receiver, implicit_params: implicit_params)
          when Prism::SingletonClassNode
            push_expr(stack, current.expression, implicit_params: implicit_params)
          when Prism::DefinedNode
            next
          when Prism::IfNode
            push_expr(stack, current.subsequent, value_used, implicit_params: implicit_params)
            push_body(
              stack,
              current.statements,
              value_used: value_used,
              allow_removal: !current.end_keyword_loc.nil?,
              implicit_params: implicit_params
            )
            push_expr(stack, current.predicate, implicit_params: implicit_params)
          when Prism::UnlessNode
            push_expr(stack, current.else_clause, value_used, implicit_params: implicit_params)
            push_body(
              stack,
              current.statements,
              value_used: value_used,
              allow_removal: !current.end_keyword_loc.nil?,
              implicit_params: implicit_params
            )
            push_expr(stack, current.predicate, implicit_params: implicit_params)
          when Prism::ElseNode
            push_body(
              stack,
              current.statements,
              value_used: value_used,
              allow_removal: !current.end_keyword_loc.nil?,
              implicit_params: implicit_params
            )
          when Prism::CaseNode, Prism::CaseMatchNode
            push_expr(stack, current.else_clause, value_used, implicit_params: implicit_params)
            current.conditions.reverse_each { |cond| push_expr(stack, cond, value_used, implicit_params: implicit_params) }
            push_expr(stack, current.predicate, implicit_params: implicit_params)
          when Prism::WhenNode
            push_body(stack, current.statements, value_used: value_used, implicit_params: implicit_params)
            current.conditions.reverse_each { |cond| push_expr(stack, cond, implicit_params: implicit_params) }
          when Prism::InNode
            push_body(stack, current.statements, value_used: value_used, implicit_params: implicit_params)
            push_expr(stack, current.pattern, implicit_params: implicit_params)
          when Prism::WhileNode, Prism::UntilNode
            push_loop(stack, current, implicit_params: implicit_params)
          when Prism::ForNode
            push_body(stack, current.statements, value_used: false, implicit_params: implicit_params)
            push_expr(stack, current.collection, implicit_params: implicit_params)
            push_expr(stack, current.index, implicit_params: implicit_params)
          when Prism::BeginNode
            push_begin(stack, current, value_used: value_used, implicit_params: implicit_params)
          when Prism::ParenthesesNode
            push_body(stack, current.body, value_used: value_used, implicit_params: implicit_params)
          when Prism::AndNode, Prism::OrNode
            push_expr(stack, current.right, value_used, implicit_params: implicit_params)
            push_expr(stack, current.left, implicit_params: implicit_params)
          when Prism::RescueModifierNode
            push_expr(stack, current.rescue_expression, value_used, implicit_params: implicit_params)
            push_expr(stack, current.expression, value_used, implicit_params: implicit_params)
          when Prism::BlockNode, Prism::LambdaNode
            push_body(stack, current.body, value_used: true, implicit_params: implicit_param_kind(current.parameters))
            push_expr(stack, current.parameters, implicit_params: implicit_params)
          when Prism::EmbeddedStatementsNode
            push_body(stack, current.statements, value_used: true, implicit_params: implicit_params)
          when Prism::PostExecutionNode
            push_body(stack, current.statements, value_used: false, implicit_params: implicit_params)
          else
            if allow_direct_removal && !value_used && removable_statement?(current) &&
                heredoc_safe?(current.location, heredocs, outer_line) &&
                !binds_scope_or_implicit_param?(current, implicit_params)
              mutations << [current.location, ""]
            end
            current.compact_child_nodes.reverse_each { |child| push_expr(stack, child, implicit_params: implicit_params) }
          end
        end

        mutations
      end

      private

      def push_expr(stack, node, value_used = true, implicit_params:)
        return if node.nil?

        stack << [node, value_used, false, implicit_params]
      end

      def push_body(stack, node, value_used:, implicit_params:, allow_removal: true)
        return if node.nil?

        stack << [node, value_used, allow_removal, implicit_params]
      end

      def push_statements(stack, statements_node, value_used:, allow_direct_removal:, implicit_params:)
        statements_node.body.reverse_each.with_index do |stmt, rev_index|
          stmt_value_used = rev_index.zero? ? value_used : false
          stack << [stmt, stmt_value_used, allow_direct_removal, implicit_params]
        end
      end

      def push_loop(stack, node, implicit_params:)
        if node.begin_modifier?
          push_expr(stack, node.predicate, implicit_params: implicit_params)
          push_body(stack, node.statements, value_used: false, implicit_params: implicit_params)
        else
          push_body(stack, node.statements, value_used: false, allow_removal: !node.closing_loc.nil?, implicit_params: implicit_params)
          push_expr(stack, node.predicate, implicit_params: implicit_params)
        end
      end

      def push_begin(stack, node, value_used:, implicit_params:)
        else_clause = node.else_clause
        push_body(stack, node.ensure_clause&.statements, value_used: false, implicit_params: implicit_params)
        push_body(stack, else_clause&.statements, value_used: value_used, implicit_params: implicit_params)

        rescue_clauses = [] #: Array[Prism::RescueNode]
        rescue_clause = node.rescue_clause
        while rescue_clause
          rescue_clauses << rescue_clause
          rescue_clause = rescue_clause.subsequent
        end
        rescue_clauses.reverse_each do |clause|
          push_body(stack, clause.statements, value_used: value_used, implicit_params: implicit_params)
          push_expr(stack, clause.reference, implicit_params: implicit_params)
          clause.exceptions.reverse_each { |ex| push_expr(stack, ex, implicit_params: implicit_params) }
        end

        statements_value_used = else_clause ? false : value_used
        push_body(stack, node.statements, value_used: statements_value_used, implicit_params: implicit_params)
      end

      def implicit_param_kind(parameters)
        parameters.is_a?(Prism::NumberedParametersNode) ? :numbered : nil
      end

      def removable_statement?(node)
        case node
        when Prism::CallNode,
             Prism::CallOperatorWriteNode, Prism::CallOrWriteNode, Prism::CallAndWriteNode,
             Prism::IndexOperatorWriteNode, Prism::IndexOrWriteNode, Prism::IndexAndWriteNode
          true
        else
          false
        end
      end

      def binds_scope_or_implicit_param?(root, implicit_params)
        stack = root.compact_child_nodes
        while (current = stack.pop)
          case current
          when Prism::BlockNode, Prism::LambdaNode
            next
          when Prism::DefNode
            receiver = current.receiver
            stack << receiver if receiver
            next
          when Prism::SingletonClassNode
            stack << current.expression
            next
          when Prism::LocalVariableWriteNode,
               Prism::LocalVariableOperatorWriteNode,
               Prism::LocalVariableOrWriteNode,
               Prism::LocalVariableAndWriteNode,
               Prism::LocalVariableTargetNode
            return true
          when Prism::ItLocalVariableReadNode
            return true
          when Prism::LocalVariableReadNode
            return true if implicit_params == :numbered && NUMBERED_PARAM_NAME.match?(current.name.to_s)
          end
          stack.concat(current.compact_child_nodes)
        end
        false
      end

      def outer_heredoc_line(def_node)
        loc = def_node.location
        return nil if loc.start_column == 0

        line_start = loc.start_offset - loc.start_column
        prefix = loc.copy(start_offset: line_start, length: loc.start_column).slice.b
        prefix.include?("<<".b) ? loc.start_line : nil
      end

      def collect_heredocs(root)
        spans = [] #: Array[[Integer, Integer?, Integer?]]
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          case current
          when Prism::StringNode, Prism::InterpolatedStringNode,
               Prism::XStringNode, Prism::InterpolatedXStringNode
            opening = current.opening_loc
            if opening&.slice&.start_with?("<<")
              closing = current.closing_loc
              spans << [opening.start_offset, closing&.start_offset, closing&.end_offset]
            end
          end
          stack.concat(current.compact_child_nodes)
        end
        spans
      end

      def heredoc_safe?(location, heredocs, outer_line)
        if outer_line && location.start_line == outer_line && location.end_line > outer_line
          return false
        end
        return true if heredocs.empty?

        start_offset = location.start_offset
        end_offset = location.end_offset

        heredocs.none? do |open_start, close_start, close_end|
          if close_start.nil? || close_end.nil?
            true
          elsif open_start < start_offset
            start_offset < close_end && end_offset > close_start
          else
            open_start < end_offset && close_end > end_offset
          end
        end
      end
    end
  end
end
