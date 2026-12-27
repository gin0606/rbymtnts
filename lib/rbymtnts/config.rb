# frozen_string_literal: true

require "yaml"

module Rbymtnts
  class Config
    DEFAULT_CONFIG_FILE = ".rbymtnts.yml"
    DEFAULT_JOBS = 1
    DEFAULT_FORMAT = "text"
    VALID_FORMATS = %w[text json].freeze
    DEFAULT_COPY_EXCLUDE = %w[.git tmp log node_modules .bundle vendor/bundle .axon].freeze
    ALLOWED_KEYS = %w[
      test_command test_commands paths exclude jobs timeout copy_exclude
      enabled_mutators disabled_mutators rails_controller_superclasses ignore
    ].freeze
    MUTATION_ID_PATTERN = /\A[0-9a-f]{64}\z/

    attr_reader :test_command, :test_commands, :paths, :exclude, :jobs, :timeout, :copy_exclude, :enabled_mutators, :disabled_mutators,
      :rails_controller_superclasses, :ignore, :list, :base, :uncommitted, :format, :include_output, :show_ignored,
      :output_jsonl, :only_ids

    def self.default_paths(root)
      %w[lib app].filter_map do |dir|
        "#{dir}/#{SourceFile::GLOB}" if File.directory?(File.join(root, dir))
      end
    end

    def self.load(
      root: Dir.pwd,
      config_path: nil,
      test_command: nil,
      paths: nil,
      jobs: nil,
      timeout: nil,
      list: false,
      base: nil,
      uncommitted: false,
      format: DEFAULT_FORMAT,
      include_output: false,
      show_ignored: false,
      output_jsonl: nil,
      only_ids: nil,
      only_ids_file: nil,
      stdin: $stdin
    )
      if !only_ids.nil? && !only_ids_file.nil?
        raise ConfigError, "Cannot specify both only_ids and only_ids_file"
      end
      validated_only_ids_file = validate_only_ids_file(only_ids_file)

      data = load_yaml(root: root, config_path: config_path)
      validate_paths(data["paths"], allow_line_ranges: false) if data.key?("paths")

      resolved_test_command = test_command.nil? ? data["test_command"] : test_command
      test_commands = validate_test_commands(data["test_commands"], default: [])
      # An explicit test_command replaces every configured command.
      test_commands = validate_test_commands([]) unless test_command.nil?
      resolved_paths = resolve_paths(data, paths, root: root)
      exclude = validate_string_array(data["exclude"], "exclude", default: [])
      resolved_jobs = if jobs.nil?
        data.key?("jobs") ? data["jobs"] : DEFAULT_JOBS
      else
        jobs
      end
      resolved_timeout = timeout.nil? ? data["timeout"] : timeout
      user_copy_exclude = validate_string_array(data["copy_exclude"], "copy_exclude", default: [])
      copy_exclude = (DEFAULT_COPY_EXCLUDE + user_copy_exclude).uniq
      enabled_mutators = validate_mutator_names(data["enabled_mutators"], "enabled_mutators", default: [])
      disabled_mutators = validate_mutator_names(data["disabled_mutators"], "disabled_mutators", default: [])
      rails_controller_superclasses = validate_controller_superclasses(
        data["rails_controller_superclasses"],
        default: []
      )
      ignore = validate_ignore_rules(data["ignore"], default: [])

      build_config = lambda do |resolved_only_ids|
        new(
          test_command: resolved_test_command,
          test_commands: test_commands,
          paths: resolved_paths,
          exclude: exclude,
          jobs: resolved_jobs,
          timeout: resolved_timeout,
          copy_exclude: copy_exclude,
          enabled_mutators: enabled_mutators,
          disabled_mutators: disabled_mutators,
          rails_controller_superclasses: rails_controller_superclasses,
          ignore: ignore,
          list: list,
          base: base,
          uncommitted: uncommitted,
          format: format,
          include_output: include_output,
          show_ignored: show_ignored,
          output_jsonl: output_jsonl,
          only_ids: resolved_only_ids
        )
      end

      config = build_config.call(only_ids)
      return config if validated_only_ids_file.nil?

      build_config.call(load_only_ids(validated_only_ids_file, root: root, stdin: stdin))
    end

    def self.validate_boolean(value, name)
      unless value == true || value == false
        raise ConfigError, "#{name} must be a boolean"
      end

      value
    end

    def self.validate_base(value)
      return nil if value.nil?

      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigError, "base must be a non-empty string"
      end

      value.dup.freeze
    end

    def self.validate_output_jsonl(value)
      return nil if value.nil?

      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigError, "output_jsonl must be a non-empty string"
      end

      value.dup.freeze
    end

    def self.validate_only_ids_file(value)
      return nil if value.nil?

      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigError, "only_ids_file must be a non-empty string"
      end

      value.dup.freeze
    end

    def self.validate_only_ids(value)
      return nil if value.nil?

      unless value.is_a?(Array)
        raise ConfigError, "only_ids must be an array of 64-character lowercase hex mutation IDs"
      end

      value.map do |item|
        unless item.is_a?(String) && item.valid_encoding? && item.encoding.ascii_compatible? && item.match?(MUTATION_ID_PATTERN)
          raise ConfigError, "Invalid mutation ID: #{Mutation.utf8_display(item.to_s).inspect}"
        end

        item.encode(Encoding::UTF_8).freeze
      end.uniq.freeze
    end

    def self.load_only_ids(path, root: Dir.pwd, stdin: $stdin)
      validated = validate_only_ids_file(path)
      raise ConfigError, "only_ids_file must be a non-empty string" if validated.nil?

      raw = if validated == "-"
        read_only_ids_stdin(stdin)
      else
        read_only_ids_file(validated, root)
      end

      parse_only_ids(raw, label: validated)
    end

    def self.read_only_ids_stdin(stdin)
      stdin.read || ""
    rescue IOError, SystemCallError => e
      raise ConfigError, "Failed to read IDs from stdin: #{e.message}"
    end
    private_class_method :read_only_ids_stdin

    def self.read_only_ids_file(validated, root)
      resolved = begin
        File.expand_path(validated, root)
      rescue ArgumentError => e
        raise ConfigError, "Failed to read IDs file #{validated}: #{e.message}"
      end

      unless File.exist?(resolved)
        raise ConfigError, "IDs file not found: #{validated}"
      end

      if File.directory?(resolved)
        raise ConfigError, "IDs file is a directory: #{validated}"
      end

      File.binread(resolved)
    rescue SystemCallError, IOError => e
      raise ConfigError, "Failed to read IDs file #{validated}: #{e.message}"
    end
    private_class_method :read_only_ids_file

    def self.parse_only_ids(raw, label:)
      ids = [] #: Array[String]
      raw.b.split("\n".b).each_with_index do |raw_line, idx|
        stripped = raw_line.sub(/\A[ \t\r]+/n, "".b).sub(/[ \t\r]+\z/n, "".b)
        next if stripped.empty?
        next if stripped.start_with?("#".b)

        unless stripped.match?(/\A[0-9a-f]{64}\z/n)
          raise ConfigError, "Invalid mutation ID at #{label}:#{idx + 1}: #{Mutation.utf8_display(stripped).inspect}"
        end

        ids << stripped.encode(Encoding::UTF_8).freeze
      end
      ids.uniq.freeze
    end

    def self.validate_paths(value, allow_line_ranges:)
      validated = validate_string_array(value, "paths")
      validated.each do |entry|
        if allow_line_ranges
          FileFinder.parse_path_entry(entry)
        elsif FileFinder.has_line_range_syntax?(entry)
          raise ConfigError, "Line range syntax is not supported in configuration paths: #{entry}"
        end
      end
      validated
    end

    def self.validate_option_combinations(base:, uncommitted:, list:, output_jsonl:, format:, show_ignored:)
      if !base.nil? && uncommitted
        raise ConfigError, "Cannot specify both --base and --uncommitted"
      end
      if list && !output_jsonl.nil?
        raise ConfigError, "Cannot specify both --list and --output-jsonl"
      end
      if show_ignored && format != "json"
        raise ConfigError, "--show-ignored is only supported with --format json"
      end
    end

    def self.validate_test_command(value, required:)
      if value.nil?
        return nil unless required
        raise ConfigError, "test_command is required (configure test_command in #{DEFAULT_CONFIG_FILE} or pass --test-command)"
      end

      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigError, "test_command must be a non-empty string"
      end

      value.dup.freeze
    end

    def self.validate_test_commands(value, default: nil)
      return default.dup.freeze if value.nil? && !default.nil?

      unless value.is_a?(Array)
        raise ConfigError, "test_commands must be an array of rules"
      end

      value.each_with_index.map do |entry, idx|
        entry.is_a?(TestCommandRule) ? entry : TestCommandRule.from_hash(entry, index: idx)
      end.freeze
    end

    def self.validate_timeout(value)
      return nil if value.nil?

      if (value.is_a?(Integer) || value.is_a?(Float)) && value.to_f.finite? && value > 0
        return value.to_f
      end

      raise ConfigError, "timeout must be a positive number"
    end

    def self.validate_jobs(value)
      unless value.is_a?(Integer) && value >= 1
        raise ConfigError, "jobs must be an integer >= 1"
      end

      value
    end

    def self.validate_format(value)
      if value.is_a?(String) && VALID_FORMATS.include?(value)
        return value.dup.freeze
      end

      raise ConfigError, "format must be one of #{VALID_FORMATS.join(", ")}: #{value.inspect}"
    end

    def self.validate_string_array(value, name, default: nil)
      return default.map { |item| item.dup.freeze }.freeze if value.nil? && !default.nil?

      unless value.is_a?(Array) && value.all? { |item| item.is_a?(String) && !item.strip.empty? }
        raise ConfigError, "#{name} must be an array of non-empty strings"
      end

      value.map { |item| item.dup.freeze }.freeze
    end

    def self.validate_mutator_names(value, name, allow_empty: true, default: nil)
      names = validate_string_array(value, name, default: default)

      if !allow_empty && names.empty?
        raise ConfigError, "#{name} must be a non-empty array of valid mutator names"
      end

      unknown = names.reject { |item| Mutators::NAMES.include?(item) }.uniq.sort
      unless unknown.empty?
        raise ConfigError,
          "Unknown mutator(s) in #{name}: #{unknown.join(", ")} (valid: #{Mutators::NAMES.join(", ")})"
      end

      names.uniq.freeze
    end

    def self.validate_controller_superclasses(value, default: nil)
      return default.dup.freeze if value.nil? && !default.nil?

      unless value.is_a?(Array) && value.all? { |item| item.is_a?(String) && item.valid_encoding? && !item.strip.empty? }
        raise ConfigError, "rails_controller_superclasses must be an array of non-empty strings"
      end

      value.map do |item|
        segments = Mutators::RailsContext.parse_constant_path(item)
        if segments.nil?
          raise ConfigError,
            "Invalid constant path in rails_controller_superclasses: #{Mutation.utf8_display(item).inspect}"
        end

        segments.join("::").freeze
      end.uniq.freeze
    end

    def self.validate_ignore_rules(value, default: nil)
      return default.dup.freeze if value.nil? && !default.nil?

      unless value.is_a?(Array)
        raise ConfigError, "ignore must be an array of rules"
      end

      value.each_with_index.map do |entry, idx|
        entry.is_a?(IgnoreRule) ? entry : IgnoreRule.from_hash(entry, index: idx)
      end.freeze
    end

    def self.load_yaml(root:, config_path:)
      explicit = !config_path.nil?
      resolved = config_path ? File.expand_path(config_path, root) : File.join(root, DEFAULT_CONFIG_FILE)

      unless File.exist?(resolved) || File.symlink?(resolved)
        raise ConfigError, "Config file not found: #{config_path}" if explicit
        return {}
      end

      unless File.file?(resolved)
        raise ConfigError, "Config path is not a regular file: #{resolved}"
      end

      raw = YAML.safe_load_file(resolved)
      return {} if raw.nil?

      unless raw.is_a?(Hash)
        raise ConfigError, "Config file must contain a YAML mapping: #{resolved}"
      end

      validate_keys(raw)
      raw
    rescue Psych::Exception, SystemCallError, IOError, ArgumentError => e
      raise ConfigError, "Failed to load config file #{resolved || config_path}: #{e.message}"
    end
    private_class_method :load_yaml

    def self.validate_keys(raw)
      unknown = raw.keys.reject { |key| key.is_a?(String) && ALLOWED_KEYS.include?(key) }
      return if unknown.empty?

      formatted = unknown.map(&:to_s).sort.join(", ")
      raise ConfigError, "Unknown configuration key(s): #{formatted}"
    end
    private_class_method :validate_keys

    def self.resolve_paths(data, override_paths, root:)
      if override_paths && !override_paths.empty?
        return override_paths
      end

      if data.key?("paths")
        return data["paths"]
      end

      default_paths(root)
    end
    private_class_method :resolve_paths

    def initialize(
      test_command:,
      paths:,
      exclude:,
      jobs:,
      timeout:,
      copy_exclude:,
      test_commands: [],
      enabled_mutators: [],
      disabled_mutators: [],
      rails_controller_superclasses: [],
      ignore: [],
      list: false,
      base: nil,
      uncommitted: false,
      format: DEFAULT_FORMAT,
      include_output: false,
      show_ignored: false,
      output_jsonl: nil,
      only_ids: nil
    )
      @list = self.class.validate_boolean(list, "list")
      @uncommitted = self.class.validate_boolean(uncommitted, "uncommitted")
      @include_output = self.class.validate_boolean(include_output, "include_output")
      @show_ignored = self.class.validate_boolean(show_ignored, "show_ignored")

      validated_base = self.class.validate_base(base)
      validated_output_jsonl = self.class.validate_output_jsonl(output_jsonl)
      validated_format = self.class.validate_format(format)
      self.class.validate_option_combinations(
        base: validated_base,
        uncommitted: @uncommitted,
        list: @list,
        output_jsonl: validated_output_jsonl,
        format: validated_format,
        show_ignored: @show_ignored
      )

      @base = validated_base
      @output_jsonl = validated_output_jsonl
      @format = validated_format
      @test_commands = self.class.validate_test_commands(test_commands)
      @test_command = self.class.validate_test_command(test_command, required: !list && @test_commands.empty?)
      @paths = self.class.validate_paths(paths, allow_line_ranges: true)
      @exclude = self.class.validate_string_array(exclude, "exclude")
      @jobs = self.class.validate_jobs(jobs)
      @timeout = self.class.validate_timeout(timeout)
      @copy_exclude = self.class.validate_string_array(copy_exclude, "copy_exclude")
      @enabled_mutators = self.class.validate_mutator_names(enabled_mutators, "enabled_mutators")
      @disabled_mutators = self.class.validate_mutator_names(disabled_mutators, "disabled_mutators")
      overlap = (@enabled_mutators & @disabled_mutators).sort
      unless overlap.empty?
        raise ConfigError, "Mutator(s) cannot be in both enabled_mutators and disabled_mutators: #{overlap.join(", ")}"
      end
      @rails_controller_superclasses = self.class.validate_controller_superclasses(rails_controller_superclasses)
      @ignore = self.class.validate_ignore_rules(ignore)
      @only_ids = self.class.validate_only_ids(only_ids)
    end

    # Returns nil when no rule applies to file_path and test_command is not set.
    def test_command_for(file_path, root:)
      @test_commands.each do |rule|
        command = rule.resolve(file_path, root: root)
        return command if command
      end
      @test_command
    end

    def list?
      @list
    end

    def uncommitted?
      @uncommitted
    end

    def diff_mode?
      !@base.nil? || @uncommitted
    end

    def include_output?
      @include_output
    end

    def show_ignored?
      @show_ignored
    end

    def generator_mutators
      Mutators::NAMES.select do |name|
        Mutators::DEFAULT_NAMES.include?(name) || @enabled_mutators.include?(name)
      end
    end

    def ignore_match(mutation)
      if @disabled_mutators.include?(mutation.mutator)
        return IgnoredMutation.new(mutation: mutation, source: "disabled_mutator")
      end

      rule_index = @ignore.index { |rule| rule.match?(mutation) }
      return nil if rule_index.nil?

      IgnoredMutation.new(mutation: mutation, source: "config_ignore", rule_index: rule_index)
    end

    def ignored?(mutation)
      !ignore_match(mutation).nil?
    end
  end
end
