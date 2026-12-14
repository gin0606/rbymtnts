# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module BinaryOperator
      private

      def mutate_binary_call(node, replacements)
        return [] unless node.is_a?(Prism::CallNode)
        return [] if node.receiver.nil?

        arguments = node.arguments
        return [] if arguments.nil? || arguments.arguments.size != 1
        return [] if arguments.arguments.first.is_a?(Prism::SplatNode)

        message_loc = node.message_loc
        return [] if message_loc.nil?

        targets = replacements[node.name]
        return [] unless targets

        targets.map { |replacement| [message_loc, replacement] }
      end
    end
  end
end
