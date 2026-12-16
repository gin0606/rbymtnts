# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class Heredoc
      include HeredocGuard

      NAME = "heredoc"

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::StringNode) || node.is_a?(Prism::InterpolatedStringNode)
        return [] unless heredoc_node?(node)

        closing = node.closing_loc
        return [] if closing.nil?

        body_start = body_start_offset(node)
        return [] if body_start.nil?

        length = closing.start_offset - body_start
        return [] if length <= 0

        [[closing.copy(start_offset: body_start, length: length), ""]]
      end

      private

      # The body is the lines between the opening line and the terminator line, which can be far
      # from the opening token and follow other heredocs opened on the same line. Its first line
      # holds the first part, whose location may skip indentation removed by `<<~`.
      def body_start_offset(node)
        first = node.is_a?(Prism::StringNode) ? node.content_loc : node.parts.first&.location
        return nil if first.nil?

        first.start_offset - first.start_column
      end
    end
  end
end
