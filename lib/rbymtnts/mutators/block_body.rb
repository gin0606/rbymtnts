# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class BlockBody
      include NilBody

      NAME = "block_body"

      def initialize
        @heredocs = [] #: Array[[Integer, Integer, Integer]]
        @program_defs = nil #: Set[Prism::DefNode]?
      end

      def name
        NAME
      end

      def mutate(node)
        if node.is_a?(Prism::ProgramNode)
          record_program(node)
          return []
        end
        return [] unless node.is_a?(Prism::DefNode)

        heredocs = @program_defs&.include?(node) ? @heredocs : collect_heredocs(node)
        mutations = [] #: Array[[Prism::Location, String]]
        stack = [] #: Array[Prism::Node]
        body = node.body
        stack << body if body # rbymtnts:disable conditional -- Steep type narrowing (nil at bottom of stack terminates pop loop identically)
        params = node.parameters
        stack << params if params

        while (current = stack.pop)
          case current
          when Prism::BlockNode, Prism::LambdaNode
            mutation = mutate_block(current, heredocs)
            mutations << mutation if mutation
            current.compact_child_nodes.reverse_each { |child| stack << child }
          else
            children = [] #: Array[Prism::Node]
            LexicalScope::Index.each_same_scope_child(current) { |child| children << child }
            children.reverse_each { |child| stack << child }
          end
        end

        mutations
      end

      private

      def record_program(program)
        defs = Set.new.compare_by_identity #: Set[Prism::DefNode]
        @heredocs = collect_heredocs(program, defs: defs)
        @program_defs = defs
      end

      def mutate_block(node, heredocs)
        return nil if implicit_parameters?(node)

        body = node.body
        return nil if body.nil? || nil_only_body?(body, allow_return: node.is_a?(Prism::LambdaNode)) # rbymtnts:disable logical_side_removal -- Steep type narrowing (nil_only_body?(nil) is true)

        location = body_nil_span(node, body, node.closing_loc)
        return nil unless location
        return nil if crosses_outer_heredoc?(location, heredocs)

        [location, format_replacement(node, location)]
      end

      def implicit_parameters?(node)
        !node.parameters.nil? && !node.parameters.is_a?(Prism::BlockParametersNode)
      end

      def format_replacement(node, location)
        leading = (node.opening_loc.slice == "do" && location.start_offset == node.opening_loc.end_offset) ? " " : ""
        trailing = (node.closing_loc.slice == "end" && location.end_offset == node.closing_loc.start_offset) ? "; " : ""
        "#{leading}nil#{trailing}"
      end

      def collect_heredocs(root, defs: nil)
        spans = [] #: Array[[Integer, Integer, Integer]]
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          defs.add(current) if defs && current.is_a?(Prism::DefNode)
          locs = heredoc_locations(current)
          if locs.is_a?(Array)
            spans << [locs[0].start_offset, locs[1].start_offset, locs[1].end_offset]
          end
          stack.concat(current.compact_child_nodes)
        end
        spans
      end

      def crosses_outer_heredoc?(location, heredocs)
        start_offset = location.start_offset
        end_offset = location.end_offset

        heredocs.any? do |open_start, close_start, close_end|
          open_start < start_offset && start_offset < close_end && end_offset >= close_start
        end
      end
    end
  end
end
