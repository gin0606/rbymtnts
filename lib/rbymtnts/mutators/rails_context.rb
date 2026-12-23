# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Recognizes Rails models, controllers, classes that include ActiveModel's validations,
    # callbacks, attributes or normalization, and ActiveSupport::Concern modules from a single class
    # or module node and its file path, without reading other files or following constant aliases.
    # Nested classes and modules are judged on their own.
    module RailsContext
      include BodyStatements

      MODEL_SUPERCLASSES = [%i[ApplicationRecord], %i[ActiveRecord Base]].freeze
      CONTROLLER_SUPERCLASSES = [%i[ApplicationController], %i[ActionController Base], %i[ActionController API]].freeze
      # The ActiveModel modules that give the including class the validation class methods, and those
      # that give it before_validation and after_validation, in Rails 8.1. ActiveModel::Model and
      # ActiveModel::API do not include the callbacks.
      ACTIVE_MODEL_VALIDATION_MODULES = [
        %i[ActiveModel Validations], %i[ActiveModel API], %i[ActiveModel Model]
      ].freeze
      ACTIVE_MODEL_CALLBACK_MODULES = [
        %i[ActiveModel Validations Callbacks], %i[ActiveModel Attributes Normalization]
      ].freeze
      # Those that give it `attribute` and `normalizes`. Neither module includes the other.
      ACTIVE_MODEL_ATTRIBUTE_MODULES = [%i[ActiveModel Attributes]].freeze
      ACTIVE_MODEL_NORMALIZATION_MODULES = [%i[ActiveModel Attributes Normalization]].freeze
      CONTROLLER_PATH_PREFIX = "app/controllers/"
      CONCERN_MODULE = %i[ActiveSupport Concern].freeze

      def self.parse_constant_path(value)
        utf8 = encode_utf8_string(value)
        return nil if utf8.nil?

        normalized = utf8.delete_prefix("::")
        parse_result = Prism.parse(normalized, version: Generator::PRISM_VERSION)
        return nil unless parse_result.success?

        case parse_result.value.statements.body
        in [node]
          segments = constant_path_segments(node)
          (segments && segments.join("::") == normalized) ? segments.freeze : nil
        else
          nil
        end
      end

      def self.parse_controller_superclasses(values)
        unless values.is_a?(Array)
          raise ArgumentError, "rails_controller_superclasses must be an Array"
        end

        values.map do |item|
          segments = parse_constant_path(item)
          if segments.nil?
            raise ArgumentError, "Invalid controller superclass constant path: #{item.inspect}"
          end

          segments
        end.uniq.freeze
      end

      def self.constant_path_segments(node)
        names = [] #: Array[Symbol]
        while node.is_a?(Prism::ConstantPathNode)
          names.unshift(Mutation.utf8_display(node.name.to_s).to_sym)
          node = node.parent
          return names if node.nil?
        end
        return nil unless node.is_a?(Prism::ConstantReadNode)

        names.unshift(Mutation.utf8_display(node.name.to_s).to_sym)
      end

      def self.encode_utf8_string(value)
        return nil unless value.is_a?(String)

        value.encode(Encoding::UTF_8)
      rescue EncodingError
        nil
      end
      private_class_method :encode_utf8_string

      attr_accessor :rails_file_path

      def initialize(rails_controller_superclasses: [], file_path: nil)
        self.rails_controller_superclasses = rails_controller_superclasses
        self.rails_file_path = file_path
      end

      def rails_controller_superclasses=(values)
        @rails_controller_superclasses = RailsContext.parse_controller_superclasses(values)
      end

      private

      def configured_controller_superclasses
        @rails_controller_superclasses || []
      end

      def rails_controller_file?
        path = @rails_file_path
        !path.nil? && PathMatcher.normalize(path).start_with?(CONTROLLER_PATH_PREFIX)
      end

      def rails_model_class?(node)
        node.is_a?(Prism::ClassNode) && MODEL_SUPERCLASSES.any? { |path| constant_path?(node.superclass, path) }
      end

      def active_model_validations?(node)
        includes_module?(node, ACTIVE_MODEL_VALIDATION_MODULES)
      end

      def active_model_callbacks?(node)
        includes_module?(node, ACTIVE_MODEL_CALLBACK_MODULES)
      end

      def active_model_attributes?(node)
        includes_module?(node, ACTIVE_MODEL_ATTRIBUTE_MODULES)
      end

      def active_model_normalization?(node)
        includes_module?(node, ACTIVE_MODEL_NORMALIZATION_MODULES)
      end

      # Whether a class includes one of the modules by a receiverless `include` directly in its body.
      def includes_module?(node, modules)
        return false unless node.is_a?(Prism::ClassNode) # rbymtnts:disable boolean -- modules already have all these names and other nodes have no declarations

        extract_body_statements(node.body).any? do |stmt|
          next false unless stmt.is_a?(Prism::CallNode) && stmt.receiver.nil? && stmt.name == :include

          (stmt.arguments&.arguments || []).any? { |argument| modules.include?(constant_path_segments(argument)) }
        end
      end

      def rails_controller_class?(node)
        return false unless node.is_a?(Prism::ClassNode)

        segments = constant_path_segments(node.superclass)
        return false if segments.nil?

        CONTROLLER_SUPERCLASSES.include?(segments) ||
          configured_controller_superclasses.include?(segments) ||
          (rails_controller_file? && segments.last.to_s.end_with?("Controller"))
      end

      def rails_concern?(node)
        return false unless node.is_a?(Prism::ModuleNode)

        extract_body_statements(node.body).any? do |stmt|
          stmt.is_a?(Prism::CallNode) && stmt.receiver.nil? && concern_extend?(stmt)
        end
      end

      def rails_controller_concern?(node)
        rails_controller_file? && rails_concern?(node)
      end

      def model_declaration_statements(node)
        rails_declaration_statements(node) { |klass| rails_model_class?(klass) }
      end

      # Returns the statements written directly in the body of a class the block recognizes and
      # directly inside the `included` blocks of a concern. The classes that include the concern
      # are not looked up.
      def rails_declaration_statements(node)
        case node
        when Prism::ClassNode
          yield(node) ? extract_body_statements(node.body) : []
        else
          included_blocks(node).flat_map { |block| extract_body_statements(block.body) }
        end
      end

      def included_blocks(node)
        extract_concern_blocks(node).values.filter_map { |block, kind| block if kind == :included }
      end

      # Returns the blocks of the `included do ... end` and `class_methods do ... end` calls written
      # directly in a module body after `extend ActiveSupport::Concern`, keyed by the call, in source
      # order.
      def extract_concern_blocks(node)
        blocks = {} #: Hash[Prism::Node, concern_block]
        return blocks unless node.is_a?(Prism::ModuleNode)

        extended = false
        extract_body_statements(node.body).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && stmt.receiver.nil?

          if concern_extend?(stmt)
            extended = true
          elsif extended && (concern_block = extract_concern_block(stmt))
            blocks[stmt] = concern_block
          end
        end
        blocks
      end

      def concern_extend?(call)
        return false unless call.name == :extend

        (call.arguments&.arguments || []).any? { |argument| constant_path?(argument, CONCERN_MODULE) }
      end

      # `included` with an argument is Module#included itself, not a block registration.
      def extract_concern_block(call)
        block = call.block
        return nil unless call.arguments.nil? && block.is_a?(Prism::BlockNode)

        case call.name
        when :included
          [block, :included]
        when :class_methods
          [block, :class_methods]
        end
      end

      def constant_path_segments(node)
        RailsContext.constant_path_segments(node)
      end

      # Whether the node spells exactly the constant path, written relatively or from the top level (`::`).
      def constant_path?(node, segments)
        constant_path_segments(node) == segments
      end
    end
  end
end
