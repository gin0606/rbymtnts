# frozen_string_literal: true

require_relative "rbymtnts/version"

module Rbymtnts
  class Error < StandardError; end

  class ConfigError < Error; end

  class BaselineError < Error; end

  class ExecutionError < Error; end
end

require_relative "rbymtnts/config"
require_relative "rbymtnts/path_matcher"
require_relative "rbymtnts/file_finder"
require_relative "rbymtnts/mutation"
require_relative "rbymtnts/mutators/boolean"
require_relative "rbymtnts/mutators/conditional"
require_relative "rbymtnts/generator"
require_relative "rbymtnts/workspace"
require_relative "rbymtnts/command_runner"
require_relative "rbymtnts/result"
require_relative "rbymtnts/runner"
require_relative "rbymtnts/reporter/text"
require_relative "rbymtnts/cli"
