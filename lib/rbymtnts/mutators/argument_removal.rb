# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class ArgumentRemoval
      include ArgumentList

      NAME = "argument_removal"
      LINE_END = /\A[ \t]*(?:#.*)?\r?\n?\z/n
      # A shorthand keyword (`k:`), an anonymous splat (`*`, `**`) or an endless range (`1..`, `k: 1...`).
      OPEN_END = /(?:\.\.|[*:])\z/n
      WORD_CHARACTER = /[\w\x80-\xFF]/n

      def name
        NAME
      end

      def mutate(node)
        list = argument_list(node)
        return [] unless list

        items = list.fetch(0)
        reads = items.map { |item| implicit_parameter_reads(item) }
        mutations = [] #: Array[[Prism::Location, String]]
        items.each_index do |index|
          # The enclosing block's parameters would change if no other argument read the implicit
          # parameters (`_1`..`_9`, `it`) that this one reads.
          others = reads.reject.with_index { |_, other| other == index }.flatten
          next unless removable?(items.fetch(index)) && (reads.fetch(index) - others).empty?

          mutation = removal(node, list, index)
          mutations << mutation if mutation
        end
        mutations
      end

      private

      def removable?(item)
        case item
        when Prism::SplatNode, Prism::AssocSplatNode, Prism::BlockArgumentNode, Prism::ForwardingArgumentsNode
          false
        else
          heredoc_free?(item) && !declares_local?(item)
        end
      end

      def removal(node, list, index)
        location = node.location
        items, _name_end, closing = list
        item = items.fetch(index).location
        following = items[index + 1]
        previous = items.fetch(index - 1) if index > 0
        if following
          removal_with_following_comma(location, list, item, following.location.start_offset)
        elsif closing && !(previous && node.is_a?(Prism::YieldNode))
          last_removal_in_parentheses(location, list, previous&.location, item, closing)
        elsif previous
          # `yield` takes no trailing comma, so the comma before its last argument goes as well.
          removal_with_preceding_comma(location, list, previous.location, item, wrap: open_ended?(previous))
        else
          # `foo a` and `super a` become `foo()` and `super()`, not a local variable read or a `super`
          # that passes the method's own arguments.
          rewrite(location, list, item.start_offset, item.end_offset, "")
        end
      end

      # Removes the argument with the comma after it, keeping a line break and comments that follow.
      def removal_with_following_comma(location, list, item, following)
        comma = separator_comma(location, item.end_offset, following)
        return nil unless comma

        end_offset = comma + 1 + slice(location, comma + 1, following).b[SPACES].to_s.bytesize
        rewrite(location, list, item.start_offset, end_offset, "")
      end

      # On the line of the previous argument, the comma before the argument goes with it (`foo(a, b)` ->
      # `foo(a)`). Otherwise only the argument and a trailing comma after it go (`foo(a)` -> `foo()`),
      # and the comma before it stays as a trailing comma, so that only the argument's line changes.
      def last_removal_in_parentheses(location, list, previous, item, closing)
        if previous && !slice(location, previous.end_offset, item.start_offset).include?("\n")
          return rewrite(location, list, previous.end_offset, item.end_offset, "")
        end

        comma = separator_comma(location, item.end_offset, closing.start_offset)
        return nil if comma.nil?

        rewrite(location, list, item.start_offset, (comma < closing.start_offset) ? comma + 1 : item.end_offset, "")
      end

      # An argument that ends without its operand or value, left last without parentheses, would take
      # the next line as it.
      def open_ended?(previous)
        OPEN_END.match?(previous.slice.b)
      end

      # Without parentheses the comma before the last argument must go, since it would continue the
      # call onto the next line. A line break and comments after it stay, unless the argument's line
      # goes on after it (`raise E,\n  "m" if c`), which then joins the previous argument's line.
      def removal_with_preceding_comma(location, list, previous, item, wrap:)
        comma = separator_comma(location, previous.end_offset, item.start_offset)
        return nil unless comma

        gap = slice(location, previous.end_offset, item.start_offset)
        line_ends = line_ends_after?(location, item.end_offset)
        if gap.include?("\n") && heredoc_opened_before?(location, comma)
          # Joining the lines would cut out the heredoc body between them. Kept apart, code after the
          # argument would start a statement of its own (a `rescue` modifier would rescue the enclosing
          # body), unless it is the closing parenthesis.
          return nil unless line_ends || list.fetch(2)

          keep = true
        else
          keep = gap.include?("\n") && line_ends
        end
        text = keep ? slice(location, previous.end_offset, comma) + slice(location, comma + 1, item.start_offset) : ""
        # Code right after the argument (`"m"if c`) would otherwise join the previous argument's name.
        text = " " if text.empty? && !wrap && WORD_CHARACTER.match?(slice(location, item.end_offset, item.end_offset + 1).b)
        rewrite(location, list, previous.end_offset, item.end_offset, text, wrap: wrap)
      end

      # Whether only blanks and a comment follow offset on its line.
      def line_ends_after?(location, offset)
        rest = span(location, offset, offset)
        LINE_END.match?(rest.slice_lines.b.byteslice(rest.start_column..).to_s)
      end
    end
  end
end
