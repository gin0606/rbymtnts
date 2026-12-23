# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module RescueRemoval
      include LayoutKeeping
      include ProgramHeredocs

      private

      def crosses_heredoc?(del_loc, owner_loc, heredocs)
        if heredocs
          deletes_heredoc_closing?(del_loc, heredocs)
        else
          del_loc.start_line != del_loc.end_line && heredoc_opened_before?(owner_loc, del_loc.start_offset)
        end
      end
    end
  end
end
