# frozen_string_literal: true

module Rbymtnts
  # The longest baseline duration of each test command, shared by the workers.
  class BaselineDurations
    def initialize
      @mutex = Mutex.new
      @durations = {} #: Hash[String, Float]
    end

    def record(test_command, duration)
      @mutex.synchronize do
        @durations[test_command] = [@durations.fetch(test_command, 0.0), duration].max
      end
    end

    def fetch(test_command)
      @mutex.synchronize { @durations.fetch(test_command) }
    end

    def longest
      @mutex.synchronize { @durations.values.max || 0.0 }
    end

    def size
      @mutex.synchronize { @durations.size }
    end
  end
end
