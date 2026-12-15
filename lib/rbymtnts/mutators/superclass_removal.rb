# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class SuperclassRemoval
      include ClassDeclaration

      NAME = "superclass_removal"

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::ClassNode)

        superclass = node.superclass
        return [] if superclass.nil? || contains_heredoc?(superclass)

        start_offset = node.constant_path.location.end_offset
        end_offset = superclass.location.end_offset
        location = node.location.copy(start_offset: start_offset, length: end_offset - start_offset)
        [[location, ""]]
      end
    end
  end
end
