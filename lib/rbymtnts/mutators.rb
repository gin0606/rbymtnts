# frozen_string_literal: true

module Rbymtnts
  module Mutators
    NAMES = [
      Boolean::NAME,
      Conditional::NAME,
      Logical::NAME,
      Comparison::NAME,
      Arithmetic::NAME,
      MethodBody::NAME,
      MethodCall::NAME,
      SafeNavigation::NAME
    ].freeze
  end
end
