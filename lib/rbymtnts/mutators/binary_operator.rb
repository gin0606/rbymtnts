# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module BinaryOperator
      include NodeUnwrapping

      private

      def mutate_binary_call(node, replacements)
        return [] unless node.is_a?(Prism::CallNode)
        return [] if node.receiver.nil? # rbymtnts:disable conditional -- binary operator CallNode always has a receiver in Ruby syntax

        arguments = node.arguments
        return [] if arguments.nil?

        operand = sole_element(arguments.arguments)
        return [] if operand.nil? || operand.is_a?(Prism::SplatNode)

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- binary operator CallNode always has message_loc

        targets = replacements[node.name]
        return [] unless targets

        targets.map { |replacement| [message_loc, replacement] }
      end
    end
  end
end
