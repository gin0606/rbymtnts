# frozen_string_literal: true

module ExtensionRegistry
  def define_extension(name, &block)
    mod = Module.new(&block)
    @extensions ||= {}
    @extensions[name] = mod
  end

  def extension_for(name)
    Object.new.extend(@extensions.fetch(name))
  end
end
