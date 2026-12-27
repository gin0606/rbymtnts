# frozen_string_literal: true

require "prism"

module Rbymtnts
  class RubySource < SourceFile
    UTF8_BOM = "\xEF\xBB\xBF".b

    def initialize(bytes, file_path:)
      super(bytes)
      @parse_result = parse_ruby(bytes)
      raise syntax_error(@parse_result.errors, file_path) unless @parse_result.success?
    end

    def root
      @parse_result.value
    end

    def encoding
      @parse_result.source.encoding
    end

    def erb_template
      nil
    end

    def method_scope(name)
      name
    end

    def edit(_mutator_name, location, replacement)
      build_edit(location.start_offset, location.end_offset, replacement)
    end

    def syntax_valid?(edit)
      Prism.parse_success?(edit.mutated_bytes, version: Generator::PRISM_VERSION)
    end

    # In source order, without embedded documents (=begin).
    def comments
      inline_comments.map do |comment|
        location = comment.location
        Comment.new(text: comment.slice, line: location.start_line, standalone: standalone?(location))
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
      heredocs = [] #: Array[SourceFile::Heredoc]
      stack = [root] #: Array[Prism::Node]
      while (node = stack.pop)
        heredoc = heredoc_for(node)
        heredocs << heredoc if heredoc

        stack.concat(node.compact_child_nodes)
      end
      heredocs.reverse
    end

    private

    def inline_comments
      @parse_result.comments.grep(Prism::InlineComment).sort_by { |comment| comment.location.start_offset }
    end

    def standalone?(location)
      line_start_offset = location.start_offset - location.start_column
      prefix = bytes.byteslice(line_start_offset, location.start_column) || "".b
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

      start_offset = first.start_offset - first.start_column
      end_offset = closing.start_offset
      return nil if end_offset <= start_offset

      Heredoc.new(start_offset: start_offset, end_offset: end_offset, opener_line: opening.start_line)
    end
  end
end
