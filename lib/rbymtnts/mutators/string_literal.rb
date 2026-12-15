# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class StringLiteral
      NAME = "string_literal"

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::StringNode)

        opening_loc = node.opening_loc
        closing_loc = node.closing_loc
        return [] if opening_loc.nil? || closing_loc.nil?
        return [] if opening_loc.slice.start_with?("<<")
        return [] if node.unescaped.empty?

        [[node.location, '""']]
      end
    end
  end
end
