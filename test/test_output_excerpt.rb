# frozen_string_literal: true

require "test_helper"
require "json"

class TestOutputExcerpt < Minitest::Test
  def test_constants_match_4096_byte_head_tail_budget
    assert_equal 4096, Rbymtnts::OutputExcerpt::MAX_BYTES
    assert_equal 1024, Rbymtnts::OutputExcerpt::HEAD_BYTES
    assert_equal "\n... [truncated] ...\n", Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
    assert_equal 4096 - 1024 - Rbymtnts::OutputExcerpt::TRUNCATION_MARKER.bytesize,
      Rbymtnts::OutputExcerpt::TAIL_BYTES
  end

  def test_returns_valid_utf8_unchanged_up_to_max_bytes
    assert_equal "", Rbymtnts::OutputExcerpt.truncate("")

    exact = "a" * 4096
    result = Rbymtnts::OutputExcerpt.truncate(exact)
    assert_equal exact, result
    assert_equal Encoding::UTF_8, result.encoding
    assert_predicate result, :valid_encoding?
    refute_includes result, Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
  end

  def test_truncates_4097_byte_ascii_using_exact_head_marker_and_tail_sizes
    marker = Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
    tail_bytes = Rbymtnts::OutputExcerpt::TAIL_BYTES
    input = ("H" * 1024) + "M" + ("X" * (3072 - tail_bytes)) + ("T" * tail_bytes)
    assert_equal 4097, input.bytesize

    result = Rbymtnts::OutputExcerpt.truncate(input)
    assert_equal 4096, result.bytesize
    assert_equal ("H" * 1024) + marker + ("T" * tail_bytes), result
    refute_includes result, "M"
  end

  def test_truncates_multibyte_utf8_on_character_boundaries_without_corrupting_bytes
    marker = Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
    tail_bytes = Rbymtnts::OutputExcerpt::TAIL_BYTES

    # Test 2-byte, 3-byte, and 4-byte UTF-8 characters straddling every cut offset
    [
      ["é", 2],
      ["あ", 3],
      ["😀", 4]
    ].each do |char, char_bytes|
      # Straddling head boundary at every interior byte position (1..char_bytes-1)
      (1...char_bytes).each do |lead_in|
        prefix_len = 1024 - lead_in
        input = ("a" * prefix_len) + char + ("b" * 4000)
        result = Rbymtnts::OutputExcerpt.truncate(input)

        assert_equal Encoding::UTF_8, result.encoding
        assert_predicate result, :valid_encoding?
        assert_operator result.bytesize, :<=, 4096
        refute_includes result, "\uFFFD"
        assert_equal ("a" * prefix_len) + marker + ("b" * tail_bytes), result
        assert_equal result, JSON.parse(JSON.generate({"x" => result}))["x"]
      end

      # Ending cleanly right at byte 1024 keeps the full character in head
      exact_head_prefix = ("a" * (1024 - char_bytes)) + char
      exact_head_result = Rbymtnts::OutputExcerpt.truncate(exact_head_prefix + ("b" * 4000))
      assert_equal exact_head_prefix + marker + ("b" * tail_bytes), exact_head_result

      # Straddling tail boundary at every interior byte position (1..char_bytes-1)
      (1...char_bytes).each do |tail_in|
        suffix_len = tail_bytes - tail_in
        input = ("a" * 2000) + char + ("z" * suffix_len)
        result = Rbymtnts::OutputExcerpt.truncate(input)

        assert_equal Encoding::UTF_8, result.encoding
        assert_predicate result, :valid_encoding?
        assert_operator result.bytesize, :<=, 4096
        refute_includes result, "\uFFFD"
        assert_equal ("a" * 1024) + marker + ("z" * suffix_len), result
        assert_equal result, JSON.parse(JSON.generate({"x" => result}))["x"]
      end

      # Starting cleanly right at bytesize - TAIL_BYTES keeps the full character in tail
      exact_tail_suffix = char + ("z" * (tail_bytes - char_bytes))
      exact_tail_result = Rbymtnts::OutputExcerpt.truncate(("a" * 2000) + exact_tail_suffix)
      assert_equal ("a" * 1024) + marker + exact_tail_suffix, exact_tail_result
    end
  end

  def test_scrubs_invalid_bytes_before_enforcing_4096_byte_limit
    short_invalid = "ok_\xFF_end".b
    short_result = Rbymtnts::OutputExcerpt.truncate(short_invalid)
    assert_equal "ok_\uFFFD_end", short_result
    assert_equal Encoding::UTF_8, short_result.encoding
    assert_predicate short_result, :valid_encoding?

    # 2,000 raw invalid bytes expand to 6,000 UTF-8 bytes after scrubbing and must still be capped at 4,096
    expanding = "\xFF".b * 2000
    expanding_result = Rbymtnts::OutputExcerpt.truncate(expanding)
    assert_equal Encoding::UTF_8, expanding_result.encoding
    assert_predicate expanding_result, :valid_encoding?
    assert_operator expanding_result.bytesize, :<=, 4096
    assert_includes expanding_result, Rbymtnts::OutputExcerpt::TRUNCATION_MARKER
    assert_equal expanding_result, JSON.parse(JSON.generate({"x" => expanding_result}))["x"]
  end
end
