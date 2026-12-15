# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
$LOAD_PATH.unshift File.expand_path(__dir__)

require "minitest"

SLOW_TEST_FILES = %w[
  test_cli.rb
  test_command_runner.rb
  test_git_diff.rb
  test_runner.rb
].freeze

# Run TestCommandRunner before TestCLI/TestRunner so CommandRunner mutations
# fail fast without compounding kill_grace delays across higher-level tests.
SLOW_TEST_CLASSES = %w[
  TestGitDiff
  TestCommandRunner
  TestCLI
  TestRunner
].freeze

test_files = Dir.glob(File.expand_path("test_*.rb", __dir__))
  .reject { |path| File.basename(path).start_with?("test_e2e_") }
  .sort
fast_files, slow_files = test_files.partition { |path| !SLOW_TEST_FILES.include?(File.basename(path)) }

module Minitest
  def self.autorun
  end
end

(fast_files + slow_files).each { |path| require path }

class FailFastAbort < StandardError
end

class FailFastReporter < Minitest::AbstractReporter
  def record(result)
    return if result.passed? || result.skipped?

    warn result
    raise FailFastAbort
  end
end

ordered_suites = Minitest::Runnable.runnables.sort_by do |klass|
  slow_idx = SLOW_TEST_CLASSES.index(klass.name)
  slow_idx ? [1, slow_idx] : [0, klass.name.to_s]
end

reporter = Minitest::CompositeReporter.new
reporter << FailFastReporter.new
options = {seed: 1, io: $stdout}
Minitest.seed = 1
srand 1

passed = true
begin
  ordered_suites.each do |suite|
    suite.run_suite(reporter, options)
  end
rescue FailFastAbort
  passed = false
end

exit(passed ? 0 : 1)
