# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Replaces code with other code while keeping the line breaks and comments in it, so that the lines
    # after it do not move.
    module LayoutKeeping
      include ArgumentList

      # What may lie between the parts of the code besides code: blanks, line breaks, line
      # continuations, comments and the separators `,` and `;`. Anything else, such as the body of a
      # heredoc or an embedded document (=begin), skips the mutation.
      CLAUSE_GAP = /\A(?:[ \t\f\v\r\n]|\\\r?\n|#[^\n]*|[,;])*\z/n
      # In such a gap, the separators and the backslash of a line continuation go with the code. Comments
      # are matched too, so that they stay whole.
      DROPPED_IN_GAP = /#[^\n]*|\\(?=\r?\n)|[,;]/n

      private

      # Replaces the bytes from the first part to the last with head, followed by the line breaks in the
      # parts and the gaps between them that hold a line break, without their separators.
      def keep_layout(location, parts, head)
        text = head.b
        parts.each_with_index do |part, index|
          if index > 0
            gap = slice(location, parts.fetch(index - 1).end_offset, part.start_offset).b
            return nil unless CLAUSE_GAP.match?(gap)

            text << kept_gap(gap)
          end
          text << line_breaks(part)
        end
        [span(location, parts.fetch(0).start_offset, parts.fetch(-1).end_offset), source_text(location, text)]
      end

      # The bytes are read and written in binary, and given back the source's encoding for display.
      def source_text(location, bytes)
        bytes.force_encoding(location.slice.encoding)
      end

      def kept_gap(gap)
        kept = gap.gsub(DROPPED_IN_GAP) { |match| match.start_with?("#") ? match : "" }
        kept.include?("\n") ? kept : ""
      end

      def line_breaks(location)
        location.slice.b.delete("^\r\n")
      end
    end
  end
end
