# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Recognizes Rails models, controllers and ActiveSupport::Concern modules from what a single
    # class or module node itself writes, without following other files, constant aliases or
    # custom base classes. Nested classes and modules are judged on their own.
    module RailsContext
      include BodyStatements

      MODEL_SUPERCLASSES = [%i[ApplicationRecord], %i[ActiveRecord Base]].freeze
      CONTROLLER_SUPERCLASSES = [%i[ApplicationController], %i[ActionController Base], %i[ActionController API]].freeze
      CONCERN_MODULE = %i[ActiveSupport Concern].freeze
      CONCERN_BLOCK_NAMES = %i[included class_methods].freeze

      private

      def rails_model_class?(node)
        node.is_a?(Prism::ClassNode) && MODEL_SUPERCLASSES.any? { |path| constant_path?(node.superclass, path) }
      end

      def rails_controller_class?(node)
        node.is_a?(Prism::ClassNode) && CONTROLLER_SUPERCLASSES.any? { |path| constant_path?(node.superclass, path) }
      end

      def model_declaration_statements(node)
        rails_declaration_statements(node) { |klass| rails_model_class?(klass) }
      end

      def controller_declaration_statements(node)
        rails_declaration_statements(node) { |klass| rails_controller_class?(klass) }
      end

      # Returns the statements written directly in the body of a class the block recognizes and
      # directly inside the `included` blocks of a concern. The classes that include the concern
      # are not looked up.
      def rails_declaration_statements(node)
        case node
        when Prism::ClassNode
          yield(node) ? extract_body_statements(node.body) : []
        else
          concern_block_calls(node).select { |call| call.name == :included }.flat_map { |call| block_statements(call) }
        end
      end

      # Returns the `included do ... end` and `class_methods do ... end` calls written directly in
      # a module body after `extend ActiveSupport::Concern`, in source order.
      def concern_block_calls(node)
        return [] unless node.is_a?(Prism::ModuleNode)

        calls = [] #: Array[Prism::CallNode]
        extended = false
        extract_body_statements(node.body).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && stmt.receiver.nil?

          if concern_extend?(stmt)
            extended = true
          elsif extended && concern_block_call?(stmt)
            calls << stmt
          end
        end
        calls
      end

      def block_statements(call)
        block = call.block
        block.is_a?(Prism::BlockNode) ? extract_body_statements(block.body) : []
      end

      def concern_extend?(call)
        return false unless call.name == :extend

        (call.arguments&.arguments || []).any? { |argument| constant_path?(argument, CONCERN_MODULE) }
      end

      # `included` with an argument is Module#included itself, not a block registration.
      def concern_block_call?(call)
        CONCERN_BLOCK_NAMES.include?(call.name) && call.arguments.nil? && call.block.is_a?(Prism::BlockNode)
      end

      # Whether the node spells exactly the constant path, written relatively or from the top level (`::`).
      def constant_path?(node, segments)
        names = [] #: Array[Symbol?]
        while node.is_a?(Prism::ConstantPathNode)
          names.unshift(node.name)
          node = node.parent
          return names == segments if node.nil?
        end
        return false unless node.is_a?(Prism::ConstantReadNode)

        names.unshift(node.name)
        names == segments
      end
    end
  end
end
