# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class TimeDirection
      NAME = "time_direction"

      REPLACEMENTS = {
        ago: "from_now",
        from_now: "ago",
        beginning_of_day: "end_of_day",
        end_of_day: "beginning_of_day",
        beginning_of_week: "end_of_week",
        end_of_week: "beginning_of_week",
        beginning_of_month: "end_of_month",
        end_of_month: "beginning_of_month",
        beginning_of_year: "end_of_year",
        end_of_year: "beginning_of_year"
      }.freeze

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::CallNode)
        return [] unless !node.receiver.nil? && node.arguments.nil? && node.block.nil?

        target = REPLACEMENTS[node.name]
        return [] unless target

        message_loc = node.message_loc
        return [] if message_loc.nil? # rbymtnts:disable conditional -- Steep type narrowing (named CallNode always has message_loc)

        [[message_loc, target]]
      end
    end
  end
end
