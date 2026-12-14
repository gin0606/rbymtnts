# frozen_string_literal: true

module Rbymtnts
  class Mutation
    attr_reader :file_path, :mutator, :start_offset, :end_offset,
      :start_line, :end_line, :original, :replacement,
      :before_lines, :after_lines

    def initialize(
      file_path:,
      mutator:,
      start_offset:,
      end_offset:,
      start_line:,
      end_line:,
      original:,
      replacement:,
      before_lines:,
      after_lines:
    )
      if start_offset < 0 || end_offset < start_offset
        raise ArgumentError, "Invalid byte offsets #{start_offset}..#{end_offset}"
      end

      @file_path = file_path.dup.freeze
      @mutator = mutator.dup.freeze
      @start_offset = start_offset
      @end_offset = end_offset
      @start_line = start_line
      @end_line = end_line
      @original = original.dup.freeze
      @replacement = replacement.dup.freeze
      @before_lines = before_lines.map { |line| line.dup.freeze }.freeze
      @after_lines = after_lines.map { |line| line.dup.freeze }.freeze
    end

    def self.replace_bytes(source_bytes, start_offset, end_offset, replacement)
      binary = source_bytes.b
      if start_offset < 0 || end_offset < start_offset || end_offset > binary.bytesize
        raise ArgumentError, "Invalid byte offsets #{start_offset}..#{end_offset} for source of #{binary.bytesize} bytes"
      end

      prefix = binary.byteslice(0, start_offset) || "".b
      suffix = binary.byteslice(end_offset, binary.bytesize - end_offset) || "".b
      prefix + replacement.b + suffix
    end

    def apply(source_bytes)
      self.class.replace_bytes(source_bytes, @start_offset, @end_offset, @replacement)
    end

    def location_label
      if @start_line == @end_line
        "#{@file_path}:#{@start_line}"
      else
        "#{@file_path}:#{@start_line}-#{@end_line}"
      end
    end

    def ==(other)
      other.is_a?(Mutation) &&
        @file_path == other.file_path &&
        @mutator == other.mutator &&
        @start_offset == other.start_offset &&
        @end_offset == other.end_offset &&
        @replacement == other.replacement
    end
    alias_method :eql?, :==

    def hash
      [@file_path, @mutator, @start_offset, @end_offset, @replacement].hash
    end
  end
end
