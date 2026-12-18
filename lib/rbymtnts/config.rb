# frozen_string_literal: true

require "yaml"

module Rbymtnts
  class Config
    DEFAULT_CONFIG_FILE = ".rbymtnts.yml"
    DEFAULT_JOBS = 1
    DEFAULT_FORMAT = "text"
    VALID_FORMATS = %w[text json].freeze
    DEFAULT_COPY_EXCLUDE = %w[.git tmp log node_modules .bundle vendor/bundle .axon].freeze
    ALLOWED_KEYS = %w[test_command paths exclude jobs timeout copy_exclude enabled_mutators disabled_mutators ignore].freeze

    attr_reader :test_command, :paths, :exclude, :jobs, :timeout, :copy_exclude, :enabled_mutators, :disabled_mutators,
      :ignore, :list, :base, :uncommitted, :format, :include_output, :output_jsonl

    def self.default_paths(root)
      %w[lib app].filter_map do |dir|
        "#{dir}/**/*.rb" if File.directory?(File.join(root, dir))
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
      output_jsonl: nil
    )
      data = load_yaml(root: root, config_path: config_path)

      resolved_test_command = test_command.nil? ? data["test_command"] : test_command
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
      ignore = validate_ignore_rules(data["ignore"], default: [])

      new(
        test_command: resolved_test_command,
        paths: resolved_paths,
        exclude: exclude,
        jobs: resolved_jobs,
        timeout: resolved_timeout,
        copy_exclude: copy_exclude,
        enabled_mutators: enabled_mutators,
        disabled_mutators: disabled_mutators,
        ignore: ignore,
        list: list,
        base: base,
        uncommitted: uncommitted,
        format: format,
        include_output: include_output,
        output_jsonl: output_jsonl
      )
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

    def self.validate_option_combinations(base:, uncommitted:, list:, output_jsonl:)
      if !base.nil? && uncommitted
        raise ConfigError, "Cannot specify both --base and --uncommitted"
      end
      if list && !output_jsonl.nil?
        raise ConfigError, "Cannot specify both --list and --output-jsonl"
      end
    end

    def self.validate_test_command(value, list:)
      if value.nil?
        return nil if list
        raise ConfigError, "test_command is required (configure test_command in #{DEFAULT_CONFIG_FILE} or pass --test-command)"
      end

      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigError, "test_command must be a non-empty string"
      end

      value.dup.freeze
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
      enabled_mutators: [],
      disabled_mutators: [],
      ignore: [],
      list: false,
      base: nil,
      uncommitted: false,
      format: DEFAULT_FORMAT,
      include_output: false,
      output_jsonl: nil
    )
      @list = self.class.validate_boolean(list, "list")
      @uncommitted = self.class.validate_boolean(uncommitted, "uncommitted")
      @include_output = self.class.validate_boolean(include_output, "include_output")

      validated_base = self.class.validate_base(base)
      validated_output_jsonl = self.class.validate_output_jsonl(output_jsonl)
      self.class.validate_option_combinations(
        base: validated_base,
        uncommitted: @uncommitted,
        list: @list,
        output_jsonl: validated_output_jsonl
      )

      @base = validated_base
      @output_jsonl = validated_output_jsonl
      @format = self.class.validate_format(format)
      @test_command = self.class.validate_test_command(test_command, list: list)
      @paths = self.class.validate_string_array(paths, "paths")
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
      @ignore = self.class.validate_ignore_rules(ignore)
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

    def generator_mutators
      Mutators::NAMES.select do |name|
        Mutators::DEFAULT_NAMES.include?(name) || @enabled_mutators.include?(name)
      end
    end

    def ignored?(mutation)
      return true if @disabled_mutators.include?(mutation.mutator)

      @ignore.any? { |rule| rule.match?(mutation) }
    end
  end
end
