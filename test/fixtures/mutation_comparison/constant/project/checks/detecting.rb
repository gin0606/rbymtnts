# frozen_string_literal: true

require "feature_flag"

abort "expected FeatureFlag::ENABLED to be true, got #{FeatureFlag::ENABLED.inspect}" unless FeatureFlag::ENABLED == true
