# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class VisibilityRemoval
      include ClassDeclaration

      NAME = "visibility_removal"
      MODIFIER_NAMES = %i[private protected public].freeze
      TARGET_NAMES = (MODIFIER_NAMES + %i[private_class_method public_class_method]).freeze
      # Only blanks and line continuations can precede the comma between two arguments.
      SEPARATOR = /\A(?:[ \t]|\\\r?\n)*,[ \t]*/n

      def name
        NAME
      end

      def mutate(node)
        mutations = [] #: Array[[Prism::Location, String]]
        visibility_calls(node).each do |call|
          mutations.concat(mutate_call(call))
        end
        mutations
      end

      private

      def visibility_calls(node)
        body = case node
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          node.body
        end

        calls = [] #: Array[Prism::CallNode]
        extract_body_statements(body).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode)
          next unless stmt.receiver.nil? && stmt.block.nil?
          next unless TARGET_NAMES.include?(stmt.name)

          calls << stmt
        end
        calls
      end

      def mutate_call(call)
        arguments = call.arguments&.arguments || []
        if arguments.empty?
          # Argument-less private_class_method/public_class_method changes nothing.
          return MODIFIER_NAMES.include?(call.name) ? [[call.location, ""]] : []
        end

        sole = arguments.first if arguments.size == 1 # rbymtnts:disable method_call -- size == 1 makes first and last identical
        case (target = unwrap_parentheses(sole))
        when Prism::DefNode
          [modifier_removal(call, sole || target)]
        when Prism::ArrayNode
          array_name_removals(call, target)
        else
          name_removals(call, arguments, call.closing_loc)
        end
      end

      def array_name_removals(call, array)
        return [] if array.opening_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (array arguments always have an opening)

        name_removals(call, array.elements, array.closing_loc)
      end

      def modifier_removal(call, argument)
        location = call.location
        opening = call.opening_loc
        closing = call.closing_loc
        if opening && closing # rbymtnts:disable logical -- opening_loc and closing_loc are paired in valid syntax
          # Keep everything between the parentheses (comments, heredoc bodies) except a trailing comma.
          argument_end = argument.location.end_offset
          tail = slice(location, argument_end, closing.start_offset)
          tail = tail.sub(",", "") if SEPARATOR.match?(tail.b)
          [location, slice(location, opening.end_offset, argument_end) + tail]
        else
          [span(location, location.start_offset, argument.location.start_offset), ""]
        end
      end

      # Each removal changes only the lines of the removed name, so that line-based comment
      # directives and diff filtering select exactly that name.
      def name_removals(call, items, closing)
        return [] if items.empty? || !items.all? { |item| static_name?(item) }
        return [[call.location, ""]] if items.size == 1

        location = call.location
        trailing_comma = trailing_comma_end(location, items.fetch(-1), closing)
        items.each_with_index.map do |item, index|
          following_item = items[index + 1]
          neighbour = following_item || items.fetch(index - 1)
          following = following_item&.location&.start_offset || trailing_comma
          removed, replacement = if following
            # Without delimiters the first name has no comma before it to continue the call.
            removal_with_following_separator(location, item, neighbour, following, continues: !closing.nil? || index > 0)
          else
            removal_with_preceding_separator(location, neighbour, item, closing)
          end
          # A first name written right after the method name (`private:a`) must not leave its replacement
          # glued to it, where `private?b` or `private%s(b)` would read as a different expression.
          replacement = " #{replacement}" if item.location.start_offset == call.message_loc&.end_offset # rbymtnts:disable safe_navigation -- Steep type narrowing (visibility calls always have a method name)
          [removed, replacement]
        end
      end

      # When the separator cannot be removed on the name's own line, the name is replaced by a neighbouring
      # name instead: repeating a name already in the list has the same effect as removing it.
      def removal_with_following_separator(location, item, neighbour, following, continues:)
        start_offset = item.location.start_offset
        gap = slice(location, item.location.end_offset, following).b
        return [span(location, start_offset, following), ""] unless gap.include?("\n")

        # The next name is on a later line: keep the line break and any comments after the separator.
        separator = gap[SEPARATOR].to_s
        return [item.location, neighbour.location.slice] if !continues || separator.include?("\n")

        [span(location, start_offset, item.location.end_offset + separator.bytesize), ""]
      end

      def removal_with_preceding_separator(location, previous, item, closing)
        gap = slice(location, previous.location.end_offset, item.location.start_offset)
        return [span(location, previous.location.end_offset, item.location.end_offset), ""] unless gap.include?("\n")

        # Inside delimiters the previous separator can stay, as a trailing comma or whitespace.
        [item.location, closing ? "" : previous.location.slice]
      end

      # Returns where the closing delimiter starts when the last name is followed by a trailing comma.
      def trailing_comma_end(location, last_item, closing)
        return nil if closing.nil?

        closing.start_offset if SEPARATOR.match?(slice(location, last_item.location.end_offset, closing.start_offset).b)
      end

      def slice(location, start_offset, end_offset)
        span(location, start_offset, end_offset).slice
      end

      def span(location, start_offset, end_offset)
        location.copy(start_offset: start_offset, length: end_offset - start_offset)
      end

      def unwrap_parentheses(node)
        while node.is_a?(Prism::ParenthesesNode)
          body = node.body
          return node unless body.is_a?(Prism::StatementsNode) && body.body.size == 1

          node = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        end
        node
      end

      def static_name?(node)
        case (target = unwrap_parentheses(node))
        when Prism::SymbolNode
          true
        when Prism::StringNode
          !heredoc_node?(target)
        else
          false
        end
      end
    end
  end
end
