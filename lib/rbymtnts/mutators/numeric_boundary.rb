# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class NumericBoundary
      NAME = "numeric_boundary"
      PRECEDING_WORD_BYTE = /\A[A-Za-z0-9_]\z/n
      SIGN_BYTE = /\A[+-]\z/n
      HORIZONTAL_SPACE_BYTE = /\A[ \t\f\v]\z/n

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::IntegerNode)

        location = node.location
        value = node.value
        leading_space = needs_leading_space?(location)
        wrap_negative = followed_by_power?(location)
        wrap_non_negative = adjacent_unary_postfix?(location)

        [value - 1, value + 1].map do |target|
          replacement = format_replacement(
            target,
            leading_space: leading_space,
            wrap_negative: wrap_negative,
            wrap_non_negative: wrap_non_negative
          )
          [location, replacement]
        end
      end

      private

      def format_replacement(target, leading_space:, wrap_negative:, wrap_non_negative:)
        text = target.to_s
        if (target < 0 && wrap_negative) || (target >= 0 && wrap_non_negative)
          text = "(#{text})"
        end
        leading_space ? " #{text}" : text
      end

      def needs_leading_space?(location)
        return false if location.start_offset == 0

        PRECEDING_WORD_BYTE.match?(byte_at(location, location.start_offset - 1))
      end

      def followed_by_power?(location)
        offset = skip_inline_whitespace(location, location.end_offset)
        byte_at(location, offset) == "*" && byte_at(location, offset + 1) == "*"
      end

      def adjacent_unary_postfix?(location)
        return false if location.start_offset == 0
        return false unless SIGN_BYTE.match?(byte_at(location, location.start_offset - 1))
        return false unless SIGN_BYTE.match?(byte_at(location, location.start_offset))

        followed_by_postfix?(location)
      end

      def followed_by_postfix?(location)
        inline_offset = skip_inline_whitespace(location, location.end_offset)
        inline_byte = byte_at(location, inline_offset)
        return true if inline_byte == "["
        return true if inline_byte == ":" && byte_at(location, inline_offset + 1) == ":"

        multiline_offset = skip_whitespace_and_comments(location, inline_offset)
        multiline_byte = byte_at(location, multiline_offset)
        if multiline_byte == "."
          byte_at(location, multiline_offset + 1) != "."
        elsif multiline_byte == "&"
          byte_at(location, multiline_offset + 1) == "."
        else
          false
        end
      end

      def skip_inline_whitespace(location, offset)
        loop do
          byte = byte_at(location, offset)
          if HORIZONTAL_SPACE_BYTE.match?(byte)
            offset += 1
            next
          end
          return offset unless byte == "\\"

          next_byte = byte_at(location, offset + 1)
          if next_byte == "\n"
            offset += 2
          elsif next_byte == "\r" && byte_at(location, offset + 2) == "\n"
            offset += 3
          else
            return offset
          end
        end
      end

      def skip_whitespace_and_comments(location, offset)
        loop do
          offset = skip_inline_whitespace(location, offset)
          byte = byte_at(location, offset)
          if byte == "\n" || byte == "\r"
            offset += 1
          elsif byte == "#"
            loop do
              offset += 1
              comment_byte = byte_at(location, offset)
              break if comment_byte.empty? || comment_byte == "\n"
            end
          else
            return offset
          end
        end
      end

      def byte_at(location, offset)
        location.copy(start_offset: offset, length: 1).slice.b
      end
    end
  end
end
