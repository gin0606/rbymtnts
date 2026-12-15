# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class MixinRemoval
      include ClassDeclaration

      NAME = "mixin_removal"
      TARGET_NAMES = %i[include extend prepend].freeze

      def name
        NAME
      end

      def mutate(node)
        mutate_declaration_removals(node, TARGET_NAMES)
      end
    end
  end
end
