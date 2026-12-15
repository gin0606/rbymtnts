# frozen_string_literal: true

require "boot_support"

class BootConfig
  extend BootSupport

  require_boot_ready ready: false
end
