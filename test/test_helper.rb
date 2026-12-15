# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "rbymtnts"

require "minitest/autorun"
require "open3"
require "tmpdir"

module GitTestHelper
  GIT_ENV_DELETE_KEYS = %w[
    GIT_DIR
    GIT_WORK_TREE
    GIT_INDEX_FILE
    GIT_OBJECT_DIRECTORY
    GIT_ALTERNATE_OBJECT_DIRECTORIES
    GIT_COMMON_DIR
    GIT_SUPER_PREFIX
    GIT_PREFIX
    GIT_CONFIG_SYSTEM
    GIT_CONFIG_COUNT
    GIT_CONFIG_PARAMETERS
    GIT_DIFF_OPTS
    LANGUAGE
  ].freeze

  def with_clean_git_env
    overrides = {
      "GIT_CONFIG_GLOBAL" => File::NULL,
      "GIT_CONFIG_NOSYSTEM" => "1",
      "GIT_CEILING_DIRECTORIES" => File.realpath(Dir.tmpdir),
      "LC_ALL" => "C"
    }
    all_keys = GIT_ENV_DELETE_KEYS + overrides.keys
    saved = all_keys.each_with_object({}) { |key, map| map[key] = ENV[key] if ENV.key?(key) }
    GIT_ENV_DELETE_KEYS.each { |key| ENV.delete(key) }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    all_keys.each do |key|
      if saved.key?(key)
        ENV[key] = saved[key]
      else
        ENV.delete(key)
      end
    end
  end

  def run_git!(dir, *args)
    stdout, stderr, status = Open3.capture3("git", "-C", dir, *args)
    raise "git #{args.join(" ")} failed (exit #{status.exitstatus}): #{stderr}" unless status.success?

    stdout
  end

  def init_git_repo(dir)
    run_git!(dir, "init", "-b", "main")
    run_git!(dir, "config", "user.email", "test@example.com")
    run_git!(dir, "config", "user.name", "Test User")
    run_git!(dir, "config", "commit.gpgsign", "false")
    run_git!(dir, "config", "tag.gpgsign", "false")
    run_git!(dir, "config", "core.autocrlf", "false")
    run_git!(dir, "config", "core.excludesFile", File::NULL)
    run_git!(dir, "config", "core.attributesFile", File::NULL)
  end
end

module ProcessTestHelper
  def process_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  def wait_until_process_exits(pid, timeout: 0.5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while process_alive?(pid)
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return false if remaining <= 0

      sleep([remaining, 0.02].min)
    end
    true
  end
end
