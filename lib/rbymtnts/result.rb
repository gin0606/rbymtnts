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
    attr_reader :mutations, :ignored_count, :unmatched_id_count

    def initialize(mutations:, ignored_count: 0, unmatched_id_count: 0)
      @mutations = mutations.dup.freeze
      @ignored_count = ignored_count
      @unmatched_id_count = unmatched_id_count
    end
  end

  class RunResult
    attr_reader :results, :ignored_count, :baseline_duration, :timeout, :file_digests, :unmatched_id_count

    def initialize(results:, ignored_count: 0, baseline_duration: nil, timeout: nil, file_digests: {}, unmatched_id_count: 0)
      @results = results.dup.freeze
      @ignored_count = ignored_count
      @baseline_duration = baseline_duration
      @timeout = timeout
      @file_digests = file_digests.dup.freeze
      @unmatched_id_count = unmatched_id_count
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
