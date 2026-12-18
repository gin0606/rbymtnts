# frozen_string_literal: true

require "prism"

module Rbymtnts
  class MethodScopeResolver
    extend Mutators::RailsContext

    class Scope
      attr_reader :namespace, :method_scope

      def self.root
        @root ||= new(namespace: [], singleton: false, resolvable: true, in_def: false, method_scope: nil)
      end

      def self.unresolvable(method_scope: nil, in_def: false) # rbymtnts:disable boolean -- resolvable: false makes singleton/in_def unused
        if method_scope.nil? && !in_def # rbymtnts:disable conditional, logical -- memoization fast path for equivalent immutable Scope
          @unresolvable ||= new(
            namespace: [],
            singleton: false, # rbymtnts:disable boolean -- resolvable: false makes singleton unused
            resolvable: false,
            in_def: false, # rbymtnts:disable boolean -- resolvable: false makes in_def unused
            method_scope: nil
          )
        else
          new(
            namespace: [],
            singleton: false, # rbymtnts:disable boolean -- resolvable: false makes singleton unused
            resolvable: false,
            in_def: in_def,
            method_scope: method_scope
          )
        end
      end

      def initialize(namespace:, singleton:, resolvable:, in_def:, method_scope:, concern_included: false)
        @namespace = namespace.map { |segment| Mutation.utf8_display(segment).freeze }.freeze
        @singleton = singleton
        @resolvable = resolvable
        @in_def = in_def
        @concern_included = concern_included
        @method_scope = method_scope ? Mutation.utf8_display(method_scope).freeze : nil
      end

      def enter_namespace(constant_path)
        kind, segments = extract_constant_segments(constant_path)
        resolved = case kind
        when :absolute
          segments
        when :relative
          (@resolvable && !@singleton && !@concern_included) ? (@namespace + segments) : nil
        end

        if resolved
          Scope.new(namespace: resolved, singleton: false, resolvable: true, in_def: false, method_scope: nil)
        else
          Scope.unresolvable
        end
      end

      def enter_singleton(expression)
        target = unwrap_parens(expression)
        resolved = target ? resolve_singleton_namespace(target) : nil # rbymtnts:disable conditional -- Steep type narrowing (resolve_singleton_namespace returns nil for nil)
        return Scope.unresolvable(method_scope: @method_scope) unless resolved

        Scope.new(
          namespace: resolved,
          singleton: true,
          resolvable: true,
          in_def: false, # rbymtnts:disable boolean -- singleton: true makes in_def unused
          method_scope: @method_scope
        )
      end

      def enter_block
        Scope.unresolvable(method_scope: @method_scope, in_def: true) # rbymtnts:disable boolean -- resolvable: false makes in_def unused
      end

      def enter_concern_block(kind)
        return Scope.unresolvable(method_scope: @method_scope) unless @resolvable

        included = kind == :included
        Scope.new(
          namespace: @namespace,
          singleton: !included,
          resolvable: true,
          in_def: false, # rbymtnts:disable boolean -- singleton/concern_included makes in_def unused
          concern_included: included,
          method_scope: @method_scope
        )
      end

      def enter_def(def_node)
        resolved_method = resolve_def_scope(def_node)
        Scope.new(
          namespace: @namespace,
          singleton: @singleton,
          resolvable: @resolvable,
          in_def: true,
          concern_included: @concern_included,
          method_scope: resolved_method
        )
      end

      private

      def resolve_def_scope(def_node)
        method_name = Mutation.utf8_display(def_node.name.to_s)
        receiver = def_node.receiver
        if receiver.nil?
          return nil unless @resolvable

          return format_scope(@namespace, @singleton ? "." : "#", method_name)
        end

        target = unwrap_parens(receiver)
        resolved = target ? resolve_singleton_namespace(target) : nil # rbymtnts:disable conditional -- Steep type narrowing (resolve_singleton_namespace returns nil for nil)
        resolved ? format_scope(resolved, ".", method_name) : nil
      end

      def resolve_singleton_namespace(target)
        if target.is_a?(Prism::SelfNode)
          (@resolvable && !@singleton && !@in_def && !@concern_included) ? @namespace : nil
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
          (@resolvable && !@singleton && @namespace.empty?) ? segments : nil
        end
      end

      def extract_constant_segments(node)
        return [:relative, [Mutation.utf8_display(node.name.to_s)]] if node.is_a?(Prism::ConstantReadNode)
        return [:dynamic, []] unless node.is_a?(Prism::ConstantPathNode) # rbymtnts:disable conditional -- early return equivalent to else branch returning [:dynamic, []]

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
