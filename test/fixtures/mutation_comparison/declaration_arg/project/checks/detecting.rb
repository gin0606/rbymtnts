# frozen_string_literal: true

require "policy"

abort "expected strict_mode enabled" unless Policy.option_enabled?(:strict_mode) == true
