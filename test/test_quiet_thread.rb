# frozen_string_literal: true

require "test_helper"

class TestQuietThread < Minitest::Test
  def test_exceptions_reach_the_joining_thread_without_a_report_on_stderr
    thread = nil
    _out, err = capture_io do
      thread = Rbymtnts::QuietThread.start { raise SecurityError, "ends the thread" }
      error = assert_raises(SecurityError) { thread.join }
      assert_equal "ends the thread", error.message
    end

    assert_empty err
    assert_equal false, thread.report_on_exception
  end
end
