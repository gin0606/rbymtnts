# frozen_string_literal: true

require "pathname"

module Rbymtnts
  class FileFinder
    GLOB_CHARS = /[*?\[\]{}]/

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
      resolved = @paths.flat_map { |entry| resolve_entry(entry) }
      resolved.uniq.reject { |rel_path| excluded?(rel_path) }.sort
    end

    private

    def resolve_entry(entry)
      pattern = normalize_entry(entry)

      if pattern.match?(GLOB_CHARS)
        resolve_glob(pattern, entry)
      else
        resolve_literal(pattern, entry)
      end
    end

    def normalize_entry(entry)
      pathname = Pathname.new(entry)
      return PathMatcher.normalize(entry) unless pathname.absolute?

      clean = pathname.cleanpath.to_s
      if lexical_inside?(clean, @root)
        relative = Pathname.new(clean).relative_path_from(Pathname.new(@root)).to_s
        return PathMatcher.normalize(relative)
      end

      real_clean = resolve_absolute_path(clean, entry)
      unless lexical_inside?(real_clean, @real_root)
        raise ConfigError, "Path is outside project root: #{entry}"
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

    def resolve_literal(pattern, original_entry)
      full = File.expand_path(pattern, @root)
      ensure_lexical_inside_root(full, original_entry)

      unless File.exist?(full)
        raise ConfigError, "Path not found: #{original_entry}"
      end

      real = resolve_real_inside_root(full, original_entry)

      if File.directory?(real)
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
