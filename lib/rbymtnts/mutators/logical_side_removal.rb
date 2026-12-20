# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class LogicalSideRemoval
      include HeredocGuard

      NAME = "logical_side_removal"
      NUMBERED_PARAMETER = /\A_[1-9]\z/

      class NodeContext
        attr_reader :source_bytes, :spine, :index, :heredoc_lines

        def initialize(source_bytes:, spine:, index:, heredoc_lines:)
          @source_bytes = source_bytes
          @spine = spine
          @index = index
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
          side_mutation(node.location, left, right, context, protect_all_writes: false),
          side_mutation(node.location, right, left, context, protect_all_writes: true)
        ].compact
      end

      private

      def record_program(program)
        index = LexicalScope::Index.build(program)
        targets, heredoc_lines = record_spines_and_heredocs(program)
        build_contexts(program, targets, index, heredoc_lines)
      end

      def record_spines_and_heredocs(program)
        targets = [] #: Array[target_entry]
        heredoc_lines = Set.new #: Set[Integer]
        stack = [[program, []]] #: Array[[Prism::Node, Array[spine_step]]]

        while (entry = stack.pop)
          current, spine = entry
          heredoc_lines << current.location.start_line if heredoc_node?(current)
          targets << [current, spine] if current.is_a?(Prism::AndNode) || current.is_a?(Prism::OrNode)
          push_spine_children(stack, current, spine)
        end

        [targets, heredoc_lines]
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

      def build_contexts(program, targets, index, heredoc_lines)
        contexts = {} #: Hash[Prism::Node, node_entry]
        source_bytes = program.location.source_lines.join.b
        targets.each do |target, spine|
          context = NodeContext.new(
            source_bytes: source_bytes,
            spine: spine,
            index: index,
            heredoc_lines: heredoc_lines
          )
          contexts[target] = [target.left, target.right, context]
        end
        contexts
      end

      def side_mutation(target_loc, kept, removed, context, protect_all_writes:)
        return nil if contains_heredoc?(removed)
        return nil if heredoc_crossed?(target_loc, kept.location, context.heredoc_lines)
        return nil unless scope_safe?(removed, context.index, protect_all_writes: protect_all_writes)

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

      def scope_safe?(removed, index, protect_all_writes:)
        return false unless index.safe_to_remove?(removed, protect_all_writes: protect_all_writes)

        numbered_param_safe?(removed, index.scope_stack(removed).fetch(-1))
      end

      def numbered_param_safe?(removed, base_scope)
        numbered_counts = Hash.new(0) #: Hash[Symbol, Integer]
        stack = [removed] #: Array[Prism::Node]
        while (current = stack.pop)
          if current.is_a?(Prism::LocalVariableReadNode) && NUMBERED_PARAMETER.match?(current.name.to_s)
            numbered_counts[current.name] += 1
          end
          LexicalScope::Index.push_same_scope_children(stack, current)
        end

        enclosing_reads = base_scope.reads
        numbered_counts.all? { |param, count| enclosing_reads.fetch(param).size > count }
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
