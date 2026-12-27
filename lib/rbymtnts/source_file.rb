# frozen_string_literal: true

require "prism"

module Rbymtnts
  # A source file and the Ruby in it. Mutators are given `root`, whose locations are in the text that was
  # parsed; every other offset is in the bytes of the file, and `edit` turns the former into the latter.
  # Line numbers are the same in both.
  class SourceFile
    ERB_EXTENSION = ".erb"
    # Directories are searched for files with these extensions.
    EXTENSIONS = [".rb", ERB_EXTENSION].freeze
    GLOB = "**/*{#{EXTENSIONS.join(",")}}".freeze
    UTF8_BOM = "\xEF\xBB\xBF".b

    # Has the comments as well, since a misplaced one can be what breaks the syntax.
    class ParseError < ExecutionError
      attr_reader :comments

      def initialize(message, comments:)
        super(message)
        @comments = comments
      end
    end

    # A replacement in the file and the bytes of the file after it.
    class Edit
      attr_reader :start_offset, :end_offset, :replacement, :mutated_bytes

      def initialize(start_offset:, end_offset:, replacement:, mutated_bytes:)
        @start_offset = start_offset
        @end_offset = end_offset
        @replacement = replacement
        @mutated_bytes = mutated_bytes
      end
    end

    # A comment that may hold a directive. It is standalone when nothing else is on its line. The placement
    # error is why a directive cannot be in it, or nil.
    class Comment
      attr_reader :text, :line, :placement_error

      def initialize(text:, line:, standalone:, placement_error:)
        @text = text
        @line = line
        @standalone = standalone
        @placement_error = placement_error
      end

      def standalone?
        @standalone
      end
    end

    # The lines of a heredoc's body.
    class Heredoc
      attr_reader :opener_line

      def initialize(start_offset:, end_offset:, opener_line:)
        @start_offset = start_offset
        @end_offset = end_offset
        @opener_line = opener_line
      end

      def contains?(start_offset, end_offset)
        @start_offset <= start_offset && end_offset <= @end_offset
      end
    end

    def self.parse(source_bytes, file_path:)
      kind = file_path&.end_with?(ERB_EXTENSION) ? ErbSource : RubySource
      kind.new(source_bytes.b, file_path: file_path)
    end

    attr_reader :bytes

    def initialize(bytes)
      @bytes = bytes
    end

    def root
      @parse_result.value
    end

    # In source order, without embedded documents (=begin).
    def comments
      inline_comments.map do |comment|
        location = comment.location
        Comment.new(
          text: comment.slice,
          line: location.start_line,
          standalone: standalone?(location),
          placement_error: placement_error(comment)
        )
      end
    end

    # The lines that are blank or hold nothing but a comment.
    def non_code_lines
      lines = blank_lines
      comments.each { |comment| lines.add(comment.line) if comment.standalone? }
      @parse_result.comments.grep(Prism::EmbDocComment) do |comment|
        location = comment.location
        end_line = (location.end_column == 0) ? location.end_line - 1 : location.end_line # rbymtnts:disable conditional -- =end inside a def body always ends with a newline
        lines.merge(location.start_line..end_line)
      end
      lines
    end

    # Inner heredocs come before the ones around them.
    def heredocs
      heredocs = [] #: Array[Heredoc]
      stack = [root] #: Array[Prism::Node]
      while (node = stack.pop)
        heredoc = heredoc_for(node)
        heredocs << heredoc if heredoc

        stack.concat(node.compact_child_nodes)
      end
      heredocs.reverse
    end

    private

    # Where a location in the text that was parsed starts in the file.
    def offset_in_file(location)
      location.start_offset
    end

    def placement_error(_comment)
      nil
    end

    def inline_comments
      @parse_result.comments.grep(Prism::InlineComment).sort_by { |comment| comment.location.start_offset }
    end

    def standalone?(location)
      start_offset = offset_in_file(location)
      # The text that was parsed can have more on the first line.
      line_start_offset = [start_offset - location.start_column, 0].max
      prefix = bytes.byteslice(line_start_offset...start_offset) || "".b
      prefix = prefix.delete_prefix(UTF8_BOM) if location.start_line == 1

      prefix.match?(/\A[ \t\f\v]*\z/)
    end

    def blank_lines
      lines = Set.new #: Set[Integer]
      bytes.each_line.with_index(1) do |raw_line, line_no|
        lines.add(line_no) if raw_line.match?(/\A[ \t\f\v\r\n]*\z/)
      end
      lines
    end

    def heredoc_for(node)
      first = case node
      when Prism::StringNode, Prism::XStringNode
        node.content_loc
      when Prism::InterpolatedStringNode, Prism::InterpolatedXStringNode
        node.parts.first&.location
      else
        return nil
      end

      opening = node.opening_loc
      return nil if opening.nil? || !opening.slice.start_with?("<<")

      closing = node.closing_loc
      return nil unless first && closing

      start_offset = offset_in_file(first) - first.start_column
      end_offset = offset_in_file(closing)
      return nil if end_offset <= start_offset

      Heredoc.new(start_offset: start_offset, end_offset: end_offset, opener_line: opening.start_line)
    end

    def parse_ruby(ruby)
      Prism.parse(ruby, version: Generator::PRISM_VERSION)
    end

    def parse_error(errors, file_path)
      details = errors.first(3).map { |e| "line #{e.location.start_line}: #{e.message}" }.join("; ")
      ParseError.new("Failed to parse #{file_path || "source"}: #{details}", comments: comments)
    end

    # Returns nil when the replacement changes nothing.
    def build_edit(start_offset, end_offset, replacement)
      mutated_bytes = Mutation.replace_bytes(@bytes, start_offset, end_offset, replacement)
      return nil if mutated_bytes == @bytes

      Edit.new(start_offset: start_offset, end_offset: end_offset, replacement: replacement, mutated_bytes: mutated_bytes)
    end
  end
end
