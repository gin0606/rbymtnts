# frozen_string_literal: true

require "feature_flag"

abort "expected FeatureFlag::ENABLED to be boolean" unless [true, false].include?(FeatureFlag::ENABLED)
