# frozen_string_literal: true

require "shellwords"

module Rbymtnts
  # Maps source files to the test command that covers them.
  class TestCommandRule
    ALLOWED_KEYS = %w[path test_command test_file].freeze
    PLACEHOLDER_PATTERN = /%\{([^{}]*)\}/n
    FILE_PLACEHOLDERS = %w[file name].freeze
    GLOB_CHARACTERS = /(?<!\\)[*?\[{]/

    def self.from_hash(raw, index:)
      label = "test_commands[#{index}]"
      unless raw.is_a?(Hash)
        raise ConfigError, "#{label} must be a mapping"
      end

      unknown = raw.keys.reject { |key| key.is_a?(String) && ALLOWED_KEYS.include?(key) }
      unless unknown.empty?
        raise ConfigError, "Unknown key(s) in #{label}: #{unknown.map(&:to_s).sort.join(", ")}"
      end

      new(path: raw["path"], test_command: raw["test_command"], test_file: raw["test_file"], label: label)
    end

    def initialize(path:, test_command:, test_file:, label:)
      @path = IgnoreRule.validate_path(path, "#{label}.path")
      @test_command = IgnoreRule.validate_non_empty_string(test_command, "#{label}.test_command")
      @test_file = test_file.nil? ? nil : IgnoreRule.validate_path(test_file, "#{label}.test_file")

      validate_placeholders!(@test_file, FILE_PLACEHOLDERS, "#{label}.test_file")
      command_placeholders = @test_file.nil? ? FILE_PLACEHOLDERS : [*FILE_PLACEHOLDERS, "test_file"]
      validate_placeholders!(@test_command, command_placeholders, "#{label}.test_command")

      @path_matcher = PathMatcher.new([@path])
    end

    # Returns the command for file_path, or nil when this rule does not apply to it.
    def resolve(file_path, root:)
      return nil unless @path_matcher.match_path_or_ancestor?(file_path)

      values = {"file" => file_path, "name" => name_for(file_path)}
      template = @test_file
      if template
        test_file = expand(template, values)
        return nil unless File.exist?(File.join(root, test_file))

        values["test_file"] = test_file
      end

      expand(@test_command, values.transform_values { |value| shell_escape(value) })
    end

    private

    def validate_placeholders!(template, allowed, name)
      return if template.nil?

      unknown = template.b.scan(PLACEHOLDER_PATTERN).flatten.uniq - allowed
      return if unknown.empty?

      formatted = unknown.map { |item| "%{#{Mutation.utf8_display(item)}}" }.join(", ")
      valid = allowed.map { |item| "%{#{item}}" }.join(", ")
      raise ConfigError, "Unknown placeholder(s) in #{name}: #{formatted} (valid: #{valid})"
    end

    # The path below the pattern's leading glob-free directories, without its extension.
    def name_for(file_path)
      literal = PathMatcher.normalize(@path).chomp("/").delete_suffix("/**")
      base = literal.split("/")
      # A real directory name may contain glob characters, and PathMatcher also matches it literally.
      unless file_path == literal || file_path.start_with?("#{literal}/")
        base = base.take_while { |segment| !segment.match?(GLOB_CHARACTERS) }
      end
      segments = file_path.b.split("/".b)
      relative = segments.drop([base.size, segments.size - 1].min).join("/")
      relative.delete_suffix(File.extname(relative)).force_encoding(Encoding::UTF_8)
    end

    # Works on bytes because file paths may not be valid UTF-8.
    def expand(template, values)
      template.b.gsub(PLACEHOLDER_PATTERN) { values.fetch($1.to_s).b }.force_encoding(Encoding::UTF_8)
    end

    def shell_escape(value)
      Shellwords.escape(value.valid_encoding? ? value : value.b)
    end
  end
end
