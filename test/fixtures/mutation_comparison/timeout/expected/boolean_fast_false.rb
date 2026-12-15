# frozen_string_literal: true

require "wait_support"

class WaitConfig
  extend WaitSupport

  STATUS = configure_fast_boot(fast: false)
end
