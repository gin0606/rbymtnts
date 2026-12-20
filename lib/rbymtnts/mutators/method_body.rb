# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class MethodBody
      include NilBody

      NAME = "method_body"

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::DefNode)

        body = node.body
        return [] if body.nil? || nil_only_body?(body, allow_return: true) # rbymtnts:disable logical_side_removal -- Steep type narrowing (nil_only_body?(nil) is true)

        end_keyword_loc = node.end_keyword_loc
        location = body_nil_span(node, body, end_keyword_loc)
        return [] unless location

        replacement = if !end_keyword_loc.nil? && location.end_offset == end_keyword_loc.start_offset
          "nil; "
        else
          "nil"
        end

        [[location, replacement]]
      end
    end
  end
end
