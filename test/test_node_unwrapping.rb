# frozen_string_literal: true

require "test_helper"

class TestNodeUnwrapping < Minitest::Test
  include Rbymtnts::Mutators::NodeUnwrapping

  def test_unwrap_parentheses_returns_the_only_statement_at_any_depth
    ["value", "(value)", "(((value)))"].each do |source|
      assert_equal "value", unwrap_parentheses(parse_statement(source)).slice, source
    end
    assert_nil unwrap_parentheses(nil)
  end

  def test_unwrap_parentheses_unwraps_a_def_receiver
    ["def (value).name; end", "def ((value)).name; end"].each do |source|
      assert_equal "value", unwrap_parentheses(parse_statement(source).receiver).slice, source
    end
  end

  def test_unwrap_parentheses_returns_the_innermost_parentheses_that_do_not_hold_a_single_statement
    {"()" => "()", "(())" => "()", "(a; b)" => "(a; b)", "((a; b))" => "(a; b)"}.each do |source, expected|
      node = unwrap_parentheses(parse_statement(source))

      assert_instance_of Prism::ParenthesesNode, node, source
      assert_equal expected, node.slice, source
    end
  end

  def test_sole_element_returns_nil_unless_there_is_exactly_one_element
    first = parse_statement("a")
    second = parse_statement("b")

    assert_nil sole_element([])
    assert_same first, sole_element([first])
    assert_nil sole_element([first, second])
    assert_nil sole_element([first, second, first])
  end

  private

  def parse_statement(source)
    Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
  end
end
