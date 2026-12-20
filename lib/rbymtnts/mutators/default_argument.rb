# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class DefaultArgument
      include HeredocGuard
      include LexicalScope

      NAME = "default_argument"
      TRAILING_COMMA = /\A(?:[ \t]|\\\r?\n)*,/n
      LINE_BREAK = /\r?\n/n

      def initialize
        @heredocs = [] #: Array[[Integer, Integer]]
        @program_defs = nil #: Set[Prism::DefNode]?
      end

      def name
        NAME
      end

      def mutate(node)
        if node.is_a?(Prism::ProgramNode)
          record_lexical_scope(node)
          record_program(node)
          return []
        end
        return [] unless node.is_a?(Prism::DefNode)

        parameters = node.parameters
        return [] unless parameters

        index = lexical_index_for(node)
        heredocs = @program_defs&.include?(node) ? @heredocs : collect_heredocs(node)
        mutations = [] #: Array[[Prism::Location, String]]

        collect_optional_mutations(node, parameters, index, heredocs, mutations)
        collect_keyword_mutations(node, parameters, index, heredocs, mutations)

        mutations
      end

      private

      def record_program(program)
        defs = Set.new.compare_by_identity #: Set[Prism::DefNode]
        @heredocs = collect_heredocs(program, defs: defs)
        @program_defs = defs
      end

      def collect_optional_mutations(def_node, parameters, index, heredocs, mutations)
        optionals = parameters.optionals
        count = optionals.size
        allow_last = parameters.rest.nil? && !parameters.keyword_rest.is_a?(Prism::ForwardingParameterNode)

        optionals.each_with_index do |param, pos|
          if pos == 0 || (pos == count - 1 && allow_last)
            mutation = mutate_parameter(def_node, param, index, heredocs, keyword: false)
            mutations << mutation if mutation
          end
        end
      end

      def collect_keyword_mutations(def_node, parameters, index, heredocs, mutations)
        parameters.keywords.each do |param|
          next unless param.is_a?(Prism::OptionalKeywordParameterNode)

          mutation = mutate_parameter(def_node, param, index, heredocs, keyword: true)
          mutations << mutation if mutation
        end
      end

      def mutate_parameter(def_node, param, index, heredocs, keyword:)
        value = param.value
        return nil if contains_heredoc?(value)
        return nil unless index.safe_to_remove?(value)

        start_offset = param.name_loc.end_offset
        end_offset = value.location.end_offset
        location = def_node.location.copy(start_offset: start_offset, length: end_offset - start_offset)
        return nil if crosses_outer_heredoc?(location, heredocs)

        rparen_loc = def_node.rparen_loc
        return [location, ""] unless rparen_loc

        breaks = line_breaks(location)
        return [location, ""] if breaks.empty?
        return [location, breaks] if keyword

        comma_offset = following_comma_offset(def_node.location, end_offset, rparen_loc.start_offset)
        return [location, breaks] unless comma_offset

        comma_location = def_node.location.copy(start_offset: start_offset, length: comma_offset + 1 - start_offset)
        [comma_location, ",#{line_breaks(comma_location)}"]
      end

      def following_comma_offset(def_location, from_offset, limit_offset)
        tail = def_location.copy(start_offset: from_offset, length: limit_offset - from_offset).slice.b
        match = tail[TRAILING_COMMA]
        match ? from_offset + match.bytesize - 1 : nil
      end

      def line_breaks(location)
        location.slice.b.scan(LINE_BREAK).join.force_encoding(Encoding::UTF_8)
      end

      def collect_heredocs(root, defs: nil)
        spans = [] #: Array[[Integer, Integer]]
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          defs.add(current) if defs && current.is_a?(Prism::DefNode)
          span = heredoc_span(current)
          spans << span if span
          stack.concat(current.compact_child_nodes)
        end
        spans
      end

      def heredoc_span(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          return nil if opening.nil? || !opening.slice.start_with?("<<")

          closing = node.closing_loc
          return nil if closing.nil? # rbymtnts:disable conditional -- unclosed heredoc is unreachable on valid AST

          [closing.start_offset, closing.end_offset]
        end
      end

      def crosses_outer_heredoc?(location, heredocs)
        start_offset = location.start_offset
        end_offset = location.end_offset

        heredocs.any? do |close_start, close_end|
          start_offset < close_end && end_offset > close_start
        end
      end
    end
  end
end
