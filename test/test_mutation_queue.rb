# frozen_string_literal: true

require "test_helper"

class TestMutationQueue < Minitest::Test
  FakeMutation = Struct.new(:file_path, :label)

  def test_assigns_every_command_once_and_gives_every_worker_a_command
    assert_equal [%w[a c], %w[b]], Rbymtnts::MutationQueue.assign_commands(%w[a b c], 2)
    assert_equal [%w[a], %w[b], %w[a]], Rbymtnts::MutationQueue.assign_commands(%w[a b], 3)
    assert_equal [%w[a], %w[a]], Rbymtnts::MutationQueue.assign_commands(%w[a], 2)
  end

  def test_drains_assigned_commands_in_order_before_sharing_the_longest_remaining_one
    queue = build_queue({"a" => 1, "b" => 2, "c" => 1, "d" => 4}, [%w[a c], %w[b], %w[d]])

    assert_equal [0, "a0", "a"], pop(queue, 0)
    assert_equal [3, "c0", "c"], pop(queue, 0)
    assert_equal [4, "d0", "d"], pop(queue, 0)
    assert_equal [5, "d1", "d"], pop(queue, 0)
    assert_equal [1, "b0", "b"], pop(queue, 1)
  end

  def test_shares_commands_with_one_mutation_while_others_remain
    queue = build_queue({"a" => 1, "b" => 1, "c" => 1, "d" => 1}, [%w[a c d], %w[b]])

    assert_equal %w[b0 a0 c0], Array.new(3) { pop(queue, 1)[1] }
    assert_nil queue.pop(1)
    assert_equal [3, "d0", "d"], pop(queue, 0)
  end

  def test_leaves_the_very_last_mutation_to_its_assigned_worker
    queue = build_queue({"a" => 1, "b" => 1}, [%w[a], %w[b]])

    assert_equal [0, "a0", "a"], pop(queue, 0)
    assert_nil queue.pop(0)
    assert_equal [1, "b0", "b"], pop(queue, 1)
    assert_nil queue.pop(1)
  end

  def test_a_worker_keeps_a_shared_command_until_its_last_mutation
    queue = build_queue({"a" => 1, "b" => 2}, [%w[a], %w[b]])

    assert_equal %w[a0 b0 b1], Array.new(3) { pop(queue, 0)[1] }
    assert_nil queue.pop(0)
  end

  def test_sharing_does_not_change_the_given_assignments
    assignments = [%w[a], %w[b]]
    queue = build_queue({"a" => 1, "b" => 2}, assignments)
    2.times { queue.pop(0) }

    assert_equal [%w[a], %w[b]], assignments
  end

  def test_clear_discards_all_pending_mutations
    queue = build_queue({"a" => 2, "b" => 2}, [%w[a], %w[b]])
    queue.clear

    assert_nil queue.pop(0)
    assert_nil queue.pop(1)
  end

  private

  def build_queue(counts, assignments)
    mutations = counts.flat_map { |command, count| Array.new(count) { |i| FakeMutation.new("#{command}.rb", "#{command}#{i}") } }
    Rbymtnts::MutationQueue.new(mutations, counts.keys.to_h { |command| ["#{command}.rb", command] }, assignments)
  end

  def pop(queue, worker_index)
    index, mutation, command = queue.pop(worker_index)
    [index, mutation.label, command]
  end
end
