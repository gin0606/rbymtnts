# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Replaces a symbol used as a value with `:__rbymtnts__`, keeping its delimiters (`:"a b"` ->
    # `:"__rbymtnts__"`, `%s(a)` -> `%s(__rbymtnts__)`, `%i[a b]` -> `%i[__rbymtnts__ b]`), so a test
    # that only checks that the value is a Symbol survives and one that compares it does not.
    #
    # Symbols that name something rather than carry a value are left alone: hash keys and keyword
    # names, `&:name`, `alias` and `undef`, and the name positions of the calls listed below. Calls
    # are recognized by their name only; other DSLs are not guessed, so their symbols are mutated as
    # ordinary arguments.
    class SymbolLiteral
      include ClassDeclaration

      NAME = "symbol_literal"
      REPLACEMENT = "__rbymtnts__"

      # Calls with any receiver or none whose first positional argument names a method, variable or constant.
      FIRST_NAME_CALLS = %i[
        send __send__ public_send try try! respond_to?
        method public_method singleton_method instance_method public_instance_method
        define_method define_singleton_method
        method_defined? public_method_defined? private_method_defined? protected_method_defined?
        instance_variable_get instance_variable_set instance_variable_defined? remove_instance_variable
        class_variable_get class_variable_set class_variable_defined? remove_class_variable
        const_get const_set const_defined? const_source_location remove_const autoload autoload?
        local_variable_get local_variable_set local_variable_defined? delegate_missing_to
        to_enum enum_for run_callbacks reset_callbacks trace_var untrace_var
        redefine_method redefine_singleton_method silence_redefinition_of_method
        remove_possible_method remove_possible_singleton_method
      ].freeze
      # Calls with any receiver or none whose positional arguments, and the elements of array literals
      # among them or used as hash keys (Forwardable's `delegate [:a, :b] => :@x`), all name methods,
      # attributes or constants.
      ALL_NAME_CALLS = %i[
        attr attr_reader attr_writer attr_accessor
        private public protected module_function private_class_method public_class_method
        private_constant public_constant deprecate_constant
        alias_method remove_method undef_method ruby2_keywords
        def_delegator def_delegators def_instance_delegator def_instance_delegators
        def_single_delegator def_single_delegators delegate instance_delegate single_delegate
        class_attribute mattr_reader mattr_writer mattr_accessor cattr_reader cattr_writer cattr_accessor
        thread_mattr_reader thread_mattr_writer thread_mattr_accessor
        thread_cattr_reader thread_cattr_writer thread_cattr_accessor
        attr_internal attr_internal_reader attr_internal_writer attr_internal_accessor
        alias_attribute define_callbacks define_model_callbacks define_attribute_methods config_accessor deprecate
      ].freeze
      # `set_callback(:save, :before, :normalize)` names a callback chain and methods; the kind in the
      # second position is a value.
      CALLBACK_CALLS = %i[set_callback skip_callback].freeze
      CALLBACK_KINDS = %w[before after around].freeze
      # Without a block, the last positional argument names the method that combines the elements.
      REDUCE_CALLS = %i[inject reduce].freeze
      # `Struct.new(:a, :b)` and `Data.define(:a, :b)` name the members.
      MEMBER_CALLS = {new: %i[Struct], define: %i[Data]}.freeze

      # Receiverless declarations written directly in the body of a Rails model (or a concern's
      # `included` block) that name an attribute, association or method. A class that includes
      # ActiveModel modules has only the declarations those modules provide.
      MODEL_FIRST_NAME_CALLS = %i[
        scope belongs_to has_one has_many has_and_belongs_to_many has_one_attached has_many_attached
        has_rich_text attribute enum serialize store composed_of delegated_type
        has_secure_password has_secure_token generates_token_for
      ].freeze
      MODEL_ALL_NAME_CALLS = (
        RailsValidationRemoval::TARGET_NAMES + RailsCallbackRemoval::MODEL_NAMES +
        %i[store_accessor attr_readonly normalizes encrypts accepts_nested_attributes_for]
      ).freeze
      # The same for a Rails controller (or a concern's `included` block).
      CONTROLLER_FIRST_NAME_CALLS = %i[layout].freeze
      CONTROLLER_ALL_NAME_CALLS = (RailsCallbackRemoval::CONTROLLER_NAMES + %i[helper_method helper]).freeze

      # Bytes that would join `__rbymtnts__` into a longer token where the original operator symbol
      # ended (`:+if c` -> `:__rbymtnts__if c`, `c ? :+: d` -> `c ? :__rbymtnts__: d`).
      FUSING_BYTE = /\A[A-Za-z0-9_?!=:\x80-\xFF]\z/n

      def name
        NAME
      end

      # The Generator visits the program node of a file before the others, so the value symbols of the
      # file are found then.
      def mutate(node)
        record_value_symbols(node) if node.is_a?(Prism::ProgramNode)
        return [] unless node.is_a?(Prism::SymbolNode) && @value_symbols&.include?(node)
        # Another spelling of the same value (`:"\x5F_rbymtnts__"`) would give an equivalent mutation.
        return [] if node.unescaped == REPLACEMENT

        location = node.location
        replacement = "#{node.opening_loc&.slice}#{REPLACEMENT}#{node.closing_loc&.slice}"
        replacement += " " if node.closing_loc.nil? && FUSING_BYTE.match?(following_byte(location))
        [[location, replacement]]
      end

      private

      def record_value_symbols(program)
        symbols = [] #: Array[Prism::SymbolNode]
        names = Set.new.compare_by_identity #: Set[Prism::Node]
        stack = [program] #: Array[Prism::Node]
        while (current = stack.pop)
          case current
          when Prism::SymbolNode
            symbols << current
          when Prism::AssocNode
            names.add(current.key)
          when Prism::BlockArgumentNode
            names.merge(current.compact_child_nodes)
          when Prism::AliasMethodNode
            names.add(current.new_name).add(current.old_name)
          when Prism::UndefNode
            names.merge(current.names)
          when Prism::CallNode
            names.merge(call_names(current))
          when Prism::ClassNode, Prism::ModuleNode
            names.merge(rails_declaration_names(current))
          end
          stack.concat(current.compact_child_nodes)
        end
        @value_symbols = symbols.reject { |symbol| names.include?(symbol) }.to_set.compare_by_identity
      end

      def call_names(call)
        name = call.name
        arguments = positional_arguments(call)
        if FIRST_NAME_CALLS.include?(name)
          arguments.first(1)
        elsif ALL_NAME_CALLS.include?(name) || member_call?(call)
          arguments.flat_map { |argument| listed_names(argument) } + hash_key_names(call)
        elsif CALLBACK_CALLS.include?(name)
          arguments.reject.with_index { |argument, index| index == 1 && callback_kind?(argument) }
        elsif REDUCE_CALLS.include?(name) && call.block.nil?
          arguments.last(1)
        else
          []
        end
      end

      def hash_key_names(call)
        (call.arguments&.arguments || []).flat_map do |argument|
          next [] unless argument.is_a?(Prism::KeywordHashNode) || argument.is_a?(Prism::HashNode)

          argument.elements.flat_map { |element| element.is_a?(Prism::AssocNode) ? listed_names(element.key) : [] }
        end
      end

      def callback_kind?(argument)
        argument.is_a?(Prism::SymbolNode) && CALLBACK_KINDS.include?(argument.unescaped)
      end

      def member_call?(call)
        constant = MEMBER_CALLS[call.name]
        !constant.nil? && constant_path?(call.receiver, constant)
      end

      def rails_declaration_names(node)
        firsts, alls = if rails_model_class?(node)
          [MODEL_FIRST_NAME_CALLS, MODEL_ALL_NAME_CALLS]
        elsif rails_controller_class?(node)
          [CONTROLLER_FIRST_NAME_CALLS, CONTROLLER_ALL_NAME_CALLS]
        elsif node.is_a?(Prism::ModuleNode)
          [MODEL_FIRST_NAME_CALLS + CONTROLLER_FIRST_NAME_CALLS, MODEL_ALL_NAME_CALLS + CONTROLLER_ALL_NAME_CALLS]
        else
          [[], []] #: [Array[Symbol], Array[Symbol]]
        end
        alls += RailsValidationRemoval::ACTIVE_MODEL_VALIDATION_NAMES if active_model_validations?(node)
        alls += RailsCallbackRemoval::ACTIVE_MODEL_CALLBACK_NAMES if active_model_callbacks?(node)
        firsts += %i[attribute] if active_model_attributes?(node)
        alls += %i[normalizes] if active_model_normalization?(node)

        rails_declaration_statements(node) { true }.flat_map do |statement|
          next [] unless statement.is_a?(Prism::CallNode) && statement.receiver.nil?

          arguments = positional_arguments(statement)
          if firsts.include?(statement.name)
            arguments.first(1)
          elsif alls.include?(statement.name)
            arguments.flat_map { |argument| listed_names(argument) }
          else
            []
          end
        end
      end

      # The arguments before the keywords, each without the parentheses around it (`private (:a)`).
      def positional_arguments(call)
        (call.arguments&.arguments || []).filter_map do |argument|
          unwrap_parentheses(argument) unless argument.is_a?(Prism::KeywordHashNode)
        end
      end

      # An argument, or the elements of an array literal given as one, splatted or not (`private %i[a b]`,
      # `attr_reader(*%i[a b])`).
      def listed_names(argument)
        listed = argument.is_a?(Prism::SplatNode) ? argument.expression : argument
        listed.is_a?(Prism::ArrayNode) ? listed.elements : [argument]
      end

      def following_byte(location)
        location.copy(start_offset: location.end_offset, length: 1).slice.b
      end
    end
  end
end
