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
        nodes = roots.flat_map { |root| scope_nodes(root) }
        implicit_reads = roots.flat_map { |root| implicit_parameter_reads(root) }.tally
        mutations = nodes.filter_map do |current|
          case current
          when Prism::RescueNode
            clause_to_nil(current, index, implicit_reads)
          when Prism::RescueModifierNode
            fallback_to_nil(current, index, implicit_reads)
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

      def clause_to_nil(clause, index, implicit_reads)
        statements = clause.statements
        return nil if statements.nil? || nil_only?(statements.body) || !removable?(statements, index, implicit_reads)

        keep_layout(statements.location, statements.body.map(&:location), "nil")
      end

      def fallback_to_nil(modifier, index, implicit_reads)
        fallback = modifier.rescue_expression
        return nil if nil_only?([fallback]) || !removable?(fallback, index, implicit_reads)

        location = fallback.location
        [location, source_text(location, line_breaks(location) + "nil")]
      end

      def nil_only?(statements)
        statements.all? { |statement| statement.is_a?(Prism::NilNode) }
      end

      def removable?(node, index, implicit_reads)
        return false unless heredoc_free?(node) && index.safe_to_remove?(node)

        implicit_parameter_reads(node).tally.all? { |parameter, count| implicit_reads.fetch(parameter) > count }
      end
    end
  end
end
