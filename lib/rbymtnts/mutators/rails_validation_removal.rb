# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module RailsValidationDeclaration
      include RailsDeclarationRemoval

      # The validation class methods of ActiveModel::Validations and ActiveRecord::Validations
      # in Rails 8.1 (validates_size_of is an alias of validates_length_of).
      TARGET_NAMES = %i[
        validates validates! validate validates_with validates_each validates_associated
        validates_absence_of validates_acceptance_of validates_comparison_of validates_confirmation_of
        validates_exclusion_of validates_format_of validates_inclusion_of validates_length_of
        validates_size_of validates_numericality_of validates_presence_of validates_uniqueness_of
      ].freeze
      # Those that ActiveModel::Validations defines; the others need Active Record.
      ACTIVE_MODEL_VALIDATION_NAMES = (TARGET_NAMES - %i[validates_associated validates_uniqueness_of]).freeze

      private

      # Returns the statements that may declare validations and the names that do so there.
      def validation_declaration_target(node)
        names = if !node.is_a?(Prism::ClassNode) || rails_model_class?(node)
          TARGET_NAMES
        elsif active_model_validations?(node)
          ACTIVE_MODEL_VALIDATION_NAMES
        else
          [] #: Array[Symbol]
        end
        [rails_declaration_statements(node) { true }, names]
      end

      # Rails rejects these calls without an attribute or validator, and `validate` without a
      # method or a block registers nothing, so other shapes are same-name DSLs or no-ops.
      def validation_call?(call, names)
        return false unless call.receiver.nil?
        return false unless names.include?(call.name)
        return true if call.name == :validate && !call.block.nil?

        non_option_arguments?(call)
      end
    end

    class RailsValidationRemoval
      include RailsValidationDeclaration

      NAME = "rails_validation_removal"

      def name
        NAME
      end

      def mutate(node)
        statements, names = validation_declaration_target(node)
        mutate_rails_declarations(statements) { |call| validation_call?(call, names) }
      end
    end
  end
end
