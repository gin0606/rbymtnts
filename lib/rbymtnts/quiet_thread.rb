# frozen_string_literal: true

module Rbymtnts
  # Starts threads whose exceptions reach the thread that joins them instead of being printed to stderr.
  module QuietThread
    def self.start
      Thread.new do
        Thread.current.report_on_exception = false
        yield
      end
    end
  end
end
