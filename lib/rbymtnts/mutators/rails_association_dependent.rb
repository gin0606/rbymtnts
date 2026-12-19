# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsAssociationDependent
      include ArgumentList
      include ClassDeclaration

      NAME = "rails_association_dependent"
      DEPENDENT_KEY = "dependent"
      DESTROY_ASYNC_VALUE = "destroy_async"
      ENSURING_OWNER_WAS_KEY = "ensuring_owner_was"
      # ActiveRecord::Associations::Builder::{HasMany,HasOne,BelongsTo}.valid_dependent_options
      # rejects other symbols at class load time, and :destroy_async raises without ActiveJob.
      REPLACEMENTS_BY_MACRO = {
        has_many: {
          "destroy" => %w[delete_all nullify].freeze,
          "delete_all" => %w[destroy nullify].freeze,
          "nullify" => %w[destroy delete_all].freeze,
          "restrict_with_exception" => %w[restrict_with_error destroy].freeze,
          "restrict_with_error" => %w[restrict_with_exception destroy].freeze,
          "destroy_async" => %w[destroy nullify].freeze
        }.freeze,
        has_one: {
          "destroy" => %w[delete nullify].freeze,
          "delete" => %w[destroy nullify].freeze,
          "nullify" => %w[destroy delete].freeze,
          "restrict_with_exception" => %w[restrict_with_error destroy].freeze,
          "restrict_with_error" => %w[restrict_with_exception destroy].freeze,
          "destroy_async" => %w[destroy nullify].freeze
        }.freeze,
        belongs_to: {
          "destroy" => %w[delete].freeze,
          "delete" => %w[destroy].freeze,
          "destroy_async" => %w[destroy delete].freeze
        }.freeze
      }.freeze

      def name
        NAME
      end

      def mutate(node)
        mutations = [] #: Array[[Prism::Location, String]]
        model_declaration_statements(node).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && association_call?(stmt)

          mutations.concat(mutate_dependent_options(stmt))
        end
        mutations
      end

      private

      # ActiveRecord defines `(name, scope = nil, **options)`, where neither positional argument can be a Hash.
      def association_call?(call)
        return false unless call.receiver.nil? && REPLACEMENTS_BY_MACRO.key?(call.name)

        positional = (call.arguments&.arguments || []).reject { |argument| argument.is_a?(Prism::KeywordHashNode) }
        !positional.empty? && positional.none? { |argument| argument.is_a?(Prism::HashNode) } &&
          positional.count { |argument| !argument.is_a?(Prism::SplatNode) } <= 2
      end

      def mutate_dependent_options(call)
        list = call_argument_list(call)
        items = list.fetch(0)
        # ActiveRecord allows ensuring_owner_was: only with dependent: :destroy_async.
        ensuring_owner = items.any? { |entry| entry.is_a?(Prism::AssocNode) && symbol_key?(entry.key, ENSURING_OWNER_WAS_KEY) }
        replacements_map = REPLACEMENTS_BY_MACRO.fetch(call.name)
        mutations = [] #: Array[[Prism::Location, String]]
        items.each_with_index do |item, index|
          next unless item.is_a?(Prism::AssocNode) && symbol_key?(item.key, DEPENDENT_KEY)

          value = item.value
          next unless value.is_a?(Prism::SymbolNode)

          unescaped = value.unescaped
          next if unescaped == DESTROY_ASYNC_VALUE && ensuring_owner

          targets = replacements_map[unescaped]
          next unless targets

          if heredoc_free?(item)
            removal = remove_argument(call, list, index)
            mutations << removal if removal
          end

          location = value.location
          opening = slice(location, location.start_offset, value.value_loc.start_offset)
          closing = value.closing_loc&.slice
          targets.each do |target|
            mutations << [location, "#{opening}#{target}#{closing}"]
          end
        end
        mutations
      end

      def symbol_key?(node, expected)
        node.is_a?(Prism::SymbolNode) && node.unescaped == expected
      end
    end
  end
end
