# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Reads the elements of a bracketed array literal (`[...]`, `%w[...]`, `%W[...]`, `%i[...]`,
    # `%I[...]`) or an explicit hash literal (`{...}`), and removes one element or all of them while
    # keeping the delimiters, so the result stays an array or a hash. Arrays without brackets
    # (`a = 1, 2`), keyword arguments and implicit hashes (`foo(k: 1)`, `[k: 1]`) and array and hash
    # patterns (`in [a, b]`, `in {k:}`) are other nodes and are not read.
    module CollectionLiteral
      include ArgumentList

      private

      def collection_parts(node)
        record_pattern_literals(node) if node.is_a?(Prism::ProgramNode)
        case node
        when Prism::ArrayNode, Prism::HashNode
          return nil if @pattern_literals&.include?(node)

          opening = node.opening_loc
          closing = node.closing_loc
          [node.elements, opening, closing] if opening && closing # rbymtnts:disable logical -- the delimiters are both present or both absent
        end
      end

      # Removes each element of a literal of the kind with two or more elements, one at a time,
      # together with its separator. A single element is left to collection_empty.
      def element_removals(node, kind)
        parts = collection_parts(node)
        return [] if parts.nil? || !node.is_a?(kind)

        elements, opening, closing = parts
        return [] if elements.size < 2

        location = node.location
        words = opening.slice.start_with?("%")
        shared = implicit_reads_shared(elements.map { |element| implicit_parameter_reads(element) })
        elements.each_index.filter_map do |index|
          next unless removable?(elements.fetch(index)) && shared.fetch(index)

          if words
            word_removal(location, elements, index)
          else
            comma_removal(location, elements, index, closing)
          end
        end
      end

      # Removes the elements and their separators but keeps the delimiters (`[1, 2]` -> `[]`, `%w[a b]`
      # -> `%w[]`, `{a: 1}` -> `{}`), so the empty literal reads the same way in its place. The line
      # breaks between and within the elements and the comments between them stay, so the lines after
      # the literal do not move.
      def emptying(node)
        parts = collection_parts(node)
        return [] if parts.nil?

        elements, opening, closing = parts
        return [] if elements.empty? || !removable?(node) || !implicit_parameter_reads(node).empty?

        location = node.location
        ends = [opening.end_offset] + elements.map { |element| element.location.end_offset }
        starts = elements.map { |element| element.location.start_offset } + [closing.start_offset]
        breaks = elements.map { |element| element.slice.b.delete("^\r\n") } + [""]
        kept = ends.each_with_index.map do |from, index|
          gap = gap_without_comma(location, from, starts.fetch(index))
          (gap.include?("\n") ? gap : "") + breaks.fetch(index)
        end
        [[location, opening.slice + kept.join + closing.slice]]
      end

      # The text from from to to without the comma there, if any, that follows the element before it.
      # Unlike separator_comma, text such as `<<x` is not taken for a heredoc, since the literal holds none.
      def gap_without_comma(location, from, to)
        gap = slice(location, from, to)
        separator = gap.b[SEPARATOR_GAP].to_s.bytesize
        return gap unless gap.getbyte(separator) == 0x2C

        gap.byteslice(0, separator).to_s + gap.byteslice(separator + 1, gap.bytesize).to_s
      end

      # Arrays written in a pattern (`in %w[a b]`, `v => %i[x y]`, `in [*, %w[a], *]`, `in %w[a]..`) are
      # value patterns, which are left alone like the rest of the pattern. Code that a pattern evaluates as a value (a
      # pinned expression `^(...)`, a guard condition, a lambda body or an interpolation) is mutated.
      # The Generator visits the program node of a file before the others, so the literals of its
      # patterns are recorded then.
      def record_pattern_literals(program)
        literals = Set.new.compare_by_identity #: Set[Prism::Node]
        stack = pattern_children(program, false)
        while (entry = stack.pop)
          current, in_pattern = entry
          literals.add(current) if in_pattern && (current.is_a?(Prism::ArrayNode) || current.is_a?(Prism::HashNode))
          stack.concat(pattern_children(current, in_pattern))
        end
        @pattern_literals = literals
      end

      # The children of node, each with whether it is part of a pattern.
      def pattern_children(node, in_pattern)
        node.compact_child_nodes.map { |child| [child, pattern_child?(node, child, in_pattern)] }
      end

      # A pattern goes on only through the nodes that combine patterns; any other node in it is a value.
      def pattern_child?(node, child, in_pattern)
        case node
        when Prism::InNode, Prism::MatchPredicateNode, Prism::MatchRequiredNode
          child.equal?(node.pattern)
        when Prism::IfNode, Prism::UnlessNode
          # In a pattern, the condition of a guard (`in a if b`) is not part of the pattern.
          in_pattern && child.equal?(node.statements)
        when Prism::StatementsNode, Prism::ParenthesesNode, Prism::ArrayPatternNode, Prism::FindPatternNode,
             Prism::HashPatternNode, Prism::AssocNode, Prism::AlternationPatternNode, Prism::CapturePatternNode,
             Prism::RangeNode
          in_pattern
        else
          false
        end
      end

      # Whether the bytes can go without taking a heredoc body with them or leaving later reads of a
      # local variable they define to become method calls.
      def removable?(node)
        heredoc_free?(node) && !declares_local?(node)
      end

      def comma_removal(location, elements, index, closing)
        # Without a method name before them, the elements are never wrapped in parentheses, whatever the closing is.
        # rbymtnts:disable-next-line array_element_removal
        list = [elements, nil, closing] #: ArgumentList::list
        item = elements.fetch(index).location
        following = elements[index + 1]
        if following
          removal_with_following_comma(location, list, item, following.location.start_offset)
        else
          last_removal_in_parentheses(location, list, elements.fetch(index - 1).location, item, closing)
        end
      end

      # Word arrays separate their elements with whitespace only. An element goes with the whitespace
      # before the next element or after the previous one on its line; on a line of its own only the
      # element goes, so that the removal changes only that line.
      def word_removal(location, elements, index)
        item = elements.fetch(index).location
        following = elements[index + 1]
        if following && !slice(location, item.end_offset, following.location.start_offset).include?("\n")
          return [span(location, item.start_offset, following.location.start_offset), ""]
        end

        previous = elements.fetch(index - 1).location if index > 0
        if previous && !slice(location, previous.end_offset, item.start_offset).include?("\n")
          return [span(location, previous.end_offset, item.end_offset), ""]
        end

        [item, ""]
      end
    end
  end
end
