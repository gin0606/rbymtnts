# frozen_string_literal: true

require "collection_extensions"

value = CollectionExtensions.extension_for(:items).active?
abort "expected active? to return boolean, got #{value.inspect}" unless [true, false].include?(value)
