# frozen_string_literal: true

require "test_helper"

class TestWorkerGroup < Minitest::Test
  def setup
    @aborts = Thread::Queue.new
    @group = Rbymtnts::WorkerGroup.new(on_abort: -> { @aborts << true })
  end

  def test_waits_for_every_worker_without_aborting
    finished = Thread::Queue.new
    @group.run(3) do |index|
      sleep 0.05
      finished << [index, Thread.current]
    end

    indexes, threads = Array.new(finished.size) { finished.pop }.transpose
    assert_equal [0, 1, 2], indexes.sort
    assert_equal 3, threads.uniq.size
    assert_equal 0, @aborts.size
    refute_predicate @group, :stopping?
    assert_nil @group.raise_failure
  end

  def test_keeps_the_first_error_and_aborts_once
    [RuntimeError, NotImplementedError].each do |error_class|
      setup
      run_one_after_another(
        -> { raise error_class, "first" },
        -> {
          assert_predicate @group, :stopping?
          assert_equal 1, @aborts.size
          raise error_class, "second"
        }
      )

      assert_equal 1, @aborts.size
      assert_equal "first", assert_raises(error_class) { @group.raise_failure }.message
    end
  end

  def test_keeps_the_first_interruption_and_stops_without_aborting
    run_one_after_another(
      -> { raise Rbymtnts::InterruptedError.new("TERM") },
      -> {
        assert_predicate @group, :stopping?
        raise Rbymtnts::InterruptedError.new("INT")
      }
    )

    assert_equal 0, @aborts.size
    assert_equal "TERM", assert_raises(Rbymtnts::InterruptedError) { @group.raise_failure }.signal_name
  end

  def test_an_error_takes_precedence_over_an_interruption_in_either_order
    failures = [-> { raise "failed" }, -> { raise Rbymtnts::InterruptedError.new("TERM") }]
    [failures, failures.reverse].each do |actions|
      setup
      run_one_after_another(*actions)

      assert_equal 1, @aborts.size
      assert_equal "failed", assert_raises(RuntimeError) { @group.raise_failure }.message
    end
  end

  def test_an_exception_that_ends_a_worker_thread_aborts_once_and_is_raised_after_the_others_end
    stopping = nil
    aborts = nil
    finished = false
    error = assert_raises(SecurityError) do
      run_one_after_another(
        -> { raise SecurityError, "ends the thread" },
        -> {
          stopping = @group.stopping?
          aborts = @aborts.size
          raise "fails later"
        },
        -> {
          sleep 0.05
          finished = true
        }
      )
    end

    assert_equal "ends the thread", error.message
    assert stopping
    assert_equal 1, aborts
    assert finished
    assert_equal 1, @aborts.size
  end

  def test_an_exception_in_the_caller_aborts_and_is_raised_after_the_workers_end
    finished = false
    waiting_caller = Thread.current
    error = assert_raises(SecurityError) do
      @group.run(1) do
        sleep 0.001 until waiting_caller.stop?
        waiting_caller.raise(SecurityError, "interrupts the caller")
        @aborts.pop(timeout: 10)
        sleep 0.05
        finished = @group.stopping?
      end
    end

    assert_equal "interrupts the caller", error.message
    assert finished
    assert_equal 0, @aborts.size
  end

  private

  # Runs each action in its own worker, once the thread of the previous worker has ended.
  def run_one_after_another(*actions)
    threads = Array.new(actions.size) { Thread::Queue.new }
    @group.run(actions.size) do |index|
      threads[index] << Thread.current
      if index > 0
        previous = threads[index - 1].pop
        sleep 0.001 while previous.alive?
      end
      actions[index].call
    end
  end
end
