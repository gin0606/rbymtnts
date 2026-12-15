# frozen_string_literal: true

module BootSupport
  def require_boot_ready(ready:)
    require "rbymtnts_missing_boot_dependency" unless ready
  end
end
