# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsNormalizesRemoval
      include RailsDeclarationRemoval

      NAME = "rails_normalizes_removal"
      WITH_KEY = "with"

      def name
        NAME
      end

      def mutate(node)
        mutate_rails_declarations(model_declaration_statements(node)) { |call| normalizes_call?(call) }
      end

      private

      # ActiveRecord::Normalization#normalizes(*names, with:, apply_to_nil: false) requires `with:`
      # and registers nothing without attribute names, so calls without both are other DSLs or no-ops.
      def normalizes_call?(call)
        return false unless call.receiver.nil? && call.name == :normalizes

        arguments = call.arguments&.arguments
        return false if arguments.nil? || arguments.size < 2

        !arguments.first.is_a?(Prism::HashNode) && with_keyword?(arguments.last)
      end

      def with_keyword?(node)
        return false unless node.is_a?(Prism::KeywordHashNode)

        node.elements.any? do |element|
          case element
          when Prism::AssocNode
            with_key?(element.key)
          else
            true
          end
        end
      end

      def with_key?(key)
        (key.is_a?(Prism::SymbolNode) && key.unescaped == WITH_KEY) || key.is_a?(Prism::InterpolatedSymbolNode)
      end
    end
  end
end
