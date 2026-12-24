# frozen_string_literal: true

require "test_helper"

class TestAstSpine < Minitest::Test
  include Rbymtnts::Mutators::AstSpine

  SOURCE = "foo(a, b)\nc"

  def test_each_node_with_spine_yields_every_node_once_after_its_parent
    visited = nodes_with_spines(SOURCE)

    assert_equal(
      {
        "Program foo(a, b)\nc" => [],
        "Statements foo(a, b)\nc" => [[0, 1]],
        "Call foo(a, b)" => [[0, 1], [0, 2]],
        "Arguments a, b" => [[0, 1], [0, 2], [0, 1]],
        "Call a" => [[0, 1], [0, 2], [0, 1], [0, 2]],
        "Call b" => [[0, 1], [0, 2], [0, 1], [1, 2]],
        "Call c" => [[0, 1], [1, 2]]
      },
      visited.to_h { |node, spine| [describe(node), spine] }
    )
    assert_equal 7, visited.size
    spines = visited.map(&:last)
    spines.drop(1).each { |spine| assert_operator spines.index(spine[0...-1]), :<, spines.index(spine) }
  end

  def test_node_after_replacement_follows_the_spine_of_each_node_in_the_new_tree
    nodes_with_spines(SOURCE).each do |node, spine|
      assert_equal describe(node).sub("foo", "quux"), describe(replace(spine, 0, 3, "quux")), spine.inspect
    end
  end

  def test_node_after_replacement_returns_nil_when_a_step_has_a_different_number_of_children
    spine = spine_of("a")

    assert_equal "Call a", describe(replace(spine, 7, 8, "z"))
    # `foo(a)` has fewer arguments and `foo(a, b, b)` has more.
    assert_nil replace(spine, 5, 8, "")
    assert_nil replace(spine, 8, 8, ", b")
    # `b` is still in the tree, but the statement after the call is gone.
    assert_nil replace(spine_of("b"), 9, 11, "")
  end

  def test_node_after_replacement_returns_nil_when_the_source_does_not_parse
    # Prism still returns a tree in which the spine of `c` leads to `c`.
    spine = spine_of("c")
    broken = "foo(a, b\nc"
    assert_equal "c", node_at_spine(parse(broken).value, spine)&.slice

    assert_nil replace(spine, 8, 9, "")
  end

  private

  def parse(source)
    Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION)
  end

  def nodes_with_spines(source)
    [].tap { |visited| each_node_with_spine(parse(source).value) { |node, spine| visited << [node, spine] } }
  end

  def spine_of(slice)
    nodes_with_spines(SOURCE).find { |node, _| node.slice == slice }.last
  end

  def replace(spine, start_offset, end_offset, replacement)
    node_after_replacement(SOURCE.b, spine, start_offset, end_offset, replacement.b)
  end

  def describe(node)
    "#{node.class.name[/\w+(?=Node\z)/]} #{node.slice}"
  end
end
