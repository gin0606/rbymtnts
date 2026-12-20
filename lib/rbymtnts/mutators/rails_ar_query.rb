# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsArQuery
      include ArgumentList

      NAME = "rails_ar_query"
      CALL_OPERATORS = %w[. &.].freeze
      REPLACEMENT_CANDIDATES = ["".b, " ".b].freeze

      class CallContext
        attr_reader :source_bytes, :spine, :enclosing_implicit_reads, :heredoc_lines, :following_op, :base_offset

        def initialize(source_bytes:, spine:, enclosing_implicit_reads:, heredoc_lines:, following_op:, base_offset: 0)
          @source_bytes = source_bytes
          @spine = spine
          @enclosing_implicit_reads = enclosing_implicit_reads
          @heredoc_lines = heredoc_lines
          @following_op = following_op
          @base_offset = base_offset
        end
      end

      def name
        NAME
      end

      def mutate(node)
        record_lexical_scope(node)
        @program_contexts = record_program(node) if node.is_a?(Prism::ProgramNode)
        return [] unless node.is_a?(Prism::CallNode)

        context = @program_contexts&.[](node) || standalone_context(node)
        return [] unless context

        where_not_call?(node) ? mutate_where_not(node, context) : mutate_chain_removal(node, context)
      end

      private

      def target_call?(call)
        return false unless CALL_OPERATORS.include?(call.call_operator_loc&.slice) && call.block.nil?

        where_not_call?(call) || chain_removal_call?(call)
      end

      def where_not_call?(call)
        return false unless call.name == :not && !call.arguments.nil?

        where_call = call.receiver
        where_call.is_a?(Prism::CallNode) &&
          where_call.name == :where &&
          where_call.arguments.nil? &&
          where_call.block.nil?
      end

      def chain_removal_call?(call)
        case call.name
        when :unscoped
          call.arguments.nil?
        when :distinct
          call.arguments.nil? || single_positional_argument?(call.arguments)
        when :limit, :offset
          single_positional_argument?(call.arguments)
        else
          false
        end
      end

      def single_positional_argument?(arguments)
        return false if arguments.nil?

        items = arguments.arguments
        return false unless items.size == 1

        first = items.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        return false if first.nil? # rbymtnts:disable conditional, boolean -- Steep type narrowing (size == 1 guarantees non-nil element)

        positional_argument?(first)
      end

      def positional_argument?(node)
        !node.is_a?(Prism::KeywordHashNode) &&
          !node.is_a?(Prism::SplatNode) &&
          !node.is_a?(Prism::ForwardingArgumentsNode)
      end

      def record_program(program)
        contexts = {} #: Hash[Prism::Node, CallContext]
        heredoc_lines = Set.new #: Set[Integer]
        source_bytes = program.location.source_lines.join.b
        reads_map = {} #: Hash[Prism::Node, Hash[Symbol, Integer]]
        following_ops = {} #: Hash[Prism::Node, Prism::Location]
        stack = [[program, []]] #: Array[[Prism::Node, Array[spine_step]]]

        while (entry = stack.pop)
          current, spine = entry
          implicit_reads = reads_map[current] || {} #: Hash[Symbol, Integer]
          heredoc_lines << current.location.start_line if heredoc_node?(current)
          if current.is_a?(Prism::CallNode)
            record_following_operator(following_ops, current)
            if target_call?(current)
              contexts[current] = CallContext.new(
                source_bytes: source_bytes,
                spine: spine,
                enclosing_implicit_reads: implicit_reads,
                heredoc_lines: heredoc_lines,
                following_op: following_ops[current]
              )
            end
          end
          push_context_children(stack, reads_map, current, spine, implicit_reads)
        end

        contexts
      end

      def record_following_operator(following_ops, call)
        receiver = call.receiver
        op_loc = call.call_operator_loc
        return unless receiver.is_a?(Prism::CallNode) && op_loc

        following_ops[receiver] = op_loc if op_loc.slice == receiver.call_operator_loc&.slice
      end

      def push_context_children(stack, reads_map, node, spine, implicit_reads)
        next_reads = block_or_lambda?(node) ? tally_implicit_reads(node) : implicit_reads
        children = node.compact_child_nodes
        count = children.size
        children.reverse_each.with_index do |child, rev_idx|
          idx = count - 1 - rev_idx
          step = [idx, count] #: spine_step
          reads_map[child] = next_reads
          stack << [child, spine + [step]]
        end
      end

      def block_or_lambda?(node)
        node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode)
      end

      def tally_implicit_reads(node)
        node.compact_child_nodes.flat_map { |child| implicit_parameter_reads(child) }.tally
      end

      def mutate_where_not(node, context)
        where_call = node.receiver
        return [] unless where_call.is_a?(Prism::CallNode) # rbymtnts:disable conditional -- Steep type narrowing (guaranteed by where_not_call?)

        where_msg = where_call.message_loc
        not_msg = node.message_loc
        return [] unless where_msg && not_msg # rbymtnts:disable conditional, logical -- Steep type narrowing (named CallNode always has message_loc)

        del_loc, rep = where_not_removal_target(node.location, where_msg, not_msg)
        return [] if heredoc_crossed?(del_loc, context.heredoc_lines)

        valid_where_not?(node, del_loc, rep.b, context) ? [[del_loc, rep]] : []
      end

      def where_not_removal_target(location, where_msg, not_msg)
        gap_loc = span(location, where_msg.end_offset, not_msg.end_offset)
        if gap_loc.slice.start_with?("\r", "\n")
          [span(location, where_msg.start_offset, not_msg.end_offset), where_msg.slice]
        else
          [gap_loc, ""]
        end
      end

      def mutate_chain_removal(node, context)
        receiver = node.receiver
        op_loc = node.call_operator_loc
        msg_loc = node.message_loc
        return [] unless receiver && op_loc && msg_loc # rbymtnts:disable conditional, logical -- Steep type narrowing (guaranteed by target_call?)

        arguments = node.arguments
        return [] if arguments && !removable_call_arguments?(node, arguments, context)

        chain_removal_candidates(node.location, receiver.location, op_loc, msg_loc, context.following_op).each do |del_loc, rep_bytes|
          next if heredoc_crossed?(del_loc, context.heredoc_lines)
          next unless valid_chain_removal?(receiver, del_loc, rep_bytes, context)

          return [[del_loc, rep_bytes.dup.force_encoding(del_loc.slice.encoding)]]
        end
        []
      end

      def standalone_context(node)
        return nil unless target_call?(node)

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
          enclosing_implicit_reads: {},
          heredoc_lines: heredoc_lines,
          following_op: nil,
          base_offset: loc.start_offset
        )
      end

      def removable_call_arguments?(call_node, arguments, context)
        !contains_heredoc?(arguments) &&
          lexical_safe_to_remove?(arguments, context_node: call_node) &&
          implicit_params_safe?(arguments, context)
      end

      def implicit_params_safe?(arguments, context)
        enclosing = context.enclosing_implicit_reads
        implicit_parameter_reads(arguments).tally.all? do |param, count|
          total = enclosing[param]
          !total.nil? && total > count
        end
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

      def valid_where_not?(node, del_loc, rep_bytes, context)
        target = mutated_spine_target(context, del_loc, rep_bytes)
        base = context.base_offset
        target.is_a?(Prism::CallNode) &&
          target.name == :where &&
          target.location.start_offset == node.location.start_offset - base &&
          target.location.end_offset == node.location.end_offset - base - del_loc.length + rep_bytes.bytesize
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
