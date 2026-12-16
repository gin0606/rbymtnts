# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsScopeRemoval
      include RailsDeclarationRemoval

      NAME = "rails_scope_removal"

      def name
        NAME
      end

      def mutate(node)
        mutate_rails_declarations(model_declaration_statements(node)) { |call| scope_call?(call) }
      end

      private

      # Rails 8.1 defines `scope(name, body, &extension)` and
      # `default_scope(scope = nil, all_queries: nil, &block)`, where a block replaces the argument,
      # and raises without a callable body, so other argument counts and hashes in place of the name
      # or body register nothing. Splats are skipped because their count is unknown. Method
      # definitions are skipped too: as the body they return a Symbol, which is not callable, and
      # elsewhere removing the call would remove the method with it.
      def scope_call?(call)
        return false unless call.receiver.nil?

        arguments = call.arguments&.arguments || []
        case call.name
        when :scope then arguments.size == 2 && plain_arguments?(arguments)
        when :default_scope then default_scope_body?(call, arguments)
        else false
        end
      end

      # Trailing keywords are the options, and a block makes the body argument optional.
      def default_scope_body?(call, arguments)
        positional = arguments.last.is_a?(Prism::KeywordHashNode) ? arguments[...-1] || [] : arguments
        return false unless plain_arguments?(positional)

        call.block.nil? ? positional.size == 1 : positional.size <= 1
      end

      def plain_arguments?(arguments)
        arguments.none? do |argument|
          argument.is_a?(Prism::HashNode) || argument.is_a?(Prism::KeywordHashNode) || argument.is_a?(Prism::SplatNode) ||
            unwrap_parentheses(argument).is_a?(Prism::DefNode)
        end
      end
    end
  end
end
