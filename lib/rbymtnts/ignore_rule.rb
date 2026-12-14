# frozen_string_literal: true

require "pathname"

module Rbymtnts
  class IgnoreRule
    ALLOWED_KEYS = %w[path method mutators].freeze
    METHOD_SCOPE_PATTERN = /\A(?:[^\s#.:]+(?:::[^\s#.:]+)*)?[#.][^\s#.]+\z/

    attr_reader :path, :method_scope, :mutators

    def self.from_hash(raw, index:)
      label = "ignore[#{index}]"
      unless raw.is_a?(Hash)
        raise ConfigError, "#{label} must be a mapping"
      end

      unknown = raw.keys.reject { |key| key.is_a?(String) && ALLOWED_KEYS.include?(key) }
      unless unknown.empty?
        formatted = unknown.map(&:to_s).sort.join(", ")
        raise ConfigError, "Unknown key(s) in #{label}: #{formatted}"
      end

      if raw.empty?
        raise ConfigError, "#{label} must specify at least one of path, method, or mutators"
      end

      path = raw.key?("path") ? validate_path(raw["path"], "#{label}.path") : nil
      method_scope = raw.key?("method") ? validate_method_scope(raw["method"], "#{label}.method") : nil
      mutators = raw.key?("mutators") ? Config.validate_mutator_names(raw["mutators"], "#{label}.mutators", allow_empty: false) : nil

      new(path: path, method_scope: method_scope, mutators: mutators)
    end

    def self.validate_path(value, name)
      path = validate_non_empty_string(value, name)
      if path != path.strip || path.include?("\0") || Pathname.new(path).absolute?
        raise ConfigError, "#{name} must be a relative path pattern within the project root"
      end

      normalized = PathMatcher.normalize(path)
      segments = normalized.chomp("/").split("/", -1)
      if normalized.empty? || normalized.start_with?("/") || segments.any? { |seg| seg.empty? || seg == "." || seg == ".." }
        raise ConfigError, "#{name} must be a relative path pattern within the project root"
      end

      path
    end

    def self.validate_method_scope(value, name)
      scope = validate_non_empty_string(value, name)
      unless scope.match?(METHOD_SCOPE_PATTERN)
        raise ConfigError, "#{name} must be a valid method scope (e.g. Foo#bar, Foo.bar, #fn)"
      end

      scope
    end

    def self.validate_non_empty_string(value, name)
      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigError, "#{name} must be a non-empty string"
      end

      value.dup.freeze
    end

    def initialize(path: nil, method_scope: nil, mutators: nil)
      if path.nil? && method_scope.nil? && mutators.nil?
        raise ConfigError, "ignore rule must specify at least one of path, method, or mutators"
      end

      validated_path = path.nil? ? nil : self.class.validate_path(path, "ignore.path")
      @path = validated_path
      @path_matcher = validated_path ? PathMatcher.new([validated_path]) : nil
      @method_scope = method_scope.nil? ? nil : self.class.validate_method_scope(method_scope, "ignore.method")
      @mutators = mutators.nil? ? nil : Config.validate_mutator_names(mutators, "ignore.mutators", allow_empty: false)
    end

    def match?(mutation)
      path_matcher = @path_matcher
      return false if path_matcher && !path_matcher.match_path_or_ancestor?(PathMatcher.normalize(mutation.file_path))
      return false if @method_scope && mutation.method_scope != @method_scope

      mutators = @mutators
      return false if mutators && !mutators.include?(mutation.mutator)

      true
    end

    def ==(other)
      other.is_a?(IgnoreRule) &&
        @path == other.path &&
        @method_scope == other.method_scope &&
        @mutators == other.mutators
    end
    alias_method :eql?, :==

    def hash
      [@path, @method_scope, @mutators].hash
    end
  end
end
