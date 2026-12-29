# frozen_string_literal: true

module Rbymtnts
  # The tags of an ERB template that hold Ruby, read the way Erubi (the engine of Rails) reads them.
  # `<%#` is a comment, which only `comments` has, and `<%%` is a literal `<%`.
  class ErbTags
    # Unlike in Erubi, `<%%>` at the end is a literal too, which only shows when no other tag follows.
    PATTERN = /<%(={1,2}|-|\#|%|\|)?+(.*?)([-=])?%>/mn
    COMMENT = /<%#.*?%>/mn

    class Tag
      # The kind is what follows `<%`, such as `=`, or nil.
      attr_reader :kind, :start_offset, :code_start, :code_end, :end_offset

      def self.from(match)
        start_offset, end_offset = match.byteoffset(0) #: [Integer, Integer]
        code_start, code_end = match.byteoffset(2) #: [Integer, Integer]
        new(kind: match[1], start_offset: start_offset, code_start: code_start, code_end: code_end, end_offset: end_offset)
      end

      def initialize(kind:, start_offset:, code_start:, code_end:, end_offset:)
        @kind = kind
        @start_offset = start_offset
        @code_start = code_start
        @code_end = code_end
        @end_offset = end_offset
      end

      def output?
        @kind == "=" || @kind == "=="
      end

      def comment?
        @kind == "#"
      end

      def ruby?
        !comment? && @kind != "%"
      end

      def code_range
        @code_start...@code_end
      end

      # Where the `%>` is, without the `-` or `=` before it.
      def closing_range
        (@end_offset - 2)...@end_offset
      end
    end

    # Reads the first tag at or after the offset, of any kind.
    def self.read(bytes, offset)
      match = PATTERN.match(bytes, offset)
      Tag.from(match) if match
    end

    attr_reader :comments

    def initialize(bytes)
      @bytes = bytes
      @tags = [] #: Array[Tag]
      @comments = [] #: Array[Tag]
      offset = 0
      while (tag = self.class.read(bytes, offset))
        @tags << tag if tag.ruby?
        @comments << tag if tag.comment?
        offset = tag.end_offset
      end
    end

    def each(&block)
      @tags.each(&block)
    end

    # The tag whose code the offset is in or right after.
    def holding(offset)
      tag = @tags.bsearch { |candidate| candidate.code_end >= offset }
      tag if tag && tag.code_start <= offset
    end

    # The tags with HTML other than blanks between them and the next one.
    def followed_by_html
      @tags.zip(@tags.drop(1)).filter_map do |tag, following|
        tag unless blank?(tag.end_offset...following&.start_offset)
      end
    end

    # The text of the template, with a `\1` for every byte of the tags without output, and a `\0` for the others.
    def masked
      @bytes.gsub(PATTERN) { |tag| (tag.match?(/\A<%[=%]/n) ? "\0" : "\1") * tag.bytesize }
    end

    # Whether nothing but blanks and ERB comments is in the range.
    def blank?(range)
      !@bytes.byteslice(range).to_s.gsub(COMMENT, "").match?(/\S/n)
    end
  end
end
