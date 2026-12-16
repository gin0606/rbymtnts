# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class StringInterpolation
      include HeredocGuard

      NAME = "string_interpolation"
      # An interpolation is removed by emptying it rather than deleting its bytes. Deleting can join the
      # neighbouring text into something else (`#` + `{a}` into a new interpolation, `\1` + `2` into one
      # escape, a line into a heredoc terminator, the indentation `<<~` removes), and a string left
      # without interpolation is frozen under `# frozen_string_literal: true`.
      EMPTY_INTERPOLATION = "\#{}"
      EMPTY_STRING = "\"\#{}\""

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::InterpolatedStringNode)

        opening = node.opening_loc
        parts = node.parts
        return [] if opening.nil? || parts.none? { |part| interpolation?(part) && !empty_interpolation?(part) }

        removals = parts.filter_map do |part|
          next if !interpolation?(part) || empty_interpolation?(part) || contains_heredoc?(part)

          [part.location, EMPTY_INTERPOLATION] #: [Prism::Location, String]
        end
        return removals if contains_heredoc?(node)

        emptied = [node.location, EMPTY_STRING] #: [Prism::Location, String]
        # Emptying the only part that adds to the value empties the string as well.
        (parts.count { |part| !adds_nothing?(part) } == 1) ? [emptied] : removals + [emptied]
      end

      private

      def interpolation?(part)
        part.is_a?(Prism::EmbeddedStatementsNode) || part.is_a?(Prism::EmbeddedVariableNode)
      end

      def empty_interpolation?(part)
        part.is_a?(Prism::EmbeddedStatementsNode) && part.statements.nil?
      end

      # An empty `#{}`, or text with no value such as a line continuation (`\` before a newline).
      def adds_nothing?(part)
        empty_interpolation?(part) || (part.is_a?(Prism::StringNode) && part.unescaped.empty?)
      end
    end
  end
end
