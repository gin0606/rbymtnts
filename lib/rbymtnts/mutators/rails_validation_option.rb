# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsValidationOption
      include RailsOptionMutation
      include RailsValidationDeclaration

      NAME = "rails_validation_option"
      VALIDATES_MACROS = %i[validates validates!].freeze
      UNIQUENESS_KEY = "uniqueness"
      SCOPE_KEY = "scope"
      CONDITION_KEYS = %w[if unless on].freeze
      UNIQUENESS_KEYS = (CONDITION_KEYS + [SCOPE_KEY]).freeze

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        statements, names = validation_declaration_target(node)
        mutations = [] #: Array[[Prism::Location, String]]
        statements.each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && validation_call?(stmt, names)

          mutations.concat(mutate_validation_call(stmt, node))
        end
        mutations
      end

      private

      def mutate_validation_call(call, context_node)
        if VALIDATES_MACROS.include?(call.name)
          return mutate_call_options(call, removable_keys: CONDITION_KEYS, replace_on: true, context_node: context_node) do |entries|
            entries.flat_map { |entry| mutate_validator_subhash(entry, context_node) }
          end
        end

        top_keys = (call.name == :validates_uniqueness_of) ? UNIQUENESS_KEYS : CONDITION_KEYS
        mutate_call_options(call, removable_keys: top_keys, replace_on: true, context_node: context_node)
      end

      def mutate_validator_subhash(entry, context_node)
        return [] unless entry.is_a?(Prism::AssocNode)

        key = entry.key
        return [] unless key.is_a?(Prism::SymbolNode)

        sub_hash = unwrap_parentheses(entry.value)
        return [] unless sub_hash.is_a?(Prism::HashNode)

        removable = (key.unescaped == UNIQUENESS_KEY) ? UNIQUENESS_KEYS : CONDITION_KEYS
        mutate_hash_options(sub_hash, removable, nil, true, context_node: context_node)
      end
    end
  end
end
