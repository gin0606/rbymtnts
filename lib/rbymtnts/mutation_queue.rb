# frozen_string_literal: true

module Rbymtnts
  # Hands out mutations so that each worker sticks to the test commands it has already run a baseline for.
  class MutationQueue
    # Every command goes to at least one worker, and every worker gets at least one command.
    def self.assign_commands(commands, worker_count)
      assignments = Array.new(worker_count) { [] } #: Array[Array[String]]
      [commands.size, worker_count].max.times do |idx|
        assignments[idx % worker_count] << commands[idx % commands.size]
      end
      assignments
    end

    def initialize(mutations, command_by_file, assignments)
      @mutex = Mutex.new
      @assignments = assignments.map(&:dup)
      @pending = {} #: Hash[String, Array[[Integer, Mutation]]]
      mutations.each_with_index do |mutation, index|
        (@pending[command_by_file.fetch(mutation.file_path)] ||= []) << [index, mutation]
      end
    end

    # Returns [index, mutation, command]. The command may be one the worker has not run yet.
    def pop(worker_index)
      @mutex.synchronize do
        assigned = @assignments.fetch(worker_index)
        command = assigned.find { |candidate| @pending.fetch(candidate).any? } || command_to_share
        next if command.nil?

        assigned << command unless assigned.include?(command)
        item = @pending.fetch(command).shift
        item && [item[0], item[1], command]
      end
    end

    def clear
      @mutex.synchronize { @pending.each_value(&:clear) }
    end

    private

    # The very last mutation is left to a worker that has already run its command:
    # helping would only add a baseline run.
    def command_to_share
      return nil if @pending.sum { |_, items| items.size } <= 1

      @pending.max_by { |_, items| items.size }&.first
    end
  end
end
