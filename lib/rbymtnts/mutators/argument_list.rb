# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Reads the comma-separated arguments of a method call, explicit `super` or `yield`, and
    # rewrites part of them while keeping the rest of the call. The removal and separator helpers
    # also serve the elements of array and hash literals, which are always delimited.
    module ArgumentList
      include HeredocGuard

      # Operator names (including index access `[]`) start with a symbol character, and only setters
      # (`a.b = c`) end with `=` otherwise. Bytes are compared so that multibyte names in any
      # source encoding start with a byte of 0x80 or above.
      NAME_START = /\A[A-Za-z_\x80-\xFF]/n
      NUMBERED_PARAMETER = /\A_[1-9]\z/
      # Blanks, line breaks, line continuations and comments around the comma between two arguments.
      SEPARATOR_GAP = /\A(?:\\\r?\n|[ \t\f\v\r\n]|#[^\n]*)*/n
      SPACES = /\A[ \t]*/n
      # `<<` followed by what may start a heredoc identifier (`<<~EOS`, `<<-"EOS"`, `<<EOS`, `<<~1`), unlike
      # a shift (`list << x`). A shift without a space (`x <<1`) and text in strings and comments may
      # also match, which only skips mutations.
      HEREDOC_OPENER = /<<[~-]?["'`\w\x80-\xFF]/n
      LINE_END = /\A[ \t]*(?:#.*)?\r?\n?\z/n
      # A shorthand keyword (`k:`), an anonymous splat (`*`, `**`) or an endless range (`1..`, `k: 1...`).
      OPEN_END = /(?:\.\.|[*:])\z/n
      WORD_CHARACTER = /[\w\x80-\xFF]/n

      private

      # Returns the arguments in source order (keyword arguments one by one, then a `&` block
      # argument), where the method name or keyword ends, and the closing parenthesis.
      def argument_list(node)
        case node
        when Prism::CallNode
          name = node.name.to_s.b
          return nil if !NAME_START.match?(name) || name.end_with?("=")

          call_argument_list(node)
        when Prism::SuperNode
          block = node.block
          list_items(node.arguments, block.is_a?(Prism::BlockArgumentNode) ? block : nil, node.keyword_loc, node.rparen_loc)
        when Prism::YieldNode
          list_items(node.arguments, nil, node.keyword_loc, node.rparen_loc)
        end
      end

      def call_argument_list(node)
        block = node.block
        list_items(node.arguments, block.is_a?(Prism::BlockArgumentNode) ? block : nil, node.message_loc, node.closing_loc)
      end

      def list_items(arguments, block_argument, name_loc, closing)
        items = (arguments&.arguments || []).flat_map do |argument|
          argument.is_a?(Prism::KeywordHashNode) ? argument.elements : [argument]
        end
        items << block_argument if block_argument
        [items, name_loc&.end_offset, closing]
      end

      # Replaces the bytes from start_offset to end_offset with text. In a call without parentheses,
      # a change at the first argument (or with wrap) wraps all arguments in parentheses: the argument
      # that comes first could otherwise read differently after the name (`foo *a` multiplies and
      # `foo [a]` indexes when `foo` is a local variable), a removed first argument has no comma
      # before it to continue a multi-line list, and a bare name or `super` left without arguments
      # would read a local variable or forward the method's own arguments.
      def rewrite(location, list, start_offset, end_offset, text, wrap: false)
        items, name_end, closing = list
        first_start = items.fetch(0).location.start_offset
        if closing.nil? && name_end && (wrap || start_offset == first_start)
          last_end = items.fetch(-1).location.end_offset
          inside = slice(location, first_start, start_offset) + text + slice(location, end_offset, last_end)
          return [span(location, name_end, last_end), "(#{inside})"]
        end

        [span(location, start_offset, end_offset), text]
      end

      # Removes the item with the comma after it, keeping a line break and comments that follow.
      def removal_with_following_comma(location, list, item, following)
        comma = separator_comma(location, item.end_offset, following)
        return nil unless comma

        end_offset = comma + 1 + slice(location, comma + 1, following).b[SPACES].to_s.bytesize
        rewrite(location, list, item.start_offset, end_offset, "")
      end

      # Removes the last item of a delimited list. On the line of the previous item, the comma before the
      # item goes with it (`foo(a, b)` -> `foo(a)`). Otherwise only the item and a trailing comma after it
      # go (`foo(a)` -> `foo()`), and the comma before it stays as a trailing comma, so that only the
      # item's line changes.
      def last_removal_in_parentheses(location, list, previous, item, closing)
        if previous && !slice(location, previous.end_offset, item.start_offset).include?("\n")
          return rewrite(location, list, previous.end_offset, item.end_offset, "")
        end

        comma = separator_comma(location, item.end_offset, closing.start_offset)
        return nil if comma.nil?

        rewrite(location, list, item.start_offset, (comma < closing.start_offset) ? comma + 1 : item.end_offset, "")
      end

      def remove_argument(node, list, index)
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

      # Returns the offset of the comma that is the first thing besides blanks and comments between
      # from and to, to when there is nothing else, or nil when something else comes first. A heredoc
      # opened on from's line before from has its body below that line, whose text may look like a
      # separator (`, x`), so nil is also returned when the gap crosses a line break after one.
      def separator_comma(location, from, to)
        gap = slice(location, from, to).b
        separator = gap[SEPARATOR_GAP].to_s
        return nil if separator.include?("\n") && heredoc_opened_before?(location, from)
        return to if separator.bytesize == gap.bytesize

        # Valid Ruby has only a comma or an embedded document (=begin) here, and taking the latter
        # for the comma leaves its =end unmatched, which the Generator's syntax check drops.
        (gap.getbyte(separator.bytesize) == 0x2C) ? from + separator.bytesize : nil # rbymtnts:disable conditional -- see above
      end

      # Whether the argument's bytes can be removed or moved without taking a heredoc body with them:
      # the argument holds no heredoc (whose body lies below the line that opens it), and a multi-line
      # argument does not start on a line where a heredoc may be opened before it (whose body would
      # lie inside the argument).
      def heredoc_free?(argument)
        return false if contains_heredoc?(argument)

        location = argument.location
        return true if location.start_line == location.end_line

        !heredoc_opened_before?(location, location.start_offset)
      end

      # Whether a heredoc may be opened on the line of offset before it.
      def heredoc_opened_before?(location, offset)
        line_start = offset - span(location, offset, offset).start_column
        HEREDOC_OPENER.match?(slice(location, line_start, offset).b)
      end

      # Whether the argument could define a local variable of the call's scope, which later code
      # would read as a method call once the argument is gone or moved after it.
      def declares_local?(argument)
        scope_nodes(argument).any? do |node|
          case node
          when Prism::LocalVariableWriteNode, Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode,
               Prism::LocalVariableOrWriteNode, Prism::LocalVariableTargetNode
            # A local of an enclosing scope (depth 1 or more inside a block) was defined before the call.
            node.depth == 0
          else
            false
          end
        end
      end

      # The implicit parameters (`_1`..`_9`, `it`) of the enclosing block that the argument reads.
      def implicit_parameter_reads(argument)
        scope_nodes(argument).filter_map do |node|
          case node
          when Prism::ItLocalVariableReadNode
            :it
          when Prism::LocalVariableReadNode
            node.name if NUMBERED_PARAMETER.match?(node.name.to_s)
          end
        end
      end

      # For each item, given the implicit_parameter_reads of each, whether another item also reads every
      # implicit parameter it reads. Otherwise removing the item would change the enclosing block's
      # parameters. Counting the readers once keeps this linear in the number of items.
      def implicit_reads_shared(reads)
        readers = reads.flat_map(&:uniq).tally
        reads.map { |own| own.all? { |read| readers.fetch(read) > 1 } }
      end

      # The nodes of root evaluated in the call's scope. Blocks and lambdas are skipped: `it`, `_1` and
      # the locals they define are their own, and an assignment in them reaches the call's scope only
      # for a local defined before. The bodies of methods, classes and modules are scopes of their own
      # too, but their receivers, names and superclasses are evaluated in the call's scope.
      def scope_nodes(root)
        nodes = [] #: Array[Prism::Node]
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          case current
          when Prism::BlockNode, Prism::LambdaNode
            next
          when Prism::DefNode
            stack.concat([current.receiver].compact)
            next
          when Prism::ClassNode
            stack.concat([current.constant_path, current.superclass].compact)
            next
          when Prism::ModuleNode
            stack << current.constant_path
            next
          when Prism::SingletonClassNode
            stack << current.expression
            next
          end

          nodes << current
          stack.concat(current.compact_child_nodes)
        end
        nodes
      end

      def slice(location, start_offset, end_offset)
        span(location, start_offset, end_offset).slice
      end

      def span(location, start_offset, end_offset)
        location.copy(start_offset: start_offset, length: end_offset - start_offset)
      end
    end
  end
end
