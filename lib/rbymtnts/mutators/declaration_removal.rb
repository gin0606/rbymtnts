# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class DeclarationRemoval
      include ClassDeclaration

      NAME = "declaration_removal"
      TARGET_NAMES = %i[alias_method delegate].freeze

      def name
        NAME
      end

      def mutate(node)
        mutate_declaration_removals(node, TARGET_NAMES)
      end
    end
  end
end
