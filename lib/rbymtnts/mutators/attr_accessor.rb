# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class AttrAccessor
      include ClassDeclaration

      NAME = "attr_accessor"
      TARGET_NAMES = %i[attr_reader attr_writer attr_accessor].freeze
      ACCESSOR_REPLACEMENTS = %w[attr_reader attr_writer].freeze

      def name
        NAME
      end

      def mutate(node)
        mutations = [] #: Array[[Prism::Location, String]]
        class_body_declarations(node, TARGET_NAMES).each do |stmt|
          mutations << [stmt.location, ""] unless contains_heredoc?(stmt)

          next unless stmt.name == :attr_accessor

          message_loc = stmt.message_loc
          next if message_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (named CallNode always has message_loc)

          ACCESSOR_REPLACEMENTS.each do |replacement|
            mutations << [message_loc, replacement]
          end
        end
        mutations
      end
    end
  end
end
