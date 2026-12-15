# frozen_string_literal: true

require "extension_registry"

class CollectionExtensions
  extend ExtensionRegistry

  define_extension :items do
    def active?
      true
    end
  end
end
