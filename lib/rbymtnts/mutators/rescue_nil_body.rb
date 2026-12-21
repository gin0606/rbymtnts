# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Identifies `rescue` clause bodies that `RescueBody` skips as equivalent to `nil`.
    module RescueNilBody
      private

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
    end
  end
end
