# frozen_string_literal: true

module WaitSupport
  def configure_fast_boot(fast:)
    sleep 10 unless fast
    :ready
  end
end
