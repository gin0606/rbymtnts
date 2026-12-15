# frozen_string_literal: true

require "wait_config"

abort "expected :ready" unless WaitConfig::STATUS == :ready
