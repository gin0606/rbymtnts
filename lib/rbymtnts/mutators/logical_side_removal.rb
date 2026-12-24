# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class LogicalSideRemoval
      include AstSpine
      include HeredocGuard

      NAME = "logical_side_removal"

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

        each_node_with_spine(program) do |current, spine|
          heredoc_lines << current.location.start_line if heredoc_node?(current)
          targets << [current, spine] if current.is_a?(Prism::AndNode) || current.is_a?(Prism::OrNode)
        end

        [targets, heredoc_lines]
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
        return nil unless context.index.safe_to_remove?(removed, protect_all_writes: protect_all_writes)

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

      def format_replacement(target_loc, kept, context)
        kept_slice = kept.slice
        return kept_slice if valid_replacement?(target_loc, kept.class, kept_slice.b, context)

        wrapped_bytes = (+"(").b.concat(kept_slice.b, ")".b)
        return nil unless valid_replacement?(target_loc, Prism::ParenthesesNode, wrapped_bytes, context)

        wrapped_bytes.force_encoding(kept_slice.encoding)
      end

      def valid_replacement?(target_loc, expected_class, replacement_bytes, context)
        start_offset = target_loc.start_offset
        target = node_after_replacement(context.source_bytes, context.spine, start_offset, target_loc.end_offset, replacement_bytes)
        target.instance_of?(expected_class) &&
          target.location.start_offset == start_offset &&
          target.location.end_offset == start_offset + replacement_bytes.bytesize
      end
    end
  end
end
