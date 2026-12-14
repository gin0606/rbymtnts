# frozen_string_literal: true

require "optparse"

module Rbymtnts
  class CLI
    EXIT_OK = 0
    EXIT_UNRESOLVED = 1
    EXIT_ERROR = 2

    class Options
      attr_reader :config_path, :test_command, :timeout, :list, :base, :uncommitted, :paths, :early_output

      def initialize(config_path:, test_command:, timeout:, list:, base:, uncommitted:, paths:, early_output:)
        @config_path = config_path
        @test_command = test_command
        @timeout = timeout
        @list = list
        @base = base
        @uncommitted = uncommitted
        @paths = paths
        @early_output = early_output
      end
    end

    def self.run(argv, stdout: $stdout, stderr: $stderr, root: Dir.pwd)
      new(stdout: stdout, stderr: stderr, root: root).run(argv)
    end

    def initialize(stdout: $stdout, stderr: $stderr, root: Dir.pwd)
      @stdout = stdout
      @stderr = stderr
      @root = root
    end

    def run(argv)
      parsed = parse_options(argv)
      if parsed.early_output
        @stdout.write(parsed.early_output)
        return EXIT_OK
      end

      config = Config.load(
        root: @root,
        config_path: parsed.config_path,
        test_command: parsed.test_command,
        timeout: parsed.timeout,
        paths: parsed.paths.empty? ? nil : parsed.paths,
        list: parsed.list,
        base: parsed.base,
        uncommitted: parsed.uncommitted
      )
      execute(config)
    rescue => e
      @stderr.puts("Error: #{e.message}")
      EXIT_ERROR
    end

    private

    def execute(config)
      runner = Runner.new(config: config, root: @root)
      reporter = Reporter::Text.new

      if config.list?
        list_result = runner.list
        @stdout.write(reporter.format_list(list_result.mutations, ignored_count: list_result.ignored_count))
        return EXIT_OK
      end

      run_result = runner.run
      @stdout.write(reporter.format(run_result))
      run_result.passed? ? EXIT_OK : EXIT_UNRESOLVED
    end

    def parse_options(argv)
      config_path = nil #: String?
      test_command = nil #: String?
      timeout = nil #: Float?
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

        opts.on("--timeout SECONDS", "Timeout in seconds per mutant") do |value|
          timeout = parse_timeout(value)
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
      if early_output.nil? && !base.nil? && uncommitted
        raise ConfigError, "Cannot specify both --base and --uncommitted"
      end

      Options.new(
        config_path: config_path,
        test_command: test_command,
        timeout: timeout,
        list: list,
        base: base,
        uncommitted: uncommitted,
        paths: paths,
        early_output: early_output
      )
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
