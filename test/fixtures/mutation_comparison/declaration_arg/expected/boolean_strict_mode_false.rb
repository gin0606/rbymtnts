# frozen_string_literal: true

require "declarative_config"

class Policy
  extend DeclarativeConfig

  option :strict_mode, enabled: false
end
