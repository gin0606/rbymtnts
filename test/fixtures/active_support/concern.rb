# frozen_string_literal: true

# Minimal stand-in for ActiveSupport::Concern with the same included/class_methods behavior,
# so that end-to-end tests can load concerns without depending on Rails.
module ActiveSupport
  module Concern
    def append_features(base)
      super
      base.extend const_get(:ClassMethods) if const_defined?(:ClassMethods, false)
      base.class_eval(&@_included_block) if instance_variable_defined?(:@_included_block)
    end

    def included(base = nil, &block)
      if base.nil?
        @_included_block = block
      else
        super
      end
    end

    def class_methods(&block)
      mod = const_defined?(:ClassMethods, false) ? const_get(:ClassMethods) : const_set(:ClassMethods, Module.new)
      mod.module_eval(&block)
    end
  end
end
