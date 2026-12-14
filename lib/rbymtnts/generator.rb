# frozen_string_literal: true

require "digest"
require "prism"

module Rbymtnts
  class Generator
    PRISM_VERSION = "current"

    def self.default_mutators
      [
        Mutators::Boolean.new,
        Mutators::Conditional.new
      ]
    end

    def initialize(mutators: self.class.default_mutators)
      @mutators = mutators
    end

    def generate(file_path, source_bytes)
      binary = source_bytes.b
      parse_result = Prism.parse(binary, version: PRISM_VERSION)
      unless parse_result.success?
        details = parse_result.errors.first(3).map { |e| "line #{e.location.start_line}: #{e.message}" }.join("; ")
        raise ExecutionError, "Failed to parse #{file_path}: #{details}"
      end

      mutations = [] #: Array[Mutation]
      seen = Set.new #: Set[String]

      visit(parse_result.value) do |node|
        @mutators.each do |mutator|
          mutator.mutate(node).each do |location, replacement|
            mutation = build_mutation(file_path, binary, mutator.name, location, replacement, seen)
            mutations << mutation if mutation
          end
        end
      end

      mutations
    end

    private

    def visit(root)
      stack = [root] #: Array[Prism::Node]
      while (node = stack.pop)
        yield node
        children = node.compact_child_nodes
        idx = children.length - 1
        while idx >= 0
          stack << children[idx]
          idx -= 1
        end
      end
    end

    def build_mutation(file_path, binary, mutator_name, location, replacement, seen)
      start_offset = location.start_offset
      end_offset = location.end_offset
      original_bytes = binary.byteslice(start_offset, end_offset - start_offset) || "".b
      mutated_bytes = Mutation.replace_bytes(binary, start_offset, end_offset, replacement)
      return nil if mutated_bytes == binary

      dedup_key = Digest::SHA256.digest(mutated_bytes)
      return nil if seen.include?(dedup_key)

      return nil unless Prism.parse_success?(mutated_bytes, version: PRISM_VERSION)

      seen.add(dedup_key)
      before_lines, after_lines = extract_diff_lines(binary, start_offset, end_offset, replacement.b)

      Mutation.new(
        file_path: file_path,
        mutator: mutator_name,
        start_offset: start_offset,
        end_offset: end_offset,
        start_line: location.start_line,
        end_line: location.end_line,
        original: utf8_display(original_bytes),
        replacement: replacement,
        before_lines: before_lines,
        after_lines: after_lines
      )
    end

    def extract_diff_lines(binary, start_offset, end_offset, replacement_bytes)
      prev_newline = (start_offset > 0) ? binary.rindex("\n".b, start_offset - 1) : nil
      line_start = prev_newline ? prev_newline + 1 : 0

      next_newline = binary.index("\n".b, end_offset)
      line_end = next_newline || binary.bytesize

      before_chunk = binary.byteslice(line_start, line_end - line_start) || "".b
      head = binary.byteslice(line_start, start_offset - line_start) || "".b
      tail = binary.byteslice(end_offset, line_end - end_offset) || "".b
      after_chunk = head + replacement_bytes + tail

      [split_display_lines(before_chunk), split_display_lines(after_chunk)]
    end

    def split_display_lines(chunk)
      utf8_display(chunk).split("\n", -1).map { |line| line.chomp("\r") }
    end

    def utf8_display(bytes)
      bytes.dup.force_encoding(Encoding::UTF_8).scrub
    end
  end
end
