# frozen_string_literal: true

module Rbymtnts
  class Runner
    AUTO_TIMEOUT_MULTIPLIER = 5.0
    MIN_AUTO_TIMEOUT = 30.0

    def initialize(config:, root: Dir.pwd, generator: Generator.new, command_runner: CommandRunner.new)
      @config = config
      @root = File.expand_path(root)
      @generator = generator
      @command_runner = command_runner
    end

    def list
      _sources, mutations, ignored_count = discover_mutations
      ListResult.new(mutations: mutations, ignored_count: ignored_count)
    end

    def run
      test_command = @config.test_command
      raise ConfigError, "test_command is required" if test_command.nil?

      sources, mutations, ignored_count = discover_mutations
      if mutations.empty?
        return RunResult.new(results: [], ignored_count: ignored_count, baseline_duration: nil, timeout: @config.timeout)
      end

      Workspace.open(@root, copy_exclude: @config.copy_exclude) do |workspace|
        baseline = run_baseline(test_command, workspace)
        effective_timeout = compute_timeout(baseline.duration)
        results = mutations.map do |mutation|
          run_mutation(mutation, sources.fetch(mutation.file_path), test_command, workspace, effective_timeout)
        end

        RunResult.new(
          results: results,
          ignored_count: ignored_count,
          baseline_duration: baseline.duration,
          timeout: effective_timeout
        )
      end
    end

    private

    def discover_mutations
      diff = collect_git_diff
      files = FileFinder.new(
        root: @root,
        paths: @config.paths,
        exclude: @config.exclude,
        copy_exclude: @config.copy_exclude
      ).find
      files = files.select { |rel_path| diff.include_file?(rel_path) } if diff

      sources = {} #: Hash[String, String]
      mutations = [] #: Array[Mutation]
      ignored_count = 0

      files.each do |rel_path|
        source_bytes = File.binread(File.join(@root, rel_path))
        sources[rel_path] = source_bytes
        directives = CommentDirectives.parse(source_bytes, file_path: rel_path)
        ranges = diff&.ranges_for(rel_path)
        line_ranges = ranges.is_a?(Array) ? ranges : nil

        active, file_ignored = @generator.generate_filtered(rel_path, source_bytes, line_ranges: line_ranges) do |mutation|
          @config.ignored?(mutation) || directives.ignored?(mutation)
        end

        mutations.concat(active)
        ignored_count += file_ignored
      end

      [sources, mutations, ignored_count]
    end

    def collect_git_diff
      return nil unless @config.diff_mode?

      GitDiff.new(root: @root).collect(base: @config.base, uncommitted: @config.uncommitted?)
    end

    def run_baseline(test_command, workspace)
      result = @command_runner.run(test_command, chdir: workspace.dir, timeout: @config.timeout)
      return result if result.success?

      reason = if result.timed_out?
        "timed out after #{@config.timeout}s"
      elsif result.termsig
        "terminated by signal #{result.termsig}"
      else
        "exited with status #{result.exit_status.inspect}"
      end

      details = [result.stderr.strip, result.stdout.strip].reject(&:empty?).join("\n")
      message = "Baseline test command failed (#{reason}): #{test_command}"
      message = "#{message}\n#{details}" unless details.empty?
      raise BaselineError, message
    end

    def compute_timeout(baseline_duration)
      @config.timeout || [baseline_duration * AUTO_TIMEOUT_MULTIPLIER, MIN_AUTO_TIMEOUT].max
    end

    def run_mutation(mutation, source_bytes, test_command, workspace, timeout)
      mutated_bytes = mutation.apply(source_bytes)
      cmd_result = workspace.with_mutation(mutation.file_path, mutated_bytes) do
        @command_runner.run(test_command, chdir: workspace.dir, timeout: timeout)
      end

      MutationResult.new(
        mutation: mutation,
        status: classify(cmd_result),
        duration: cmd_result.duration
      )
    end

    def classify(cmd_result)
      if cmd_result.timed_out?
        :timeout
      elsif cmd_result.success?
        :survived
      else
        :killed
      end
    end
  end
end
