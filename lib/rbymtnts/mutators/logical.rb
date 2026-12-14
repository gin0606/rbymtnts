# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class Logical
      NAME = "logical"

      OPERATOR_REPLACEMENTS = {
        "&&" => "||",
        "||" => "&&",
        "and" => "or",
        "or" => "and"
      }.freeze

      def name
        NAME
      end

      def mutate(node)
        case node
        when Prism::AndNode, Prism::OrNode
          mutate_logical_operator(node)
        when Prism::CallNode
          mutate_negation(node)
        else
          []
        end
      end

      private

      def mutate_logical_operator(node)
        replacement = OPERATOR_REPLACEMENTS[node.operator_loc.slice]
        replacement ? [[node.operator_loc, replacement]] : [] # rbymtnts:disable conditional -- defensive guard (all AndNode/OrNode operators are in OPERATOR_REPLACEMENTS)
      end

      def mutate_negation(node)
        return [] unless node.name == :!
        return [] unless node.arguments.nil? # rbymtnts:disable conditional -- unary !/not without call operator cannot take arguments
        return [] unless node.call_operator_loc.nil?

        receiver = node.receiver
        return [] if receiver.nil? # rbymtnts:disable conditional -- Steep type narrowing (unary !/not always has receiver)

        opening_loc = node.opening_loc
        closing_loc = node.closing_loc
        replacement = if opening_loc && closing_loc # rbymtnts:disable logical -- opening_loc and closing_loc are paired in valid syntax
          rel_start = opening_loc.start_offset - node.location.start_offset
          node.slice.byteslice(rel_start..) || "(#{receiver.slice})"
        else
          receiver.slice
        end

        [[node.location, replacement]]
      end
    end
  end
end
