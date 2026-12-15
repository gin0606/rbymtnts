# frozen_string_literal: true

require "policy"

abort "expected strict_mode to be boolean" unless [true, false].include?(Policy.option_enabled?(:strict_mode))
