# frozen_string_literal: true

module Rbymtnts
  module Mutators
    class RailsPersistence
      include CallNameSwap

      NAME = "rails_persistence"

      REPLACEMENTS = {
        save!: "save",
        create!: "create",
        update!: "update",
        destroy!: "destroy",
        find_or_create_by!: "find_or_create_by",
        create_or_find_by!: "create_or_find_by",
        first_or_create!: "first_or_create"
      }.freeze

      # Bytes that would join the shortened name into a different token once the `!` is gone
      # (`save!if x` -> `saveif x`, `save!?a` -> `save?a`, `save!!a` -> `save!a`).
      FUSING_BYTE = /\A[A-Za-z0-9_?!\x80-\xFF]\z/n

      def name
        NAME
      end

      def mutate(node)
        candidates = mutate_call_name(node, REPLACEMENTS)
        return [] unless node.is_a?(Prism::CallNode)

        candidates.map do |location, replacement|
          # Unlike the bang name, a bare non-bang name reads a local variable of that name when one is
          # in scope (`def a(save) = save!` -> `save`, `save! -1` -> `save - 1`), so the call keeps an
          # explicit receiver unless parentheses already make it a call.
          replacement = "self.#{replacement}" if node.receiver.nil? && node.opening_loc.nil?
          next_byte = location.copy(start_offset: location.end_offset, length: 1).slice.b
          [location, FUSING_BYTE.match?(next_byte) ? "#{replacement} " : replacement]
        end
      end
    end
  end
end
