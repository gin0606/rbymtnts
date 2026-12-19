# frozen_string_literal: true

require "digest"
require "prism"

module Rbymtnts
  class Generator
    def self.resolve_prism_version(ruby_version = RUBY_VERSION)
      ["current", ruby_version[/\A\d+\.\d+/]].compact.find do |version|
        Prism.parse_success?("", version: version)
      rescue ArgumentError
        false
      end || "latest"
    end

    PRISM_VERSION = resolve_prism_version.freeze

    def self.default_mutators(rails_controller_superclasses: [])
      Mutators.default_mutators(rails_controller_superclasses: rails_controller_superclasses)
    end

    def self.for_mutators(names, rails_controller_superclasses: [])
      new(mutators: Mutators.build(names, rails_controller_superclasses: rails_controller_superclasses))
    end

    def self.parse_source(binary, file_path: nil)
      parse_result = Prism.parse(binary, version: PRISM_VERSION)
      return parse_result if parse_result.success?

      details = parse_result.errors.first(3).map { |e| "line #{e.location.start_line}: #{e.message}" }.join("; ")
      label = file_path || "source"
      raise ExecutionError, "Failed to parse #{label}: #{details}"
    end

    def initialize(mutators: self.class.default_mutators)
      @mutators = mutators
    end

    def generate(file_path, source_bytes)
      active, _ignored = generate_filtered(file_path, source_bytes) { false }
      active
    end

    def generate_filtered(file_path, source_bytes, line_ranges: nil)
      active, ignored_entries = generate_partitioned(file_path, source_bytes, line_ranges: line_ranges) do |mutation|
        yield(mutation) ? true : nil
      end
      [active, ignored_entries.size]
    end

    def generate_with_ignored(file_path, source_bytes, line_ranges: nil, &block)
      generate_partitioned(file_path, source_bytes, line_ranges: line_ranges, &block)
    end

    private

    def generate_partitioned(file_path, source_bytes, line_ranges: nil)
      binary = source_bytes.b
      parse_result = self.class.parse_source(binary, file_path: file_path)

      @mutators.each do |mutator|
        case mutator
        when Mutators::RailsContext
          mutator.rails_file_path = file_path
        end
      end

      source_encoding = parse_result.source.encoding
      mutations = [] #: Array[Mutation]
      active_seen = Set.new #: Set[String]
      ignored_by_key = {} #: Hash[String, untyped]

      MethodScopeResolver.each_node_with_scope(parse_result.value) do |node, method_scope|
        @mutators.each do |mutator|
          def_line = (mutator.name == Mutators::MethodBody::NAME) ? node.location.start_line : nil
          mutation_scope = mutation_method_scope(node, mutator, method_scope)

          mutator.mutate(node).each do |location, replacement|
            next if line_ranges && !GitDiff.ranges_overlap?(line_ranges, location.start_line, location.end_line)

            candidate = build_mutation(
              file_path,
              binary,
              source_encoding,
              mutator.name,
              location,
              replacement,
              active_seen,
              method_scope: mutation_scope,
              def_line: def_line
            )
            next unless candidate

            dedup_key, mutation = candidate
            ignored = yield(mutation)
            if ignored
              ignored_by_key[dedup_key] ||= ignored
            else
              active_seen.add(dedup_key)
              ignored_by_key.delete(dedup_key)
              mutations << mutation
            end
          end
        end
      end

      [mutations, ignored_by_key.values]
    end

    def build_mutation(file_path, binary, source_encoding, mutator_name, location, replacement, active_seen, method_scope: nil, def_line: nil)
      start_offset = location.start_offset
      end_offset = location.end_offset
      original_bytes = binary.byteslice(start_offset, end_offset - start_offset) || "".b
      replacement_bytes = replacement.b
      mutated_bytes = Mutation.replace_bytes(binary, start_offset, end_offset, replacement_bytes)
      return nil if mutated_bytes == binary

      dedup_key = Digest::SHA256.digest(mutated_bytes)
      return nil if active_seen.include?(dedup_key)

      return nil unless Prism.parse_success?(mutated_bytes, version: PRISM_VERSION)

      before_lines, after_lines = extract_diff_lines(binary, source_encoding, start_offset, end_offset, replacement_bytes)

      mutation = Mutation.new(
        file_path: file_path,
        mutator: mutator_name,
        start_offset: start_offset,
        end_offset: end_offset,
        start_line: location.start_line,
        end_line: location.end_line,
        original: decode_chunk(original_bytes, source_encoding),
        replacement: replacement,
        replacement_bytes: replacement_bytes,
        before_lines: before_lines,
        after_lines: after_lines,
        method_scope: method_scope,
        def_line: def_line
      )

      [dedup_key, mutation]
    end

    def extract_diff_lines(binary, source_encoding, start_offset, end_offset, replacement_bytes)
      prev_newline = (start_offset > 0) ? binary.rindex("\n".b, start_offset - 1) : nil # rbymtnts:disable numeric_literal -- AST mutation start_offset never points at a newline byte, so rindex at start_offset is equivalent
      line_start = prev_newline ? prev_newline + 1 : 0

      next_newline = binary.index("\n".b, end_offset)
      line_end = next_newline || binary.bytesize

      before_chunk = binary.byteslice(line_start, line_end - line_start) || "".b
      head = binary.byteslice(line_start, start_offset - line_start) || "".b
      tail = binary.byteslice(end_offset, line_end - end_offset) || "".b
      after_chunk = head + replacement_bytes + tail

      [split_display_lines(before_chunk, source_encoding), split_display_lines(after_chunk, source_encoding)]
    end

    def split_display_lines(chunk, source_encoding)
      decoded = decode_chunk(chunk, source_encoding)
      return [""] if decoded.empty?

      decoded.split("\n", -1).map { |line| line.chomp("\r") }
    end

    # Mutators that rewrite ClassNode/ModuleNode bodies during the outer node visit must use the body's nil method_scope.
    def mutation_method_scope(node, mutator, method_scope)
      return method_scope unless node.is_a?(Prism::ClassNode) || node.is_a?(Prism::ModuleNode)

      case mutator
      when Mutators::ClassDeclaration, Mutators::RescueBody
        nil
      else
        method_scope
      end
    end

    def decode_chunk(chunk, source_encoding)
      Mutation.utf8_display(chunk.dup.force_encoding(source_encoding))
    end
  end
end
