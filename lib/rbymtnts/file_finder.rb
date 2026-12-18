# frozen_string_literal: true

require "pathname"

module Rbymtnts
  class FileFinder
    GLOB_CHARS = /[*?\[\]{}]/
    LINE_RANGE_SPEC = /\A(\d+)(?:-(\d+))?\z/

    def self.has_line_range_syntax?(entry)
      !find_line_range_colon(entry).nil?
    end

    def self.parse_path_entry(entry)
      colon_idx = find_line_range_colon(entry)
      return [entry, nil] if colon_idx.nil?

      base_path = entry[0...colon_idx] || ""
      spec = entry[(colon_idx + 1)..] || ""

      if base_path.strip.empty?
        raise ConfigError, "Invalid path with line range (missing file path): #{entry}"
      end

      range = parse_line_range_spec(spec, entry)

      if !Pathname.new(base_path).absolute? && base_path.match?(GLOB_CHARS)
        raise ConfigError, "Line ranges cannot be specified on glob patterns: #{entry}"
      end

      [base_path, range]
    end

    def self.parse_line_range_spec(spec, entry)
      match = LINE_RANGE_SPEC.match(spec)
      unless match
        raise ConfigError, "Invalid line range in path: #{entry}"
      end

      start_line = Integer(match[1], 10)
      end_line = match[2] ? Integer(match[2], 10) : start_line

      if start_line < 1 || end_line < 1
        raise ConfigError, "Invalid line range (line numbers must be >= 1) in path: #{entry}"
      end

      if start_line > end_line
        raise ConfigError, "Invalid line range (start line > end line) in path: #{entry}"
      end

      start_line..end_line
    end
    private_class_method :parse_line_range_spec

    def self.merge_ranges(ranges)
      merge_intervals(normalized_intervals(ranges)).map { |r_begin, r_end| r_begin..r_end }.freeze
    end

    def self.intersect_ranges(left, right)
      validate_line_ranges!(left)
      validate_line_ranges!(right)

      return right.is_a?(Array) ? merge_ranges(right) : :all unless left.is_a?(Array)
      return merge_ranges(left) unless right.is_a?(Array)

      left_intervals = merge_intervals(normalized_intervals(left))
      right_intervals = merge_intervals(normalized_intervals(right))
      intersections = [] #: Array[[Integer, Integer]]

      left_intervals.each do |a_begin, a_end|
        right_intervals.each do |b_begin, b_end|
          lo = [a_begin, b_begin].max
          hi = [a_end, b_end].min
          intersections << [lo, hi] if lo <= hi
        end
      end

      merge_intervals(intersections).map { |r_begin, r_end| r_begin..r_end }.freeze
    end

    def self.validate_line_ranges!(value)
      return if value == :all || value.is_a?(Array)

      raise ArgumentError, "Expected :all or Array of line ranges, got #{value.inspect}"
    end
    private_class_method :validate_line_ranges!

    def self.normalized_intervals(ranges)
      ranges.filter_map do |range|
        r_begin = range.begin
        r_end = range.end
        next nil if r_begin.nil? || r_end.nil?

        inclusive_end = range.exclude_end? ? r_end - 1 : r_end
        next nil if r_begin < 1 || inclusive_end < r_begin

        [r_begin, inclusive_end]
      end
    end
    private_class_method :normalized_intervals

    def self.merge_intervals(intervals)
      return [] if intervals.empty?

      sorted = intervals.sort
      merged = [sorted[0]]
      sorted[1..]&.each do |r_begin, r_end|
        last_begin, last_end = merged[-1]
        if r_begin <= last_end + 1
          merged[-1] = [last_begin, [last_end, r_end].max]
        else
          merged << [r_begin, r_end]
        end
      end
      merged
    end
    private_class_method :merge_intervals

    def self.find_line_range_colon(entry)
      slash_idx = entry.rindex("/")
      basename_start = slash_idx ? slash_idx + 1 : 0
      basename = entry[basename_start..] || ""

      idx = 0
      len = basename.length
      while idx < len
        char = basename[idx]
        if char == ":"
          return basename_start + idx
        elsif char == "["
          close_idx = find_matching_bracket(basename, idx)
          if close_idx
            idx = close_idx + 1
            next
          end
        end
        idx += 1
      end

      nil
    end
    private_class_method :find_line_range_colon

    def self.find_matching_bracket(str, open_idx)
      depth = 1
      idx = open_idx + 1
      len = str.length
      while idx < len
        case str[idx]
        when "["
          depth += 1
        when "]"
          depth -= 1
          return idx if depth == 0
        end
        idx += 1
      end
      nil
    end
    private_class_method :find_matching_bracket

    def initialize(root:, paths:, exclude: [], copy_exclude: [])
      @root = File.expand_path(root)
      @real_root = begin
        File.realpath(@root)
      rescue SystemCallError => e
        raise ConfigError, "Root directory not found: #{root} (#{e.message})"
      end
      @paths = paths
      @exclude_matcher = PathMatcher.new(exclude, dotmatch: false)
      @copy_exclude_matcher = PathMatcher.new(copy_exclude, dotmatch: true)
    end

    def find
      find_with_ranges.keys
    end

    def find_with_ranges
      targets = {} #: Hash[String, :all | Array[Range[Integer]]]

      @paths.each do |entry|
        raw_path, line_range = self.class.parse_path_entry(entry)
        resolve_entry(raw_path, entry, line_range: line_range).each do |rel_path|
          record_target_range(targets, rel_path, line_range)
        end
      end

      result = {} #: Hash[String, :all | Array[Range[Integer]]]
      targets.keys.sort.each do |rel_path|
        next if excluded?(rel_path)

        value = targets.fetch(rel_path)
        result[rel_path] = value.is_a?(Array) ? self.class.merge_ranges(value) : :all
      end
      result
    end

    private

    def record_target_range(targets, rel_path, line_range)
      if line_range.nil?
        targets[rel_path] = :all
        return
      end

      existing = targets[rel_path]
      return if existing == :all

      if existing.is_a?(Array)
        existing << line_range
      else
        targets[rel_path] = [line_range]
      end
    end

    def resolve_entry(raw_path, original_entry, line_range: nil)
      pattern = normalize_entry(raw_path, original_entry)

      if pattern.match?(GLOB_CHARS)
        if line_range
          raise ConfigError, "Line ranges cannot be specified on glob patterns: #{original_entry}"
        end

        resolve_glob(pattern, original_entry)
      else
        resolve_literal(pattern, original_entry, line_range: line_range)
      end
    end

    def normalize_entry(entry, original_entry = entry)
      pathname = Pathname.new(entry)
      return PathMatcher.normalize(entry) unless pathname.absolute?

      clean = pathname.cleanpath.to_s
      if lexical_inside?(clean, @root)
        relative = Pathname.new(clean).relative_path_from(Pathname.new(@root)).to_s
        return PathMatcher.normalize(relative)
      end

      real_clean = resolve_absolute_path(clean, original_entry)
      unless lexical_inside?(real_clean, @real_root)
        raise ConfigError, "Path is outside project root: #{original_entry}"
      end

      relative = Pathname.new(real_clean).relative_path_from(Pathname.new(@real_root)).to_s
      PathMatcher.normalize(relative)
    end

    def resolve_absolute_path(clean, original_entry)
      current = clean
      trailing = [] #: Array[String]

      loop do
        if File.exist?(current)
          resolved_base = File.realpath(current)
          return trailing.empty? ? resolved_base : File.join(resolved_base, *trailing.reverse) # rbymtnts:disable conditional -- false branch equivalent: File.join(base, *[]) equals base
        end

        parent = File.dirname(current)
        # rbymtnts:disable conditional -- true branch unreachable on POSIX (if false equivalent; root always exists before parent == current)
        if parent == current
          return trailing.empty? ? current : File.join(current, *trailing.reverse)
        end
        # rbymtnts:enable conditional

        trailing << File.basename(current)
        current = parent
      end
    rescue SystemCallError => e
      raise ConfigError, "Failed to resolve path #{original_entry}: #{e.message}"
    end

    def resolve_glob(pattern, original_entry)
      Dir.glob(pattern, base: @root).filter_map do |match|
        full = File.expand_path(match, @root)
        next if File.symlink?(full)
        next unless File.file?(full)

        real = resolve_real_inside_root(full, original_entry)
        relative_from_real_root(real)
      end
    end

    def resolve_literal(pattern, original_entry, line_range: nil)
      full = File.expand_path(pattern, @root)
      ensure_lexical_inside_root(full, original_entry)

      unless File.exist?(full)
        raise ConfigError, "Path not found: #{original_entry}"
      end

      real = resolve_real_inside_root(full, original_entry)

      if File.directory?(real)
        if line_range
          raise ConfigError, "Line ranges cannot be specified on directories: #{original_entry}"
        end

        Dir.glob("**/*.rb", base: real).filter_map do |rel|
          file_full = File.join(real, rel)
          next if File.symlink?(file_full)
          next unless File.file?(file_full)

          real_file = resolve_real_inside_root(file_full, original_entry)
          relative_from_real_root(real_file)
        end
      elsif File.file?(real)
        [relative_from_real_root(real)]
      else
        raise ConfigError, "Path not found: #{original_entry}"
      end
    end

    def ensure_lexical_inside_root(full_path, original_entry)
      return if lexical_inside?(full_path, @root)

      raise ConfigError, "Path is outside project root: #{original_entry}"
    end

    def lexical_inside?(path, base)
      path == base || path.start_with?("#{base}/")
    end

    def resolve_real_inside_root(full_path, original_entry)
      real = File.realpath(full_path)
      return real if lexical_inside?(real, @real_root)

      raise ConfigError, "Path resolves outside project root: #{original_entry}"
    end

    def relative_from_real_root(real_path)
      Pathname.new(real_path).relative_path_from(Pathname.new(@real_root)).to_s
    end

    def excluded?(rel_path)
      @exclude_matcher.match_path_or_ancestor?(rel_path) ||
        @copy_exclude_matcher.match_path_or_ancestor?(rel_path)
    end
  end
end
