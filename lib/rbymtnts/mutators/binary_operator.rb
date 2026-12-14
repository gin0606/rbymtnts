# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module BinaryOperator
      private

      def mutate_binary_call(node, replacements)
        return [] unless node.is_a?(Prism::CallNode)
        return [] if node.receiver.nil? # rbymtnts:disable conditional -- binary operator CallNode always has a receiver in Ruby syntax

        arguments = node.arguments
        return [] if arguments.nil? || arguments.arguments.size != 1
        return [] if arguments.arguments.first.is_a?(Prism::SplatNode) # rbymtnts:disable method_call -- size == 1 makes first and last identical

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- binary operator CallNode always has message_loc

        targets = replacements[node.name]
        return [] unless targets

        targets.map { |replacement| [message_loc, replacement] }
      end
    end
  end
end
