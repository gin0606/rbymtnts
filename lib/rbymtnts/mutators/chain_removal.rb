# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module ChainRemoval
      include ArgumentList

      CALL_OPERATORS = %w[. &.].freeze
      REPLACEMENT_CANDIDATES = ["".b, " ".b].freeze

      class CallContext
        attr_reader :source_bytes, :spine, :heredoc_lines, :following_op, :base_offset

        def initialize(source_bytes:, spine:, heredoc_lines:, following_op:, base_offset: 0)
          @source_bytes = source_bytes
          @spine = spine
          @heredoc_lines = heredoc_lines
          @following_op = following_op
          @base_offset = base_offset
        end
      end

      private

      def record_chain_program(program, &predicate)
        @program_contexts = record_program(program, &predicate)
      end

      def chain_context(node, &predicate)
        @program_contexts&.[](node) || standalone_context(node, &predicate)
      end

      def record_program(program)
        contexts = {} #: Hash[Prism::Node, CallContext]
        heredoc_lines = Set.new #: Set[Integer]
        source_bytes = program.location.source_lines.join.b
        following_ops = {} #: Hash[Prism::Node, Prism::Location]
        stack = [[program, []]] #: Array[[Prism::Node, Array[spine_step]]]

        while (entry = stack.pop)
          current, spine = entry
          heredoc_lines << current.location.start_line if heredoc_node?(current)
          if current.is_a?(Prism::CallNode)
            record_following_operator(following_ops, current)
            if yield(current)
              contexts[current] = CallContext.new(
                source_bytes: source_bytes,
                spine: spine,
                heredoc_lines: heredoc_lines,
                following_op: following_ops[current]
              )
            end
          end
          push_context_children(stack, current, spine)
        end

        contexts
      end

      def record_following_operator(following_ops, call)
        receiver = call.receiver
        op_loc = call.call_operator_loc
        return unless receiver.is_a?(Prism::CallNode) && op_loc

        following_ops[receiver] = op_loc if op_loc.slice == receiver.call_operator_loc&.slice
      end

      def push_context_children(stack, node, spine)
        children = node.compact_child_nodes
        count = children.size
        children.reverse_each.with_index do |child, rev_idx|
          idx = count - 1 - rev_idx
          step = [idx, count] #: spine_step
          stack << [child, spine + [step]]
        end
      end

      def standalone_context(node)
        return nil unless yield(node)

        heredoc_lines = Set.new #: Set[Integer]
        loc = node.location
        heredoc_lines << loc.start_line if heredoc_opened_before?(loc, loc.start_offset)
        stack = [node] #: Array[Prism::Node]
        while (current = stack.pop)
          heredoc_lines << current.location.start_line if heredoc_node?(current)
          stack.concat(current.compact_child_nodes)
        end
        CallContext.new(
          source_bytes: node.slice.b,
          spine: [[0, 1], [0, 1]],
          heredoc_lines: heredoc_lines,
          following_op: nil,
          base_offset: loc.start_offset
        )
      end

      def mutate_chain_removal(node, context)
        receiver = node.receiver
        op_loc = node.call_operator_loc
        msg_loc = node.message_loc
        return [] unless receiver && op_loc && msg_loc # rbymtnts:disable conditional, logical, logical_side_removal -- Steep type narrowing (callers' predicate requires named . / &. calls)

        chain_removal_candidates(node.location, receiver.location, op_loc, msg_loc, context.following_op).each do |del_loc, rep_bytes|
          next if heredoc_crossed?(del_loc, context.heredoc_lines)
          next unless valid_chain_removal?(receiver, del_loc, rep_bytes, context)

          return [[del_loc, rep_bytes.dup.force_encoding(del_loc.slice.encoding)]]
        end
        []
      end

      def chain_removal_candidates(loc, recv_loc, op_loc, msg_loc, following_op)
        end_offset = loc.end_offset
        candidates = [] #: Array[[Prism::Location, String]]
        if following_op && op_loc.start_line < msg_loc.start_line && following_op.end_line == loc.end_line
          candidates << [span(loc, msg_loc.start_offset, following_op.end_offset), "".b]
        end

        op_span = span(loc, op_loc.start_offset, end_offset)
        REPLACEMENT_CANDIDATES.each { |rep| candidates << [op_span, rep] }
        if line_ends_after?(loc, end_offset)
          candidates << [op_span, Array.new(loc.end_line - op_loc.start_line + 1, "#").join("\n").b]
        end

        append_receiver_join_candidates(candidates, loc, recv_loc, end_offset)
        candidates
      end

      def append_receiver_join_candidates(candidates, loc, recv_loc, end_offset)
        anchor = recv_loc.start_offset + recv_loc.slice.chop.bytesize
        prefix = slice(loc, anchor, recv_loc.end_offset).b
        join_span = span(loc, anchor, end_offset)
        REPLACEMENT_CANDIDATES.each { |rep| candidates << [join_span, prefix + rep] }
      end

      def heredoc_crossed?(del_loc, heredoc_lines)
        (del_loc.start_line...del_loc.end_line).any? { |line| heredoc_lines.include?(line) }
      end

      def valid_chain_removal?(receiver, del_loc, rep_bytes, context)
        target = mutated_spine_target(context, del_loc, rep_bytes)
        base = context.base_offset
        target.instance_of?(receiver.class) &&
          target.location.start_offset == receiver.location.start_offset - base &&
          target.location.end_offset == receiver.location.end_offset - base
      end

      def mutated_spine_target(context, del_loc, rep_bytes)
        base = context.base_offset
        mutated = Mutation.replace_bytes(context.source_bytes, del_loc.start_offset - base, del_loc.end_offset - base, rep_bytes)
        parsed = Prism.parse(mutated, version: Generator::PRISM_VERSION)
        return nil unless parsed.success?

        node_at_spine(parsed.value, context.spine)
      end

      def node_at_spine(root, spine)
        current = root
        spine.each do |child_index, child_count|
          children = current.compact_child_nodes
          return nil unless children.size == child_count

          current = children.fetch(child_index)
        end
        current
      end
    end
  end
end
