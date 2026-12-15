# frozen_string_literal: true

module DeclarativeConfig
  def option(name, enabled:)
    @options ||= {}
    @options[name] = enabled
  end

  def option_enabled?(name)
    @options.fetch(name)
  end
end
