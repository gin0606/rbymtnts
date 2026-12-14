# frozen_string_literal: true

require "test_helper"

class TestRbymtnts < Minitest::Test
  def test_that_it_has_a_version_number
    refute_nil ::Rbymtnts::VERSION
  end

  def test_interrupted_error_defaults_and_custom_message
    default_err = Rbymtnts::InterruptedError.new("INT")
    assert_equal "INT", default_err.signal_name
    assert_equal "Interrupted by SIGINT", default_err.message
    assert_equal Signal.list["INT"], default_err.signal_number
    assert_equal 128 + Signal.list["INT"], default_err.exit_status

    custom_err = Rbymtnts::InterruptedError.new("TERM", "custom interrupt")
    assert_equal "TERM", custom_err.signal_name
    assert_equal "custom interrupt", custom_err.message
    assert_equal 128 + Signal.list["TERM"], custom_err.exit_status
  end
end
