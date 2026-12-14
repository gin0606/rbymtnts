# frozen_string_literal: true

module Rbymtnts
  class PathMatcher
    BASE_FLAGS = File::FNM_PATHNAME | File::FNM_EXTGLOB

    def self.normalize(pattern)
      normalized = pattern.dup
      normalized = normalized.delete_prefix("./") while normalized.start_with?("./")
      normalized
    end

    def initialize(patterns, dotmatch: false)
      @patterns = patterns.map { |pattern| self.class.normalize(pattern) }
      @flags = dotmatch ? (BASE_FLAGS | File::FNM_DOTMATCH) : BASE_FLAGS
    end

    def match?(rel_path, directory: false)
      @patterns.any? { |pattern| match_pattern?(pattern, rel_path, directory: directory) }
    end

    def match_path_or_ancestor?(rel_path)
      return true if match?(rel_path, directory: false)

      segments = rel_path.split("/")
      return false if segments.size <= 1

      prefix = segments[0] || ""
      return true if match?(prefix, directory: true)

      (1...(segments.size - 1)).each do |idx|
        prefix = "#{prefix}/#{segments[idx]}"
        return true if match?(prefix, directory: true)
      end
      false
    end

    private

    def match_pattern?(pattern, rel_path, directory:)
      directory_only = pattern.end_with?("/")
      stripped = pattern.chomp("/")

      if stripped.end_with?("/**")
        base = stripped.delete_suffix("/**")
        rel_path.start_with?("#{base}/") || File.fnmatch?("#{stripped}/*", rel_path, @flags)
      elsif directory_only
        return rel_path.start_with?("#{stripped}/") unless directory

        rel_path == stripped ||
          rel_path.start_with?("#{stripped}/") ||
          File.fnmatch?(stripped, rel_path, @flags)
      else
        rel_path == stripped ||
          rel_path.start_with?("#{stripped}/") ||
          File.fnmatch?(stripped, rel_path, @flags)
      end
    end
  end
end
