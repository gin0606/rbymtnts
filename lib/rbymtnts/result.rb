# frozen_string_literal: true

module Rbymtnts
  class MutationResult
    VALID_STATUSES = %i[killed survived timeout].freeze

    attr_reader :mutation, :status, :duration, :exit_status, :termsig, :stdout_excerpt, :stderr_excerpt

    def initialize(
      mutation:,
      status:,
      duration:,
      exit_status: nil,
      termsig: nil,
      stdout_excerpt: nil,
      stderr_excerpt: nil
    )
      unless VALID_STATUSES.include?(status)
        raise ArgumentError, "Invalid mutation status: #{status.inspect}"
      end

      @mutation = mutation
      @status = status
      @duration = duration
      @exit_status = exit_status
      @termsig = termsig
      @stdout_excerpt = stdout_excerpt ? OutputExcerpt.truncate(stdout_excerpt).freeze : nil
      @stderr_excerpt = stderr_excerpt ? OutputExcerpt.truncate(stderr_excerpt).freeze : nil
    end

    def killed?
      @status == :killed
    end

    def survived?
      @status == :survived
    end

    def timeout?
      @status == :timeout
    end
  end

  class IgnoredMutation
    VALID_SOURCES = %w[disabled_mutator config_ignore inline_directive].freeze

    attr_reader :mutation, :source, :reason, :rule_index, :directive_line

    def self.resolve_count(ignored_count, ignored_mutations)
      resolved = ignored_count.nil? ? (ignored_mutations&.size || 0) : ignored_count
      if !ignored_mutations.nil? && ignored_mutations.size != resolved
        raise ArgumentError, "ignored_mutations size (#{ignored_mutations.size}) must match ignored_count (#{resolved})"
      end

      resolved
    end

    def initialize(mutation:, source:, reason: nil, rule_index: nil, directive_line: nil)
      unless VALID_SOURCES.include?(source)
        raise ArgumentError, "Invalid ignore source: #{source.inspect}"
      end

      validate_source_fields!(source, reason: reason, rule_index: rule_index, directive_line: directive_line)

      @mutation = mutation
      @source = source.dup.freeze
      @reason = reason ? Mutation.utf8_display(reason).freeze : nil
      @rule_index = rule_index
      @directive_line = directive_line
    end

    private

    def validate_source_fields!(source, reason:, rule_index:, directive_line:)
      case source
      when "disabled_mutator"
        validate_disabled_mutator!(reason: reason, rule_index: rule_index, directive_line: directive_line)
      when "config_ignore"
        validate_config_ignore!(reason: reason, rule_index: rule_index, directive_line: directive_line)
      when "inline_directive"
        validate_inline_directive!(reason: reason, rule_index: rule_index, directive_line: directive_line)
      end
    end

    def validate_disabled_mutator!(reason:, rule_index:, directive_line:)
      return if reason.nil? && rule_index.nil? && directive_line.nil?

      raise ArgumentError, "disabled_mutator does not accept reason, rule_index, or directive_line"
    end

    def validate_config_ignore!(reason:, rule_index:, directive_line:)
      unless rule_index.is_a?(Integer) && rule_index >= 0
        raise ArgumentError, "Invalid ignore rule_index: #{rule_index.inspect}"
      end
      return if reason.nil? && directive_line.nil?

      raise ArgumentError, "config_ignore does not accept reason or directive_line"
    end

    def validate_inline_directive!(reason:, rule_index:, directive_line:)
      unless directive_line.is_a?(Integer) && directive_line >= 1
        raise ArgumentError, "Invalid directive_line: #{directive_line.inspect}"
      end
      unless rule_index.nil?
        raise ArgumentError, "inline_directive does not accept rule_index"
      end
      return if reason.nil?
      return if reason.is_a?(String) && !reason.strip.empty?

      raise ArgumentError, "Invalid ignore reason: #{reason.inspect}"
    end
  end

  class Summary
    attr_reader :total, :killed, :survived, :timeout, :ignored, :score

    def initialize(total:, killed:, survived:, timeout:, ignored:, score:)
      @total = total
      @killed = killed
      @survived = survived
      @timeout = timeout
      @ignored = ignored
      @score = score
    end
  end

  class ListResult
    attr_reader :mutations, :ignored_count, :unmatched_id_count, :ignored_mutations

    def initialize(mutations:, ignored_count: nil, unmatched_id_count: 0, ignored_mutations: nil)
      @mutations = mutations.dup.freeze
      @ignored_count = IgnoredMutation.resolve_count(ignored_count, ignored_mutations)
      @unmatched_id_count = unmatched_id_count
      @ignored_mutations = ignored_mutations ? ignored_mutations.dup.freeze : nil
    end
  end

  class TestCommandResult
    attr_reader :test_command, :file_paths, :baseline_duration, :timeout

    def initialize(test_command:, file_paths:, baseline_duration:, timeout:)
      @test_command = test_command
      @file_paths = file_paths.dup.freeze
      @baseline_duration = baseline_duration
      @timeout = timeout
    end
  end

  class RunResult
    attr_reader :results, :ignored_count, :baseline_duration, :timeout, :file_digests, :unmatched_id_count, :ignored_mutations,
      :test_commands

    def initialize(results:, ignored_count: nil, baseline_duration: nil, timeout: nil, file_digests: {}, unmatched_id_count: 0, ignored_mutations: nil, test_commands: nil)
      @results = results.dup.freeze
      @ignored_count = IgnoredMutation.resolve_count(ignored_count, ignored_mutations)
      @baseline_duration = baseline_duration
      @timeout = timeout
      @file_digests = file_digests.dup.freeze
      @unmatched_id_count = unmatched_id_count
      @ignored_mutations = ignored_mutations ? ignored_mutations.dup.freeze : nil
      @test_commands = test_commands ? test_commands.dup.freeze : nil
    end

    def summary
      killed = @results.count(&:killed?)
      survived = @results.count(&:survived?)
      timeout_count = @results.count(&:timeout?)
      total = @results.size
      score = total.zero? ? 100.0 : ((killed + timeout_count).to_f / total * 100.0).round(2).to_f

      Summary.new(
        total: total,
        killed: killed,
        survived: survived,
        timeout: timeout_count,
        ignored: @ignored_count,
        score: score
      )
    end

    def unresolved_results
      @results.select { |result| result.survived? || result.timeout? }
    end

    def passed?
      @results.none?(&:survived?)
    end
  end
end
