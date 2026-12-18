# frozen_string_literal: true

require "digest"

module Rbymtnts
  class Mutation
    attr_reader :file_path, :mutator, :start_offset, :end_offset,
      :start_line, :end_line, :original, :replacement, :replacement_bytes,
      :before_lines, :after_lines, :method_scope, :def_line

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
      after_lines:,
      method_scope: nil,
      replacement_bytes: nil,
      def_line: nil
    )
      if start_offset < 0 || end_offset < start_offset
        raise ArgumentError, "Invalid byte offsets #{start_offset}..#{end_offset}"
      end
      if !start_line.is_a?(Integer) || !end_line.is_a?(Integer) || start_line < 1 || end_line < start_line
        raise ArgumentError, "Invalid line range #{start_line.inspect}..#{end_line.inspect}"
      end
      if !def_line.nil? && (!def_line.is_a?(Integer) || def_line < 1)
        raise ArgumentError, "Invalid def_line: #{def_line.inspect}"
      end

      @file_path = file_path.dup.freeze
      @mutator = mutator.dup.freeze
      @start_offset = start_offset
      @end_offset = end_offset
      @start_line = start_line
      @end_line = end_line
      @replacement_bytes = (replacement_bytes || replacement).b.freeze
      @original = self.class.utf8_display(original).freeze
      @replacement = self.class.utf8_display(replacement).freeze
      @before_lines = before_lines.map { |line| self.class.utf8_display(line).freeze }.freeze
      @after_lines = after_lines.map { |line| self.class.utf8_display(line).freeze }.freeze
      @method_scope = method_scope ? self.class.utf8_display(method_scope).freeze : nil
      @def_line = def_line
    end

    def self.replace_bytes(source_bytes, start_offset, end_offset, replacement)
      binary = source_bytes.b
      if start_offset < 0 || end_offset < start_offset || end_offset > binary.bytesize
        raise ArgumentError, "Invalid byte offsets #{start_offset}..#{end_offset} for source of #{binary.bytesize} bytes"
      end

      prefix = binary.byteslice(0, start_offset) || "".b
      suffix = binary.byteslice(end_offset, binary.bytesize - end_offset) || "".b # rbymtnts:disable arithmetic -- byteslice clamps length past bytesize
      prefix + replacement.b + suffix
    end

    def self.utf8_display(text)
      if text.encoding == Encoding::UTF_8 && text.valid_encoding? # rbymtnts:disable conditional -- fast path equivalent to encode(UTF_8)
        text.dup
      elsif text.encoding != Encoding::ASCII_8BIT && text.valid_encoding?
        begin
          text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        rescue Encoding::ConverterNotFoundError
          text.b.force_encoding(Encoding::UTF_8).scrub
        end
      else
        text.b.force_encoding(Encoding::UTF_8).scrub
      end
    end

    def id
      Digest::SHA256.hexdigest(
        "v1\0".b + @file_path.b + "\0".b + @mutator.b + "\0".b +
          @start_offset.to_s.b + "\0".b + @end_offset.to_s.b + "\0".b + @replacement_bytes
      )
    end

    def apply(source_bytes)
      self.class.replace_bytes(source_bytes, @start_offset, @end_offset, @replacement_bytes)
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
        @replacement_bytes == other.replacement_bytes
    end
    alias_method :eql?, :==

    def hash
      [@file_path, @mutator, @start_offset, @end_offset, @replacement_bytes].hash
    end
  end
end
