# frozen_string_literal: true

require "collection_extensions"

value = CollectionExtensions.extension_for(:items).active?
abort "expected active? to be true, got #{value.inspect}" unless value == true
