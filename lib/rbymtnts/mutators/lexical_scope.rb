# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module LexicalScope
      # Those whose block takes exactly the arguments that it reads.
      LAMBDA_METHODS = %i[lambda define_method define_singleton_method].freeze
      NUMBERED_PARAMETER = /\A_[1-9]\z/

      class Scope
        attr_reader :defs, :reads, :bare_calls, :implicit_reads

        def initialize(forwarded_params = [])
          @defs = {} #: Hash[Symbol, Array[Integer]]
          @reads = {} #: Hash[Symbol, Array[Integer]]
          @bare_calls = {} #: Hash[Symbol, Array[Integer]]
          @implicit_reads = {} #: Hash[Symbol, Array[Integer]]
          @forwarded_params = forwarded_params
        end

        def add_def(name, seq)
          (@defs[name] ||= []) << seq
        end

        def add_read(name, seq)
          (@reads[name] ||= []) << seq
        end

        def add_bare_call(name, seq)
          (@bare_calls[name] ||= []) << seq
        end

        def add_implicit_read(name, seq)
          (@implicit_reads[name] ||= []) << seq
        end

        def record_forwarded_reads(seq)
          @forwarded_params.each { |name| add_read(name, seq) }
        end
      end

      class Index
        def self.build(root)
          scope_map = {} #: Hash[Prism::Node, Array[Scope]]
          scope_map[root] = [Scope.new]
          lex_enters = {} #: Hash[Prism::Node, Integer]
          lex_children = {} #: Hash[Prism::Node, Array[Prism::Node]]
          order = [] #: Array[Prism::Node]
          stack = [root] #: Array[Prism::Node]

          while (current = stack.pop)
            seq = order.size
            order << current
            lex_enters[current] = seq
            scope_stack = scope_map.fetch(current)
            record_usage(current, scope_stack, seq)
            lex_children[current] = push_lexical_children(stack, current, scope_stack, scope_map)
          end

          new(
            scope_map: scope_map,
            lex_enters: lex_enters,
            lex_exits: compute_exits(order, lex_enters, lex_children)
          )
        end

        def self.resolve_scope(scope_stack, depth)
          idx = scope_stack.size - 1 - depth
          (idx >= 0) ? scope_stack.fetch(idx) : nil
        end

        def self.push_same_scope_children(stack, node)
          return if node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode)

          each_same_scope_child(node) { |child| stack << child }
        end

        def self.each_same_scope_child(node, &block)
          case node
          when Prism::DefNode
            receiver = node.receiver
            yield receiver if receiver
          when Prism::ClassNode
            yield node.constant_path
            superclass = node.superclass
            yield superclass if superclass
          when Prism::ModuleNode
            yield node.constant_path
          when Prism::SingletonClassNode
            yield node.expression
          else
            node.compact_child_nodes.each(&block)
          end
        end

        def self.push_lexical_children(stack, node, scope_stack, scope_map)
          inner_scopes = child_scope_map(node, scope_stack)
          children = lexical_children(node)
          children.reverse_each do |child|
            scope_map[child] = inner_scopes.fetch(child, scope_stack)
            stack << child
          end
          children
        end

        def self.lexical_children(node)
          case node
          when Prism::IfNode, Prism::UnlessNode, Prism::WhileNode, Prism::UntilNode
            node.compact_child_nodes.sort_by { |child| child.location.start_offset }
          when Prism::MatchWriteNode
            [node.call, *node.targets]
          else
            node.compact_child_nodes
          end
        end

        def self.compute_exits(order, enters, children_map)
          exits = {} #: Hash[Prism::Node, Integer]
          order.reverse_each do |node|
            children = children_map.fetch(node)
            exits[node] = children.empty? ? enters.fetch(node) + 1 : exits.fetch(children.fetch(-1))
          end
          exits
        end

        def self.child_scope_map(node, scope_stack)
          map = {} #: Hash[Prism::Node, Array[Scope]]
          case node
          when Prism::DefNode
            def_scope = Scope.new(forwarded_param_names(node.parameters))
            assign_scope(map, [node.parameters, node.body].compact, [def_scope])
          when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
            assign_scope(map, [node.body].compact, [Scope.new])
          when Prism::BlockNode, Prism::LambdaNode
            assign_scope(map, node.compact_child_nodes, scope_stack + [Scope.new])
          end
          map
        end

        def self.forwarded_param_names(parameters)
          return [] unless parameters

          parameters.compact_child_nodes.filter_map { |param| forwarded_param_name(param) }
        end

        def self.forwarded_param_name(param)
          case param
          when Prism::RequiredParameterNode, Prism::OptionalParameterNode,
               Prism::RestParameterNode, Prism::RequiredKeywordParameterNode,
               Prism::OptionalKeywordParameterNode, Prism::KeywordRestParameterNode
            param.name
          end
        end

        def self.assign_scope(map, targets, scopes)
          targets.each { |target| map[target] = scopes }
        end

        def self.record_usage(node, scope_stack, seq)
          case node
          when Prism::RequiredParameterNode, Prism::OptionalParameterNode,
               Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode,
               Prism::BlockLocalVariableNode
            scope_stack.fetch(-1).add_def(node.name, seq)
          when Prism::RestParameterNode, Prism::KeywordRestParameterNode, Prism::BlockParameterNode
            name = node.name
            scope_stack.fetch(-1).add_def(name, seq) if name # rbymtnts:disable conditional -- Steep type narrowing for anonymous *, **, & parameters
          when Prism::LocalVariableWriteNode, Prism::LocalVariableTargetNode
            scope_stack.fetch(-1).add_def(node.name, seq) if node.depth == 0
          when Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode, Prism::LocalVariableOrWriteNode
            scope_stack.fetch(-1).add_def(node.name, seq) if node.depth == 0
            resolve_scope(scope_stack, node.depth)&.add_read(node.name, seq)
          when Prism::LocalVariableReadNode
            record_local_read(node, scope_stack, seq)
          when Prism::ForwardingSuperNode
            scope_stack.fetch(0).record_forwarded_reads(seq)
          when Prism::CallNode
            scope_stack.each { |scope| scope.add_bare_call(node.name, seq) } if bare_call?(node)
          when Prism::ItLocalVariableReadNode
            scope_stack.each { |scope| scope.add_bare_call(:it, seq) }
            scope_stack.fetch(-1).add_implicit_read(:it, seq)
          end
        end

        def self.record_local_read(node, scope_stack, seq)
          scope = resolve_scope(scope_stack, node.depth)
          return unless scope

          scope.add_read(node.name, seq)
          scope.add_implicit_read(node.name, seq) if NUMBERED_PARAMETER.match?(node.name.to_s)
        end

        def self.bare_call?(node)
          node.receiver.nil? && node.opening_loc.nil? && node.arguments.nil? && node.block.nil?
        end

        private_class_method :push_lexical_children, :lexical_children, :compute_exits,
          :child_scope_map, :forwarded_param_names, :forwarded_param_name,
          :assign_scope, :record_usage, :record_local_read, :bare_call?

        def initialize(scope_map:, lex_enters:, lex_exits:)
          @scope_map = scope_map
          @lex_enters = lex_enters
          @lex_exits = lex_exits
        end

        def include?(node)
          @lex_enters.key?(node)
        end

        def lex_enter(node)
          @lex_enters.fetch(node)
        end

        def lex_exit(node)
          @lex_exits.fetch(node)
        end

        def scope_stack(node)
          @scope_map.fetch(node)
        end

        def local_variable_defined?(node, name)
          seq = @lex_enters[node]
          return false unless seq

          @scope_map.fetch(node).any? do |scope|
            defs = scope.defs[name]
            !defs.nil? && defs.fetch(0) < seq
          end
        end

        def safe_to_remove?(node, protect_all_writes: false)
          safe_to_remove_range?(node, lex_enter(node), lex_exit(node), protect_all_writes: protect_all_writes)
        end

        def safe_to_remove_range?(roots, start_seq, end_seq, protect_all_writes: false)
          root_list = roots.is_a?(Array) ? roots : [roots]
          return true if root_list.empty?

          base_scope_stack = @scope_map.fetch(root_list.fetch(0))
          base_scope = base_scope_stack.fetch(-1)
          return false unless implicit_reads_safe?(base_scope, start_seq, end_seq)

          if protect_all_writes
            all_writes_safe?(root_list, base_scope_stack, start_seq, end_seq)
          else
            own_definitions_safe?(root_list, base_scope, start_seq, end_seq)
          end
        end

        # For the part of a node that is in the location. In an ERB template, that can be the start of a node
        # without its end, as in `end; bar do |x|`, and the rest would go to what is before it.
        # Stricter than safe_to_remove? for local variables, but lets a block lose its implicit parameters,
        # since one that prints its item often has no other use of it.
        def safe_to_remove_from_template?(root, location)
          offsets = location.start_offset...location.end_offset
          removed = subtree(root).select { |node| offsets.cover?(node.location.start_offset) }
          return true if removed.empty?
          return false if removed.any? { |node| cut?(node, location) }

          start_seq = removed.map { |node| lex_enter(node) }.min #: Integer
          end_seq = removed.map { |node| lex_enter(node) }.max + 1
          return false if removed.any? { |node| read_after?(node, end_seq) }

          implicit_parameters_safe?(scope_stack(removed.fetch(0)).fetch(-1), start_seq, end_seq)
        end

        def safe_to_swap_range?(items, first_index, second_index)
          first_slot = items.fetch(first_index)
          last_slot = items.fetch(second_index)
          range_start = lex_enter(first_slot)
          scope = @scope_map.fetch(first_slot).fetch(-1)
          introduced = introduced_names_in_range(items, first_index, second_index, scope, range_start)
          return true if introduced.empty?

          swapped = [last_slot] #: Array[Prism::Node]
          ((first_index + 1)...second_index).each { |idx| swapped << items.fetch(idx) }
          swapped << first_slot
          introduced.all? { |name| swap_preserves_variable?(scope, name, swapped) }
        end

        private

        def implicit_reads_safe?(scope, start_seq, end_seq)
          scope.implicit_reads.each_value.all? { |reads| reads_outside?(reads, start_seq, end_seq) }
        end

        # Losing one changes the arity of a lambda, and losing `_2` changes the value of `_1`.
        def implicit_parameters_safe?(scope, start_seq, end_seq)
          return implicit_reads_safe?(scope, start_seq, end_seq) if lambda_scopes.include?(scope)

          kept, lost = scope.implicit_reads.partition { |_, reads| reads_outside?(reads, start_seq, end_seq) }
          kept.empty? || lost.all? { |name, _| name < kept.map(&:first).max }
        end

        def lambda_scopes
          @lambda_scopes ||= @scope_map.each_key.with_object(Set.new.compare_by_identity) do |node, scopes|
            case node
            when Prism::LambdaNode
              scopes.merge(inner_scopes(node))
            when Prism::CallNode
              block = node.block
              scopes.merge(inner_scopes(block)) if block.is_a?(Prism::BlockNode) && LAMBDA_METHODS.include?(node.name)
            end
          end
        end

        def inner_scopes(block)
          block.compact_child_nodes.map { |child| scope_stack(child).fetch(-1) }
        end

        # Clauses do not count: they belong to a node that is before the location and has its end after it.
        def cut?(node, location)
          return false if node.location.end_offset <= location.end_offset

          case node
          when Prism::StatementsNode, Prism::ElseNode, Prism::RescueNode, Prism::EnsureNode, Prism::WhenNode, Prism::InNode
            false
          when Prism::IfNode
            node.if_keyword_loc&.slice != "elsif"
          else
            true
          end
        end

        # Outer nodes come first.
        def subtree(root)
          nodes = [root] #: Array[Prism::Node]
          nodes.each { |node| nodes.concat(node.compact_child_nodes) }
        end

        # Whether the node assigns a variable of its scope that is read later. An assignment in between can
        # be skipped or, like `+=`, need the lost one.
        def read_after?(node, end_seq)
          write = local_write_node(node)
          reads = scope_stack(node).fetch(-1).reads[write.name] if write
          !reads.nil? && reads.fetch(-1) >= end_seq
        end

        def all_writes_safe?(root_list, base_scope_stack, start_seq, end_seq)
          stack = root_list.map { |node| [node, 0] } #: Array[[Prism::Node, Integer]]
          while (entry = stack.pop)
            current, extra_depth = entry
            next if @lex_enters.fetch(current) >= end_seq

            return false if unsafe_outer_write?(current, extra_depth, base_scope_stack, start_seq, end_seq)

            push_children_with_depth(stack, current, extra_depth)
          end
          true
        end

        def unsafe_outer_write?(node, extra_depth, base_scope_stack, start_seq, end_seq)
          write = local_write_node(node)
          return false unless write
          return false if write.depth < extra_depth

          scope = self.class.resolve_scope(base_scope_stack, write.depth - extra_depth)
          return false unless scope

          reads_outside?(scope.reads[write.name], start_seq, end_seq)
        end

        def own_definitions_safe?(root_list, scope, start_seq, end_seq)
          stack = root_list.dup
          while (current = stack.pop)
            next if @lex_enters.fetch(current) >= end_seq

            write = local_write_node(current)
            return false if write && write.depth == 0 && !definition_removable?(scope, write.name, start_seq, end_seq)

            self.class.push_same_scope_children(stack, current)
          end
          true
        end

        def definition_removable?(scope, name, start_seq, end_seq)
          defs = scope.defs.fetch(name)
          return true if defs.fetch(0) < start_seq

          reads = scope.reads[name]
          return true unless reads

          first_read_after = reads.bsearch { |seq| seq >= end_seq }
          return true unless first_read_after

          next_def = defs.bsearch { |seq| seq >= end_seq }
          !next_def.nil? && first_read_after >= next_def
        end

        def reads_outside?(reads, start_seq, end_seq)
          return false unless reads

          reads.fetch(0) < start_seq || reads.fetch(-1) >= end_seq
        end

        def introduced_names_in_range(items, first_index, second_index, scope, range_start)
          introduced = Set.new #: Set[Symbol]
          stack = (first_index..second_index).map { |idx| items.fetch(idx) }
          while (current = stack.pop)
            write = local_write_node(current)
            if write && write.depth == 0 && scope.defs.fetch(write.name).fetch(0) >= range_start
              introduced.add(write.name)
            end
            self.class.push_same_scope_children(stack, current)
          end
          introduced
        end

        def swap_preserves_variable?(scope, name, swapped_slots)
          defs = scope.defs.fetch(name)
          reads = scope.reads[name]
          bare_calls = scope.bare_calls[name]
          seen_def = false

          swapped_slots.each do |slot|
            s_enter = lex_enter(slot)
            s_exit = lex_exit(slot)
            first_def = first_in_range(defs, s_enter, s_exit)
            first_read = reads && first_in_range(reads, s_enter, s_exit)

            return false if !seen_def && first_read && !(first_def && first_def < first_read)
            return false if seen_def && bare_calls && first_in_range(bare_calls, s_enter, s_exit)

            seen_def = true if first_def
          end

          true
        end

        def first_in_range(seqs, start_seq, end_seq)
          found = seqs.bsearch { |seq| seq >= start_seq }
          (found && found < end_seq) ? found : nil
        end

        def local_write_node(node)
          case node
          when Prism::LocalVariableWriteNode, Prism::LocalVariableOperatorWriteNode,
               Prism::LocalVariableAndWriteNode, Prism::LocalVariableOrWriteNode,
               Prism::LocalVariableTargetNode
            node
          end
        end

        def push_children_with_depth(stack, node, extra_depth)
          if node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode)
            node.compact_child_nodes.each { |child| stack << [child, extra_depth + 1] }
          else
            self.class.each_same_scope_child(node) { |child| stack << [child, extra_depth] }
          end
        end
      end

      private

      def record_lexical_scope(node)
        @lexical_index = Index.build(node) if node.is_a?(Prism::ProgramNode)
      end

      def lexical_index_for(node)
        index = @lexical_index
        return index if index&.include?(node)

        Index.build(node)
      end

      def lexical_safe_to_remove?(node, context_node: node, protect_all_writes: false)
        lexical_index_for(context_node).safe_to_remove?(node, protect_all_writes: protect_all_writes)
      end

      def lexical_safe_to_swap?(items, first_index, second_index, context_node:)
        lexical_index_for(context_node).safe_to_swap_range?(items, first_index, second_index)
      end

      def lexical_local_variable_defined?(node, name)
        index = @lexical_index
        return false unless index

        index.local_variable_defined?(node, name)
      end
    end
  end
end
