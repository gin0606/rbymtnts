# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module ClassDeclaration
      private

      def class_body_declarations(node, names)
        body = case node
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          node.body
        end

        matched = [] #: Array[Prism::CallNode]
        extract_body_statements(body).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode)
          next unless declaration_call?(stmt, names)

          matched << stmt
        end
        matched
      end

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

      def declaration_call?(node, names)
        return false unless node.receiver.nil?
        return false unless node.block.nil?
        return false unless names.include?(node.name)

        arguments = node.arguments
        !arguments.nil? && !arguments.arguments.empty?
      end

      def contains_heredoc?(root)
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          return true if heredoc_node?(current)

          stack.concat(current.compact_child_nodes)
        end
        false
      end

      def heredoc_node?(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          !opening.nil? && opening.slice.start_with?("<<")
        else
          false
        end
      end

      def mutate_declaration_removals(node, names)
        mutations = [] #: Array[[Prism::Location, String]]
        class_body_declarations(node, names).each do |stmt|
          next if contains_heredoc?(stmt)

          mutations << [stmt.location, ""]
        end
        mutations
      end
    end
  end
end
