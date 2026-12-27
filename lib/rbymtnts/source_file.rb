# frozen_string_literal: true

require "prism"

module Rbymtnts
  # A source file and the Ruby in it. Mutators are given `root`, whose locations are in the text that was
  # parsed; every other offset is in the bytes of the file, and `edit` turns the former into the latter.
  # Line numbers are the same in both.
  class SourceFile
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

    # A comment that may hold a directive. It is standalone when nothing else is on its line.
    class Comment
      attr_reader :text, :line

      def initialize(text:, line:, standalone:)
        @text = text
        @line = line
        @standalone = standalone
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
      kind = file_path&.end_with?(".erb") ? ErbSource : RubySource
      kind.new(source_bytes.b, file_path: file_path)
    end

    attr_reader :bytes

    def initialize(bytes)
      @bytes = bytes
    end

    private

    def parse_ruby(ruby)
      Prism.parse(ruby, version: Generator::PRISM_VERSION)
    end

    def syntax_error(errors, file_path)
      details = errors.first(3).map { |e| "line #{e.location.start_line}: #{e.message}" }.join("; ")
      ExecutionError.new("Failed to parse #{file_path || "source"}: #{details}")
    end

    # Returns nil when the replacement changes nothing.
    def build_edit(start_offset, end_offset, replacement)
      mutated_bytes = Mutation.replace_bytes(@bytes, start_offset, end_offset, replacement)
      return nil if mutated_bytes == @bytes

      Edit.new(start_offset: start_offset, end_offset: end_offset, replacement: replacement, mutated_bytes: mutated_bytes)
    end
  end
end
