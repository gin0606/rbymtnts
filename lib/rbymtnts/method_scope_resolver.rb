# frozen_string_literal: true

require "prism"

module Rbymtnts
  class MethodScopeResolver
    extend Mutators::RailsContext

    # A lexical position while walking the tree. The subclasses are its possible states, and each
    # overrides only the lookups it can answer statically. The defaults answer nil (unknown).
    class Scope
      attr_reader :method_scope

      def self.root
        @root ||= Namespace.new([], nil)
      end

      def initialize(method_scope)
        @method_scope = method_scope ? Mutation.utf8_display(method_scope).freeze : nil
      end

      def enter_namespace(constant_path)
        kind, segments = extract_constant_segments(constant_path)
        resolved = case kind
        when :absolute
          segments
        when :relative
          nested_namespace(segments)
        end

        resolved ? Namespace.new(resolved, nil) : Unresolvable.new(nil)
      end

      def enter_singleton(expression)
        target = unwrap_parens(expression)
        resolved = target ? resolve_singleton_namespace(target) : nil # rbymtnts:disable conditional -- Steep type narrowing (resolve_singleton_namespace returns nil for nil)
        resolved ? Singleton.new(resolved, @method_scope) : Unresolvable.new(@method_scope)
      end

      def enter_block
        Unresolvable.new(@method_scope)
      end

      def enter_concern_block(_kind)
        Unresolvable.new(@method_scope)
      end

      def enter_def(def_node)
        def_body(resolve_def_scope(def_node))
      end

      private

      # The state inside a def whose method scope is the given one.
      def def_body(method_scope)
        self.class.new(method_scope)
      end

      # The method scope of a def without a receiver.
      def own_method_scope(_method_name)
      end

      # The namespace that `self` refers to.
      def self_namespace
      end

      # The namespace that a relative constant refers to.
      def relative_constant_namespace(_segments)
      end

      # The namespace that a class or module with a relative name opens.
      def nested_namespace(_segments)
      end

      def resolve_def_scope(def_node)
        method_name = Mutation.utf8_display(def_node.name.to_s)
        receiver = def_node.receiver
        return own_method_scope(method_name) if receiver.nil?

        target = unwrap_parens(receiver)
        resolved = target ? resolve_singleton_namespace(target) : nil # rbymtnts:disable conditional -- Steep type narrowing (resolve_singleton_namespace returns nil for nil)
        resolved ? format_scope(resolved, ".", method_name) : nil
      end

      def resolve_singleton_namespace(target)
        if target.is_a?(Prism::SelfNode)
          self_namespace
        else
          resolve_constant_target(target)
        end
      end

      def format_scope(namespace, separator, method_name)
        prefix = namespace.join("::")
        "#{prefix}#{separator}#{method_name}"
      end

      def resolve_constant_target(node)
        kind, segments = extract_constant_segments(node)
        case kind
        when :absolute
          segments
        when :relative
          relative_constant_namespace(segments)
        end
      end

      def extract_constant_segments(node)
        segments = [] #: Array[String]
        current = node #: Prism::Node?
        while current.is_a?(Prism::ConstantPathNode)
          name = current.name
          return [:dynamic, []] if name.nil? # rbymtnts:disable conditional -- error-recovery AST guard (valid ConstantPathNode always has name)

          segments.unshift(Mutation.utf8_display(name.to_s))
          current = current.parent
        end

        if current.nil?
          [:absolute, segments]
        elsif current.is_a?(Prism::ConstantReadNode)
          segments.unshift(Mutation.utf8_display(current.name.to_s))
          [:relative, segments]
        else
          [:dynamic, []]
        end
      end

      def unwrap_parens(node)
        current = node #: Prism::Node?
        while current.is_a?(Prism::ParenthesesNode)
          body = current.body
          if body.is_a?(Prism::StatementsNode)
            return nil unless body.body.size == 1

            current = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
          else
            current = body
          end
        end
        current
      end
    end

    # Inside a block, or a class or singleton class whose target is unknown.
    class Unresolvable < Scope
    end

    # Base of the states where a def without a receiver belongs to a known namespace.
    class MethodOwner < Scope
      attr_reader :namespace

      def initialize(namespace, method_scope)
        super(method_scope)
        @namespace = namespace.map { |segment| Mutation.utf8_display(segment).freeze }.freeze
      end

      private

      def def_body(method_scope)
        self.class.new(@namespace, method_scope)
      end

      def own_method_scope(method_name)
        format_scope(@namespace, "#", method_name)
      end
    end

    # The body of a class or module, or the top level.
    class Namespace < MethodOwner
      def enter_concern_block(kind)
        (kind == :included) ? ConcernIncluded.new(@namespace, @method_scope) : Singleton.new(@namespace, @method_scope)
      end

      private

      def def_body(method_scope)
        InDef.new(@namespace, method_scope)
      end

      def self_namespace
        @namespace
      end

      # Inside a namespace, the lookup could find the constant in any enclosing one.
      def relative_constant_namespace(segments)
        @namespace.empty? ? segments : nil
      end

      def nested_namespace(segments)
        @namespace + segments
      end
    end

    # The body of a def, where `self` is not taken to be the namespace.
    class InDef < Namespace
      private

      def self_namespace
      end
    end

    # The body of `class << target`, or of a concern's `class_methods` block.
    class Singleton < MethodOwner
      private

      def own_method_scope(method_name)
        format_scope(@namespace, ".", method_name)
      end
    end

    # The body of a concern's `included` block, where `self` is the including class.
    class ConcernIncluded < MethodOwner
    end

    def self.each_node_with_scope(root)
      node_stack = [root] #: Array[Prism::Node]
      scope_stack = [Scope.root] #: Array[Scope]
      concern_blocks = {} #: Hash[Prism::BlockNode, :included | :class_methods]

      while (node = node_stack.pop)
        scope = scope_stack.pop || Scope.root
        case node
        when Prism::ModuleNode
          yield node, scope.method_scope
          register_concern_blocks(node, concern_blocks)
          push_child(node_stack, scope_stack, node.body, scope.enter_namespace(node.constant_path))
          push_child(node_stack, scope_stack, node.constant_path, scope)
        when Prism::ClassNode
          yield node, scope.method_scope
          push_child(node_stack, scope_stack, node.body, scope.enter_namespace(node.constant_path))
          push_child(node_stack, scope_stack, node.superclass, scope)
          push_child(node_stack, scope_stack, node.constant_path, scope)
        when Prism::SingletonClassNode
          yield node, scope.method_scope
          push_child(node_stack, scope_stack, node.body, scope.enter_singleton(node.expression))
          push_child(node_stack, scope_stack, node.expression, scope)
        when Prism::DefNode
          def_scope = scope.enter_def(node)
          yield node, def_scope.method_scope
          push_child(node_stack, scope_stack, node.body, def_scope)
          push_child(node_stack, scope_stack, node.parameters, def_scope)
          push_child(node_stack, scope_stack, node.receiver, scope)
        when Prism::BlockNode
          yield node, scope.method_scope
          concern_kind = concern_blocks.delete(node)
          block_scope = concern_kind ? scope.enter_concern_block(concern_kind) : scope.enter_block
          push_child(node_stack, scope_stack, node.body, block_scope)
          push_child(node_stack, scope_stack, node.parameters, block_scope)
        when Prism::LambdaNode
          yield node, scope.method_scope
          block_scope = scope.enter_block
          push_child(node_stack, scope_stack, node.body, block_scope)
          push_child(node_stack, scope_stack, node.parameters, block_scope)
        when Prism::ImaginaryNode
          yield node, scope.method_scope
        else
          yield node, scope.method_scope
          node.compact_child_nodes.reverse_each do |child|
            node_stack << child
            scope_stack << scope
          end
        end
      end
    end

    def self.register_concern_blocks(module_node, concern_blocks)
      concern_block_calls(module_node).each do |call|
        block = call.block
        kind = (call.name == :included) ? :included : :class_methods #: :included | :class_methods
        concern_blocks[block] = kind if block.is_a?(Prism::BlockNode) # rbymtnts:disable conditional -- Steep type narrowing (concern_block_call? already requires Prism::BlockNode)
      end
    end
    private_class_method :register_concern_blocks

    def self.push_child(node_stack, scope_stack, child, scope)
      return unless child

      node_stack << child
      scope_stack << scope
    end
    private_class_method :push_child
  end
end
