# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class LogicalSideRemoval
      include HeredocGuard

      NAME = "logical_side_removal"
      NUMBERED_PARAMETER = /\A_[1-9]\z/

      class LexicalScope
        attr_reader :definitions, :reads

        def initialize(forwarded_params = [])
          @definitions = {} #: Hash[Symbol, Integer]
          @reads = {} #: Hash[Symbol, Array[Integer]]
          @forwarded_params = forwarded_params
        end

        def add_definition(name, seq)
          @definitions[name] ||= seq
        end

        def add_read(name, seq)
          (@reads[name] ||= []) << seq
        end

        def record_forwarded_reads(seq)
          @forwarded_params.each { |name| add_read(name, seq) }
        end
      end

      class Operand
        attr_reader :node, :lex_enter, :lex_exit

        def initialize(node:, lex_enter:, lex_exit:)
          @node = node
          @lex_enter = lex_enter
          @lex_exit = lex_exit
        end
      end

      class NodeContext
        attr_reader :source_bytes, :spine, :scope_stack, :heredoc_lines

        def initialize(source_bytes:, spine:, scope_stack:, heredoc_lines:)
          @source_bytes = source_bytes
          @spine = spine
          @scope_stack = scope_stack
          @heredoc_lines = heredoc_lines
        end
      end

      def name
        NAME
      end

      def mutate(node)
        @program_contexts = record_program(node) if node.is_a?(Prism::ProgramNode)
        entry = @program_contexts&.[](node)
        return [] unless entry

        left, right, context = entry
        [
          side_mutation(node.location, left.node, right, context, protect_all_writes: false),
          side_mutation(node.location, right.node, left, context, protect_all_writes: true)
        ].compact
      end

      private

      def record_program(program)
        scope_map, heredoc_lines, lex_enters, lex_exits = record_lexical_order(program)
        targets = record_spines(program)
        build_contexts(program, targets, scope_map, heredoc_lines, lex_enters, lex_exits)
      end

      def record_lexical_order(program)
        scope_map = {program => [LexicalScope.new]} #: Hash[Prism::Node, Array[LexicalScope]]
        heredoc_lines = Set.new #: Set[Integer]
        lex_enters = {} #: Hash[Prism::Node, Integer]
        lex_children = {} #: Hash[Prism::Node, Array[Prism::Node]]
        order = [] #: Array[Prism::Node]
        stack = [program] #: Array[Prism::Node]

        while (current = stack.pop)
          seq = order.size
          order << current
          lex_enters[current] = seq
          scope_stack = scope_map.fetch(current)
          heredoc_lines << current.location.start_line if heredoc_node?(current)
          record_lex_usage(current, scope_stack, seq)
          lex_children[current] = push_lexical_children(stack, current, scope_stack, scope_map)
        end

        [scope_map, heredoc_lines, lex_enters, compute_exits(order, lex_enters, lex_children)]
      end

      def push_lexical_children(stack, node, scope_stack, scope_map)
        inner_scopes = child_scope_map(node, scope_stack)
        children = lexical_children(node)
        children.reverse_each do |child|
          scope_map[child] = inner_scopes.fetch(child, scope_stack)
          stack << child
        end
        children
      end

      def lexical_children(node)
        children = node.compact_child_nodes
        case node
        when Prism::IfNode, Prism::UnlessNode, Prism::WhileNode, Prism::UntilNode
          children.sort_by { |child| child.location.start_offset }
        else
          children
        end
      end

      def compute_exits(order, enters, children_map)
        exits = {} #: Hash[Prism::Node, Integer]
        order.reverse_each do |node|
          children = children_map.fetch(node)
          exits[node] = if children.empty?
            enters.fetch(node) + 1
          else
            exits.fetch(children.fetch(-1))
          end
        end
        exits
      end

      def record_spines(program)
        targets = [] #: Array[target_entry]
        stack = [[program, []]] #: Array[[Prism::Node, Array[spine_step]]]

        while (entry = stack.pop)
          current, spine = entry
          targets << [current, spine] if current.is_a?(Prism::AndNode) || current.is_a?(Prism::OrNode)
          push_spine_children(stack, current, spine)
        end

        targets
      end

      def push_spine_children(stack, node, spine)
        children = node.compact_child_nodes
        count = children.size
        children.reverse_each.with_index do |child, rev_idx|
          idx = count - 1 - rev_idx
          step = [idx, count] #: spine_step
          stack << [child, spine + [step]]
        end
      end

      def build_contexts(program, targets, scope_map, heredoc_lines, lex_enters, lex_exits)
        contexts = {} #: Hash[Prism::Node, node_entry]
        source_bytes = program.location.source_lines.join.b
        targets.each do |target, spine|
          context = NodeContext.new(
            source_bytes: source_bytes,
            spine: spine,
            scope_stack: scope_map.fetch(target),
            heredoc_lines: heredoc_lines
          )
          left = build_operand(target.left, lex_enters, lex_exits)
          right = build_operand(target.right, lex_enters, lex_exits)
          contexts[target] = [left, right, context]
        end
        contexts
      end

      def build_operand(node, lex_enters, lex_exits)
        Operand.new(node: node, lex_enter: lex_enters.fetch(node), lex_exit: lex_exits.fetch(node))
      end

      def child_scope_map(node, scope_stack)
        map = {} #: Hash[Prism::Node, Array[LexicalScope]]
        case node
        when Prism::DefNode
          def_scope = LexicalScope.new(forwarded_param_names(node.parameters))
          assign_scope(map, [node.parameters, node.body].compact, [def_scope])
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          assign_scope(map, [node.body].compact, [LexicalScope.new])
        when Prism::BlockNode, Prism::LambdaNode
          assign_scope(map, node.compact_child_nodes, scope_stack + [LexicalScope.new])
        end
        map
      end

      def forwarded_param_names(parameters)
        return [] unless parameters

        parameters.compact_child_nodes.filter_map { |param| forwarded_param_name(param) }
      end

      def forwarded_param_name(param)
        case param
        when Prism::RequiredParameterNode, Prism::OptionalParameterNode,
             Prism::RestParameterNode, Prism::RequiredKeywordParameterNode,
             Prism::OptionalKeywordParameterNode, Prism::KeywordRestParameterNode
          param.name
        end
      end

      def assign_scope(map, targets, scopes)
        targets.each { |target| map[target] = scopes }
      end

      def record_lex_usage(node, scope_stack, seq)
        case node
        when Prism::RequiredParameterNode, Prism::OptionalParameterNode,
             Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode,
             Prism::BlockLocalVariableNode
          scope_stack.fetch(-1).add_definition(node.name, seq)
        when Prism::RestParameterNode, Prism::KeywordRestParameterNode, Prism::BlockParameterNode
          name = node.name
          scope_stack.fetch(-1).add_definition(name, seq) if name # rbymtnts:disable conditional -- Steep type narrowing for anonymous *, **, & parameters
        when Prism::LocalVariableWriteNode, Prism::LocalVariableTargetNode
          resolve_scope(scope_stack, node.depth).add_definition(node.name, seq)
        when Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode, Prism::LocalVariableOrWriteNode
          record_compound_write(node, scope_stack, seq)
        when Prism::LocalVariableReadNode
          resolve_scope(scope_stack, node.depth).add_read(node.name, seq)
        when Prism::ForwardingSuperNode
          scope_stack.fetch(0).record_forwarded_reads(seq)
        end
      end

      def record_compound_write(node, scope_stack, seq)
        target_scope = resolve_scope(scope_stack, node.depth)
        target_scope.add_definition(node.name, seq)
        target_scope.add_read(node.name, seq)
      end

      def resolve_scope(scope_stack, depth)
        scope_stack.fetch(scope_stack.size - 1 - depth)
      end

      def side_mutation(target_loc, kept, removed, context, protect_all_writes:)
        return nil if contains_heredoc?(removed.node)
        return nil if heredoc_crossed?(target_loc, kept.location, context.heredoc_lines)
        return nil unless scope_safe?(removed, context.scope_stack, protect_all_writes: protect_all_writes)

        replacement = format_replacement(target_loc, kept, context)
        replacement ? [target_loc, replacement] : nil
      end

      def heredoc_crossed?(target_loc, kept_loc, heredoc_lines)
        line_in_range?(heredoc_lines, target_loc.start_line, kept_loc.start_line) ||
          line_in_range?(heredoc_lines, kept_loc.end_line, target_loc.end_line)
      end

      def line_in_range?(lines, from_line, to_line)
        (from_line...to_line).any? { |line| lines.include?(line) }
      end

      def scope_safe?(removed, base_scope_stack, protect_all_writes:)
        numbered_counts = Hash.new(0) #: Hash[Symbol, Integer]
        stack = [[removed.node, 0]] #: Array[[Prism::Node, Integer]]

        while (entry = stack.pop)
          current, extra_depth = entry
          return false if unsafe_local_write?(current, extra_depth, base_scope_stack, removed, protect_all_writes)

          collect_numbered_read(current, extra_depth, numbered_counts)
          push_removed_children(stack, current, extra_depth)
        end

        enclosing_reads = base_scope_stack.fetch(-1).reads
        numbered_counts.all? { |param, count| enclosing_reads.fetch(param).size > count }
      end

      def unsafe_local_write?(node, extra_depth, base_scope_stack, removed, protect_all_writes)
        case node
        when Prism::LocalVariableWriteNode, Prism::LocalVariableOperatorWriteNode,
             Prism::LocalVariableAndWriteNode, Prism::LocalVariableOrWriteNode,
             Prism::LocalVariableTargetNode
          return false if node.depth < extra_depth

          scope = resolve_scope(base_scope_stack, node.depth - extra_depth)
          referenced_after?(scope, node.name, removed, protect_all_writes)
        else
          false
        end
      end

      def referenced_after?(scope, name, removed, protect_all_writes)
        reads = scope.reads[name]
        if protect_all_writes
          reads_outside?(reads, removed.lex_enter, removed.lex_exit)
        else
          scope.definitions.fetch(name) >= removed.lex_enter &&
            reads_after?(reads, removed.lex_exit)
        end
      end

      def reads_outside?(reads, enter_seq, exit_seq)
        reads_before?(reads, enter_seq) || reads_after?(reads, exit_seq)
      end

      def reads_before?(reads, enter_seq)
        return false unless reads

        reads.any? { |seq| seq < enter_seq }
      end

      def reads_after?(reads, exit_seq)
        return false unless reads

        reads.any? { |seq| seq >= exit_seq }
      end

      def collect_numbered_read(node, extra_depth, numbered_counts)
        return unless extra_depth == 0 && node.is_a?(Prism::LocalVariableReadNode)

        numbered_counts[node.name] += 1 if NUMBERED_PARAMETER.match?(node.name.to_s)
      end

      def push_removed_children(stack, node, extra_depth)
        case node
        when Prism::DefNode
          receiver = node.receiver
          stack << [receiver, extra_depth] if receiver
        when Prism::ClassNode
          stack << [node.constant_path, extra_depth]
          superclass = node.superclass
          stack << [superclass, extra_depth] if superclass
        when Prism::ModuleNode
          stack << [node.constant_path, extra_depth]
        when Prism::SingletonClassNode
          stack << [node.expression, extra_depth]
        when Prism::BlockNode, Prism::LambdaNode
          node.compact_child_nodes.each { |child| stack << [child, extra_depth + 1] }
        else
          node.compact_child_nodes.each { |child| stack << [child, extra_depth] }
        end
      end

      def format_replacement(target_loc, kept, context)
        kept_slice = kept.slice
        return kept_slice if valid_replacement?(target_loc, kept.class, kept_slice.b, context)

        wrapped_bytes = (+"(").b.concat(kept_slice.b, ")".b)
        return nil unless valid_replacement?(target_loc, Prism::ParenthesesNode, wrapped_bytes, context)

        wrapped_bytes.force_encoding(kept_slice.encoding)
      end

      def valid_replacement?(target_loc, expected_class, replacement_bytes, context)
        start_offset = target_loc.start_offset
        end_offset = target_loc.end_offset
        mutated = Mutation.replace_bytes(context.source_bytes, start_offset, end_offset, replacement_bytes)
        parsed = Prism.parse(mutated, version: Generator::PRISM_VERSION)
        return false unless parsed.success?

        preserves_spine?(parsed.value, context.spine, expected_class, start_offset, replacement_bytes.bytesize)
      end

      def preserves_spine?(root, spine, expected_class, start_offset, kept_len)
        current = root
        spine.each do |child_index, child_count|
          children = current.compact_child_nodes
          return false unless children.size == child_count

          current = children.fetch(child_index)
        end
        current.instance_of?(expected_class) &&
          current.location.start_offset == start_offset &&
          current.location.end_offset == start_offset + kept_len
      end
    end
  end
end
