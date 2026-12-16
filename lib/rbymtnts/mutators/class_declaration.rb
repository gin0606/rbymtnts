# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module ClassDeclaration
      include HeredocGuard
      include RailsContext

      private

      def class_body_declarations(node, names)
        matched = [] #: Array[Prism::CallNode]
        declaration_statements(node).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode)
          next unless declaration_call?(stmt, names)

          matched << stmt
        end
        matched
      end

      # Returns the statements written directly in a class, module or singleton class body. In an
      # ActiveSupport::Concern module, the statements directly inside its `included` and
      # `class_methods` blocks replace those calls, as they declare on the including class and
      # on its class methods.
      def declaration_statements(node)
        body = case node
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          node.body
        end

        concern_blocks = concern_block_calls(node)
        extract_body_statements(body).flat_map do |stmt|
          concern_block = concern_blocks.find { |call| call.equal?(stmt) }
          concern_block ? block_statements(concern_block) : [stmt]
        end
      end

      def declaration_call?(node, names)
        return false unless node.receiver.nil?
        return false unless node.block.nil?
        return false unless names.include?(node.name)

        arguments = node.arguments
        !arguments.nil? && !arguments.arguments.empty?
      end

      def mutate_declaration_removals(node, names)
        mutations = [] #: Array[[Prism::Location, String]]
        class_body_declarations(node, names).each do |stmt|
          next if contains_heredoc?(stmt)

          mutations << [stmt.location, ""]
        end
        mutations
      end

      # Returns the expression inside parentheses that hold a single statement.
      def unwrap_parentheses(node)
        while node.is_a?(Prism::ParenthesesNode)
          body = node.body
          return node unless body.is_a?(Prism::StatementsNode) && body.body.size == 1

          node = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        end
        node
      end
    end
  end
end
