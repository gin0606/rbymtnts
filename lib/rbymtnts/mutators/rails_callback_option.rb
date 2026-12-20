# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsCallbackOption
      include RailsOptionMutation
      include RailsCallbackDeclaration

      NAME = "rails_callback_option"
      CONTROLLER_REMOVABLE_KEYS = %w[only except if unless].freeze
      MODEL_REMOVABLE_KEYS = %w[if unless on].freeze
      ACTION_KEY_REPLACEMENTS = {
        "only" => "except",
        "except" => "only"
      }.freeze

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        statements, names = callback_declaration_target(node)
        mutations = [] #: Array[[Prism::Location, String]]
        statements.each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && callback_call?(stmt, names)

          mutations.concat(mutate_callback_call(stmt, node))
        end
        mutations
      end

      private

      def mutate_callback_call(call, context_node)
        if CONTROLLER_NAMES.include?(call.name)
          mutate_call_options(
            call,
            removable_keys: CONTROLLER_REMOVABLE_KEYS,
            key_replacements: ACTION_KEY_REPLACEMENTS,
            context_node: context_node
          )
        else
          mutate_call_options(
            call,
            removable_keys: MODEL_REMOVABLE_KEYS,
            replace_on: true,
            context_node: context_node
          )
        end
      end
    end
  end
end
