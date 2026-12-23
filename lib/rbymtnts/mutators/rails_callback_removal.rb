# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module RailsCallbackDeclaration
      include RailsDeclarationRemoval

      # The action callback class methods of AbstractController::Callbacks in Rails 8.1.
      SKIP_ACTION_NAMES = %i[skip_before_action skip_after_action skip_around_action].freeze
      CONTROLLER_NAMES = (%i[
        before_action after_action around_action
        prepend_before_action prepend_after_action prepend_around_action
        append_before_action append_after_action append_around_action
      ] + SKIP_ACTION_NAMES).freeze
      # The model callbacks of ActiveRecord::Callbacks and ActiveRecord::Transactions in Rails 8.1.
      MODEL_NAMES = %i[
        before_validation after_validation
        before_save around_save after_save before_create around_create after_create
        before_update around_update after_update before_destroy around_destroy after_destroy
        after_commit after_rollback after_create_commit after_update_commit after_destroy_commit after_save_commit
        after_initialize after_find after_touch
      ].freeze
      # The callbacks of ActiveModel::Validations::Callbacks in Rails 8.1.
      ACTIVE_MODEL_CALLBACK_NAMES = %i[before_validation after_validation].freeze
      CONCERN_NAMES = (CONTROLLER_NAMES + MODEL_NAMES).freeze

      private

      # Returns the statements that may declare callbacks and the names that do so there. A concern's
      # included blocks declare on the classes that include it, which are not looked up, so they may
      # hold the callbacks of either models or controllers.
      def callback_declaration_target(node)
        names = if !node.is_a?(Prism::ClassNode)
          CONCERN_NAMES
        elsif rails_model_class?(node)
          MODEL_NAMES
        elsif rails_controller_class?(node)
          CONTROLLER_NAMES
        else
          [] #: Array[Symbol]
        end
        names += ACTIVE_MODEL_CALLBACK_NAMES if active_model_callbacks?(node)
        [rails_declaration_statements(node) { true }, names]
      end

      # Rails registers nothing without a method name, object or block, and the skip_*_action
      # methods ignore a block, so other shapes are same-name DSLs or no-ops.
      def callback_call?(call, names)
        return false unless call.receiver.nil?
        return false unless names.include?(call.name)
        return true if !call.block.nil? && !SKIP_ACTION_NAMES.include?(call.name)

        non_option_arguments?(call)
      end
    end

    class RailsCallbackRemoval
      include RailsCallbackDeclaration

      NAME = "rails_callback_removal"

      def name
        NAME
      end

      def mutate(node)
        statements, names = callback_declaration_target(node)
        mutate_rails_declarations(statements) { |call| callback_call?(call, names) }
      end
    end
  end
end
