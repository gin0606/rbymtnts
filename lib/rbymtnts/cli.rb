# frozen_string_literal: true

require "optparse"

module Rbymtnts
  class CLI
    EXIT_OK = 0
    EXIT_UNRESOLVED = 1
    EXIT_ERROR = 2
    EXIT_BROKEN_PIPE = 128 + (Signal.list["PIPE"] || 13)

    class BrokenPipeError < StandardError
    end
    private_constant :BrokenPipeError

    class Options
      attr_reader :config_path, :test_command, :jobs, :timeout, :format, :include_output, :show_ignored, :output_jsonl,
        :only_ids_file, :list, :base, :uncommitted, :paths, :early_output

      def initialize(config_path:, test_command:, jobs:, timeout:, format:, include_output:, show_ignored:, output_jsonl:, only_ids_file:, list:, base:, uncommitted:, paths:, early_output:)
        @config_path = config_path
        @test_command = test_command
        @jobs = jobs
        @timeout = timeout
        @format = format
        @include_output = include_output
        @show_ignored = show_ignored
        @output_jsonl = output_jsonl
        @only_ids_file = only_ids_file
        @list = list
        @base = base
        @uncommitted = uncommitted
        @paths = paths
        @early_output = early_output
      end
    end

    def self.run(argv, stdin: $stdin, stdout: $stdout, stderr: $stderr, root: Dir.pwd)
      new(stdin: stdin, stdout: stdout, stderr: stderr, root: root).run(argv)
    end

    def initialize(stdin: $stdin, stdout: $stdout, stderr: $stderr, root: Dir.pwd)
      @stdin = stdin
      @stdout = stdout
      @stderr = stderr
      @root = root
    end

    def run(argv)
      parsed = parse_options(argv)
      if parsed.early_output
        write_stdout(parsed.early_output)
        return EXIT_OK
      end

      config = Config.load(
        root: @root,
        config_path: parsed.config_path,
        test_command: parsed.test_command,
        jobs: parsed.jobs,
        timeout: parsed.timeout,
        format: parsed.format || Config::DEFAULT_FORMAT,
        include_output: parsed.include_output,
        show_ignored: parsed.show_ignored,
        output_jsonl: parsed.output_jsonl,
        only_ids_file: parsed.only_ids_file,
        stdin: @stdin,
        paths: parsed.paths.empty? ? nil : parsed.paths, # rbymtnts:disable conditional -- false branch equivalent: Config.resolve_paths treats [] and nil identically
        list: parsed.list,
        base: parsed.base,
        uncommitted: parsed.uncommitted
      )
      execute(config)
    rescue InterruptedError => e
      e.exit_status
    rescue BrokenPipeError
      EXIT_BROKEN_PIPE
    rescue => e
      @stderr.puts("Error: #{e.message}")
      EXIT_ERROR
    end

    private

    def execute(config)
      progress = config.list? ? nil : Reporter::Progress.new(@stderr) # rbymtnts:disable conditional -- false branch equivalent: Runner#list never emits progress
      runner = Runner.new(config: config, root: @root, progress: progress)
      reporter = build_reporter(config.format)

      if config.list?
        list_result = runner.list
        emit_unmatched_ids_warning(list_result.unmatched_id_count)
        write_stdout(
          reporter.format_list(
            list_result.mutations,
            ignored_count: list_result.ignored_count,
            ignored_mutations: list_result.ignored_mutations
          )
        )
        return EXIT_OK
      end

      run_result = runner.run { |unmatched_count| emit_unmatched_ids_warning(unmatched_count) }
      write_stdout(reporter.format(run_result))
      emit_timeout_warning(run_result.summary.timeout)
      run_result.passed? ? EXIT_OK : EXIT_UNRESOLVED
    end

    def write_stdout(content)
      stdout = @stdout
      stdout.write(content)
      case stdout
      when IO
        stdout.flush
      end
    rescue Errno::EPIPE
      raise BrokenPipeError
    end

    def emit_unmatched_ids_warning(unmatched_count)
      return if unmatched_count.zero?

      noun = (unmatched_count == 1) ? "1 mutation ID" : "#{unmatched_count} mutation IDs"
      @stderr.puts("Warning: #{noun} from --only-ids-file did not match any active mutation.")
    rescue IOError, SystemCallError
      nil
    end

    def emit_timeout_warning(timeout_count)
      return if timeout_count.zero?

      noun = (timeout_count == 1) ? "1 mutation timed out and was" : "#{timeout_count} mutations timed out and were"
      @stderr.puts(
        "Warning: #{noun} counted as detected. " \
        "If unexpected, re-run with a higher --timeout to check for surviving mutations."
      )
    rescue IOError, SystemCallError
      nil
    end

    def build_reporter(format)
      case format
      when "json"
        Reporter::Json.new
      else
        Reporter::Text.new
      end
    end

    def parse_options(argv)
      config_path = nil #: String?
      test_command = nil #: String?
      raw_jobs = nil #: String?
      timeout = nil #: Float?
      raw_format = nil #: String?
      include_output = false
      show_ignored = false
      output_jsonl = nil #: String?
      raw_only_ids_file = nil #: String?
      list = false
      base = nil #: String?
      uncommitted = false
      early_output = nil #: String?

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: rbymtnts [options] [PATH ...]"

        opts.on("-c", "--config PATH", "Path to configuration file (default: #{Config::DEFAULT_CONFIG_FILE})") do |path|
          config_path = path
        end

        opts.on("--test-command COMMAND", "Command to run tests") do |command|
          test_command = command
        end

        opts.on("-j", "--jobs N", "Number of parallel workers (default: #{Config::DEFAULT_JOBS})") do |value|
          raw_jobs = value
        end

        opts.on("--timeout SECONDS", "Timeout in seconds per mutant") do |value|
          timeout = parse_timeout(value)
        end

        opts.on("--format FORMAT", "Output format: text or json (default: #{Config::DEFAULT_FORMAT})") do |value|
          raw_format = value
        end

        opts.on("--include-output", "Include truncated stdout/stderr excerpts in JSON/JSONL output") do
          include_output = true
        end

        opts.on("--show-ignored", "Include ignored mutation details in JSON output") do
          show_ignored = true
        end

        opts.on("--output-jsonl PATH", "Write streaming JSONL mutation results to PATH") do |path|
          output_jsonl = path
        end

        opts.on("--only-ids-file PATH", "Filter mutations to IDs listed in PATH (one per line, '-' for stdin)") do |path|
          raw_only_ids_file = path
        end

        opts.on("--base REF", "Mutate only lines changed since merge-base with REF (including uncommitted and untracked)") do |ref|
          base = ref
        end

        opts.on("--uncommitted", "Mutate only uncommitted changes (staged, unstaged, untracked)") do
          uncommitted = true
        end

        opts.on("--list", "List generated mutations without running tests") do
          list = true
        end

        opts.on("-v", "--version", "Show version") do
          early_output ||= "rbymtnts #{Rbymtnts::VERSION}\n"
        end

        opts.on("-h", "--help", "Show this help message") do
          early_output ||= opts.to_s
        end
      end

      paths = parser.parse(argv.dup)
      jobs = nil #: Integer?
      format = nil #: String?
      only_ids_file = nil #: String?
      if early_output.nil?
        format = Config.validate_format(raw_format) unless raw_format.nil?
        Config.validate_option_combinations(
          base: base,
          uncommitted: uncommitted,
          list: list,
          output_jsonl: output_jsonl,
          format: format || Config::DEFAULT_FORMAT,
          show_ignored: show_ignored
        )
        jobs = parse_jobs(raw_jobs) unless raw_jobs.nil?
        only_ids_file = Config.validate_only_ids_file(raw_only_ids_file)
      end

      Options.new(
        config_path: config_path,
        test_command: test_command,
        jobs: jobs,
        timeout: timeout,
        format: format,
        include_output: include_output,
        show_ignored: show_ignored,
        output_jsonl: output_jsonl,
        only_ids_file: only_ids_file,
        list: list,
        base: base,
        uncommitted: uncommitted,
        paths: paths,
        early_output: early_output
      )
    end

    def parse_jobs(value)
      parsed = Integer(value, 10)
      unless parsed >= 1
        raise ConfigError, "jobs must be an integer >= 1: #{value}"
      end

      parsed
    rescue ArgumentError, TypeError
      raise ConfigError, "jobs must be an integer >= 1: #{value}"
    end

    def parse_timeout(value)
      parsed = Float(value)
      unless parsed.finite? && parsed > 0
        raise ConfigError, "timeout must be a positive number: #{value}"
      end

      parsed
    rescue ArgumentError, TypeError
      raise ConfigError, "timeout must be a positive number: #{value}"
    end
  end
end
