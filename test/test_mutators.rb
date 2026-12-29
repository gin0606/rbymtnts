# frozen_string_literal: true

require "test_helper"
require "digest"

class TestMutators < Minitest::Test
  def test_boolean_mutator_flips_true_and_false
    source = <<~RUBY
      def flag
        a = true
        b = false
        [a, b]
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new])
    mutations = generator.generate("lib/flag.rb", source)

    assert_equal 2, mutations.size
    assert_equal ["boolean", "boolean"], mutations.map(&:mutator)
    assert_equal [2, 3], mutations.map(&:start_line)
    assert_equal ["lib/flag.rb:2", "lib/flag.rb:3"], mutations.map(&:location_label)
    assert_equal ["false", "true"], mutations.map(&:replacement)

    assert_includes mutations[0].apply(source), "  a = false\n"
    assert_includes mutations[1].apply(source), "  b = true\n"
  end

  def test_conditional_mutator_handles_if_elsif_unless_modifiers_and_ternary
    source = <<~RUBY
      def check(a, b, c)
        if a
          1
        elsif b
          2
        end
        unless c
          3
        end
        4 if a
        5 unless b
        c ? 6 : 7
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])
    mutations = generator.generate("lib/check.rb", source)

    assert_equal 12, mutations.size
    assert mutations.all? { |m| m.mutator == "conditional" }

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("if a", "if true")
    assert_includes applied, source.sub("if a", "if false")
    assert_includes applied, source.sub("elsif b", "elsif true")
    assert_includes applied, source.sub("elsif b", "elsif false")
    assert_includes applied, source.sub("unless c", "unless true")
    assert_includes applied, source.sub("unless c", "unless false")
    assert_includes applied, source.sub("4 if a", "4 if true")
    assert_includes applied, source.sub("4 if a", "4 if false")
    assert_includes applied, source.sub("5 unless b", "5 unless true")
    assert_includes applied, source.sub("5 unless b", "5 unless false")
    assert_includes applied, source.sub("c ? 6 : 7", "true ? 6 : 7")
    assert_includes applied, source.sub("c ? 6 : 7", "false ? 6 : 7")

    applied.each do |code|
      assert Prism.parse(code).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_conditional_mutator_skips_same_boolean_literal
    source = <<~RUBY
      if true
        1
      end
      if false
        2
      end
      true ? 3 : 4
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])
    mutations = generator.generate("lib/lit.rb", source)

    assert_equal 3, mutations.size
    assert_equal ["false", "true", "false"], mutations.map(&:replacement)
    assert_equal [1, 4, 7], mutations.map(&:start_line)

    # Also verify Conditional#mutate directly skips same boolean literal (not only Generator's no-op guard)
    if_true_node = Prism.parse("if true; 1; end").value.statements.body.first
    candidates = Rbymtnts::Mutators::Conditional.new.mutate(if_true_node)
    assert_equal ["false"], candidates.map(&:last)

    if_paren_true = Prism.parse("if(true); 1; end").value.statements.body.first
    assert_equal ["(false)"], Rbymtnts::Mutators::Conditional.new.mutate(if_paren_true).map(&:last)

    # Space-separated parenthesized boolean must not emit equivalent mutation via Generator
    spaced_parens = generator.generate("lib/spaced.rb", "if (true)\n  1\nend\nunless (false)\n  2\nend\n")
    assert_equal ["false", "true"], spaced_parens.map(&:replacement)

    nested_parens = Prism.parse("if ((true)); 1; end").value.statements.body.first
    assert_equal ["false"], Rbymtnts::Mutators::Conditional.new.mutate(nested_parens).map(&:last)

    # Multi-statement and empty parens are not treated as boolean literals
    ["(a; b)", "(true; b)", "(a; true)"].each do |predicate|
      multi_parens = Prism.parse("if #{predicate}; 1; end").value.statements.body.first
      assert_equal ["true", "false"], Rbymtnts::Mutators::Conditional.new.mutate(multi_parens).map(&:last), predicate
    end
    empty_parens = Prism.parse("if (); 1; end").value.statements.body.first
    assert_equal ["true", "false"], Rbymtnts::Mutators::Conditional.new.mutate(empty_parens).map(&:last)
  end

  def test_conditional_mutator_handles_spaceless_ternary_and_skips_heredoc_predicates
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])

    ternary_src = "def m(x, a, b) = x==1?a:b\n"
    ternary_mutations = generator.generate("lib/ternary.rb", ternary_src)
    assert_equal ["(true)", "(false)"], ternary_mutations.map(&:replacement)
    ternary_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      assert_conditional_ast(m.apply(ternary_src), expected_bool) do |stmts|
        body_node = stmts.first.body.body.first
        assert_instance_of Prism::IfNode, body_node
        body_node
      end
    end

    num_ternary = "x>0?1:2\n"
    num_mutations = generator.generate("lib/num_ternary.rb", num_ternary)
    assert_equal ["(true)", "(false)"], num_mutations.map(&:replacement)

    heredoc_src = <<~RUBY
      if valid?(<<~SQL)
        SELECT 1
      SQL
        run
      end
    RUBY
    assert_equal [], generator.generate("lib/heredoc.rb", heredoc_src)
  end

  def test_conditional_mutator_preserves_valid_syntax_for_adjacent_parentheses
    source = <<~RUBY
      if(x)
        1
      end
      unless(y)
        2
      end
      if(true)
        3
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])
    mutations = generator.generate("lib/parens.rb", source)

    assert_equal 5, mutations.size
    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("if(x)", "if(true)")
    assert_includes applied, source.sub("if(x)", "if(false)")
    assert_includes applied, source.sub("unless(y)", "unless(true)")
    assert_includes applied, source.sub("unless(y)", "unless(false)")
    assert_includes applied, source.sub("if(true)", "if(false)")

    expected_checks = [
      [0, Prism::IfNode, Prism::TrueNode],
      [0, Prism::IfNode, Prism::FalseNode],
      [1, Prism::UnlessNode, Prism::TrueNode],
      [1, Prism::UnlessNode, Prism::FalseNode],
      [2, Prism::IfNode, Prism::FalseNode]
    ]
    mutations.zip(expected_checks).each do |mutation, (stmt_index, expected_node, expected_bool)|
      assert_conditional_ast(mutation.apply(source), expected_bool) do |stmts|
        node = stmts[stmt_index]
        assert_instance_of expected_node, node
        node
      end
    end
  end

  def test_conditional_mutator_boundary_offsets_and_non_adjacent_predicates
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])

    start_zero_src = "x ? 1 : a"
    start_zero_mutations = generator.generate("lib/start_zero.rb", start_zero_src)
    assert_equal ["true", "false"], start_zero_mutations.map(&:replacement)
    assert_equal ["true ? 1 : a", "false ? 1 : a"], start_zero_mutations.map { |m| m.apply(start_zero_src) }
    start_zero_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(start_zero_src), expected_bool) { |stmts| stmts.first }
      assert_instance_of Prism::IfNode, node
      assert_instance_of expected_bool, node.predicate
    end

    eof_adjacent_src = "1 if(x)"
    eof_adjacent_mutations = generator.generate("lib/eof_adj.rb", eof_adjacent_src)
    assert_equal ["(true)", "(false)"], eof_adjacent_mutations.map(&:replacement)
    assert_equal ["1 if(true)", "1 if(false)"], eof_adjacent_mutations.map { |m| m.apply(eof_adjacent_src) }
    eof_adjacent_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(eof_adjacent_src), expected_bool) { |stmts| stmts.first }
      assert_instance_of Prism::IfNode, node
    end

    eof_spaced_src = "1 if x"
    eof_spaced_mutations = generator.generate("lib/eof_spaced.rb", eof_spaced_src)
    assert_equal ["true", "false"], eof_spaced_mutations.map(&:replacement)
    assert_equal ["1 if true", "1 if false"], eof_spaced_mutations.map { |m| m.apply(eof_spaced_src) }
    eof_spaced_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(eof_spaced_src), expected_bool) { |stmts| stmts.first }
      assert_instance_of Prism::IfNode, node
      assert_instance_of expected_bool, node.predicate
    end

    spaced_then_src = "if (x) then 1 end"
    spaced_then_mutations = generator.generate("lib/spaced_then.rb", spaced_then_src)
    assert_equal ["true", "false"], spaced_then_mutations.map(&:replacement)
    assert_equal ["if true then 1 end", "if false then 1 end"], spaced_then_mutations.map { |m| m.apply(spaced_then_src) }
    spaced_then_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(spaced_then_src), expected_bool) { |stmts| stmts.first }
      assert_instance_of Prism::IfNode, node
      refute_nil node.then_keyword_loc
      assert_instance_of expected_bool, node.predicate
    end

    semicolon_src = "if (x); 1; end"
    semicolon_mutations = generator.generate("lib/semicolon.rb", semicolon_src)
    assert_equal ["true", "false"], semicolon_mutations.map(&:replacement)
    assert_equal ["if true; 1; end", "if false; 1; end"], semicolon_mutations.map { |m| m.apply(semicolon_src) }
    semicolon_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(semicolon_src), expected_bool) { |stmts| stmts.first }
      assert_instance_of Prism::IfNode, node
      assert_instance_of expected_bool, node.predicate
    end

    preceding_question_src = "def f; a ?foo ? 1 : 2 : 3; end"
    preceding_question_mutations = generator.generate("lib/preceding_q.rb", preceding_question_src).select { |m| m.original == "foo" }
    assert_equal ["true", "false"], preceding_question_mutations.map(&:replacement)
    assert_equal [
      "def f; a ?true ? 1 : 2 : 3; end",
      "def f; a ?false ? 1 : 2 : 3; end"
    ], preceding_question_mutations.map { |m| m.apply(preceding_question_src) }
    preceding_question_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(preceding_question_src), expected_bool) do |stmts|
        outer = stmts.first.body.body.first
        assert_instance_of Prism::IfNode, outer
        outer.statements.body.first
      end
      assert_instance_of Prism::IfNode, node
      assert_instance_of expected_bool, node.predicate
    end
  end

  def test_conditional_mutator_wraps_spaceless_then_and_preserves_ast
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])

    then_cases = [
      ["if (x)then 1 end", "(x)", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::IfNode],
      ["if \"a\"then 1 end", "\"a\"", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::IfNode],
      ["if 1then 2 end", "1", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::IfNode],
      ["unless (x)then 1 end", "(x)", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::UnlessNode],
      ["if (x)then\n  1\nend", "(x)", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::IfNode],
      ["unless (x)then\n  1\nend", "(x)", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::UnlessNode],
      ["if (x)then; 1; end", "(x)", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::IfNode],
      ["if (x)then 1; end", "(x)", ["(true)", "(false)"], [Prism::TrueNode, Prism::FalseNode], Prism::IfNode],
      ["if (true)then 1 end", "(true)", ["(false)"], [Prism::FalseNode], Prism::IfNode],
      ["if (true)then\n  1\nend", "(true)", ["(false)"], [Prism::FalseNode], Prism::IfNode],
      ["unless (false)then 1 end", "(false)", ["(true)"], [Prism::TrueNode], Prism::UnlessNode]
    ]
    then_cases.each do |src, orig, expected_repls, expected_bools, expected_node_class|
      mutations = generator.generate("lib/then.rb", src)
      assert_equal expected_repls, mutations.map(&:replacement), "Unexpected replacements for #{src.inspect}"
      assert_equal Array.new(expected_repls.size, orig), mutations.map(&:original)
      mutations.zip(expected_bools).each do |m, expected_bool|
        node = assert_conditional_ast(m.apply(src), expected_bool) { |stmts| stmts.first }
        assert_instance_of expected_node_class, node
        refute_nil node.then_keyword_loc, "Expected then_keyword_loc for #{m.apply(src).inspect}"
        assert_equal 1, node.statements.body.size
        assert_instance_of Prism::IntegerNode, node.statements.body.first
      end
    end

    ["if a\n  1\nelsif (x)then 2 end", "if a\n  1\nelsif (x)then\n  2\nend"].each do |src|
      mutations = generator.generate("lib/elsif.rb", src).select { |m| m.original == "(x)" }
      assert_equal ["(true)", "(false)"], mutations.map(&:replacement), "Unexpected replacements for #{src.inspect}"
      mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
        node = assert_conditional_ast(m.apply(src), expected_bool) { |stmts| stmts.first.subsequent }
        assert_instance_of Prism::IfNode, node
        refute_nil node.then_keyword_loc
        assert_instance_of Prism::IntegerNode, node.statements.body.first
      end
    end
  end

  def test_conditional_mutator_wraps_adjacent_modifier_and_ternary_keywords_and_preserves_ast
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])

    [
      ["def f; 1 if (x)end", Prism::IfNode],
      ["def f; 1 unless (x)end", Prism::UnlessNode]
    ].each do |src, expected_node_class|
      mutations = generator.generate("lib/mod_end.rb", src)
      assert_equal ["(true)", "(false)"], mutations.map(&:replacement), "Unexpected replacements for #{src.inspect}"
      mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
        node = assert_conditional_ast(m.apply(src), expected_bool) { |stmts| stmts.first.body.body.first }
        assert_instance_of expected_node_class, node
      end
    end

    [
      ["if a; 1 if (x)else 2 end", Prism::IfNode],
      ["if a; 1 unless (x)else 2 end", Prism::UnlessNode]
    ].each do |src, expected_node_class|
      mutations = generator.generate("lib/mod_else.rb", src).select { |m| m.original == "(x)" }
      assert_equal ["(true)", "(false)"], mutations.map(&:replacement), "Unexpected replacements for #{src.inspect}"
      mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
        node = assert_conditional_ast(m.apply(src), expected_bool) do |stmts|
          outer = stmts.first
          assert_instance_of Prism::IfNode, outer
          assert_instance_of Prism::ElseNode, outer.subsequent
          outer.statements.body.first
        end
        assert_instance_of expected_node_class, node
      end
    end

    [
      ["1 if (x)if y", Prism::IfNode],
      ["1 unless (x)if y", Prism::UnlessNode]
    ].each do |src, expected_node_class|
      mutations = generator.generate("lib/mod_if.rb", src).select { |m| m.original == "(x)" }
      assert_equal ["(true)", "(false)"], mutations.map(&:replacement), "Unexpected replacements for #{src.inspect}"
      mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
        node = assert_conditional_ast(m.apply(src), expected_bool) do |stmts|
          outer = stmts.first
          assert_instance_of Prism::IfNode, outer
          assert_instance_of Prism::CallNode, outer.predicate
          assert_equal :y, outer.predicate.name
          outer.statements.body.first
        end
        assert_instance_of expected_node_class, node
      end
    end

    [
      ["1 if (x)rescue 2", Prism::IfNode],
      ["1 unless (x)rescue 2", Prism::UnlessNode]
    ].each do |src, expected_node_class|
      mutations = generator.generate("lib/mod_rescue.rb", src)
      assert_equal ["(true)", "(false)"], mutations.map(&:replacement), "Unexpected replacements for #{src.inspect}"
      mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
        node = assert_conditional_ast(m.apply(src), expected_bool) do |stmts|
          rescue_node = stmts.first
          assert_instance_of Prism::RescueModifierNode, rescue_node
          rescue_node.expression
        end
        assert_instance_of expected_node_class, node
      end
    end

    return_src = "def f(x); return(x) ? 1 : 2; end"
    return_mutations = generator.generate("lib/ternary_return.rb", return_src)
    assert_equal ["(true)", "(false)"], return_mutations.map(&:replacement)
    return_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(return_src), expected_bool) do |stmts|
        ret = stmts.first.body.body.first
        assert_instance_of Prism::ReturnNode, ret
        ret.arguments.arguments.first
      end
      assert_instance_of Prism::IfNode, node
    end

    and_src = "a and(x) ? 1 : 2"
    and_mutations = generator.generate("lib/ternary_and.rb", and_src)
    assert_equal ["(true)", "(false)"], and_mutations.map(&:replacement)
    and_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(and_src), expected_bool) do |stmts|
        and_node = stmts.first
        assert_instance_of Prism::AndNode, and_node
        and_node.right
      end
      assert_instance_of Prism::IfNode, node
    end

    when_src = "case v; when(x) ? 1 : 2; end"
    when_mutations = generator.generate("lib/ternary_when.rb", when_src)
    assert_equal ["(true)", "(false)"], when_mutations.map(&:replacement)
    when_mutations.zip([Prism::TrueNode, Prism::FalseNode]).each do |m, expected_bool|
      node = assert_conditional_ast(m.apply(when_src), expected_bool) do |stmts|
        case_node = stmts.first
        assert_instance_of Prism::CaseNode, case_node
        case_node.conditions.first.conditions.first
      end
      assert_instance_of Prism::IfNode, node
    end
  end

  def test_byte_offset_replacement_with_utf8_multibyte_characters
    source = <<~RUBY
      # 日本語のコメント
      def greet(名前)
        if 名前 == "太郎" # 判定
          true
        else
          false
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new
    mutations = generator.generate("lib/greet.rb", source)

    assert_equal 7, mutations.size
    assert_equal(
      ["method_body", "conditional", "conditional", "comparison", "string_literal", "boolean", "boolean"],
      mutations.map(&:mutator)
    )
    assert mutations.all? { |m| m.method_scope == "#greet" }
    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert Prism.parse(mutated).success?, "Expected valid Ruby:\n#{mutated.force_encoding("UTF-8")}"
    end

    cond_true = mutations.find { |m| m.mutator == "conditional" && m.replacement == "true" }
    refute_nil cond_true
    assert_equal ['  if 名前 == "太郎" # 判定'], cond_true.before_lines
    assert_equal ["  if true # 判定"], cond_true.after_lines

    str_mut = mutations.find { |m| m.mutator == "string_literal" }
    refute_nil str_mut
    assert_equal ['  if 名前 == "太郎" # 判定'], str_mut.before_lines
    assert_equal ['  if 名前 == "" # 判定'], str_mut.after_lines
  end

  def test_default_mutators_include_all_default_categories
    assert_equal(
      %w[boolean conditional case_branch rescue_body rescue_exception_removal rescue_clause_removal logical logical_side_removal comparison arithmetic range_boundary method_body block_body default_argument method_call time_direction safe_navigation numeric_literal numeric_boundary string_literal string_interpolation heredoc regexp array_element_removal hash_element_removal collection_empty superclass_removal mixin_removal declaration_removal attr_accessor statement_removal erb_output_removal erb_block_body rails_validation_removal rails_validation_option rails_callback_removal rails_callback_option rails_scope_removal rails_normalizes_removal rails_ar_order rails_ar_query rails_http_status],
      Rbymtnts::Generator.default_mutators.map(&:name)
    )
    assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, Rbymtnts::Mutators.default_mutators.map(&:name)
    %w[alias_swap find_detect_swap cardinality_swap visibility_removal rails_persistence argument_removal argument_swap symbol_literal rails_association_dependent method_chain_removal].each do |optional_name|
      refute_includes Rbymtnts::Generator.default_mutators.map(&:name), optional_name
    end
  end

  def test_mutator_registries_match_requires_rbs_and_readme_tables
    assert_empty Rbymtnts::Mutators::DEFAULT_NAMES & Rbymtnts::Mutators::OPTIONAL_NAMES
    assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + Rbymtnts::Mutators::OPTIONAL_NAMES, Rbymtnts::Mutators::NAMES
    assert_equal 42, Rbymtnts::Mutators::DEFAULT_NAMES.size
    assert_equal 10, Rbymtnts::Mutators::OPTIONAL_NAMES.size

    root = File.expand_path("..", __dir__)
    lib_entry = File.read(File.join(root, "lib/rbymtnts.rb"))
    rbs_content = File.read(File.join(root, "sig/rbymtnts/mutation.rbs"))
    readme_content = File.read(File.join(root, "README.md"))

    Rbymtnts::Mutators::REGISTRY.each_value do |klass|
      class_name = klass.name.split("::").last
      file_slug = class_name.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
      assert_includes lib_entry, %(require_relative "rbymtnts/mutators/#{file_slug}"), "Missing require_relative for #{class_name}"
      assert_match(/^\s*class #{Regexp.escape(class_name)}\b/, rbs_content, "Missing RBS declaration for #{class_name}")
    end

    assert_includes readme_content, "#{Rbymtnts::Mutators::DEFAULT_NAMES.size} default mutators are enabled out of the box"
    default_section = readme_content[/### Default Mutators\n(.*?)### Optional Mutators/m, 1]
    optional_section = readme_content[/### Optional Mutators[^\n]*\n(.*?)### Rails Models/m, 1]
    readme_default_names = default_section.scan(/^\|\s*`([a-z0-9_]+)`\s*\|/).flatten
    readme_optional_names = optional_section.scan(/^\|\s*`([a-z0-9_]+)`\s*\|/).flatten

    assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, readme_default_names
    assert_equal Rbymtnts::Mutators::OPTIONAL_NAMES, readme_optional_names
  end

  def test_generator_for_mutators_and_mutators_build_reject_unknown_mutator_names
    assert_equal %w[boolean alias_swap find_detect_swap cardinality_swap],
      Rbymtnts::Mutators.build(%w[boolean alias_swap find_detect_swap cardinality_swap]).map(&:name)

    build_error = assert_raises(ArgumentError) { Rbymtnts::Mutators.build(["unknown_mutator"]) }
    assert_equal 'Unknown mutator: "unknown_mutator"', build_error.message

    generator_error = assert_raises(ArgumentError) { Rbymtnts::Generator.for_mutators(["missing_mutator"]) }
    assert_equal 'Unknown mutator: "missing_mutator"', generator_error.message
  end

  def test_find_detect_swap_mutator_swaps_find_and_detect_in_both_directions
    source = <<~RUBY
      # 日本語コメント
      def lookup(一覧, repo, id)
        一覧.find { |項目| 項目 == "対象" }
        一覧.detect(&:even?)
        一覧.find(-> { :missing }) { |x| x > 0 }
        一覧.detect(-> { :missing }) { |x| x > 0 }
        repo.find(id)
        repo.detect(id)
        一覧&.find(&:odd?)
        一覧&.detect(&:odd?)
        find(id)
        detect(id)
        find
        detect
        { find: }
        { detect: }
        repo.fetch(find:)
        repo.fetch(detect:)
        find = 1
        find
        detect = 2
        detect
        repo.find = 1
        repo.detect = 2
        :find
        :detect
        一覧.find_all(&:even?)
        一覧.find_index(&:even?)
        一覧.map(&:to_s)
        一覧.collect(&:to_s)
        一覧.select(&:even?)
        一覧.filter(&:even?)
      end
    RUBY

    # Default generator must not emit find_detect_swap mutations
    default_mutations = Rbymtnts::Generator.new.generate("lib/lookup.rb", source)
    assert_empty default_mutations.select { |m| m.mutator == "find_detect_swap" }

    # alias_swap must not emit find/detect swaps
    alias_mutations = Rbymtnts::Generator.for_mutators(["alias_swap"]).generate("lib/lookup.rb", source)
    assert_equal %w[map collect select filter], alias_mutations.map(&:original)

    # Generator.for_mutators selects find_detect_swap explicitly
    generator = Rbymtnts::Generator.for_mutators(["find_detect_swap"])
    mutations = generator.generate("lib/lookup.rb", source)

    assert mutations.all? { |m| m.mutator == "find_detect_swap" }
    assert_equal 16, mutations.size

    applied = mutations.map { |m| m.apply(source).force_encoding("UTF-8") }
    assert_includes applied, source.sub('一覧.find { |項目| 項目 == "対象" }', '一覧.detect { |項目| 項目 == "対象" }')
    assert_includes applied, source.sub("一覧.detect(&:even?)", "一覧.find(&:even?)")
    assert_includes applied, source.sub("一覧.find(-> { :missing }) { |x| x > 0 }", "一覧.detect(-> { :missing }) { |x| x > 0 }")
    assert_includes applied, source.sub("一覧.detect(-> { :missing }) { |x| x > 0 }", "一覧.find(-> { :missing }) { |x| x > 0 }")
    assert_includes applied, source.sub("repo.find(id)", "repo.detect(id)")
    assert_includes applied, source.sub("repo.detect(id)", "repo.find(id)")
    assert_includes applied, source.sub("一覧&.find(&:odd?)", "一覧&.detect(&:odd?)")
    assert_includes applied, source.sub("一覧&.detect(&:odd?)", "一覧&.find(&:odd?)")
    assert_includes applied, source.sub("  find(id)\n", "  detect(id)\n")
    assert_includes applied, source.sub("  detect(id)\n", "  find(id)\n")
    assert_includes applied, source.sub("  find\n  detect\n", "  detect\n  detect\n")
    assert_includes applied, source.sub("  find\n  detect\n", "  find\n  find\n")
    assert_includes applied, source.sub("  { find: }\n", "  { find: detect }\n")
    assert_includes applied, source.sub("  { detect: }\n", "  { detect: find }\n")
    assert_includes applied, source.sub("  repo.fetch(find:)\n", "  repo.fetch(find: detect)\n")
    assert_includes applied, source.sub("  repo.fetch(detect:)\n", "  repo.fetch(detect: find)\n")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_alias_swap_mutator_swaps_map_collect_and_select_filter_in_both_directions
    source = <<~RUBY
      # 日本語コメント
      class ConfigList
        OPTIONS = [[:a, "甲"], [:b, "乙"]].freeze
        register allowed: OPTIONS.map(&:last)

        def transform(一覧)
          一覧.map { |項目| 項目.to_s }
          一覧.collect(&:to_s)
          一覧.select { |項目| 項目 != "無効" }
          一覧.filter(&:even?)
          一覧&.map(&:upcase)
          一覧&.collect(&:upcase)
          一覧&.select(&:odd?)
          一覧&.filter(&:odd?)
          map { |x| x }
          collect { |x| x }
          select(1) { |x| x }
          filter(1) { |x| x }
          { map: }
          { collect: }
          { select: }
          { filter: }
          fetch(map:, collect:, select:, filter:)
          map = 1
          map
          collect = 2
          collect
          select = 3
          select
          filter = 4
          filter
          一覧.map = 1
          一覧.collect = 2
          一覧.select = 3
          一覧.filter = 4
          :map
          :collect
          :select
          :filter
          一覧.flat_map(&:to_s)
          一覧.filter_map(&:to_s)
          一覧.collect_concat(&:to_s)
          一覧.select!(&:odd?)
          一覧.find(&:even?)
          一覧.detect(&:odd?)
        end
      end
    RUBY

    default_mutations = Rbymtnts::Generator.new.generate("lib/config_list.rb", source)
    assert_empty default_mutations.select { |m| m.mutator == "alias_swap" }

    generator = Rbymtnts::Generator.for_mutators(["alias_swap"])
    mutations = generator.generate("lib/config_list.rb", source)

    assert mutations.all? { |m| m.mutator == "alias_swap" }
    assert_equal 21, mutations.size
    assert_empty mutations.select { |m| %w[find detect].include?(m.original) }

    applied = mutations.map { |m| m.apply(source).force_encoding("UTF-8") }
    assert_includes applied, source.sub("OPTIONS.map(&:last)", "OPTIONS.collect(&:last)")
    assert_includes applied, source.sub("一覧.map { |項目| 項目.to_s }", "一覧.collect { |項目| 項目.to_s }")
    assert_includes applied, source.sub("一覧.collect(&:to_s)", "一覧.map(&:to_s)")
    assert_includes applied, source.sub('一覧.select { |項目| 項目 != "無効" }', '一覧.filter { |項目| 項目 != "無効" }')
    assert_includes applied, source.sub("一覧.filter(&:even?)", "一覧.select(&:even?)")
    assert_includes applied, source.sub("一覧&.map(&:upcase)", "一覧&.collect(&:upcase)")
    assert_includes applied, source.sub("一覧&.collect(&:upcase)", "一覧&.map(&:upcase)")
    assert_includes applied, source.sub("一覧&.select(&:odd?)", "一覧&.filter(&:odd?)")
    assert_includes applied, source.sub("一覧&.filter(&:odd?)", "一覧&.select(&:odd?)")
    assert_includes applied, source.sub("    map { |x| x }\n", "    collect { |x| x }\n")
    assert_includes applied, source.sub("    collect { |x| x }\n", "    map { |x| x }\n")
    assert_includes applied, source.sub("    select(1) { |x| x }\n", "    filter(1) { |x| x }\n")
    assert_includes applied, source.sub("    filter(1) { |x| x }\n", "    select(1) { |x| x }\n")
    assert_includes applied, source.sub("    { map: }\n", "    { map: collect }\n")
    assert_includes applied, source.sub("    { collect: }\n", "    { collect: map }\n")
    assert_includes applied, source.sub("    { select: }\n", "    { select: filter }\n")
    assert_includes applied, source.sub("    { filter: }\n", "    { filter: select }\n")
    assert_includes applied, source.sub("fetch(map:, collect:, select:, filter:)", "fetch(map: collect, collect:, select:, filter:)")
    assert_includes applied, source.sub("fetch(map:, collect:, select:, filter:)", "fetch(map:, collect: map, select:, filter:)")
    assert_includes applied, source.sub("fetch(map:, collect:, select:, filter:)", "fetch(map:, collect:, select: filter, filter:)")
    assert_includes applied, source.sub("fetch(map:, collect:, select:, filter:)", "fetch(map:, collect:, select:, filter: select)")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_cardinality_swap_mutator_generates_all_six_directions_and_preserves_syntax
    source = <<~RUBY
      # 日本語コメント
      def measure(一覧)
        一覧.count
        一覧.size
        一覧.length
        一覧.count(1)
        一覧.count { |項目| 項目 > 0 }
        一覧.count(&:even?)
        一覧&.size
        count(1)
        size
        length
        { count: }
        fetch(size:, length:)
        count = 1
        count
        size = 2
        size
        length = 3
        length
        一覧.count = 1
        一覧.size = 2
        一覧.length = 3
        一覧.count += 1
        一覧.size ||= 1
        一覧.length &&= 1
        :count
        :size
        :length
        一覧.bytesize
        一覧.count_by(&:even?)
      end
    RUBY

    default_mutations = Rbymtnts::Generator.new.generate("lib/measure.rb", source)
    assert_empty default_mutations.select { |m| m.mutator == "cardinality_swap" }

    generator = Rbymtnts::Generator.for_mutators(["cardinality_swap"])
    mutations = generator.generate("lib/measure.rb", source)

    assert mutations.all? { |m| m.mutator == "cardinality_swap" }
    assert_equal 26, mutations.size

    applied = mutations.map { |m| m.apply(source).force_encoding("UTF-8") }
    assert_includes applied, source.sub("  一覧.count\n", "  一覧.size\n")
    assert_includes applied, source.sub("  一覧.count\n", "  一覧.length\n")
    assert_includes applied, source.sub("  一覧.size\n", "  一覧.count\n")
    assert_includes applied, source.sub("  一覧.size\n", "  一覧.length\n")
    assert_includes applied, source.sub("  一覧.length\n", "  一覧.count\n")
    assert_includes applied, source.sub("  一覧.length\n", "  一覧.size\n")
    assert_includes applied, source.sub("一覧.count(1)", "一覧.size(1)")
    assert_includes applied, source.sub("一覧.count(1)", "一覧.length(1)")
    assert_includes applied, source.sub("一覧.count { |項目| 項目 > 0 }", "一覧.size { |項目| 項目 > 0 }")
    assert_includes applied, source.sub("一覧.count { |項目| 項目 > 0 }", "一覧.length { |項目| 項目 > 0 }")
    assert_includes applied, source.sub("一覧.count(&:even?)", "一覧.size(&:even?)")
    assert_includes applied, source.sub("一覧.count(&:even?)", "一覧.length(&:even?)")
    assert_includes applied, source.sub("一覧&.size", "一覧&.count")
    assert_includes applied, source.sub("一覧&.size", "一覧&.length")
    assert_includes applied, source.sub("  count(1)\n", "  size(1)\n")
    assert_includes applied, source.sub("  count(1)\n", "  length(1)\n")
    assert_includes applied, source.sub("  size\n  length\n", "  count\n  length\n")
    assert_includes applied, source.sub("  size\n  length\n", "  length\n  length\n")
    assert_includes applied, source.sub("  size\n  length\n", "  size\n  count\n")
    assert_includes applied, source.sub("  size\n  length\n", "  size\n  size\n")
    assert_includes applied, source.sub("  { count: }\n", "  { count: size }\n")
    assert_includes applied, source.sub("  { count: }\n", "  { count: length }\n")
    assert_includes applied, source.sub("fetch(size:, length:)", "fetch(size: count, length:)")
    assert_includes applied, source.sub("fetch(size:, length:)", "fetch(size: length, length:)")
    assert_includes applied, source.sub("fetch(size:, length:)", "fetch(size:, length: count)")
    assert_includes applied, source.sub("fetch(size:, length:)", "fetch(size:, length: size)")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_logical_mutator_swaps_operators_removes_unary_negation_and_skips_dot_calls
    source = <<~RUBY
      def check(a, b, x)
        a && b
        a || b
        a and b
        a or b
        !a
        ! a
        !(a + b)
        not a
        not(a)
        not(a + b)
        not (a)
        not()
        not(
          a +
          b
        )
        !!a
        +a
        -a
        ~a
        x.!
        x.!()
        x&.!
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Logical.new])
    mutations = generator.generate("lib/logic.rb", source)

    assert mutations.all? { |m| m.mutator == "logical" }
    applied = mutations.map { |m| m.apply(source) }

    assert_includes applied, source.sub("  a && b", "  a || b")
    assert_includes applied, source.sub("  a || b", "  a && b")
    assert_includes applied, source.sub("  a and b", "  a or b")
    assert_includes applied, source.sub("  a or b", "  a and b")
    assert_includes applied, source.sub("  !a\n", "  a\n")
    assert_includes applied, source.sub("  ! a\n", "  a\n")
    assert_includes applied, source.sub("  !(a + b)\n", "  (a + b)\n")
    assert_includes applied, source.sub("  not a\n", "  a\n")
    assert_includes applied, source.sub("  not(a)\n", "  (a)\n")
    assert_includes applied, source.sub("  not(a + b)\n", "  (a + b)\n")
    assert_includes applied, source.sub("  not (a)\n", "  (a)\n")
    assert_includes applied, source.sub("  not()\n", "  ()\n")
    assert_includes applied, source.sub("  not(\n    a +\n    b\n  )\n", "  (\n    a +\n    b\n  )\n")
    assert_includes applied, source.sub("  !!a\n", "  !a\n")

    # Dot / safe-navigation ! calls are excluded; !!a is deduplicated to a single mutation
    assert_equal 14, mutations.size
    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_comparison_mutator_transforms_binary_operators_and_skips_non_targets
    source = <<~RUBY
      class Child < Base
        def compare(a, b, xs)
          a == b
          a != b
          a < b
          a <= b
          a > b
          a >= b
          a.==(b)
          a <=> b
          a === b
          a << b
          a.==
          a.==(1, 2)
          a.==(*xs)
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Comparison.new])
    mutations = generator.generate("lib/cmp.rb", source)

    assert mutations.all? { |m| m.mutator == "comparison" }
    assert_equal 9, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("a == b", "a != b")
    assert_includes applied, source.sub("a != b", "a == b")
    assert_includes applied, source.sub("a < b", "a <= b")
    assert_includes applied, source.sub("a < b", "a > b")
    assert_includes applied, source.sub("a <= b", "a < b")
    assert_includes applied, source.sub("a > b", "a >= b")
    assert_includes applied, source.sub("a > b", "a < b")
    assert_includes applied, source.sub("a >= b", "a > b")
    assert_includes applied, source.sub("a.==(b)", "a.!=(b)")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_arithmetic_mutator_swaps_binary_operators_and_skips_unary_and_compound
    source = <<~RUBY
      def calc(a, b, xs)
        a + b
        a - b
        a * b
        a / b
        a.+(b)
        +a
        -a
        +1
        -1
        a.+@
        a.-@
        a += 1
        a -= 1
        a *= 2
        a /= 2
        a.+(1, 2)
        a.+(*xs)
        [*xs]
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Arithmetic.new])
    mutations = generator.generate("lib/arith.rb", source)

    assert mutations.all? { |m| m.mutator == "arithmetic" }
    assert_equal 5, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("a + b", "a - b")
    assert_includes applied, source.sub("a - b", "a + b")
    assert_includes applied, source.sub("a * b", "a / b")
    assert_includes applied, source.sub("a / b", "a * b")
    assert_includes applied, source.sub("a.+(b)", "a.-(b)")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_method_body_mutator_handles_statements_endless_def_and_skips_empty_or_nil
    source = <<~RUBY
      def normal(x)
        y = x + 1
        y * 2
      end

      def endless(x) = x + 1
      def tight_endless(x)=x
      def tight_end; (1)end
      def multi_starting_nil; nil; 1; end
      def multi_ending_nil; 1; nil; end
      def paren_multi_nil; (nil; 1); end
      def regular_string; "hello"; end
      def word_array; %w[a b]; end
      def return_value; return 1; end
      def return_multiple_nils; return nil, nil; end
      def return_splat; return *[]; end
      def begin_non_nil; begin; 1; end; end

      def empty_single; end
      def empty_multi
      end
      def comment_only
        # comment
      end
      def literal_nil
        nil
      end
      def paren_nil
        ((nil))
      end
      def empty_parens; (); end
      def endless_empty_parens = ()
      def multi_nil; nil; nil; end
      def bare_return; return; end
      def explicit_return_nil; return nil; end
      def explicit_return_paren_nil; return (nil); end
      def explicit_begin_nil
        begin
          nil
        end
      end
      def endless_nil = nil
      def endless_paren_nil = (nil)
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::MethodBody.new])
    mutations = generator.generate("lib/body.rb", source)

    assert mutations.all? { |m| m.mutator == "method_body" }
    assert_equal 13, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("  y = x + 1\n  y * 2", "  nil")
    assert_includes applied, source.sub("def endless(x) = x + 1", "def endless(x) = nil")
    assert_includes applied, source.sub("def tight_endless(x)=x", "def tight_endless(x)=nil")
    assert_includes applied, source.sub("def tight_end; (1)end", "def tight_end; nil; end")
    assert_includes applied, source.sub("def multi_starting_nil; nil; 1; end", "def multi_starting_nil; nil; end")
    assert_includes applied, source.sub("def multi_ending_nil; 1; nil; end", "def multi_ending_nil; nil; end")
    assert_includes applied, source.sub("def paren_multi_nil; (nil; 1); end", "def paren_multi_nil; nil; end")
    assert_includes applied, source.sub('def regular_string; "hello"; end', "def regular_string; nil; end")
    assert_includes applied, source.sub("def word_array; %w[a b]; end", "def word_array; nil; end")
    assert_includes applied, source.sub("def return_value; return 1; end", "def return_value; nil; end")
    assert_includes applied, source.sub("def return_multiple_nils; return nil, nil; end", "def return_multiple_nils; nil; end")
    assert_includes applied, source.sub("def return_splat; return *[]; end", "def return_splat; nil; end")
    assert_includes applied, source.sub("def begin_non_nil; begin; 1; end; end", "def begin_non_nil; nil; end")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_method_body_mutator_handles_single_and_multiline_rescue_else_ensure
    cases = {
      "def f; 1; rescue; 2; end\n" => "def f; nil; end\n",
      "def f; 1; rescue; 2;end\n" => "def f; nil;end\n",
      "def f; 1; rescue; 2 end\n" => "def f; nil end\n",
      "def f; 1; rescue; (2)end\n" => "def f; nil; end\n",
      "def f; ensure; 2; end\n" => "def f; nil; end\n",
      "def f; rescue; 2; else; 3; end\n" => "def f; nil; end\n",
      "def f; 1; rescue; 2; else; 3; ensure; 4; end\n" => "def f; nil; end\n",
      "def f\n  1\nrescue\n  2\nend\n" => "def f\n  nil\nend\n",
      "class C\n  def f\n    1\n  rescue => e\n    e\n  else\n    3\n  ensure\n    4\n  end\nend\n" =>
        "class C\n  def f\n    nil\n  end\nend\n",
      "def f\n  nil\nensure\n  cleanup\nend\n" => "def f\n  nil\nend\n",
      "def f\r\n  1\r\nrescue\r\n  2\r\nend\r\n" => "def f\r\n  nil\r\nend\r\n"
    }

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::MethodBody.new])
    cases.each do |src, expected|
      mutations = generator.generate("lib/begin.rb", src)
      assert_equal 1, mutations.size, "Expected 1 mutation for #{src.inspect}"
      mutated = mutations.first.apply(src)
      assert_equal expected, mutated, "Mismatch for #{src.inspect}"
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby for #{mutated.inspect}"
    end

    skipped = [
      "def f; rescue; 2; end\n",
      "def f; ensure; end\n",
      "def f\n  nil\nrescue\n  2\nend\n",
      "def f\n  nil\nensure\n  nil\nend\n",
      "def f\n  # comment\nrescue\n  2\nend\n"
    ]
    skipped.each do |src|
      assert_equal [], generator.generate("lib/skip_begin.rb", src), "Expected skip for #{src.inspect}"
    end
  end

  def test_method_body_mutator_handles_heredocs_safely
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::MethodBody.new])

    heredoc_return = "# header\ndef usage\n  <<~TXT\n    hello\n  TXT\nend\n"
    mutations = generator.generate("lib/heredoc_body.rb", heredoc_return)
    assert_equal 1, mutations.size
    assert_equal "# header\ndef usage\n  nil\nend\n", mutations.first.apply(heredoc_return)

    heredoc_crlf = "# header\r\ndef usage\r\n  <<~TXT\r\n    hello\r\n  TXT\r\nend\r\n"
    crlf_mutations = generator.generate("lib/heredoc_crlf.rb", heredoc_crlf)
    assert_equal 1, crlf_mutations.size
    assert_equal "# header\r\ndef usage\r\n  nil\r\nend\r\n", crlf_mutations.first.apply(heredoc_crlf)

    heredoc_multi = "def pair\n  <<~A + <<~B\n    first\n  A\n    second\n  B\nend\n"
    multi_mutations = generator.generate("lib/heredoc_multi.rb", heredoc_multi)
    assert_equal 1, multi_mutations.size
    assert_equal "def pair\n  nil\nend\n", multi_mutations.first.apply(heredoc_multi)

    heredoc_mid = "def greet\n  a = <<~TXT\n    hello\n  TXT\n  a\nend\n"
    mid_mutations = generator.generate("lib/heredoc_mid.rb", heredoc_mid)
    assert_equal 1, mid_mutations.size
    assert_equal "def greet\n  nil\nend\n", mid_mutations.first.apply(heredoc_mid)

    heredoc_rescue = "def fallback\n  1\nrescue\n  <<~TXT\n    hello\n  TXT\nend\n"
    rescue_mutations = generator.generate("lib/heredoc_rescue.rb", heredoc_rescue)
    assert_equal 1, rescue_mutations.size
    assert_equal "def fallback\n  nil\nend\n", rescue_mutations.first.apply(heredoc_rescue)

    heredoc_interp = "def interp(x)\n  <<~TXT\n    hello \#{x}\n  TXT\nend\n"
    interp_mutations = generator.generate("lib/heredoc_interp.rb", heredoc_interp)
    assert_equal 1, interp_mutations.size
    assert_equal "def interp(x)\n  nil\nend\n", interp_mutations.first.apply(heredoc_interp)

    heredoc_xstring = "def cmd\n  <<~`CMD`\n    echo hi\n  CMD\nend\n"
    xstring_mutations = generator.generate("lib/heredoc_xstring.rb", heredoc_xstring)
    assert_equal 1, xstring_mutations.size
    assert_equal "def cmd\n  nil\nend\n", xstring_mutations.first.apply(heredoc_xstring)

    heredoc_interp_xstring = "def cmd_interp(x)\n  <<~`CMD`\n    echo \#{x}\n  CMD\nend\n"
    interp_xstring_mutations = generator.generate("lib/heredoc_interp_xstring.rb", heredoc_interp_xstring)
    assert_equal 1, interp_xstring_mutations.size
    assert_equal "def cmd_interp(x)\n  nil\nend\n", interp_xstring_mutations.first.apply(heredoc_interp_xstring)

    heredoc_modifier = "def mod_pair\n  <<~FIRST if <<~SECOND\n    first\n  FIRST\n    second\n  SECOND\nend\n"
    modifier_mutations = generator.generate("lib/heredoc_modifier.rb", heredoc_modifier)
    assert_equal 1, modifier_mutations.size
    assert_equal "def mod_pair\n  nil\nend\n", modifier_mutations.first.apply(heredoc_modifier)

    # Character literals (?a) have opening_loc "?" and closing_loc nil, not heredoc openers
    char_literal_src = "def char\n  ?a\nend\n"
    char_mutations = generator.generate("lib/char_lit.rb", char_literal_src)
    assert_equal 1, char_mutations.size
    assert_equal "def char\n  nil\nend\n", char_mutations.first.apply(char_literal_src)

    # Endless def heredoc or heredoc closing after `end` is skipped safely
    assert_equal [], generator.generate("lib/endless_hd.rb", "def f = <<~TXT\n  hello\nTXT\n")
    assert_equal [], generator.generate("lib/after_end_hd.rb", "def f; <<~TXT; end\nhello\nTXT\n")
    assert_equal [], generator.generate("lib/after_end_merge_hd.rb", "def f; <<~TXT; end; def g\nhello\nTXT\n\nend\n")
    assert_equal [], generator.generate("lib/rescue_hd.rb", "def f; 1; rescue; <<~TXT; end\nhello\nTXT\n")
    assert_equal [], generator.generate("lib/rescue_body_hd.rb", "def f; <<~TXT; rescue; 2; end\nhello\nTXT\n")
  end

  def test_method_call_mutator_replaces_only_message_loc_and_skips_non_calls
    source = <<~RUBY
      class Processor
        OPTIONS = [[:a, "alpha"], [:b, "beta"]].freeze
        configure allowed: OPTIONS.map(&:last)

        def process(xs, val)
          xs.select { |x| x > 0 }
          xs.filter(&:even?)
          xs.reject(&:nil?)
          xs.map(&:to_s)
          xs.map { |x| x * 2 }
          xs&.map(&:upcase)
          map { |x| x }
          { map: }
          fetch(first:, map:)
          xs.any?(&:odd?)
          xs.all? { |x| x }
          xs.first(2)
          xs.last
          val.blank?
          val.present?
          blank?
          xs&.select(&:odd?)
          select = [1]
          select
          map = [2]
          map
          xs.select = 1
          xs.map = 2
          :select
          :map
          xs.each(&:to_s)
          xs.flat_map(&:to_s)
          xs.sort
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::MethodCall.new])
    mutations = generator.generate("lib/calls.rb", source)

    assert mutations.all? { |m| m.mutator == "method_call" }
    assert_equal 19, mutations.size

    decl_mutation = mutations.find { |m| m.start_line == 3 }
    refute_nil decl_mutation
    assert_nil decl_mutation.method_scope
    assert_equal "map", decl_mutation.original
    assert_equal "each", decl_mutation.replacement

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("OPTIONS.map(&:last)", "OPTIONS.each(&:last)")
    assert_includes applied, source.sub("xs.select { |x| x > 0 }", "xs.reject { |x| x > 0 }")
    assert_includes applied, source.sub("xs.filter(&:even?)", "xs.reject(&:even?)")
    assert_includes applied, source.sub("xs.reject(&:nil?)", "xs.select(&:nil?)")
    assert_includes applied, source.sub("xs.map(&:to_s)", "xs.each(&:to_s)")
    assert_includes applied, source.sub("xs.map { |x| x * 2 }", "xs.each { |x| x * 2 }")
    assert_includes applied, source.sub("xs&.map(&:upcase)", "xs&.each(&:upcase)")
    assert_includes applied, source.sub("    map { |x| x }\n", "    each { |x| x }\n")
    assert_includes applied, source.sub("    { map: }\n", "    { map: each }\n")
    assert_includes applied, source.sub("fetch(first:, map:)", "fetch(first: last, map:)")
    assert_includes applied, source.sub("fetch(first:, map:)", "fetch(first:, map: each)")
    assert_includes applied, source.sub("xs.any?(&:odd?)", "xs.all?(&:odd?)")
    assert_includes applied, source.sub("xs.all? { |x| x }", "xs.any? { |x| x }")
    assert_includes applied, source.sub("xs.first(2)", "xs.last(2)")
    assert_includes applied, source.sub("xs.last", "xs.first")
    assert_includes applied, source.sub("val.blank?", "val.present?")
    assert_includes applied, source.sub("val.present?", "val.blank?")
    assert_includes applied, source.sub("    blank?\n", "    present?\n")
    assert_includes applied, source.sub("xs&.select(&:odd?)", "xs&.reject(&:odd?)")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_safe_navigation_mutator_replaces_operator_across_call_forms
    source = <<~RUBY
      def nav(a, xs)
        a&.foo
        a&.foo(1)
        a&.foo&.bar
        a&.x = 1
        a&.x += 1
        a&.x ||= 1
        a&.x &&= 1
        a&.(1)
        a&.[](0)
        a.foo
        Foo::bar(1)
        xs.map(&:to_s)
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::SafeNavigation.new])
    mutations = generator.generate("lib/nav.rb", source)

    assert mutations.all? { |m| m.mutator == "safe_navigation" }
    assert_equal 10, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("  a&.foo\n", "  a.foo\n")
    assert_includes applied, source.sub("  a&.foo(1)\n", "  a.foo(1)\n")
    assert_includes applied, source.sub("  a&.foo&.bar\n", "  a.foo&.bar\n")
    assert_includes applied, source.sub("  a&.foo&.bar\n", "  a&.foo.bar\n")
    assert_includes applied, source.sub("  a&.x = 1\n", "  a.x = 1\n")
    assert_includes applied, source.sub("  a&.x += 1\n", "  a.x += 1\n")
    assert_includes applied, source.sub("  a&.x ||= 1\n", "  a.x ||= 1\n")
    assert_includes applied, source.sub("  a&.x &&= 1\n", "  a.x &&= 1\n")
    assert_includes applied, source.sub("  a&.(1)\n", "  a.(1)\n")
    assert_includes applied, source.sub("  a&.[](0)\n", "  a.[](0)\n")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_all_six_new_mutators_preserve_utf8_multibyte_offsets_and_valid_syntax
    source = <<~RUBY
      # 日本語コメント
      class User
        def 確認(名前, 一覧, 値)
          ラベル = "こんにちは世界"
          対象 = 一覧&.select { |項目| 項目 != "無効" && !値.blank? }
          合計 = 値 + 1
          not(名前.nil?) ? [ラベル, 対象, 合計] : nil
        rescue StandardError
          "エラー"
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new.generate("lib/user.rb", source)
    categories = mutations.map(&:mutator).uniq
    %w[conditional logical comparison arithmetic method_body method_call safe_navigation].each do |cat|
      assert_includes categories, cat, "Expected #{cat} mutation in UTF-8 source"
    end

    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?,
        "Expected valid Ruby for [#{mutation.mutator}] #{mutation.original} -> #{mutation.replacement}:\n#{mutated.force_encoding("UTF-8")}"
    end

    not_mut = mutations.find { |m| m.mutator == "logical" && m.original == "not(名前.nil?)" }
    refute_nil not_mut
    assert_equal "(名前.nil?)", not_mut.replacement
    assert_includes not_mut.apply(source).force_encoding("UTF-8"), "    (名前.nil?) ? [ラベル, 対象, 合計] : nil"

    applied_utf8 = mutations.map { |m| [m.mutator, m.apply(source).force_encoding("UTF-8")] }
    assert_includes applied_utf8, ["safe_navigation", source.sub("一覧&.select", "一覧.select")]
    assert_includes applied_utf8, ["method_call", source.sub("一覧&.select", "一覧&.reject")]
    assert_includes applied_utf8, ["method_call", source.sub("!値.blank?", "!値.present?")]
    assert_includes applied_utf8, ["comparison", source.sub('項目 != "無効"', '項目 == "無効"')]
    assert_includes applied_utf8, ["logical", source.sub("&& !値.blank?", "|| !値.blank?")]
    assert_includes applied_utf8, ["logical", source.sub("&& !値.blank?", "&& 値.blank?")]
    assert_includes applied_utf8, ["arithmetic", source.sub("値 + 1", "値 - 1")]
    assert_includes applied_utf8, ["method_body", <<~RUBY]
      # 日本語コメント
      class User
        def 確認(名前, 一覧, 値)
          nil
        end
      end
    RUBY
  end

  def test_non_utf8_and_invalid_utf8_sources_format_list_and_apply_bytes_safely
    reporter = Rbymtnts::Reporter::Text.new
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Logical.new])

    sjis_source = "# encoding: Shift_JIS\ndef f(x)\n  !x.include?(\"日本\")\nend\n".encode("Shift_JIS")
    sjis_mutations = generator.generate("lib/sjis.rb", sjis_source)
    assert_equal 1, sjis_mutations.size
    assert_equal Encoding::UTF_8, sjis_mutations.first.original.encoding
    assert_equal Encoding::UTF_8, sjis_mutations.first.replacement.encoding
    assert_equal '!x.include?("日本")', sjis_mutations.first.original
    assert_equal 'x.include?("日本")', sjis_mutations.first.replacement
    assert_equal ['  !x.include?("日本")'], sjis_mutations.first.before_lines
    assert_equal ['  x.include?("日本")'], sjis_mutations.first.after_lines
    assert_includes reporter.format_list(sjis_mutations), 'lib/sjis.rb:3 [logical] !x.include?("日本") -> x.include?("日本")'
    sjis_applied = sjis_mutations.first.apply(sjis_source)
    expected_sjis = "# encoding: Shift_JIS\ndef f(x)\n  x.include?(\"日本\")\nend\n".encode("Shift_JIS").b
    assert_equal expected_sjis, sjis_applied
    assert Prism.parse(sjis_applied, version: Rbymtnts::Generator::PRISM_VERSION).success?

    invalid_comment_source = "x = not(\n  a # caf\xE9\n)\n".b
    invalid_mutations = generator.generate("lib/invalid_utf8.rb", invalid_comment_source)
    assert_equal 1, invalid_mutations.size
    assert_equal Encoding::UTF_8, invalid_mutations.first.replacement.encoding
    assert invalid_mutations.first.replacement.valid_encoding?
    assert_includes reporter.format_list(invalid_mutations), "lib/invalid_utf8.rb:1-3 [logical] not( a # caf\uFFFD ) -> ( a # caf\uFFFD )"
    assert_equal "x = (\n  a # caf\xE9\n)\n".b, invalid_mutations.first.apply(invalid_comment_source)

    binary_source = "# encoding: binary\n!\"\\xFF\"\n".b
    binary_mutations = generator.generate("lib/bin.rb", binary_source)
    assert_equal 1, binary_mutations.size
    assert_includes reporter.format_list(binary_mutations), "lib/bin.rb:2 [logical]"
    assert_equal "# encoding: binary\n\"\\xFF\"\n".b, binary_mutations.first.apply(binary_source)

    # Encoding supported by Prism without a Ruby UTF-8 converter (Windows-1258) falls back cleanly
    win1258_source = "# encoding: Windows-1258\nclass Foo\n  def b\xEAr\n    !\"Vi\xEAt\"\n  end\nend\n".b
    win1258_mutations = Rbymtnts::Generator.new.generate("lib/win1258.rb", win1258_source)
    refute_empty win1258_mutations
    win1258_mutations.each do |m|
      assert_equal Encoding::UTF_8, m.replacement.encoding
      assert m.replacement.valid_encoding?
      assert_equal Encoding::UTF_8, m.method_scope.encoding
      assert m.method_scope.valid_encoding?
    end
    assert_includes reporter.format_list(win1258_mutations), "lib/win1258.rb:4 [logical]"

    # Direct Mutation.new enforces UTF-8 display normalization while preserving replacement_bytes
    direct_sjis = Rbymtnts::Mutation.new(
      file_path: "lib/direct.rb",
      mutator: "logical",
      start_offset: 0,
      end_offset: 4,
      start_line: 1,
      end_line: 1,
      original: "!日本".encode("Shift_JIS"),
      replacement: "日本".encode("Shift_JIS"),
      before_lines: ["!日本".encode("Shift_JIS")],
      after_lines: ["日本".encode("Shift_JIS")],
      method_scope: "Foo#日本".encode("Shift_JIS")
    )
    assert_equal Encoding::UTF_8, direct_sjis.original.encoding
    assert_equal Encoding::UTF_8, direct_sjis.replacement.encoding
    assert_equal Encoding::UTF_8, direct_sjis.method_scope.encoding
    assert_equal ["!日本"], direct_sjis.before_lines
    assert_equal [Encoding::UTF_8], direct_sjis.before_lines.map(&:encoding)
    assert_equal ["日本"], direct_sjis.after_lines
    assert_equal [Encoding::UTF_8], direct_sjis.after_lines.map(&:encoding)
    assert_equal "日本".encode("Shift_JIS").b, direct_sjis.replacement_bytes
    assert_includes reporter.format_list([direct_sjis]), "lib/direct.rb:1 [logical] !日本 -> 日本"
  end

  def test_multiline_conditional_diff_and_location_label
    source = <<~RUBY
      if a &&
         b
        1
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])
    mutations = generator.generate("lib/multi.rb", source)

    assert_equal 2, mutations.size
    first = mutations.first
    assert_equal "lib/multi.rb:1-2", first.location_label
    assert_equal ["if a &&", "   b"], first.before_lines
    assert_equal ["if true"], first.after_lines
  end

  def test_deduplicates_identical_mutations_across_mutators
    generator = Rbymtnts::Generator.new

    mutations = generator.generate("lib/dup.rb", "if true\n  1\nend\n")
    assert_equal 3, mutations.size
    assert_equal %w[conditional numeric_literal numeric_boundary], mutations.map(&:mutator)
    assert_equal %w[false 0 2], mutations.map(&:replacement)

    paren_mutations = generator.generate("lib/dup_paren.rb", "if(true)\n  1\nend\n")
    assert_equal 3, paren_mutations.size
    assert_equal %w[conditional numeric_literal numeric_boundary], paren_mutations.map(&:mutator)
    assert_equal "if(false)\n  1\nend\n", paren_mutations[0].apply("if(true)\n  1\nend\n")
    assert_equal "if(true)\n  0\nend\n", paren_mutations[1].apply("if(true)\n  1\nend\n")
    assert_equal "if(true)\n  2\nend\n", paren_mutations[2].apply("if(true)\n  1\nend\n")
  end

  def test_handles_deeply_nested_expressions_without_stack_overflow
    source = "x = #{(["1"] * 6000).join(" + ")}\nflag = true\n"
    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/deep.rb", source)

    assert_equal 1, mutations.size
    assert_equal "false", mutations.first.replacement

    deep_parens = "def deep\n  #{"(" * 2000}true#{")" * 2000}\nend\n"
    all_mutations = Rbymtnts::Generator.new.generate("lib/deep_all.rb", deep_parens)
    assert_equal %w[method_body boolean], all_mutations.map(&:mutator)
  end

  def test_mutation_replace_bytes_rejects_invalid_offsets
    assert_raises(ArgumentError) { Rbymtnts::Mutation.replace_bytes("abc", -1, 1, "x") }
    assert_raises(ArgumentError) { Rbymtnts::Mutation.replace_bytes("abc", 2, 1, "x") }
    assert_raises(ArgumentError) { Rbymtnts::Mutation.replace_bytes("abc", 0, 5, "x") }
  end

  def test_mutation_validates_offsets_and_implements_value_equality
    base_attrs = {
      file_path: "lib/a.rb",
      mutator: "boolean",
      start_offset: 0,
      end_offset: 4,
      start_line: 1,
      end_line: 1,
      original: "true",
      replacement: "false",
      before_lines: ["true"],
      after_lines: ["false"]
    }

    assert_raises(ArgumentError) { Rbymtnts::Mutation.new(**base_attrs, start_offset: -1) }
    assert_raises(ArgumentError) { Rbymtnts::Mutation.new(**base_attrs, start_offset: 5, end_offset: 4) }

    m1 = Rbymtnts::Mutation.new(**base_attrs)
    m2 = Rbymtnts::Mutation.new(**base_attrs)
    assert_equal m1, m2
    assert m1.eql?(m2)
    assert_equal m1.hash, m2.hash
    refute_equal m1, "not a mutation"

    {
      file_path: "lib/b.rb",
      mutator: "conditional",
      start_offset: 1,
      end_offset: 5,
      replacement: "nil"
    }.each do |field, value|
      different = Rbymtnts::Mutation.new(**base_attrs, field => value)
      refute_equal m1, different, "Expected Mutation#== to differ when #{field} changes"
    end

    raw_a = Rbymtnts::Mutation.new(**base_attrs, replacement: "caf\uFFFD", replacement_bytes: "caf\xE9".b)
    raw_b = Rbymtnts::Mutation.new(**base_attrs, replacement: "caf\uFFFD", replacement_bytes: "caf\xE8".b)
    raw_a_dup = Rbymtnts::Mutation.new(**base_attrs, replacement: "caf\uFFFD", replacement_bytes: "caf\xE9".b)
    refute_equal raw_a, raw_b
    assert_equal raw_a, raw_a_dup
    assert_equal raw_a.hash, raw_a_dup.hash
  end

  def test_mutation_id_is_deterministic_sha256_and_handles_binary_fields
    base_attrs = {
      file_path: "lib/a.rb",
      mutator: "boolean",
      start_offset: 0,
      end_offset: 4,
      start_line: 1,
      end_line: 1,
      original: "true",
      replacement: "false",
      before_lines: ["true"],
      after_lines: ["false"]
    }

    m1 = Rbymtnts::Mutation.new(**base_attrs)
    m2 = Rbymtnts::Mutation.new(**base_attrs)
    expected_id = Digest::SHA256.hexdigest(
      "v1\0".b + "lib/a.rb".b + "\0".b + "boolean".b + "\0".b + "0".b + "\0".b + "4".b + "\0".b + "false".b
    )

    assert_match(/\A[0-9a-f]{64}\z/, m1.id)
    assert_equal expected_id, m1.id
    assert_equal m1.id, m2.id

    m1.freeze
    assert_equal expected_id, m1.id

    # Display-only fields do not affect identity or id
    display_variant = Rbymtnts::Mutation.new(
      **base_attrs,
      start_line: 9,
      end_line: 10,
      original: "TRUE",
      before_lines: ["  true"],
      after_lines: ["  false"],
      method_scope: "Foo#bar",
      def_line: 8
    )
    assert_equal m1, display_variant
    assert_equal m1.id, display_variant.id

    # Binary-encoded ASCII path matches UTF-8 path for both equality and id
    binary_ascii = Rbymtnts::Mutation.new(**base_attrs, file_path: "lib/a.rb".b)
    assert_equal m1, binary_ascii
    assert_equal m1.id, binary_ascii.id

    # Changing any of the 5 identity fields changes id
    {
      file_path: "lib/b.rb",
      mutator: "conditional",
      start_offset: 1,
      end_offset: 5,
      replacement: "nil"
    }.each do |field, value|
      different = Rbymtnts::Mutation.new(**base_attrs, field => value)
      refute_equal m1.id, different.id, "Expected Mutation#id to differ when #{field} changes"
    end

    # Distinct raw replacement_bytes with identical display strings produce distinct ids
    raw_a = Rbymtnts::Mutation.new(**base_attrs, replacement: "caf\uFFFD", replacement_bytes: "caf\xE9".b)
    raw_b = Rbymtnts::Mutation.new(**base_attrs, replacement: "caf\uFFFD", replacement_bytes: "caf\xE8".b)
    raw_a_dup = Rbymtnts::Mutation.new(**base_attrs, replacement: "caf\uFFFD", replacement_bytes: "caf\xE9".b)
    refute_equal raw_a.id, raw_b.id
    assert_equal raw_a.id, raw_a_dup.id

    # Distinct non-UTF-8 file_paths that scrub to the same UTF-8 display string must not collide or raise
    bad_path_a = Rbymtnts::Mutation.new(**base_attrs, file_path: "lib/bad_\xFF.rb".b)
    bad_path_b = Rbymtnts::Mutation.new(**base_attrs, file_path: "lib/bad_\xFE.rb".b)
    assert_equal Rbymtnts::Mutation.utf8_display(bad_path_a.file_path), Rbymtnts::Mutation.utf8_display(bad_path_b.file_path)
    assert_match(/\A[0-9a-f]{64}\z/, bad_path_a.id)
    assert_match(/\A[0-9a-f]{64}\z/, bad_path_b.id)
    refute_equal bad_path_a.id, bad_path_b.id

    # Non-UTF-8 Shift_JIS file_path does not raise Encoding::CompatibilityError and differs from UTF-8 bytes
    sjis_path = "lib/\x82\xA0.rb".dup.force_encoding(Encoding::SHIFT_JIS)
    utf8_path = "lib/あ.rb"
    sjis_mut = Rbymtnts::Mutation.new(**base_attrs, file_path: sjis_path)
    utf8_mut = Rbymtnts::Mutation.new(**base_attrs, file_path: utf8_path)
    assert_match(/\A[0-9a-f]{64}\z/, sjis_mut.id)
    refute_equal sjis_mut.id, utf8_mut.id
  end

  def test_extracts_diff_lines_for_offset_zero_eof_without_newline_and_crlf
    source = "true\nfalse\n"
    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/top.rb", source)

    assert_equal ["true"], mutations[0].before_lines
    assert_equal ["false"], mutations[0].after_lines

    no_eof_newline = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/eof.rb", "true")
    assert_equal 1, no_eof_newline.size
    assert_equal ["true"], no_eof_newline[0].before_lines
    assert_equal ["false"], no_eof_newline[0].after_lines

    crlf = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/crlf.rb", "true\r\n")
    assert_equal 1, crlf.size
    assert_equal ["true"], crlf[0].before_lines
    assert_equal ["false"], crlf[0].after_lines
  end

  def test_split_display_lines_preserves_trailing_and_empty_lines_across_lf_and_crlf
    trailing_newline_mutator = Object.new
    def trailing_newline_mutator.name
      "trailing_newline"
    end

    def trailing_newline_mutator.mutate(node)
      return [[node.location, "a\n"]] if node.is_a?(Prism::CallNode) && node.name == :+
      []
    end

    trailing = Rbymtnts::Generator.new(mutators: [trailing_newline_mutator]).generate("lib/trailing.rb", "a +\nb\n")
    assert_equal 1, trailing.size
    assert_equal ["a +", "b"], trailing[0].before_lines
    assert_equal ["a", ""], trailing[0].after_lines

    clear_line_mutator = Object.new
    def clear_line_mutator.name
      "clear_line"
    end

    def clear_line_mutator.mutate(node)
      return [[node.location, ""]] if node.is_a?(Prism::TrueNode)
      []
    end

    lf_cleared = Rbymtnts::Generator.new(mutators: [clear_line_mutator]).generate("lib/lf.rb", "class A\ntrue\nend\n")
    assert_equal 1, lf_cleared.size
    assert_equal ["true"], lf_cleared[0].before_lines
    assert_equal [""], lf_cleared[0].after_lines

    crlf_cleared = Rbymtnts::Generator.new(mutators: [clear_line_mutator]).generate("lib/crlf_clear.rb", "class A\r\ntrue\r\nend\r\n")
    assert_equal 1, crlf_cleared.size
    assert_equal ["true"], crlf_cleared[0].before_lines
    assert_equal [""], crlf_cleared[0].after_lines
  end

  def test_filters_out_syntax_invalid_mutations_and_handles_invalid_source
    broken_mutator = Object.new
    def broken_mutator.name
      "broken"
    end

    def broken_mutator.mutate(node)
      return [[node.location, "))) invalid syntax ((("]] if node.is_a?(Prism::TrueNode)
      []
    end

    noop_mutator = Object.new
    def noop_mutator.name
      "noop"
    end

    def noop_mutator.mutate(node)
      return [[node.location, "true"]] if node.is_a?(Prism::TrueNode)
      []
    end

    assert_equal [], Rbymtnts::Generator.new(mutators: [broken_mutator]).generate("lib/a.rb", "true\n")
    assert_equal [], Rbymtnts::Generator.new(mutators: [noop_mutator]).generate("lib/a.rb", "true\n")
    error = assert_raises(Rbymtnts::ExecutionError) do
      Rbymtnts::Generator.new.generate("lib/bad.rb", "if true\n")
    end
    assert_match(%r{Failed to parse lib/bad\.rb}, error.message)

    many_errors_source = "def a(\nend\ndef b(\nend\ndef c(\nend\ndef d(\nend\n"
    syntax_errors = Prism.parse(many_errors_source, version: Rbymtnts::Generator::PRISM_VERSION).errors
    assert_operator syntax_errors.size, :>, 3
    first_three = syntax_errors.first(3).map { |e| "line #{e.location.start_line}: #{e.message}" }
    many_err = assert_raises(Rbymtnts::ExecutionError) do
      Rbymtnts::Generator.new.generate("lib/many.rb", many_errors_source)
    end
    assert_equal "Failed to parse lib/many.rb: #{first_three.join("; ")}", many_err.message
  end

  def test_mutation_zero_length_offsets_and_utf8_display_encoding_edge_cases
    m = Rbymtnts::Mutation.new(
      file_path: "lib/a.rb",
      mutator: "boolean",
      start_offset: 0,
      end_offset: 0,
      start_line: 1,
      end_line: 1,
      original: "",
      replacement: "x",
      before_lines: [""],
      after_lines: ["x"]
    )
    assert_equal "xabc".b, m.apply("abc".b)
    assert_equal "aXbc".b, Rbymtnts::Mutation.replace_bytes("abc".b, 1, 1, "X")

    # Binary bytes containing valid UTF-8 sequences must decode as UTF-8 rather than replacing each byte
    assert_equal "é", Rbymtnts::Mutation.utf8_display("\xC3\xA9".b)

    # Invalid UTF-8 bytes must be scrubbed to a valid UTF-8 string
    invalid_utf8 = "a\xFFb".dup.force_encoding(Encoding::UTF_8)
    scrubbed = Rbymtnts::Mutation.utf8_display(invalid_utf8)
    assert_equal Encoding::UTF_8, scrubbed.encoding
    assert_predicate scrubbed, :valid_encoding?
    assert_equal "a\uFFFDb", scrubbed
  end

  def test_method_body_skips_empty_parens_and_empty_begin_statements_nil_only_bodies
    source = <<~RUBY
      def empty_parens
        ()
      end

      def empty_statements_ensure_nil
      ensure
        nil
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::MethodBody.new])
    assert_equal [], generator.generate("lib/nil_only.rb", source)

    # Non-nil statement followed by empty parens or empty-statements begin must NOT be treated as nil-only
    non_nil_source = <<~RUBY
      def side_effect_then_empty_parens
        1
        ()
      end

      def side_effect_then_empty_begin
        1
        begin
        ensure
          nil
        end
      end
    RUBY
    mutations = generator.generate("lib/non_nil.rb", non_nil_source)
    assert_equal %w[#side_effect_then_empty_parens #side_effect_then_empty_begin], mutations.map(&:method_scope)
  end

  def test_numeric_literal_mutator_replaces_nonzero_integers_and_floats_and_preserves_syntax
    source = <<~RUBY
      class Pricing
        MAX_RETRIES = 3
        NEGATIVE_OFFSET = -5
        HEX_LIMIT = 0x10
        BIN_MASK = 0b101
        OCT_MODE = 0o755
        DEC_COUNT = 0d12
        LEGACY_OCT = 010
        UNDERSCORE_NUM = 1_000
        PLUS_NUM = +7
        TAX_RATE = 0.08
        NEGATIVE_RATE = -1.5
        SCI_RATE = 1.5e-2
        PLUS_FLOAT = +2.5

        validates :amount, min: 10, max: 99.5

        def calc(scale = 2, bonus: 4.5)
          return-1 if scale == 0
          return+1.5 if bonus == 0
          a = -1.abs
          b = 1?-2:-3
          c = - 4
          d = -(6)
          [a, b, c, d]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericLiteral.new])
    mutations = generator.generate("lib/pricing.rb", source)

    assert mutations.all? { |m| m.mutator == "numeric_literal" }
    assert_equal 25, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    [
      ["MAX_RETRIES = 3", "MAX_RETRIES = 0"],
      ["NEGATIVE_OFFSET = -5", "NEGATIVE_OFFSET = 0"],
      ["HEX_LIMIT = 0x10", "HEX_LIMIT = 0"],
      ["BIN_MASK = 0b101", "BIN_MASK = 0"],
      ["OCT_MODE = 0o755", "OCT_MODE = 0"],
      ["DEC_COUNT = 0d12", "DEC_COUNT = 0"],
      ["LEGACY_OCT = 010", "LEGACY_OCT = 0"],
      ["UNDERSCORE_NUM = 1_000", "UNDERSCORE_NUM = 0"],
      ["PLUS_NUM = +7", "PLUS_NUM = 0"],
      ["TAX_RATE = 0.08", "TAX_RATE = 0"],
      ["NEGATIVE_RATE = -1.5", "NEGATIVE_RATE = 0"],
      ["SCI_RATE = 1.5e-2", "SCI_RATE = 0"],
      ["PLUS_FLOAT = +2.5", "PLUS_FLOAT = 0"],
      ["min: 10, max: 99.5", "min: 0, max: 99.5"],
      ["min: 10, max: 99.5", "min: 10, max: 0"],
      ["def calc(scale = 2, bonus: 4.5)", "def calc(scale = 0, bonus: 4.5)"],
      ["def calc(scale = 2, bonus: 4.5)", "def calc(scale = 2, bonus: 0)"],
      ["return-1 if scale == 0", "return 0 if scale == 0"],
      ["return+1.5 if bonus == 0", "return 0 if bonus == 0"],
      ["a = -1.abs", "a = 0.abs"],
      ["b = 1?-2:-3", "b = 0?-2:-3"],
      ["b = 1?-2:-3", "b = 1?0:-3"],
      ["b = 1?-2:-3", "b = 1?-2:0"],
      ["c = - 4", "c = - 0"],
      ["d = -(6)", "d = -(0)"]
    ].each do |from, to|
      assert_includes applied, source.sub(from, to), "Expected mutation #{from.inspect} -> #{to.inspect}"
    end

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end

    # Signed literal at byte offset 0 (including without trailing newline) must not insert a leading space
    ["-42\n", "-42"].each do |bof_src|
      bof_mutations = generator.generate("lib/bof.rb", bof_src)
      assert_equal ["0"], bof_mutations.map(&:replacement)
      assert_equal bof_src.sub("-42", "0"), bof_mutations.first.apply(bof_src)
    end

    # Keyword-adjacent signed literals in control-flow and logical expressions keep valid keywords
    kw_source = "if-1; unless+2; a and-3; b or-4; end; end\n"
    kw_mutations = generator.generate("lib/kw.rb", kw_source)
    assert_equal [" 0", " 0", " 0", " 0"], kw_mutations.map(&:replacement)
    kw_mutations.each do |m|
      mutated = m.apply(kw_source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby: #{mutated.inspect}"
    end

    # Direct mutate on non-numeric node returns []
    str_node = Prism.parse('"1"', version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::NumericLiteral.new.mutate(str_node)
  end

  def test_numeric_literal_mutator_excludes_zeros_rationals_imaginaries_and_non_literals
    source = <<~RUBY
      class ZeroAndNonNumeric
        ZERO_INT = 0
        ZERO_UNDERSCORE = 0_0
        ZERO_HEX = 0x0
        ZERO_BIN = 0b0
        ZERO_OCT = 0o0
        ZERO_DEC = 0d0
        ZERO_LEGACY = 00
        NEG_ZERO = -0
        POS_ZERO = +0
        NEG_HEX_ZERO = -0x0
        SPACED_NEG_ZERO = - 0
        ZERO_FLOAT = 0.0
        ZERO_FLOAT_LONG = 0.00
        ZERO_EXP = 0e0
        ZERO_EXP_POS = 0.0e10
        NEG_ZERO_FLOAT = -0.0
        POS_ZERO_FLOAT = +0.0
        NEG_ZERO_EXP = -0e0
        RAT_INT = 1r
        RAT_ZERO = 0r
        RAT_FLOAT = 1.5r
        RAT_NEG = -1r
        IMAG_INT = 1i
        IMAG_ZERO = 0i
        IMAG_FLOAT = 1.5i
        IMAG_NEG = -1i
        IMAG_RAT = 1ri
        IMAG_NEG_RAT = -1ri
        LINE_NUM = __LINE__
        STR_NUM = "123"
        SYM_NUM = :"456"
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericLiteral.new])
    assert_equal [], generator.generate("lib/zeros.rb", source)
  end

  def test_numeric_literal_mutator_keeps_adjacent_sign_outside_postfix
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericLiteral.new])
    postfixes = [
      ".abs", "&.abs", "::abs", "[0]",
      "\n.abs", "\n  &.abs", " # comment\n  .abs", " # comment\n&.abs"
    ]

    %w[-+ +- -- ++].product(%w[1 1.5], postfixes).each do |signs, number, postfix|
      source = "#{signs}#{number}#{postfix}"
      mutated = "#{signs[0]}(0)#{postfix}"
      assert_equal [mutated], generator.generate("lib/signs.rb", source).map { |m| m.apply(source) }, "For #{source.inspect}"
      assert_equal shape_ignoring_numbers(source), shape_ignoring_numbers(mutated), "For #{source.inspect}"
    end
  end

  def test_numeric_literal_mutator_adds_no_parentheses_where_the_sign_cannot_change_the_binding
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericLiteral.new])
    {
      "-+1" => ["-0"],
      "-+1 * 2" => ["-0 * 2", "-+1 * 0"],
      "-+1 ** 2" => ["-0 ** 2", "-+1 ** 0"],
      "-1.abs" => ["0.abs"],
      "- 1.abs" => ["- 0.abs"]
    }.each do |source, expected|
      assert_equal expected, generator.generate("lib/signs.rb", source).map { |m| m.apply(source) }, "For #{source.inspect}"
    end
  end

  def test_string_literal_mutator_replaces_nonempty_plain_strings_and_preserves_syntax
    source = <<~RUBY
      class Labels
        DOUBLE = "production"
        SINGLE = 'staging'
        SPACE = " "
        ESCAPED = "\\n"
        NULL_BYTE = "\\0"
        PCT_LOWER = %q(alpha)
        PCT_UPPER = %Q[beta]
        PCT_BARE = %{gamma}
        PCT_BANG = %!delta!
        PCT_ANGLE = %q<epsilon>
        MAP = {"key" => :value, 'other' => :next}
        CONCAT = "part1" "part2"
        MULTILINE_CONCAT = "line1 " \\
          "line2"
        CONCAT_WITH_INTERP = "prefix-" "\#{env}"
        NESTED_IN_INTERP = "outer \#{"inner"}"

        validates :code, format: {message: "invalid"}

        def describe(prefix = "v1", suffix: 'ok')
          multi = "first
      second"
          [prefix, suffix, multi]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringLiteral.new])
    mutations = generator.generate("lib/labels.rb", source)

    assert mutations.all? { |m| m.mutator == "string_literal" }
    assert mutations.all? { |m| m.replacement == '""' }
    assert_equal 22, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    [
      ['DOUBLE = "production"', 'DOUBLE = ""'],
      ["SINGLE = 'staging'", 'SINGLE = ""'],
      ['SPACE = " "', 'SPACE = ""'],
      ['ESCAPED = "\\n"', 'ESCAPED = ""'],
      ['NULL_BYTE = "\\0"', 'NULL_BYTE = ""'],
      ["PCT_LOWER = %q(alpha)", 'PCT_LOWER = ""'],
      ["PCT_UPPER = %Q[beta]", 'PCT_UPPER = ""'],
      ["PCT_BARE = %{gamma}", 'PCT_BARE = ""'],
      ["PCT_BANG = %!delta!", 'PCT_BANG = ""'],
      ["PCT_ANGLE = %q<epsilon>", 'PCT_ANGLE = ""'],
      ['{"key" => :value, \'other\' => :next}', '{"" => :value, \'other\' => :next}'],
      ['{"key" => :value, \'other\' => :next}', '{"key" => :value, "" => :next}'],
      ['CONCAT = "part1" "part2"', 'CONCAT = "" "part2"'],
      ['CONCAT = "part1" "part2"', 'CONCAT = "part1" ""'],
      ['MULTILINE_CONCAT = "line1 " \\', 'MULTILINE_CONCAT = "" \\'],
      ['  "line2"', '  ""'],
      ["CONCAT_WITH_INTERP = \"prefix-\" \"\#{env}\"", "CONCAT_WITH_INTERP = \"\" \"\#{env}\""],
      ["NESTED_IN_INTERP = \"outer \#{\"inner\"}\"", "NESTED_IN_INTERP = \"outer \#{\"\"}\""],
      ['message: "invalid"', 'message: ""'],
      ['def describe(prefix = "v1", suffix: \'ok\')', 'def describe(prefix = "", suffix: \'ok\')'],
      ['def describe(prefix = "v1", suffix: \'ok\')', 'def describe(prefix = "v1", suffix: "")'],
      ["multi = \"first\nsecond\"", 'multi = ""']
    ].each do |from, to|
      assert_includes applied, source.sub(from, to), "Expected mutation #{from.inspect} -> #{to.inspect}"
    end

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end

    # Direct mutate on non-string node returns []
    int_node = Prism.parse("1", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::StringLiteral.new.mutate(int_node)
  end

  def test_string_literal_mutator_excludes_empty_interpolated_heredoc_word_array_symbol_regexp_and_special_forms
    source = <<~RUBY
      class ExcludedStrings
        EMPTY_DOUBLE = ""
        EMPTY_SINGLE = ''
        EMPTY_PCT_Q = %q()
        EMPTY_PCT_UPPER = %Q()
        EMPTY_PCT_BARE = %()
        ESCAPED_EMPTY = "\\
      "
        INTERP = "hello \#{name}"
        INTERP_ONLY = "\#{name}"
        INTERP_IVAR = "hi \#@user"
        INTERP_CVAR = "hi \#@@org"
        INTERP_GVAR = "hi \#$global"
        INTERP_PCT = %Q(hello \#{name})
        HEREDOC = <<EOF
      hello
      EOF
        HEREDOC_SQUIGGLY = <<~SQL
          SELECT 1
        SQL
        HEREDOC_SINGLE = <<-'TXT'
          plain
        TXT
        HEREDOC_INTERP = <<~MSG
          hello \#{name}
        MSG
        WORDS_LOWER = %w[foo bar]
        WORDS_UPPER = %W[foo bar]
        WORDS_INTERP = %W[foo \#{bar}]
        SYM = :foo
        SYM_DOUBLE = :"foo"
        SYM_SINGLE = :'foo'
        SYM_INTERP = :"foo_\#{bar}"
        SYM_PCT = %s(foo)
        SYM_ARRAY = %i[foo bar]
        SYM_ARRAY_INTERP = %I[foo \#{bar}]
        HASH_SYM_KEYS = {a: 0, "b": 0, 'c': 0, "d\#{x}": 0}
        REGEX = /foo/
        REGEX_PCT = %r{foo}
        REGEX_INTERP = /foo \#{bar}/
        BACKTICK = `echo hi`
        PCT_X = %x(echo hi)
        BACKTICK_INTERP = `echo \#{bar}`
        CHAR_LIT = ?a
        CHAR_ESC = ?\\n
        FILE_PATH = __FILE__
        ENC = __ENCODING__
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringLiteral.new])
    assert_equal [], generator.generate("lib/excluded_strings.rb", source)
  end

  def test_numeric_and_string_literal_mutators_preserve_multibyte_and_non_utf8_encodings
    euc_source = "# encoding: euc-jp\nclass Price料金\n  def 計算\n    名前 = \"太郎\"\n    単価 = 100\n    [名前, 単価]\n  end\nend\n".encode("EUC-JP")
    sjis_source = "# encoding: shift_jis\nclass Price料金\n  def 計算\n    名前 = '花子'\n    単価 = -2.5\n    [名前, 単価]\n  end\nend\n".encode("Shift_JIS")
    bin_source = "# encoding: binary\nDATA_BYTES = \"\\xFF\"\n".b

    generator = Rbymtnts::Generator.new(
      mutators: [Rbymtnts::Mutators::NumericLiteral.new, Rbymtnts::Mutators::StringLiteral.new]
    )

    euc_mutations = generator.generate("lib/euc_price.rb", euc_source)
    assert_equal %w[string_literal numeric_literal], euc_mutations.map(&:mutator)
    euc_mutations.each do |m|
      mutated = m.apply(euc_source.b)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
      assert_equal Encoding::UTF_8, m.original.encoding
      assert_predicate m.original, :valid_encoding?
    end
    assert_equal "# encoding: euc-jp\nclass Price料金\n  def 計算\n    名前 = \"\"\n    単価 = 100\n    [名前, 単価]\n  end\nend\n".encode("EUC-JP").b,
      euc_mutations[0].apply(euc_source.b)
    assert_equal "# encoding: euc-jp\nclass Price料金\n  def 計算\n    名前 = \"太郎\"\n    単価 = 0\n    [名前, 単価]\n  end\nend\n".encode("EUC-JP").b,
      euc_mutations[1].apply(euc_source.b)

    sjis_mutations = generator.generate("lib/sjis_price.rb", sjis_source)
    assert_equal %w[string_literal numeric_literal], sjis_mutations.map(&:mutator)
    sjis_mutations.each do |m|
      mutated = m.apply(sjis_source.b)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
    end

    bin_mutations = generator.generate("lib/bin_data.rb", bin_source)
    assert_equal %w[string_literal], bin_mutations.map(&:mutator)
    assert_equal "# encoding: binary\nDATA_BYTES = \"\"\n".b, bin_mutations.first.apply(bin_source)
  end

  def test_string_interpolation_mutator_empties_each_interpolation_and_the_string
    source = <<~RUBY
      class Greeter
        def greet(name, items)
          plain = "Hello, \#{name}!"
          ivar = "id=\#@id"
          cvar = "org=\#@@org"
          gvar = "pid=\#$pid"
          pct_upper = %Q(count: \#{items.size})
          pct_bare = %[first \#{items.first}]
          only = "\#{name}"
          only_pct = %Q{\#{name}}
          pair = "\#{name}-\#{items.size}"
          multi = "line \#{name}
      next"
          concat = "a\#{name}" "b"
          nested = "outer \#{"inner \#{name}"}"
          hash = {"key-\#{name}" => 1}
          with_empty = "a\#{}\#{name}"
          only_with_empty = "\#{}\#{name}"
          only_continued = "\#{name}\\
      "
          [plain, ivar, cvar, gvar, pct_upper, pct_bare, only, only_pct, pair, multi, concat, nested, hash, with_empty, only_with_empty, only_continued]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringInterpolation.new])
    mutations = generator.generate("lib/greeter.rb", source)

    assert mutations.all? { |m| m.mutator == "string_interpolation" }
    assert mutations.all? { |m| m.method_scope == "Greeter#greet" }
    expected = [
      ["plain = \"Hello, \#{name}!\"", "plain = \"Hello, \#{}!\""],
      ["plain = \"Hello, \#{name}!\"", "plain = \"\#{}\""],
      ["ivar = \"id=\#@id\"", "ivar = \"id=\#{}\""],
      ["ivar = \"id=\#@id\"", "ivar = \"\#{}\""],
      ["cvar = \"org=\#@@org\"", "cvar = \"org=\#{}\""],
      ["cvar = \"org=\#@@org\"", "cvar = \"\#{}\""],
      ["gvar = \"pid=\#$pid\"", "gvar = \"pid=\#{}\""],
      ["gvar = \"pid=\#$pid\"", "gvar = \"\#{}\""],
      ["%Q(count: \#{items.size})", "%Q(count: \#{})"],
      ["%Q(count: \#{items.size})", "\"\#{}\""],
      ["%[first \#{items.first}]", "%[first \#{}]"],
      ["%[first \#{items.first}]", "\"\#{}\""],
      # Emptying the only interpolation and emptying the string give the same value: one mutation
      ["only = \"\#{name}\"", "only = \"\#{}\""],
      ["%Q{\#{name}}", "\"\#{}\""],
      ["\"\#{name}-\#{items.size}\"", "\"\#{}-\#{items.size}\""],
      ["\"\#{name}-\#{items.size}\"", "\"\#{name}-\#{}\""],
      ["\"\#{name}-\#{items.size}\"", "\"\#{}\""],
      ["\"line \#{name}\nnext\"", "\"line \#{}\nnext\""],
      ["\"line \#{name}\nnext\"", "\"\#{}\""],
      ["\"a\#{name}\" \"b\"", "\"a\#{}\" \"b\""],
      ["\"a\#{name}\" \"b\"", "\"\#{}\" \"b\""],
      ["\"outer \#{\"inner \#{name}\"}\"", "\"outer \#{}\""],
      ["\"outer \#{\"inner \#{name}\"}\"", "\"\#{}\""],
      ["\"outer \#{\"inner \#{name}\"}\"", "\"outer \#{\"inner \#{}\"}\""],
      ["\"outer \#{\"inner \#{name}\"}\"", "\"outer \#{\"\#{}\"}\""],
      ["{\"key-\#{name}\" => 1}", "{\"key-\#{}\" => 1}"],
      ["{\"key-\#{name}\" => 1}", "{\"\#{}\" => 1}"],
      # An interpolation that is already empty is left alone
      ["\"a\#{}\#{name}\"", "\"a\#{}\#{}\""],
      ["\"a\#{}\#{name}\"", "\"\#{}\""],
      # Parts that add nothing (an empty interpolation, a line continuation) still leave one interpolation only
      ["only_with_empty = \"\#{}\#{name}\"", "only_with_empty = \"\#{}\""],
      ["only_continued = \"\#{name}\\\n\"", "only_continued = \"\#{}\""]
    ].map { |from, to| replace_once(source, from, to) }

    applied = mutations.map { |m| m.apply(source) }
    assert_equal expected.sort, applied.sort
    applied.each { |code| assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}" }

    int_node = Prism.parse("1", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::StringInterpolation.new.mutate(int_node)
  end

  def test_string_interpolation_mutations_change_only_the_interpolated_value
    # Deleting these interpolations' bytes would join their neighbours into something else
    # (RAW_CR becomes a raw carriage return, which a following newline would turn into CRLF)
    source = <<~'RUBY'.sub("RAW_CR", "\r")
      # frozen_string_literal: true
      def build(a)
        [
          "##{a}{b}",
          "#@#{a}b",
          "#$#{a}b",
          "\1#{a}2",
          "\x4#{a}1",
          "aRAW_CR#{a}
      b",
          <<B,
      #{a}B
      after
      B
          <<~C,
            C#{a}
            after
          C
          <<~D
          #{a}  first
            second
          D
        ].map { |text| text << "!" }
      end
    RUBY
    build = lambda do |code|
      mod = Module.new
      mod.module_eval(code)
      Object.new.extend(mod).send(:build, "VALUE")
    end
    original = build.call(source)
    assert_equal ["#VALUE{b}!", "\#@VALUEb!", "\#$VALUEb!", "\u0001VALUE2!", "\u0004VALUE1!", "a\rVALUE\nb!"], original.first(6)

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringInterpolation.new])
    mutations = generator.generate("lib/build.rb", source)
    mutations.each do |m|
      mutated = build.call(m.apply(source))
      changed = (0...original.size).reject { |i| mutated[i] == original[i] }
      assert_equal 1, changed.size, "Expected one changed string for #{m.original.inspect} -> #{m.replacement.inspect}"
      i = changed.first
      expected = (m.replacement == "\#{}") ? original[i].sub("VALUE", "") : "!"
      assert_equal expected, mutated[i], "Unexpected value for #{m.original.inspect} -> #{m.replacement.inspect}"
    end
    # Six strings get one emptied interpolation and one emptied string each; the three heredocs one emptied interpolation
    assert_equal 15, mutations.size
  end

  def test_string_interpolation_mutator_empties_heredoc_interpolations_individually_at_their_body_bytes
    source = <<~RUBY
      def render(name, rows)
        plain = <<EOS
      plain \#{name} \#@id \#@@org \#$pid
      EOS
        dash = <<-EOS
          dash \#{name}
          \#{rows.size} dash rows
          EOS
        squiggly = <<~"EOS"
          title: \#{name}
          \#{rows.size} rows
            \#{rows.first}
        EOS
        both = [<<~A, <<~B]
          first \#{name}
        A
          second \#{rows.last}
        B
        [plain, dash, squiggly, both]
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringInterpolation.new])
    mutations = generator.generate("lib/render.rb", source)

    # Heredocs are never emptied by string_interpolation (that is the heredoc mutator's job)
    expected = [
      ["plain \#{name} \#@id", "plain \#{} \#@id"],
      ["\#{name} \#@id \#@@org", "\#{name} \#{} \#@@org"],
      ["\#@id \#@@org \#$pid", "\#@id \#{} \#$pid"],
      ["\#@@org \#$pid\n", "\#@@org \#{}\n"],
      ["dash \#{name}", "dash \#{}"],
      ["    \#{rows.size} dash rows", "    \#{} dash rows"],
      ["title: \#{name}", "title: \#{}"],
      ["    \#{rows.size} rows", "    \#{} rows"],
      ["      \#{rows.first}", "      \#{}"],
      ["first \#{name}", "first \#{}"],
      ["second \#{rows.last}", "second \#{}"]
    ].map { |from, to| replace_once(source, from, to) }

    applied = mutations.map { |m| m.apply(source) }
    assert_equal expected.sort, applied.sort
    assert mutations.all? { |m| m.replacement == "\#{}" }
    assert_equal [3, 3, 3, 3, 6, 7, 10, 11, 12, 15, 17], mutations.map(&:start_line).sort
    assert(mutations.all? { |m| m.start_line == m.end_line })
    applied.each { |code| assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}" }
  end

  def test_string_interpolation_mutator_excludes_plain_strings_symbols_regexps_commands_and_heredoc_interpolations
    source = <<~RUBY
      class Skipped
        PLAIN = "plain"
        SINGLE = 'single \#{name}'
        EMPTY = ""
        EMPTY_INTERP = "\#{}"
        EMPTY_INTERP_PCT = %Q(\#{})
        TEXT_AND_EMPTY_INTERP = "a\#{}"
        ESCAPED = "\\\#{name}"
        CONCAT = "a" "b"
        PLAIN_HEREDOC = <<~EOS
          plain
        EOS
        RAW_HEREDOC = <<~'EOS'
          raw \#{name}
        EOS
        WORDS = %W[a\#{b} c]
        SYMBOL = :"sym_\#{name}"
        SYMBOLS = %I[a\#{b}]
        SYMBOL_KEY = {"key_\#{name}": 1}
        REGEXP = /re_\#{name}/
        REGEXP_PCT = %r{re_\#{name}}
        COMMAND = `echo \#{name}`
        COMMAND_PCT = %x(echo \#{name})
        COMMAND_HEREDOC = <<~`CMD`
          echo \#{name}
        CMD
        HEREDOC_IN_INTERP = "a\#{<<~EOS}b"
          inner
        EOS
        HEREDOC_IN_HEREDOC = <<~OUTER
          \#{<<~INNER}
            inner
          INNER
        OUTER
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringInterpolation.new])
    assert_equal [], generator.generate("lib/skipped.rb", source)
  end

  def test_heredoc_mutator_empties_each_nonempty_body_and_keeps_identifiers
    source = <<~RUBY
      class Templates
        PLAIN = <<EOS
      plain body
      EOS
        DASH = <<-EOS
          dash body
          EOS
        SQUIGGLY = <<~EOS
          squiggly one
            squiggly two
        EOS
        SINGLE = <<~'EOS'
          single \#{raw}
        EOS
        DOUBLE = <<-"EOS"
          double body
        EOS
        INTERP = <<~EOS
          interp \#{RUBY_VERSION}
        EOS
        LEADING = <<~EOS
            \#{RUBY_VERSION} leading
        EOS
        CHAINED = <<~EOS.lines.map(&:strip)
          chained body
        EOS
        PAIR = [<<~FIRST, <<~SECOND, "tail"]
          first body
        FIRST
          second body
        SECOND
        CALL = format(<<~FMT, 1)
          %d call body
        FMT
        BLANK_LINE = <<~EOS

        EOS
        OUTER = <<~OUTER
          outer \#{<<~INNER.strip} end
            inner body
          INNER
          outer tail
        OUTER
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Heredoc.new])
    mutations = generator.generate("lib/templates.rb", source)

    bodies = [
      "plain body\n",
      "    dash body\n",
      "    squiggly one\n      squiggly two\n",
      "    single \#{raw}\n",
      "    double body\n",
      "    interp \#{RUBY_VERSION}\n",
      # The first part starts after the indentation `<<~` removes; the body still starts at the line start
      "      \#{RUBY_VERSION} leading\n",
      "    chained body\n",
      "    first body\n",
      "    second body\n",
      "    %d call body\n",
      "\n",
      "    outer \#{<<~INNER.strip} end\n      inner body\n    INNER\n    outer tail\n",
      "      inner body\n"
    ]
    assert mutations.all? { |m| m.mutator == "heredoc" && m.replacement == "" }
    assert_equal bodies.sort, mutations.map(&:original).sort
    # Each mutation removes exactly its own body bytes, wherever they are relative to the opening token
    mutations.each do |m|
      assert_equal m.original, source.byteslice(m.start_offset, m.end_offset - m.start_offset)
      mutated = m.apply(source)
      assert_equal source.bytesize - m.original.bytesize, mutated.bytesize
      assert_equal source.byteslice(0, m.start_offset) + source.byteslice(m.end_offset..), mutated
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{mutated}"
    end
    pair_first = mutations.find { |m| m.original == "    first body\n" }
    pair_second = mutations.find { |m| m.original == "    second body\n" }
    # The location ends where the terminator line starts, so end_line is the terminator's line
    assert_equal [28, 29], [pair_first.start_line, pair_first.end_line]
    assert_equal [30, 31], [pair_second.start_line, pair_second.end_line]
    assert_includes pair_second.apply(source), "  PAIR = [<<~FIRST, <<~SECOND, \"tail\"]\n    first body\n  FIRST\n  SECOND\n"
    assert_includes mutations.find { |m| m.original == "plain body\n" }.apply(source), "  PLAIN = <<EOS\nEOS\n"
    assert_includes mutations.find { |m| m.original == "    dash body\n" }.apply(source), "  DASH = <<-EOS\n    EOS\n"

    mutator = Rbymtnts::Mutators::Heredoc.new
    assert_equal [], mutator.mutate(Prism.parse('"x"', version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
    assert_equal [], mutator.mutate(Prism.parse("<<~EOS\nEOS\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
  end

  def test_heredoc_mutator_excludes_empty_bodies_commands_and_other_literals
    source = <<~RUBY
      class Skipped
        EMPTY = <<~EOS
        EOS
        EMPTY_DASH = <<-'EOS'
          EOS
        COMMAND = <<~`CMD`
          echo hi
        CMD
        COMMAND_INTERP = <<~`CMD`
          echo \#{name}
        CMD
        PLAIN = "plain"
        INTERP = "a\#{b}"
        MULTILINE = "first
      second"
        PCT = %q(x)
        WORDS = %W[a b]
        SYMBOL = :"sym"
        REGEXP = /x/
        SHIFT = items << "x"
        SHIFT_CONST = items << EOS
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Heredoc.new])
    assert_equal [], generator.generate("lib/skipped.rb", source)
  end

  def test_string_interpolation_and_heredoc_leave_plain_strings_to_string_literal_by_default
    source = <<~RUBY
      def describe(name)
        plain = "plain"
        only = "\#{name}"
        mixed = "x\#{name}"
        doc = <<~EOS
          doc \#{name}
        EOS
        raw = <<~'EOS'
          raw
        EOS
        [plain, only, mixed, doc, raw]
      end
    RUBY

    default_mutations = Rbymtnts::Generator.new.generate("lib/describe.rb", source)
      .select { |m| %w[string_literal string_interpolation heredoc].include?(m.mutator) }
    assert_equal(
      [
        ["string_literal", 2, '"plain"'],
        ["string_interpolation", 3, "\"\#{name}\""],
        ["string_interpolation", 4, "\#{name}"],
        ["string_interpolation", 4, "\"x\#{name}\""],
        ["string_interpolation", 6, "\#{name}"],
        ["heredoc", 6, "    doc \#{name}\n"],
        ["heredoc", 9, "    raw\n"]
      ],
      default_mutations.map { |m| [m.mutator, m.start_line, m.original] }
    )
    string_literal_only = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StringLiteral.new]).generate("lib/describe.rb", source)
    assert_equal string_literal_only.map(&:original), default_mutations.select { |m| m.mutator == "string_literal" }.map(&:original)
    all_default = Rbymtnts::Generator.new.generate("lib/describe.rb", source)
    assert_equal all_default.size, all_default.map { |m| m.apply(source) }.uniq.size
  end

  def test_string_interpolation_and_heredoc_preserve_bom_crlf_multibyte_and_non_utf8_encodings
    generator = Rbymtnts::Generator.new(
      mutators: [Rbymtnts::Mutators::StringInterpolation.new, Rbymtnts::Mutators::Heredoc.new]
    )

    utf8_source = "\xEF\xBB\xBF# 挨拶\r\ndef 挨拶(名前)\r\n  一行 = \"こんにちは\#{名前}さん\"\r\n  <<~EOS\r\n    本文 \#{名前}\r\n  EOS\r\nend\r\n".b
    utf8_applied = generator.generate("lib/greet.rb", utf8_source).map { |m| [m.mutator, m.apply(utf8_source)] }
    assert_equal(
      [
        ["string_interpolation", utf8_source.sub("こんにちは\#{名前}さん".b, "こんにちは\#{}さん".b)],
        ["string_interpolation", utf8_source.sub("\"こんにちは\#{名前}さん\"".b, "\"\#{}\"".b)],
        ["string_interpolation", utf8_source.sub("本文 \#{名前}".b, "本文 \#{}".b)],
        ["heredoc", utf8_source.sub("    本文 \#{名前}\r\n".b, "".b)]
      ],
      utf8_applied
    )

    euc_source = "# encoding: euc-jp\ndef 表示(名前)\n  \"表示\#{名前}\"\nend\nTEXT = <<EOS\n表 \#{1}\nEOS\n".encode("EUC-JP").b
    euc_applied = generator.generate("lib/euc.rb", euc_source).map { |m| m.apply(euc_source) }
    assert_equal(
      [
        "# encoding: euc-jp\ndef 表示(名前)\n  \"表示\#{}\"\nend\nTEXT = <<EOS\n表 \#{1}\nEOS\n",
        "# encoding: euc-jp\ndef 表示(名前)\n  \"\#{}\"\nend\nTEXT = <<EOS\n表 \#{1}\nEOS\n",
        "# encoding: euc-jp\ndef 表示(名前)\n  \"表示\#{名前}\"\nend\nTEXT = <<EOS\n表 \#{}\nEOS\n",
        "# encoding: euc-jp\ndef 表示(名前)\n  \"表示\#{名前}\"\nend\nTEXT = <<EOS\nEOS\n"
      ].map { |code| code.encode("EUC-JP").b },
      euc_applied
    )

    # "表" ends with 0x5C ("\\") in Shift_JIS; it must stay a character, not escape the following byte
    sjis_source = "# encoding: shift_jis\nX = \"表\#{1}表\"\nY = <<~EOS\n  表\n  \#{2}表\nEOS\n".encode("Shift_JIS").b
    sjis_applied = generator.generate("lib/sjis.rb", sjis_source).map { |m| m.apply(sjis_source) }
    assert_equal(
      [
        "# encoding: shift_jis\nX = \"表\#{}表\"\nY = <<~EOS\n  表\n  \#{2}表\nEOS\n",
        "# encoding: shift_jis\nX = \"\#{}\"\nY = <<~EOS\n  表\n  \#{2}表\nEOS\n",
        "# encoding: shift_jis\nX = \"表\#{1}表\"\nY = <<~EOS\n  表\n  \#{}表\nEOS\n",
        "# encoding: shift_jis\nX = \"表\#{1}表\"\nY = <<~EOS\nEOS\n"
      ].map { |code| code.encode("Shift_JIS").b },
      sjis_applied
    )
    (utf8_applied.map(&:last) + euc_applied + sjis_applied).each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
  end

  def test_superclass_removal_mutator_removes_superclass_across_forms_and_skips_non_targets
    source = <<~RUBY
      class Child < Base
        def own; :ok; end
      end

      class Compact < Base; end
      class CompactWithBody < Base; def own; :ok; end; end
      class Tight<Base;end
      class ::Ns::Sub < ::Root::Base # keep comment
      end
      class Dynamic < Struct.new(:a, :b)
        def c; a; end
      end
      class Multiline <
        Base
        def own; :ok; end
      end
      class ExplicitObject < Object
      end

      class NoSuper
      end
      module PlainModule
      end
      class << self
      end
      DynamicClass = Class.new(Base)
      class HeredocSuper < const_get(<<~NAME.strip)
        Base
      NAME
      end
      class InterpHeredocSuper < const_get(<<~NAME.strip)
        \#{prefix}Base
      NAME
      end
      class BacktickHeredocSuper < const_get(<<~`CMD`.strip)
        Base
      CMD
      end
      class InterpBacktickHeredocSuper < const_get(<<~`CMD`.strip)
        \#{prefix}Base
      CMD
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::SuperclassRemoval.new])
    mutations = generator.generate("lib/hierarchy.rb", source)

    assert_equal 8, mutations.size
    assert mutations.all? { |m| m.mutator == "superclass_removal" }
    assert mutations.all? { |m| m.replacement == "" }

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("class Child < Base", "class Child")
    assert_includes applied, source.sub("class Compact < Base; end", "class Compact; end")
    assert_includes applied, source.sub("class CompactWithBody < Base; def own; :ok; end; end", "class CompactWithBody; def own; :ok; end; end")
    assert_includes applied, source.sub("class Tight<Base;end", "class Tight;end")
    assert_includes applied, source.sub("class ::Ns::Sub < ::Root::Base # keep comment", "class ::Ns::Sub # keep comment")
    assert_includes applied, source.sub("class Dynamic < Struct.new(:a, :b)", "class Dynamic")
    assert_includes applied, source.sub("class Multiline <\n  Base", "class Multiline")
    assert_includes applied, source.sub("class ExplicitObject < Object", "class ExplicitObject")

    multiline = mutations.find { |m| m.original.include?("\n") }
    refute_nil multiline
    assert_equal 13, multiline.start_line
    assert_equal 14, multiline.end_line
    assert_equal ["class Multiline <", "  Base"], multiline.before_lines
    assert_equal ["class Multiline"], multiline.after_lines

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end

    # Direct non-ClassNode call returns []
    int_node = Prism.parse("1", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::SuperclassRemoval.new.mutate(int_node)
  end

  def test_mixin_removal_mutator_targets_independent_class_and_module_declarations_only
    source = <<~RUBY
      include TopLevelMixin

      class Service
        include Auditable
        extend ClassHelpers, Trackable
        prepend(Instrumentation)
        include(*EXTRA_MODS)
        include Module.new { def dyn; 1; end }
        include A; extend B # keep comment
      include Unindented
        include(
          MultiA,
          MultiB
        )

        # Excluded forms inside class body
        self.include SelfRecv
        other.extend OtherRecv
        other.prepend OtherRecv
        include
        extend()
        prepend(&blk)
        include WithBlock do
        end
        x = include Assigned
        include Conditional if true
        include UnlessMod unless false
        include Rescued rescue nil
        include(Chained).tap {}
        (include Parenthesized)
        private include Wrapped
        include const_get(<<~MOD.strip)
          HeredocMod
        MOD
        include const_get(<<~MOD.strip)
          \#{prefix}InterpMod
        MOD
        include const_get(<<~`CMD`.strip)
          BacktickMod
        CMD
        include const_get(<<~`CMD`.strip)
          \#{prefix}InterpBacktickMod
        CMD
        include = 1
        self.include = 2

        def inside_method
          include MethodCall
          extend MethodCall
          prepend MethodCall
          class << self
            include ScopedSingletonMixin
          end
        end

        Class.new do
          include InsideBlock
        end
      end

      module Feature
        extend self
        include ModA
      rescue LoadError
        include ModFallback1
      rescue StandardError
        include ModFallback2
      else
        extend ModElse
      ensure
        prepend ModEnsure
      end

      class EmptyBeforeRescue
      rescue StandardError
        include OnlyInRescue
      end

      class EmptyRescueBody
        include BeforeEmptyRescue
      rescue StandardError
      else
      ensure
      end

      class Compact; include InlineMixin; end
      class CompactNoSemi; prepend InlinePrepend end
      class << self
        extend RootSingletonExt
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::MixinRemoval.new])
    mutations = generator.generate("lib/service.rb", source)

    assert mutations.all? { |m| m.mutator == "mixin_removal" }
    assert mutations.all? { |m| m.replacement == "" }

    expected_originals = [
      "include Auditable",
      "extend ClassHelpers, Trackable",
      "prepend(Instrumentation)",
      "include(*EXTRA_MODS)",
      "include Module.new { def dyn; 1; end }",
      "include A",
      "extend B",
      "include Unindented",
      "include(\n    MultiA,\n    MultiB\n  )",
      "include ScopedSingletonMixin",
      "extend self",
      "include ModA",
      "include ModFallback1",
      "include ModFallback2",
      "extend ModElse",
      "prepend ModEnsure",
      "include OnlyInRescue",
      "include BeforeEmptyRescue",
      "include InlineMixin",
      "prepend InlinePrepend",
      "extend RootSingletonExt"
    ]
    assert_equal expected_originals, mutations.map(&:original)

    scoped = mutations.find { |m| m.original == "include ScopedSingletonMixin" }
    assert_equal "Service#inside_method", scoped.method_scope

    unindented = mutations.find { |m| m.original == "include Unindented" }
    assert_equal ["include Unindented"], unindented.before_lines
    assert_equal [""], unindented.after_lines

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("include A; extend B # keep comment", "; extend B # keep comment")
    assert_includes applied, source.sub("include A; extend B # keep comment", "include A;  # keep comment")
    assert_includes applied, source.sub("class Compact; include InlineMixin; end", "class Compact; ; end")
    assert_includes applied, source.sub("class CompactNoSemi; prepend InlinePrepend end", "class CompactNoSemi;  end")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_declaration_removal_mutator_targets_independent_alias_method_and_delegate_only
    source = <<~RUBY
      alias_method :top_a, :top_b
      delegate :top, to: :other

      class Account
        alias_method :full_name, :name
        alias_method("display_name", "name")
        alias_method(*ALIAS_PAIR)
        delegate :email, to: :profile
        delegate :city,
          :zip,
          to: :address,
          prefix: true
        delegate :a, to: :x; alias_method :b, :c # keep comment
      delegate :unindented, to: :target
        delegate(*%w[first second], to: :target)

        # Excluded forms
        alias legacy_alias name
        self.alias_method :s_a, :s_b
        obj.delegate :d_a, to: :x
        alias_method
        delegate()
        delegate :blocked, to: :x do
        end
        delegate :blk_arg, to: :x, &blk
        res = alias_method :assigned, :name
        delegate :cond, to: :x if true
        private alias_method :priv_a, :name
        delegate :heredoc_del, to: <<~TARGET.strip
          profile
        TARGET
        delegate :xstr_del, to: <<~`CMD`.strip
          profile
        CMD

        def helper
          alias_method :in_def, :other
          delegate :in_def, to: :x
        end

        items.each do
          delegate :in_block, to: :x
        end
      end

      module Delegating
        delegate :ping, to: :client
      rescue StandardError
        alias_method :fallback, :default
      end

      class << self
        alias_method :build, :new
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::DeclarationRemoval.new])
    mutations = generator.generate("lib/account.rb", source)

    assert mutations.all? { |m| m.mutator == "declaration_removal" }
    assert mutations.all? { |m| m.replacement == "" }

    expected_originals = [
      "alias_method :full_name, :name",
      'alias_method("display_name", "name")',
      "alias_method(*ALIAS_PAIR)",
      "delegate :email, to: :profile",
      "delegate :city,\n    :zip,\n    to: :address,\n    prefix: true",
      "delegate :a, to: :x",
      "alias_method :b, :c",
      "delegate :unindented, to: :target",
      "delegate(*%w[first second], to: :target)",
      "delegate :ping, to: :client",
      "alias_method :fallback, :default",
      "alias_method :build, :new"
    ]
    assert_equal expected_originals, mutations.map(&:original)

    multiline = mutations.find { |m| m.original.start_with?("delegate :city") }
    assert_equal 9, multiline.start_line
    assert_equal 12, multiline.end_line

    mutations.each do |m|
      mutated = m.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{mutated}"
    end
  end

  def test_attr_accessor_mutator_removes_all_three_and_swaps_attr_accessor_to_reader_and_writer
    source = <<~RUBY
      attr_accessor :top_level

      class Record
        attr_reader :id, :code
        attr_writer :secret
        attr_accessor :title, :body
        attr_accessor(:status)
        attr_accessor "label"
        attr_accessor(
          :multi_a,
          :multi_b
        )
        attr_reader :x; attr_writer :y # keep comment
      attr_reader :unindented
        attr_reader("part_" "name")
        attr_accessor(*%w[alpha beta])
        attr_accessor <<~ATTR_NAME.strip
          from_heredoc
        ATTR_NAME
        attr_accessor <<~`CMD`.strip
          \#{prefix}from_xstr_heredoc
        CMD
        attr_reader <<~READER_NAME.strip
          heredoc_reader
        READER_NAME

        # Excluded forms
        attr :legacy
        attr :legacy_rw, true
        self.attr_accessor :self_recv
        obj.attr_reader :obj_recv
        attr_reader
        attr_writer()
        attr_accessor(&blk)
        attr_accessor :with_blk do
        end
        private attr_reader :priv_read
        private attr_accessor :priv_acc
        x = attr_accessor :assigned
        attr_writer :cond if true

        def helper
          attr_reader :in_def
          attr_writer :in_def
          attr_accessor :in_def
        end

        Class.new do
          attr_accessor :in_block
        end
      end

      module HasAttrs
        attr_reader :mod_attr
      ensure
        attr_accessor :ensured_attr
      end

      class << self
        attr_writer :config
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::AttrAccessor.new])
    mutations = generator.generate("lib/record.rb", source)

    assert mutations.all? { |m| m.mutator == "attr_accessor" }

    expected_pairs = [
      ["attr_reader :id, :code", ""],
      ["attr_writer :secret", ""],
      ["attr_accessor :title, :body", ""],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ["attr_accessor(:status)", ""],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ['attr_accessor "label"', ""],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ["attr_accessor(\n    :multi_a,\n    :multi_b\n  )", ""],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ["attr_reader :x", ""],
      ["attr_writer :y", ""],
      ["attr_reader :unindented", ""],
      ['attr_reader("part_" "name")', ""],
      ["attr_accessor(*%w[alpha beta])", ""],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      # Heredoc attr_accessor skips removal, keeps reader/writer swaps
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ["attr_reader :mod_attr", ""],
      ["attr_accessor :ensured_attr", ""],
      ["attr_accessor", "attr_reader"],
      ["attr_accessor", "attr_writer"],
      ["attr_writer :config", ""]
    ]
    assert_equal expected_pairs, mutations.map { |m| [m.original, m.replacement] }

    applied = mutations.map { |m| m.apply(source) }
    assert_includes applied, source.sub("attr_accessor :title, :body", "")
    assert_includes applied, source.sub("attr_accessor :title, :body", "attr_reader :title, :body")
    assert_includes applied, source.sub("attr_accessor :title, :body", "attr_writer :title, :body")
    assert_includes applied, source.sub("attr_accessor(:status)", "attr_reader(:status)")
    assert_includes applied, source.sub("attr_accessor(:status)", "attr_writer(:status)")
    assert_includes applied, source.sub("attr_accessor <<~ATTR_NAME.strip", "attr_reader <<~ATTR_NAME.strip")
    assert_includes applied, source.sub("attr_accessor <<~ATTR_NAME.strip", "attr_writer <<~ATTR_NAME.strip")
    assert_includes applied, source.sub("attr_reader :x; attr_writer :y # keep comment", "; attr_writer :y # keep comment")
    assert_includes applied, source.sub("attr_reader :x; attr_writer :y # keep comment", "attr_reader :x;  # keep comment")

    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_declaration_mutators_preserve_multibyte_and_non_utf8_encodings
    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      class Child子クラス < Base親クラス
        include Mod共通機能
        alias_method :別名, :元名
        attr_accessor :名前
      end
    RUBY

    sjis_source = <<~RUBY.encode("Shift_JIS")
      # encoding: shift_jis
      class Child子クラス < Base親クラス
        extend Mod拡張機能
        delegate :参照, to: :委譲先
        attr_reader :項目
      end
    RUBY

    generator = Rbymtnts::Generator.new(
      mutators: Rbymtnts::Mutators.build(%w[superclass_removal mixin_removal declaration_removal attr_accessor])
    )

    euc_mutations = generator.generate("lib/euc_decl.rb", euc_source)
    assert_equal %w[superclass_removal mixin_removal declaration_removal attr_accessor attr_accessor attr_accessor],
      euc_mutations.map(&:mutator)
    euc_mutations.each do |m|
      mutated = m.apply(euc_source.b)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
      assert_equal Encoding::UTF_8, m.original.encoding
      assert_predicate m.original, :valid_encoding?
    end
    assert_equal euc_source.sub(" < Base親クラス".encode("EUC-JP"), "".encode("EUC-JP")).b,
      euc_mutations[0].apply(euc_source.b)
    assert_equal euc_source.sub("attr_accessor :名前".encode("EUC-JP"), "attr_reader :名前".encode("EUC-JP")).b,
      euc_mutations[4].apply(euc_source.b)
    assert_equal euc_source.sub("attr_accessor :名前".encode("EUC-JP"), "attr_writer :名前".encode("EUC-JP")).b,
      euc_mutations[5].apply(euc_source.b)

    sjis_mutations = generator.generate("lib/sjis_decl.rb", sjis_source)
    assert_equal %w[superclass_removal mixin_removal declaration_removal attr_accessor],
      sjis_mutations.map(&:mutator)
    sjis_mutations.each do |m|
      mutated = m.apply(sjis_source.b)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
      assert_equal Encoding::UTF_8, m.original.encoding
      assert_predicate m.original, :valid_encoding?
    end
  end

  def test_statement_removal_targets_standalone_calls_multiline_branches_blocks_writes_and_shovel
    source = <<~RUBY
      class Recorder
        def post(log, id); log.push(id); :ok; end

        def full(log, obj, arr, items, flag, kind, key)
          notify # keep comment
          log.push(
            id_a,
            id_b
          ) # multiline comment
          obj&.ping
          self.status = :active
          obj.attr = :val
          obj&.other = :safe_val
          obj.count += 1
          obj.tag ||= :default
          obj.flag &&= false
          arr[0] = :first
          arr[key] += 1
          arr[key] ||= :init
          arr[key] &&= :updated
          log << :appended
          a.b.c
          callable.(1)

          if flag
            log.push(:in_if_a)
            log.push(:in_if_b)
          elsif other?
            log.push(:in_elsif)
          else
            log.push(:in_else)
          end

          unless flag
            log.push(:in_unless)
          else
            log.push(:in_unless_else)
          end

          case kind
          when :a
            log.push(:in_when)
          else
            log.push(:in_case_else)
          end

          case kind
          in Symbol
            log.push(:in_pattern)
          else
            log.push(:in_pattern_else)
          end

          items.each do |item|
            log.push(item)
            transform(item)
          end

          items.each { |item| log.push(item); transform(item) }
          items.each(&:touch)

          (log.push(:paren_a); log.push(:paren_b))
          flag && (log.push(:and_a); log.push(:and_b))
          flag || (log.push(:or_a); log.push(:or_b))
          (log.push(:rescue_mod_a)) rescue (log.push(:rescue_mod_b))
          flag ? (log.push(:tern_a); :ta) : (log.push(:tern_b); :tb)

          x = (log.push(:in_assign_paren); :assigned)
          "\#{log.push(:in_interp); x}"

          begin
            log.push(:in_begin)
          rescue ArgumentError
            log.push(:in_rescue_first)
          rescue StandardError
            log.push(:in_rescue_second)
          else
            log.push(:in_begin_else)
          ensure
            log.push(:in_begin_ensure)
          end

          :done
        end

        def endless_paren(log) = (log.push(:endless); :ok)
        def with_default(log, val = (log.push(:default_arg); 1))
          val
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/recorder.rb", source)

    assert mutations.all? { |m| m.mutator == "statement_removal" }
    assert mutations.all? { |m| m.replacement == "" }

    expected_originals = [
      "log.push(id)",
      "notify",
      "log.push(\n      id_a,\n      id_b\n    )",
      "obj&.ping",
      "self.status = :active",
      "obj.attr = :val",
      "obj&.other = :safe_val",
      "obj.count += 1",
      "obj.tag ||= :default",
      "obj.flag &&= false",
      "arr[0] = :first",
      "arr[key] += 1",
      "arr[key] ||= :init",
      "arr[key] &&= :updated",
      "log << :appended",
      "a.b.c",
      "callable.(1)",
      "log.push(:in_if_a)",
      "log.push(:in_if_b)",
      "log.push(:in_elsif)",
      "log.push(:in_else)",
      "log.push(:in_unless)",
      "log.push(:in_unless_else)",
      "log.push(:in_when)",
      "log.push(:in_case_else)",
      "log.push(:in_pattern)",
      "log.push(:in_pattern_else)",
      "items.each do |item|\n      log.push(item)\n      transform(item)\n    end",
      "log.push(item)",
      "items.each { |item| log.push(item); transform(item) }",
      "log.push(item)",
      "items.each(&:touch)",
      "log.push(:paren_a)",
      "log.push(:paren_b)",
      "log.push(:and_a)",
      "log.push(:and_b)",
      "log.push(:or_a)",
      "log.push(:or_b)",
      "log.push(:rescue_mod_a)",
      "log.push(:rescue_mod_b)",
      "log.push(:tern_a)",
      "log.push(:tern_b)",
      "log.push(:in_assign_paren)",
      "log.push(:in_interp)",
      "log.push(:in_begin)",
      "log.push(:in_rescue_first)",
      "log.push(:in_rescue_second)",
      "log.push(:in_begin_else)",
      "log.push(:in_begin_ensure)",
      "log.push(:endless)",
      "log.push(:default_arg)"
    ]
    assert_equal expected_originals, mutations.map(&:original)

    post_mut = mutations.first
    assert_equal "Recorder#post", post_mut.method_scope
    assert_equal source.sub("def post(log, id); log.push(id); :ok; end", "def post(log, id); ; :ok; end"),
      post_mut.apply(source)

    notify_mut = mutations[1]
    assert_equal source.sub("    notify # keep comment", "     # keep comment"), notify_mut.apply(source)

    multiline_mut = mutations[2]
    assert_equal 6, multiline_mut.start_line
    assert_equal 9, multiline_mut.end_line
    assert_equal source.sub("    log.push(\n      id_a,\n      id_b\n    ) # multiline comment", "     # multiline comment"),
      multiline_mut.apply(source)

    mutations.each do |m|
      mutated = m.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby for #{m.original.inspect}:\n#{mutated}"
    end
  end

  def test_statement_removal_tracks_tail_value_discard_in_ensure_else_and_loops
    source = <<~RUBY
      class TailContexts
        def with_ensure(res, log)
          work(res)
        ensure
          if res.open?
            res.close
          end
          log.push(:ensured)
        end

        def with_rescue_else(log)
          log.push(:try_body)
        rescue ArgumentError
          log.push(:rescue_first_step)
          log.push(:rescue_first_tail)
        rescue StandardError
          log.push(:rescue_second_step)
          log.push(:rescue_second_tail)
        else
          log.push(:else_step)
          log.push(:else_tail)
        end

        def with_while(q, log)
          while q.any?
            log.push(q.pop)
          end
        end

        def with_until(q, log)
          until q.empty?
            log.push(q.pop)
          end
        end

        def with_begin_while(q, log)
          begin
            log.push(q.pop)
          end while (log.push(:cond_step); q.any?)
        end

        def with_for(items, log)
          for item in items
            log.push(item)
          end
        end

        def with_end_hook(log)
          END { log.push(:at_exit) }
        end

        def block_with_rescue_ensure(items, log)
          items.each do |item|
            work(item)
          rescue StandardError => e
            log.push(e)
            recover(item)
          ensure
            cleanup(item)
          end
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/tails.rb", source)

    expected_originals = [
      "res.close",
      "log.push(:ensured)",
      "log.push(:try_body)",
      "log.push(:rescue_first_step)",
      "log.push(:rescue_second_step)",
      "log.push(:else_step)",
      "log.push(q.pop)",
      "log.push(q.pop)",
      "log.push(q.pop)",
      "log.push(:cond_step)",
      "log.push(item)",
      "log.push(:at_exit)",
      "log.push(e)",
      "cleanup(item)"
    ]
    assert_equal expected_originals, mutations.map(&:original)

    mutations.each do |m|
      mutated = m.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby for #{m.original.inspect}:\n#{mutated}"
    end
  end

  def test_statement_removal_excludes_return_candidates_subexpressions_assignments_control_and_outside_def
    source = <<~RUBY
      top_level_call
      top_level_other

      class Excluded
        include SomeMixin
        class_body_call

        def empty_method
        end

        def single_call(log)
          log.push(1)
        end

        def endless_call(log) = log.push(1)

        def return_candidate_writes(obj, arr, log)
          obj.attr = 1
        end

        def return_candidate_compound(obj)
          obj.count += 1
        end

        def return_candidate_index(arr)
          arr[0] = 1
        end

        def return_candidate_index_compound(arr)
          arr[0] ||= 1
        end

        def return_candidate_shovel(log)
          log << 1
        end

        def return_candidate_branches(flag, kind, log)
          if flag
            log.push(:if_tail)
          elsif check(kind)
            log.push(:elsif_tail)
          else
            log.push(:else_tail)
          end
        end

        def return_candidate_unless(flag, log)
          unless flag
            log.push(:unless_tail)
          else
            log.push(:unless_else_tail)
          end
        end

        def return_candidate_case(kind, log)
          case fetch(kind)
          when match_a
            log.push(:when_tail)
          else
            log.push(:case_else_tail)
          end
        end

        def return_candidate_case_match(val, log)
          case val
          in Integer => n if valid?(n)
            log.push(n)
          else
            log.push(:in_else_tail)
          end
        end

        def return_candidate_begin(log)
          work
        rescue error_class => err
          log.push(err)
        end

        def return_candidate_parens_and_logic(flag, log)
          flag && (log.push(:rhs_tail))
        end

        def return_candidate_rescue_modifier(log)
          (log.push(:a)) rescue (log.push(:b))
        end

        def block_and_lambda_tails(items, log)
          fn = ->(x) { log.push(x) }
          items.map { |x| log.push(x) }
        end

        def assignments_and_keywords(obj, items, flag, log)
          local = compute(1)
          local += compute(2)
          local ||= compute(3)
          local &&= compute(4)
          @ivar = compute(5)
          @ivar += compute(6)
          @ivar ||= compute(7)
          @ivar &&= compute(8)
          @@cvar = compute(9)
          $gvar = compute(10)
          a, b = pair_a, pair_b
          obj.x, obj.y = 1, 2
          local
          return log.push(:ret) if flag
          log.push(:mod_if) if check_mod(flag)
          log.push(:mod_unless) unless check_mod(flag)
          log.push(:mod_while) while check_mod(flag)
          log.push(:mod_until) until check_mod(flag)
          log.push(:mod_rescue) rescue fallback_call
          flag ? log.push(:tern_t) : log.push(:tern_f)
          flag && log.push(:and_rhs)
          flag || log.push(:or_rhs)
          super(log)
          super
          yield(log)
          items.each do |x|
            next log.push(x) if x.nil?
            break log.push(x) if x == :stop
            x
          end
          class << obj
            sclass_body_call
          end
          return :done
        end

        def conditions_and_arguments(log, x)
          if cond_call(arg_call(x))
            :a
          end
          while loop_cond(x)
            :b
          end
          for i in coll_call(x)
            :c
          end
          "\#{format_val(x)}"
          return recv_call.mid_call(inner_arg)
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/excluded.rb", source)

    # Only `items.each do ... end` inside `assignments_and_keywords` is a standalone non-last call in a def!
    assert_equal 1, mutations.size
    assert_equal "Excluded#assignments_and_keywords", mutations.first.method_scope
    assert mutations.first.original.start_with?("items.each do |x|")
  end

  def test_statement_removal_handles_nested_defs_in_own_context_without_duplication
    source = <<~RUBY
      class Container
        def outer(log, flag)
          log.push(:outer_before)
          def inner(other, flag = (other.push(:inner_default); true))
            if flag
              other.push(:inner_branch)
            end
            other.push(:inner_step)
            other.push(:inner_tail)
          end
          def ((log.push(:receiver_step); fetch_recv)).singleton_inner(other)
            other.push(:singleton_step)
            :singleton_ok
          end
          class << self
            class_level_call
            if flag
              class_branch_call
            end
            def nested_method(other)
              other.push(:nested_class_step)
              :nested_ok
            end
          end
          :outer_ok
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/nested.rb", source)

    assert_equal(
      [
        ["Container#outer", "log.push(:outer_before)"],
        ["Container#outer", "log.push(:receiver_step)"],
        ["Container#inner", "other.push(:inner_default)"],
        ["Container#inner", "other.push(:inner_branch)"],
        ["Container#inner", "other.push(:inner_step)"],
        [nil, "other.push(:singleton_step)"],
        [nil, "other.push(:nested_class_step)"]
      ],
      mutations.map { |m| [m.method_scope, m.original] }
    )

    # Confirm direct StatementRemoval#mutate on outer_def emits only outer's own mutations (no double generation)
    outer_def = Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.body.body.first
    direct_outer = Rbymtnts::Mutators::StatementRemoval.new.mutate(outer_def).map { |loc, _| loc.slice }
    assert_equal ["log.push(:outer_before)", "log.push(:receiver_step)"], direct_outer

    refute mutations.any? { |m| m.original.include?("inner_tail") }
    refute mutations.any? { |m| m.original.include?("class_level_call") }
    refute mutations.any? { |m| m.original.include?("class_branch_call") }
    refute mutations.any? { |m| m.original.include?("fetch_recv") }
  end

  def test_statement_removal_heredoc_boundaries_preserve_valid_syntax
    source = <<~RUBY
      class HeredocCases
        def run(log, items)
          log.push(<<~TXT)
            hello
          TXT
          <<~STRIPPED.strip
            receiver heredoc
          STRIPPED
      log.push(:unindented_after_heredoc)
          log.push(<<~`CMD`)
            echo hi
          CMD
          items.each(<<~ARG) { |x| :done }
            arg body
          ARG
          items.each do |x|
            log.push(<<~INNER)
              inside block
            INNER
            :done
          end
          a(<<~SIB); items.each do |x|
            sibling body
          SIB
            :done
          end
          b(<<~SIB)
            second body with same delimiter
          SIB
          a(<<~SAME); side_call(1)
            same line heredoc
          SAME
          msg = <<~INTERP
            \#{log.push(:in_heredoc_interp); "text"}
          INTERP
          log.push(:after_heredocs)
          msg
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/heredoc_cases.rb", source)

    assert_equal(
      [
        "log.push(:unindented_after_heredoc)",
        "items.each do |x|\n      log.push(<<~INNER)\n        inside block\n      INNER\n      :done\n    end",
        "side_call(1)",
        "log.push(:in_heredoc_interp)",
        "log.push(:after_heredocs)"
      ],
      mutations.map(&:original)
    )

    mutations.each do |m|
      mutated = m.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{mutated}"
    end

    # Outer heredoc opened on the same line before `def` must not be crossed by a multiline removal,
    # while a single-line removal on that same line remains safe.
    outer_heredoc_source = <<~RUBY
      x = <<~EOF; def multi(log); log.push(
        hello
      EOF
        1
      ); :ok; end
      y = <<~EOF
        world
      EOF
      z = <<~ONE; def single(log); log.push(1); :ok; end
        body
      ONE
        def indented_same_line(log); log.push(
          2
        ); :ok; end
    RUBY
    outer_mutations = generator.generate("lib/outer_heredoc.rb", outer_heredoc_source)
    assert_equal ["log.push(1)", "log.push(\n    2\n  )"], outer_mutations.map(&:original)
    assert_equal outer_heredoc_source.sub("def single(log); log.push(1); :ok; end", "def single(log); ; :ok; end"),
      outer_mutations.first.apply(outer_heredoc_source)
  end

  def test_statement_removal_skips_calls_whose_interpolated_heredoc_body_would_be_left_behind
    generator = Rbymtnts::Generator.for_mutators(["statement_removal"])

    # Without the call, the interpolation line reads as a comment and the terminator as a constant,
    # so the result still parses and only the heredoc check rejects it.
    ["log.push(<<~TXT)", "log.push(<<~`TXT`)", "log.push <<~TXT"].each do |call|
      source = "def f(log, x)\n  #{call}\n    \#{x}\n  TXT\n  log.flush\n  x\nend\n"
      assert Prism.parse_success?(source.sub(call, ""), version: Rbymtnts::Generator::PRISM_VERSION)
      assert_equal ["log.flush"], generator.generate("lib/interpolated_heredoc.rb", source).map(&:original), call
    end
  end

  def test_statement_removal_visits_nested_expressions_in_control_positions_and_skips_modifier_loops_directly
    source = <<~RUBY
      class ControlPositions
        def run(log, items, obj, flag, val)
          x = if flag
            compute_a
          else
            compute_b
          end
          consume((log.push(:arg_step); compute_arg))
          return (log.push(:ret_step); compute_ret) if flag
          class << (log.push(:sclass_expr); fetch_obj)
          end
          if (log.push(:if_pred); check_if?)
            :a
          end
          unless (log.push(:unless_pred); check_unless?)
            :b
          end
          case (log.push(:case_pred); fetch_val)
          when (log.push(:when_cond); expected_val)
            :c
          end
          case val
          in Integer => n if (log.push(:in_guard); check_guard?(n))
            :d
          end
          while (log.push(:while_pred); check_while?)
            log.push(:while_body)
          end
          for obj[(log.push(:for_idx); 0)] in (log.push(:for_coll); fetch_items)
            :e
          end
          (log.push(:and_left); check_lhs?) && :f
          items.each { |p = (log.push(:block_param); default_val)| p }
          begin
            :g
          rescue (log.push(:rescue_ex); fetch_error_class) => obj[(log.push(:rescue_ref); 0)]
            :h
          end
          x
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/control_positions.rb", source)

    assert_equal(
      [
        "consume((log.push(:arg_step); compute_arg))",
        "log.push(:arg_step)",
        "log.push(:ret_step)",
        "log.push(:sclass_expr)",
        "log.push(:if_pred)",
        "log.push(:unless_pred)",
        "log.push(:case_pred)",
        "log.push(:when_cond)",
        "log.push(:in_guard)",
        "log.push(:while_pred)",
        "log.push(:while_body)",
        "log.push(:for_idx)",
        "log.push(:for_coll)",
        "log.push(:and_left)",
        "items.each { |p = (log.push(:block_param); default_val)| p }",
        "log.push(:block_param)",
        "log.push(:rescue_ex)",
        "log.push(:rescue_ref)"
      ],
      mutations.map(&:original)
    )

    # Direct mutator invocation must not emit removals for modifier loops/conditionals
    mod_def = Prism.parse("def f(x); a while x; b until x; c if x; d unless x; :ok; end", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::StatementRemoval.new.mutate(mod_def)
  end

  def test_statement_removal_excludes_defined_local_bindings_and_implicit_block_params
    source = <<~RUBY
      class ScopeSafety
        def local_bindings(rows, log, str)
          rows.each_with_object(acc = {}) { |r, h| h[r] = 1 }
          log.push(x = 1)
          log.push(x_op += 1)
          log.push(x_or ||= 2)
          log.push(x_and &&= 3)
          log.push(/(?<hit>\\w+)/ =~ str)
          log.push((a, b = 1, 2))
          log.push(def (h = Object.new).call; end)
          log.push(class << (o = Object.new); self; end)
          register(-> { tmp = 1; tmp })
          register(-> { log.push(it); :done })
          rows.each do |r|
            block_local = r * 2
            log.push(block_local)
            block_local
          end
          [acc, x, x_op, x_or, x_and, hit, a, b, h, o]
        end

        def implicit_params(pairs, items, log)
          pairs.each do
            log.push(:numbered_safe)
            log.push(_2)
            _1.touch
            log.push(class << _2; end)
            items.each { log.push(it); :inner_done }
            use(_1)
          end
          define_method(:hook) do
            log.push(:it_safe)
            log.push(it)
            it.touch
            log.push(def (it).m; end)
            :done
          end
          fn_explicit = ->(x) { log.push(x); :lambda_done }
          fn_numbered = -> { log.push(:lambda_num_safe); log.push(_2); _1.touch; :done }
          fn_it = -> { log.push(:lambda_it_safe); log.push(it); it.touch; :done }
          [fn_explicit, fn_numbered, fn_it]
        end

        def defined_operands(log)
          defined?((log.push(:never_eval); :a))
          defined?(log.push(:never_eval_single))
          :ok
        end
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    mutations = generator.generate("lib/scope_safety.rb", source)

    # Before Ruby 3.4, `it` in a block without parameters is a method call rather than a block parameter,
    # so statements holding its only read in the enclosing block are removed too
    before_it_param = RUBY_VERSION < "3.4"
    assert_equal(
      [
        "register(-> { tmp = 1; tmp })",
        "register(-> { log.push(it); :done })",
        *(["log.push(it)"] if before_it_param),
        "rows.each do |r|\n      block_local = r * 2\n      log.push(block_local)\n      block_local\n    end",
        "log.push(block_local)",
        "pairs.each do\n      log.push(:numbered_safe)\n      log.push(_2)\n      _1.touch\n      log.push(class << _2; end)\n      items.each { log.push(it); :inner_done }\n      use(_1)\n    end",
        "log.push(:numbered_safe)",
        "log.push(_2)",
        "_1.touch",
        "log.push(class << _2; end)",
        "items.each { log.push(it); :inner_done }",
        *(["log.push(it)"] if before_it_param),
        "define_method(:hook) do\n      log.push(:it_safe)\n      log.push(it)\n      it.touch\n      log.push(def (it).m; end)\n      :done\n    end",
        "log.push(:it_safe)",
        "log.push(it)",
        "it.touch",
        "log.push(def (it).m; end)",
        "log.push(x)",
        "log.push(:lambda_num_safe)",
        "log.push(:lambda_it_safe)",
        "log.push(it)",
        "it.touch"
      ],
      mutations.map(&:original)
    )
  end

  def test_statement_removal_preserves_crlf_multibyte_non_utf8_and_deduplication
    crlf_source = "class C\r\n  def run(log)\r\n    log.push(:a) # 日本語\r\n    :ok\r\n  end\r\nend\r\n"
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    crlf_mutations = generator.generate("lib/crlf.rb", crlf_source)
    assert_equal 1, crlf_mutations.size
    assert_equal crlf_source.sub("log.push(:a)", "").b, crlf_mutations.first.apply(crlf_source)

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      class Record記録
        def 実行(履歴)
          履歴.push(:開始) # コメント保持
          :完了
        end
      end
    RUBY
    euc_mutations = generator.generate("lib/euc_stmt.rb", euc_source)
    assert_equal 1, euc_mutations.size
    euc_mutated = euc_mutations.first.apply(euc_source.b)
    assert_equal euc_source.sub("履歴.push(:開始)".encode("EUC-JP"), "".encode("EUC-JP")).b, euc_mutated
    assert Prism.parse(euc_mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
    assert_equal Encoding::UTF_8, euc_mutations.first.original.encoding
    assert_predicate euc_mutations.first.original, :valid_encoding?

    sjis_source = <<~RUBY.encode("Shift_JIS")
      # encoding: shift_jis
      class Record記録
        def 実行(履歴)
          履歴 << "項目"
          :完了
        end
      end
    RUBY
    sjis_mutations = generator.generate("lib/sjis_stmt.rb", sjis_source)
    assert_equal 1, sjis_mutations.size
    sjis_mutated = sjis_mutations.first.apply(sjis_source.b)
    assert_equal sjis_source.sub('履歴 << "項目"'.encode("Shift_JIS"), "".encode("Shift_JIS")).b, sjis_mutated
    assert Prism.parse(sjis_mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
    assert_equal Encoding::UTF_8, sjis_mutations.first.original.encoding
    assert_predicate sjis_mutations.first.original, :valid_encoding?

    # Generator deduplication (identical mutated bytes) + ignored vs active distinction
    post_source = "def post(log, id); log.push(id); :ok; end\n"
    dup_gen = Rbymtnts::Generator.new(
      mutators: [Rbymtnts::Mutators::StatementRemoval.new, Rbymtnts::Mutators::StatementRemoval.new]
    )
    dedup_active, dedup_ignored = dup_gen.generate_filtered("lib/post.rb", post_source) { false }
    assert_equal ["statement_removal"], dedup_active.map(&:mutator)
    assert_equal 0, dedup_ignored

    dedup_only_ignored_active, dedup_only_ignored = dup_gen.generate_filtered("lib/post.rb", post_source) { true }
    assert_equal [], dedup_only_ignored_active
    assert_equal 1, dedup_only_ignored

    default_gen = Rbymtnts::Generator.new
    active, ignored = default_gen.generate_filtered("lib/post.rb", post_source) { |m| m.mutator == "method_body" }
    assert_equal ["statement_removal"], active.map(&:mutator)
    assert_equal 1, ignored
  end

  def test_numeric_boundary_mutator_covers_all_integer_forms_and_positions
    source = <<~RUBY
      class Boundaries
        ZERO = 0 # keep comment
        ZERO_UNDERSCORE = 0_0
        ZERO_HEX = 0x0
        ZERO_BIN = 0b0
        ZERO_OCT = 0o0
        ZERO_DEC = 0d0
        ZERO_LEGACY = 00
        NEG_ZERO = -0
        POS_ZERO = +0
        MAX_RETRIES = 3
        NEG_OFFSET = -5
        POS_SIGNED = +7
        HEX_LIMIT = 0x10
        NEG_HEX = -0x10
        BIN_MASK = 0b101
        NEG_BIN = -0b101
        OCT_MODE = 0o755
        DEC_COUNT = 0d12
        LEGACY_OCT = 010
        UNDERSCORE_NUM = 1_000
        BIG_NUM = 100_000_000_000_000_000_000

        validates :age, min: 0, max: 18

        def evaluate(arr, x, limit = 0, offset: -1)
          foo(0)
          bar -1
          r1 = 0..10
          r2 = -5...-1
          r3 = ..0
          r4 = 0..
          s1 = arr[0]
          s2 = arr[-1]
          s3 = arr[1, 2]
          c1 = x < 10
          c2 = x >= -1
          h = {0 => 1, k: 0}
          interp = "\#{0}"
          case x
          when 0
            :zero
          else
            [r1, r2, r3, r4, s1, s2, s3, c1, c2, h, interp]
          end
        end

        def endless_zero = 0
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericBoundary.new])
    mutations = generator.generate("lib/boundaries.rb", source)

    assert mutations.all? { |m| m.mutator == "numeric_boundary" }
    assert_equal 90, mutations.size

    applied = mutations.map { |m| m.apply(source) }
    expected_pairs = [
      ["ZERO = 0 # keep comment", "ZERO = -1 # keep comment"],
      ["ZERO = 0 # keep comment", "ZERO = 1 # keep comment"],
      ["ZERO_UNDERSCORE = 0_0", "ZERO_UNDERSCORE = -1"],
      ["ZERO_UNDERSCORE = 0_0", "ZERO_UNDERSCORE = 1"],
      ["ZERO_HEX = 0x0", "ZERO_HEX = -1"],
      ["ZERO_HEX = 0x0", "ZERO_HEX = 1"],
      ["ZERO_BIN = 0b0", "ZERO_BIN = -1"],
      ["ZERO_BIN = 0b0", "ZERO_BIN = 1"],
      ["ZERO_OCT = 0o0", "ZERO_OCT = -1"],
      ["ZERO_OCT = 0o0", "ZERO_OCT = 1"],
      ["ZERO_DEC = 0d0", "ZERO_DEC = -1"],
      ["ZERO_DEC = 0d0", "ZERO_DEC = 1"],
      ["ZERO_LEGACY = 00", "ZERO_LEGACY = -1"],
      ["ZERO_LEGACY = 00", "ZERO_LEGACY = 1"],
      ["NEG_ZERO = -0", "NEG_ZERO = -1"],
      ["NEG_ZERO = -0", "NEG_ZERO = 1"],
      ["POS_ZERO = +0", "POS_ZERO = -1"],
      ["POS_ZERO = +0", "POS_ZERO = 1"],
      ["MAX_RETRIES = 3", "MAX_RETRIES = 2"],
      ["MAX_RETRIES = 3", "MAX_RETRIES = 4"],
      ["NEG_OFFSET = -5", "NEG_OFFSET = -6"],
      ["NEG_OFFSET = -5", "NEG_OFFSET = -4"],
      ["POS_SIGNED = +7", "POS_SIGNED = 6"],
      ["POS_SIGNED = +7", "POS_SIGNED = 8"],
      ["HEX_LIMIT = 0x10", "HEX_LIMIT = 15"],
      ["HEX_LIMIT = 0x10", "HEX_LIMIT = 17"],
      ["NEG_HEX = -0x10", "NEG_HEX = -17"],
      ["NEG_HEX = -0x10", "NEG_HEX = -15"],
      ["BIN_MASK = 0b101", "BIN_MASK = 4"],
      ["BIN_MASK = 0b101", "BIN_MASK = 6"],
      ["NEG_BIN = -0b101", "NEG_BIN = -6"],
      ["NEG_BIN = -0b101", "NEG_BIN = -4"],
      ["OCT_MODE = 0o755", "OCT_MODE = 492"],
      ["OCT_MODE = 0o755", "OCT_MODE = 494"],
      ["DEC_COUNT = 0d12", "DEC_COUNT = 11"],
      ["DEC_COUNT = 0d12", "DEC_COUNT = 13"],
      ["LEGACY_OCT = 010", "LEGACY_OCT = 7"],
      ["LEGACY_OCT = 010", "LEGACY_OCT = 9"],
      ["UNDERSCORE_NUM = 1_000", "UNDERSCORE_NUM = 999"],
      ["UNDERSCORE_NUM = 1_000", "UNDERSCORE_NUM = 1001"],
      ["BIG_NUM = 100_000_000_000_000_000_000", "BIG_NUM = 99999999999999999999"],
      ["BIG_NUM = 100_000_000_000_000_000_000", "BIG_NUM = 100000000000000000001"],
      ["min: 0, max: 18", "min: -1, max: 18"],
      ["min: 0, max: 18", "min: 1, max: 18"],
      ["min: 0, max: 18", "min: 0, max: 17"],
      ["min: 0, max: 18", "min: 0, max: 19"],
      ["limit = 0, offset: -1", "limit = -1, offset: -1"],
      ["limit = 0, offset: -1", "limit = 1, offset: -1"],
      ["limit = 0, offset: -1", "limit = 0, offset: -2"],
      ["limit = 0, offset: -1", "limit = 0, offset: 0"],
      ["foo(0)", "foo(-1)"],
      ["foo(0)", "foo(1)"],
      ["bar -1", "bar -2"],
      ["bar -1", "bar 0"],
      ["r1 = 0..10", "r1 = -1..10"],
      ["r1 = 0..10", "r1 = 1..10"],
      ["r1 = 0..10", "r1 = 0..9"],
      ["r1 = 0..10", "r1 = 0..11"],
      ["r2 = -5...-1", "r2 = -6...-1"],
      ["r2 = -5...-1", "r2 = -4...-1"],
      ["r2 = -5...-1", "r2 = -5...-2"],
      ["r2 = -5...-1", "r2 = -5...0"],
      ["r3 = ..0", "r3 = ..-1"],
      ["r3 = ..0", "r3 = ..1"],
      ["r4 = 0..", "r4 = -1.."],
      ["r4 = 0..", "r4 = 1.."],
      ["s1 = arr[0]", "s1 = arr[-1]"],
      ["s1 = arr[0]", "s1 = arr[1]"],
      ["s2 = arr[-1]", "s2 = arr[-2]"],
      ["s2 = arr[-1]", "s2 = arr[0]"],
      ["s3 = arr[1, 2]", "s3 = arr[0, 2]"],
      ["s3 = arr[1, 2]", "s3 = arr[2, 2]"],
      ["s3 = arr[1, 2]", "s3 = arr[1, 1]"],
      ["s3 = arr[1, 2]", "s3 = arr[1, 3]"],
      ["c1 = x < 10", "c1 = x < 9"],
      ["c1 = x < 10", "c1 = x < 11"],
      ["c2 = x >= -1", "c2 = x >= -2"],
      ["c2 = x >= -1", "c2 = x >= 0"],
      ["h = {0 => 1, k: 0}", "h = {-1 => 1, k: 0}"],
      ["h = {0 => 1, k: 0}", "h = {1 => 1, k: 0}"],
      ["h = {0 => 1, k: 0}", "h = {0 => 0, k: 0}"],
      ["h = {0 => 1, k: 0}", "h = {0 => 2, k: 0}"],
      ["h = {0 => 1, k: 0}", "h = {0 => 1, k: -1}"],
      ["h = {0 => 1, k: 0}", "h = {0 => 1, k: 1}"],
      ["interp = \"\#{0}\"", "interp = \"\#{-1}\""],
      ["interp = \"\#{0}\"", "interp = \"\#{1}\""],
      ["when 0", "when -1"],
      ["when 0", "when 1"],
      ["def endless_zero = 0", "def endless_zero = -1"],
      ["def endless_zero = 0", "def endless_zero = 1"]
    ]
    expected_pairs.each do |from, to|
      assert_includes applied, source.sub(from, to), "Expected mutation #{from.inspect} -> #{to.inspect}"
    end
    applied.each do |code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_numeric_boundary_mutator_preserves_unary_signs_operators_and_precedence
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericBoundary.new])

    # Power operator `**` binds tighter than unary `-`, so negative base replacements must be parenthesized
    power_cases = [
      ["0**2", 0, ["(-1)**2", "1**2"]],
      ["0 ** 2", 0, ["(-1) ** 2", "1 ** 2"]],
      ["0 \\\n** 2", 0, ["(-1) \\\n** 2", "1 \\\n** 2"]],
      ["0 \\\r\n** 2", 0, ["(-1) \\\r\n** 2", "1 \\\r\n** 2"]],
      ["0 * 2", 0, ["-1 * 2", "1 * 2"]],
      ["-0**2", 1, ["-(-1)**2", "-1**2"]],
      ["+0**2", 0, ["(-1)**2", "1**2"]],
      ["-1**2", 1, ["-0**2", "-2**2"]],
      ["(-1)**2", 1, ["(-2)**2", "(0)**2"]],
      ["2**0", 3, ["2**-1", "2**1"]],
      ["2**0**2", 3, ["2**(-1)**2", "2**1**2"]]
    ]
    power_cases.each do |expr, target_offset, expected_exprs|
      muts = generator.generate("lib/pow.rb", expr)
      target_muts = muts.select { |m| m.start_offset == target_offset }
      assert_equal expected_exprs, target_muts.map { |m| m.apply(expr) }, "For #{expr.inspect}"
      expected_exprs.each do |mut_expr|
        assert Prism.parse(mut_expr, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby: #{mut_expr.inspect}"
      end
    end

    # Verify AST binding directly: `(-1)**2` is `CallNode(:**)` with `ParenthesesNode(-1)` receiver, NOT `-@` outside `**`
    pow_ast = Prism.parse("(-1)**2", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_instance_of Prism::CallNode, pow_ast
    assert_equal :**, pow_ast.name
    assert_instance_of Prism::ParenthesesNode, pow_ast.receiver
    assert_equal(-1, unwrap_parens(pow_ast.receiver).value)

    # Adjacent unary sign + postfix operators must not merge sign into literal and flip precedence
    unary_postfix_cases = [
      ["-+1.abs", ["-(0).abs", "-(2).abs"]],
      ["-+1\n.abs", ["-(0)\n.abs", "-(2)\n.abs"]],
      ["-+1\n  .abs", ["-(0)\n  .abs", "-(2)\n  .abs"]],
      ["-+1 #\n.abs", ["-(0) #\n.abs", "-(2) #\n.abs"]],
      ["-+1 # a\n.abs", ["-(0) # a\n.abs", "-(2) # a\n.abs"]],
      ["-+1 # comment\n  &.abs", ["-(0) # comment\n  &.abs", "-(2) # comment\n  &.abs"]],
      ["-+1\r\n  .abs", ["-(0)\r\n  .abs", "-(2)\r\n  .abs"]],
      ["-+2[0]", ["-(1)[0]", "-(3)[0]"]],
      ["-+1 [0]", ["-(0) [0]", "-(2) [0]"]],
      ["-+1::abs", ["-(0)::abs", "-(2)::abs"]],
      ["--0.to_s", ["--1.to_s", "-(1).to_s"]]
    ]
    unary_postfix_cases.each do |expr, expected_exprs|
      muts = generator.generate("lib/unary_postfix.rb", expr)
      first_muts = muts.first(2)
      assert_equal expected_exprs, first_muts.map { |m| m.apply(expr) }, "For #{expr.inspect}"
      expected_exprs.each do |mut_expr|
        assert Prism.parse(mut_expr, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby: #{mut_expr.inspect}"
      end
    end

    # Verify AST binding directly: `-(2).abs` keeps unary `-@` outside `.abs`
    unary_ast = Prism.parse("-(2).abs", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_instance_of Prism::CallNode, unary_ast
    assert_equal :-@, unary_ast.name
    assert_instance_of Prism::CallNode, unary_ast.receiver
    assert_equal :abs, unary_ast.receiver.name
    assert_equal 2, unwrap_parens(unary_ast.receiver.receiver).value

    # Non-postfix operators after adjacent double signs must NOT wrap needlessly
    non_postfix_sign_cases = [
      ["-+1..5", ["-0..5", "-2..5"]],
      ["-+1...5", ["-0...5", "-2...5"]],
      ["-+1 & 2", ["-0 & 2", "-2 & 2"]],
      ["-+1 && 2", ["-0 && 2", "-2 && 2"]],
      ["cond ? -+1 : 2", ["cond ? -0 : 2", "cond ? -2 : 2"]],
      ["+1.abs # -", ["0.abs # -", "2.abs # -"]],
      ["x = +1.abs", ["x = 0.abs", "x = 2.abs"]],
      ["x-1.abs", ["x-0.abs", "x-2.abs"]],
      ["--1", ["--2", "-0"]],
      ["-+1", ["-0", "-2"]],
      ["x--1", ["x--2", "x-0"]],
      ["x-+1", ["x-0", "x-2"]],
      ["x-0", ["x--1", "x-1"]],
      ["x+0", ["x+-1", "x+1"]],
      ["x<<0", ["x<<-1", "x<<1"]],
      ["- 4", ["- 3", "- 5"]],
      ["- 0", ["- -1", "- 1"]],
      ["-(6)", ["-(5)", "-(7)"]],
      ["-1.abs", ["-2.abs", "0.abs"]],
      ["0.abs", ["-1.abs", "1.abs"]],
      ["0&.abs", ["-1&.abs", "1&.abs"]],
      ["1?-2:-3", ["0?-2:-3", "2?-2:-3"]]
    ]
    non_postfix_sign_cases.each do |expr, expected_exprs|
      muts = generator.generate("lib/non_postfix.rb", expr)
      assert_equal expected_exprs, muts.first(2).map { |m| m.apply(expr) }, "For #{expr.inspect}"
      expected_exprs.each do |mut_expr|
        assert Prism.parse(mut_expr, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby: #{mut_expr.inspect}"
      end
    end

    # Keyword-adjacent signed literals keep valid keyword separation (and parenthesize negative base of **)
    kw_cases = [
      ["def f; return-1; end", ["def f; return -2; end", "def f; return 0; end"]],
      ["def f; return+1; end", ["def f; return 0; end", "def f; return 2; end"]],
      ["def f; return-0; end", ["def f; return -1; end", "def f; return 1; end"]],
      ["def f; return+0**2; end", ["def f; return (-1)**2; end", "def f; return 1**2; end"]],
      ["if-1; end", ["if -2; end", "if 0; end"]],
      ["unless+2; end", ["unless 1; end", "unless 3; end"]],
      ["a and-3", ["a and -4", "a and -2"]],
      ["b or-4", ["b or -5", "b or -3"]]
    ]
    kw_cases.each do |expr, expected_exprs|
      muts = generator.generate("lib/kw_boundary.rb", expr)
      assert_equal expected_exprs, muts.first(2).map { |m| m.apply(expr) }, "For #{expr.inspect}"
      expected_exprs.each do |mut_expr|
        assert Prism.parse(mut_expr, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby: #{mut_expr.inspect}"
      end
    end

    # Beginning and end of file (with and without trailing newline or trailing comment)
    [
      ["0", ["-1", "1"]],
      ["-42", ["-43", "-41"]],
      ["-42\n", ["-43\n", "-41\n"]],
      ["-+1 # eof comment", ["-0 # eof comment", "-2 # eof comment"]],
      ["-+1", ["-0", "-2"]]
    ].each do |eof_src, expected_outputs|
      eof_muts = generator.generate("lib/eof.rb", eof_src)
      assert_equal expected_outputs, eof_muts.map { |m| m.apply(eof_src) }, "For #{eof_src.inspect}"
    end
  end

  def test_numeric_boundary_mutator_excludes_floats_rationals_imaginaries_and_non_integers
    source = <<~RUBY
      class NonIntegers
        ZERO_FLOAT = 0.0
        ZERO_FLOAT_LONG = 0.00
        POS_FLOAT = 1.5
        NEG_FLOAT = -1.5
        SIGNED_FLOAT = +2.5
        ZERO_EXP = 0e0
        EXP_FLOAT = 1e2
        SCI_FLOAT = 1.5e-2
        NEG_ZERO_FLOAT = -0.0
        POS_ZERO_FLOAT = +0.0
        RAT_ZERO = 0r
        RAT_INT = 1r
        RAT_NEG = -1r
        RAT_FLOAT = 1.5r
        IMAG_ZERO = 0i
        IMAG_INT = 1i
        IMAG_NEG = -1i
        IMAG_FLOAT = 1.5i
        IMAG_RAT = 1ri
        IMAG_NEG_RAT = -1ri
        LINE_NUM = __LINE__
        STR_NUM = "123"
        SINGLE_STR = '0'
        CHAR_LIT = ?0
        SYM_NUM = :"456"
        REGEX_NUM = /789/
      end
    RUBY

    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericBoundary.new])
    assert_equal [], generator.generate("lib/non_integers.rb", source)

    # Direct mutate on non-IntegerNode returns []
    ["1.5", "1r", "1i", "__LINE__", '"1"'].each do |snippet|
      node = Prism.parse(snippet, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
      assert_equal [], Rbymtnts::Mutators::NumericBoundary.new.mutate(node), "Expected [] for #{snippet}"
    end
  end

  def test_numeric_boundary_deduplicates_with_numeric_literal_and_coexists_with_comparison
    source = <<~RUBY
      def check(x)
        return-1 if x < 10
        x == 0 ? 1 : 5
      end
    RUBY

    # Both numeric_literal and numeric_boundary enabled: `return-1 -> return 0` and `1 -> 0` are deduplicated
    both_gen = Rbymtnts::Generator.new(
      mutators: [
        Rbymtnts::Mutators::Comparison.new,
        Rbymtnts::Mutators::NumericLiteral.new,
        Rbymtnts::Mutators::NumericBoundary.new
      ]
    )
    both_muts = both_gen.generate("lib/check.rb", source)
    summary = both_muts.map { |m| [m.mutator, m.original, m.replacement] }

    # Comparison is not speculated away by numeric_boundary (and vice versa)
    assert_includes summary, ["comparison", "<", "<="]
    assert_includes summary, ["comparison", "<", ">"]
    assert_includes summary, ["comparison", "==", "!="]
    assert_includes summary, ["numeric_literal", "10", "0"]
    assert_includes summary, ["numeric_boundary", "10", "9"]
    assert_includes summary, ["numeric_boundary", "10", "11"]

    # Shared zero replacements (`-1 -> 0` and `1 -> 0`) emitted once (from numeric_literal); other boundary values remain
    assert_includes summary, ["numeric_literal", "-1", " 0"]
    assert_includes summary, ["numeric_boundary", "-1", " -2"]
    refute_includes summary, ["numeric_boundary", "-1", " 0"]
    assert_includes summary, ["numeric_literal", "1", "0"]
    assert_includes summary, ["numeric_boundary", "1", "2"]
    refute_includes summary, ["numeric_boundary", "1", "0"]

    # Zero itself is handled only by numeric_boundary
    assert_includes summary, ["numeric_boundary", "0", "-1"]
    assert_includes summary, ["numeric_boundary", "0", "1"]

    # Non-boundary integer 5 has 0 (numeric_literal) and 4, 6 (numeric_boundary)
    assert_includes summary, ["numeric_literal", "5", "0"]
    assert_includes summary, ["numeric_boundary", "5", "4"]
    assert_includes summary, ["numeric_boundary", "5", "6"]

    # Disabling numeric_literal leaves numeric_boundary generating BOTH `0` and `-2`/`2`
    no_lit_active, no_lit_ignored = both_gen.generate_filtered("lib/check.rb", source) { |m| m.mutator == "numeric_literal" }
    no_lit_summary = no_lit_active.map { |m| [m.mutator, m.original, m.replacement] }
    assert_includes no_lit_summary, ["numeric_boundary", "-1", " -2"]
    assert_includes no_lit_summary, ["numeric_boundary", "-1", " 0"]
    assert_includes no_lit_summary, ["numeric_boundary", "1", "0"]
    assert_includes no_lit_summary, ["numeric_boundary", "1", "2"]
    # Ignored: `10 -> 0` and `5 -> 0` (2); `-1 -> 0` and `1 -> 0` are active via numeric_boundary so not ignored
    assert_equal 2, no_lit_ignored

    # Disabling numeric_boundary leaves numeric_literal and comparison intact
    no_bnd_active, no_bnd_ignored = both_gen.generate_filtered("lib/check.rb", source) { |m| m.mutator == "numeric_boundary" }
    no_bnd_summary = no_bnd_active.map { |m| [m.mutator, m.original, m.replacement] }
    assert_includes no_bnd_summary, ["comparison", "<", "<="]
    assert_includes no_bnd_summary, ["numeric_literal", "-1", " 0"]
    assert_includes no_bnd_summary, ["numeric_literal", "10", "0"]
    assert_includes no_bnd_summary, ["numeric_literal", "1", "0"]
    assert_includes no_bnd_summary, ["numeric_literal", "5", "0"]
    refute no_bnd_summary.any? { |mut, _, _| mut == "numeric_boundary" }
    # Ignored: `-2`, `9`, `11`, `-1`(from 0), `1`(from 0), `2`, `4`, `6` = 8 (`-1 -> 0` and `1 -> 0` are active via numeric_literal)
    assert_equal 8, no_bnd_ignored

    # Disabling comparison leaves numeric_boundary intact on `x < 10` and `x == 0`
    no_cmp_active, no_cmp_ignored = both_gen.generate_filtered("lib/check.rb", source) { |m| m.mutator == "comparison" }
    no_cmp_summary = no_cmp_active.map { |m| [m.mutator, m.original, m.replacement] }
    assert_includes no_cmp_summary, ["numeric_boundary", "10", "9"]
    assert_includes no_cmp_summary, ["numeric_boundary", "10", "11"]
    assert_includes no_cmp_summary, ["numeric_boundary", "0", "-1"]
    assert_includes no_cmp_summary, ["numeric_boundary", "0", "1"]
    assert_equal 3, no_cmp_ignored
  end

  def test_numeric_boundary_and_numeric_literal_emit_one_zero_when_a_sign_precedes_the_literal
    generator = Rbymtnts::Generator.for_mutators(%w[numeric_literal numeric_boundary])

    {
      "-+1.abs" => ["-(0).abs", "-(2).abs"],
      "+-1.abs" => ["+(0).abs", "+-2.abs"],
      "--1.abs" => ["-(0).abs", "--2.abs"],
      "++1.abs" => ["+(0).abs", "+(2).abs"]
    }.each do |source, (zero, other)|
      mutations = generator.generate("lib/signs.rb", source)
      assert_equal [["numeric_literal", zero], ["numeric_boundary", other]],
        mutations.map { |m| [m.mutator, m.apply(source)] }, "For #{source.inspect}"
    end
  end

  def test_numeric_boundary_preserves_bom_crlf_comments_and_non_utf8_encodings
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericBoundary.new])

    bom_crlf = "\xEF\xBB\xBF# 日本語コメント\r\nLIMIT = 0 # 末尾コメント\r\n"
    bom_muts = generator.generate("lib/bom_crlf.rb", bom_crlf)
    assert_equal %w[-1 1], bom_muts.map(&:replacement)
    assert_equal "\xEF\xBB\xBF# 日本語コメント\r\nLIMIT = -1 # 末尾コメント\r\n".b, bom_muts[0].apply(bom_crlf.b)
    assert_equal "\xEF\xBB\xBF# 日本語コメント\r\nLIMIT = 1 # 末尾コメント\r\n".b, bom_muts[1].apply(bom_crlf.b)

    euc_source = "# encoding: euc-jp\nclass Price料金\n  単価 = 100 # 税抜き\nend\n".encode("EUC-JP")
    euc_muts = generator.generate("lib/euc_boundary.rb", euc_source)
    assert_equal %w[99 101], euc_muts.map(&:replacement)
    euc_muts.each_with_index do |m, idx|
      expected_val = (idx == 0) ? "99" : "101"
      mutated = m.apply(euc_source.b)
      assert_equal euc_source.sub("100".encode("EUC-JP"), expected_val.encode("EUC-JP")).b, mutated
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
      assert_equal Encoding::UTF_8, m.original.encoding
      assert_predicate m.original, :valid_encoding?
    end

    sjis_source = "# encoding: shift_jis\nclass Price料金\n  下限 = -1 # 最小値\nend\n".encode("Shift_JIS")
    sjis_muts = generator.generate("lib/sjis_boundary.rb", sjis_source)
    assert_equal %w[-2 0], sjis_muts.map(&:replacement)
    sjis_muts.each_with_index do |m, idx|
      expected_val = (idx == 0) ? "-2" : "0"
      mutated = m.apply(sjis_source.b)
      assert_equal sjis_source.sub("-1".encode("Shift_JIS"), expected_val.encode("Shift_JIS")).b, mutated
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?
      assert_equal Encoding::UTF_8, m.original.encoding
      assert_predicate m.original, :valid_encoding?
    end
  end

  def test_visibility_removal_is_optional_and_selectable
    refute_includes Rbymtnts::Generator.default_mutators.map(&:name), "visibility_removal"
    assert_equal %w[alias_swap find_detect_swap cardinality_swap visibility_removal rails_persistence argument_removal argument_swap symbol_literal rails_association_dependent method_chain_removal], Rbymtnts::Mutators::OPTIONAL_NAMES
    assert_equal %w[visibility_removal], Rbymtnts::Mutators.build(%w[visibility_removal]).map(&:name)

    source = "class Account\n  private\n  def pin; end\nend\n"
    assert_empty Rbymtnts::Generator.new.generate("lib/account.rb", source).select { |m| m.mutator == "visibility_removal" }
    assert_equal ["visibility_removal"],
      Rbymtnts::Generator.for_mutators(["visibility_removal"]).generate("lib/account.rb", source).map(&:mutator)
  end

  def test_visibility_removal_targets_each_valid_form_in_class_module_and_singleton_class_bodies
    source = <<~RUBY
      class Account
        def open_api; end
        private
        def hidden; end
        protected
        def guarded; end
        public
        def reopened; end
        private()
        private :open_api
        protected :hidden, "guarded"
        public :"hidden", %s(guarded), ?x
        private [:a, :b]
        private(%i[c d e])
        public %w[f g]
        private(:h, :i)
        private def inline_a; end
        protected def inline_b = 1
        public(def inline_c; end)
        private_class_method :build, "create"
        public_class_method [:build]
        private_class_method def self.factory; end
        public_class_method(def self.open_factory = 1)
        private; def after_semicolon; end # keep comment
        class << self
          private
          def singleton_hidden; end
          public :singleton_hidden
        end
      end

      module Helpers
        private
        def helper; end
      rescue StandardError
        public :helper
      else
        private :helper
      ensure
        protected :helper
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["visibility_removal"])
    mutations = generator.generate("lib/account.rb", source)

    expected = [
      [3, "  private\n  def hidden", "  \n  def hidden"],
      [5, "  protected\n  def guarded", "  \n  def guarded"],
      [7, "  public\n  def reopened", "  \n  def reopened"],
      [9, "  private()\n", "  \n"],
      [10, "  private :open_api\n", "  \n"],
      [11, "protected :hidden, \"guarded\"", "protected \"guarded\""],
      [11, "protected :hidden, \"guarded\"", "protected :hidden"],
      [12, "public :\"hidden\", %s(guarded), ?x", "public %s(guarded), ?x"],
      [12, "public :\"hidden\", %s(guarded), ?x", "public :\"hidden\", ?x"],
      [12, "public :\"hidden\", %s(guarded), ?x", "public :\"hidden\", %s(guarded)"],
      [13, "private [:a, :b]", "private [:b]"],
      [13, "private [:a, :b]", "private [:a]"],
      [14, "private(%i[c d e])", "private(%i[d e])"],
      [14, "private(%i[c d e])", "private(%i[c e])"],
      [14, "private(%i[c d e])", "private(%i[c d])"],
      [15, "public %w[f g]", "public %w[g]"],
      [15, "public %w[f g]", "public %w[f]"],
      [16, "private(:h, :i)", "private(:i)"],
      [16, "private(:h, :i)", "private(:h)"],
      [17, "private def inline_a; end", "def inline_a; end"],
      [18, "protected def inline_b = 1", "def inline_b = 1"],
      [19, "public(def inline_c; end)", "def inline_c; end"],
      [20, "private_class_method :build, \"create\"", "private_class_method \"create\""],
      [20, "private_class_method :build, \"create\"", "private_class_method :build"],
      [21, "  public_class_method [:build]\n", "  \n"],
      [22, "private_class_method def self.factory; end", "def self.factory; end"],
      [23, "public_class_method(def self.open_factory = 1)", "def self.open_factory = 1"],
      [24, "private; def after_semicolon; end # keep comment", "; def after_semicolon; end # keep comment"],
      [26, "    private\n    def singleton_hidden", "    \n    def singleton_hidden"],
      [28, "    public :singleton_hidden\n", "    \n"],
      [33, "  private\n  def helper", "  \n  def helper"],
      [36, "  public :helper\n", "  \n"],
      [38, "  private :helper\n", "  \n"],
      [40, "  protected :helper\n", "  \n"]
    ]
    assert_equal(
      expected.map { |line, from, to| [line, replace_once(source, from, to)] },
      mutations.map { |m| [m.start_line, m.apply(source)] }
    )
    assert mutations.all? { |m| m.mutator == "visibility_removal" && m.method_scope.nil? }
    mutations.each { |m| assert Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success? }
  end

  def test_visibility_removal_changes_only_the_removed_names_line_in_multiline_lists
    source = <<~RUBY
      module Lists
        private :a,
                :b
        private :c, # about c
                :d  # about d
        private(:e, # about e
                :f)
        private :g, :h, # about h
                :i
        private [
          :j, # about j
          :k
        ]
        private :l, \\
          :m
        private def n
          1
        end
        private(
          def o; end
        )
        private :p,
      =begin
      An embedded document between names stays untouched.
      =end
          :q, :r
        private %i[
          y
          z
        ]
        private(:w \\
          , :x)
        private(:cc, :dd # x, y
        )
        private:s1,
          :s2
        private:t1, ?t
        private:t2,
          %s(t3)
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["visibility_removal"]).generate("lib/lists.rb", source)

    expected = [
      # Without parentheses the first and last names on their own lines are replaced by a neighbouring name.
      ["private :a,", "private :b,"],
      [":a,\n          :b", ":a,\n          :a"],
      ["private :c, # about c", "private :d, # about c"],
      [":d  # about d", ":c  # about d"],
      ["private(:e, # about e", "private(# about e"],
      ["          :f)", "          )"],
      ["private :g, :h, # about h", "private :h, # about h"],
      ["private :g, :h, # about h", "private :g, # about h"],
      ["# about h\n          :i", "# about h\n          :h"],
      ["    :j, # about j", "    # about j"],
      ["# about j\n    :k", "# about j\n    "],
      ["private :l, \\", "private :m, \\"],
      ["\\\n    :m", "\\\n    :l"],
      ["private def n", "def n"],
      ["private(\n    def o; end\n  )", "\n    def o; end\n  "],
      ["private :p,", "private :q,"],
      ["    :q, :r", "    :r"],
      ["    :q, :r", "    :q"],
      ["%i[\n    y", "%i[\n    "],
      ["    z\n  ]", "    \n  ]"],
      ["private(:w \\", "private(:x \\"],
      ["    , :x)", "    , )"],
      ["private(:cc, :dd # x, y", "private(:dd # x, y"],
      ["private(:cc, :dd # x, y", "private(:cc # x, y"],
      # A replacement for a name written right after the method name keeps a space before it.
      ["private:s1,", "private :s2,"],
      ["private:s1,\n    :s2", "private:s1,\n    :s1"],
      ["private:t1, ?t", "private ?t"],
      ["private:t1, ?t", "private:t1"],
      ["private:t2,", "private %s(t3),"],
      ["    %s(t3)", "    :t2"]
    ]
    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }
    # Each name's removal stays on that name's line, so line-based directives and diff filtering select only it.
    # A parenthesized `def` spans the whole call.
    assert_equal(
      [2, 3, 4, 5, 6, 7, 8, 8, 9, 11, 12, 14, 15, 16, [19, 21], 22, 26, 26, 28, 29, 31, 32, 33, 33, 35, 36, 37, 37, 38, 39],
      mutations.map { |m| (m.start_line == m.end_line) ? m.start_line : [m.start_line, m.end_line] }
    )
    # Mutants parse without new warnings, so suites run with -w and strict warnings do not detect them spuriously.
    assert_empty Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION).warnings
    mutations.each do |m|
      result = Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION)
      assert result.success?
      assert_empty result.warnings.map(&:message), "Unexpected warning in:\n#{m.apply(source)}"
    end

    # Each remaining name stays inside the original call (no statement split leaves a bare `private`).
    mutations.each do |m|
      body = Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.body.body
      bare = body.select { |stmt| stmt.is_a?(Prism::CallNode) && stmt.arguments.nil? }
      assert_empty bare, "Unexpected bare visibility call in:\n#{m.apply(source)}"
    end
  end

  def test_visibility_removal_keeps_parenthesized_contents_handles_trailing_commas_and_wrapped_arguments
    source = <<~RUBY
      class Account
        private(def a = <<~SQL
          SELECT 1
        SQL
        )
        def c = <<~SQL
          SELECT 2
        SQL
        private(
          # Returns the cached token
          def o; end # trailing, kept
        )
        private(
          :c, # x
          :d, # y
        )
        private [
          :e,
          :f,
        ]
        private(:g, :h,)
        private (def d; end)
        private (:c)
        private((:d))
        private ([:e, :f])
        private (:g), (:h)
        private((def z; end))
        private(def t; end,)
        private(
          def u
          end, # after
        )
        private_class_method(def self.v; end ,)
        private((def w; end),)
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["visibility_removal"]).generate("lib/account.rb", source)

    expected = [
      ["private(def a = <<~SQL\n    SELECT 1\n  SQL\n  )", "def a = <<~SQL\n    SELECT 1\n  SQL\n  "],
      ["private(\n    # Returns the cached token\n    def o; end # trailing, kept\n  )", "\n    # Returns the cached token\n    def o; end # trailing, kept\n  "],
      ["    :c, # x", "    # x"],
      ["    :d, # y", "    # y"],
      ["    :e,\n", "    \n"],
      ["    :f,\n", "    \n"],
      ["private(:g, :h,)", "private(:h,)"],
      ["private(:g, :h,)", "private(:g, )"],
      ["  private (def d; end)", "  (def d; end)"],
      ["  private (:c)\n", "  \n"],
      ["  private((:d))\n", "  \n"],
      ["private ([:e, :f])", "private ([:f])"],
      ["private ([:e, :f])", "private ([:e])"],
      ["private (:g), (:h)", "private (:h)"],
      ["private (:g), (:h)", "private (:g)"],
      ["  private((def z; end))", "  (def z; end)"],
      # A trailing comma after a `def` argument is dropped with the modifier; comments after it stay.
      ["private(def t; end,)", "def t; end"],
      ["private(\n    def u\n    end, # after\n  )", "\n    def u\n    end # after\n  "],
      ["private_class_method(def self.v; end ,)", "def self.v; end "],
      ["private((def w; end),)", "(def w; end)"]
    ]
    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }
    mutations.each { |m| assert Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success? }
  end

  def test_visibility_removal_excludes_non_targets
    source = <<~RUBY
      private
      private :top_level

      class Excluded
        module_function
        module_function :a
        private_constant :X
        public_constant :Y
        private_class_method
        private []
        private %i[]
        private name_var
        private :a, name_var
        private :"dyn_\#{x}"
        private "dyn_\#{x}"
        private *names
        private :a, *names
        private [:a, name_var]
        private [*names]
        private :a, [:b]
        private [:a, :b], :c
        private(def mixed; end, :b)
        private attr_reader :q
        private alias_method(:r, :s)
        private(&blk)
        private(:a, &blk)
        private :a do
        end
        private { }
        private(a: 1)
        private <<~NAME
          heredoc_name
        NAME
        private def a; end, def b; end
        private :a, def c; end
        private (:a; :b)
        private ()
        self.private :a
        self.private
        other.public :a
        x = private :a
        private :a if cond
        private if cond
        (private :a)
        foo(private(:a))
        memoize private def memo; end

        def inside_method
          private :a
          private
        end

        Class.new do
          private :a
          private
        end

        included do
          private
          def concern_method; end
        end

        public :sentinel
        private = 1
        private
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["visibility_removal"]).generate("lib/excluded.rb", source)

    # Only the sentinel is a target; the trailing `private` reads the local variable assigned by `private = 1`.
    assert_equal [["public :sentinel", ""]], mutations.map { |m| [m.original, m.replacement] }
  end

  def test_visibility_removal_keeps_definitions_and_changes_only_external_callability
    source = <<~RUBY
      class Account
        def self.build; :build; end
        private_class_method :build
        private_class_method def self.secret_factory; :secret_factory; end

        def balance; :balance; end
        def statement; :statement; end
        private :balance, :statement
        private
        def pin; :pin; end
        public
        def summary; :summary; end
        protected def compare_key; :compare_key; end

        class << self
          private
          def audit; :audit; end
        end
      end
    RUBY

    profile = lambda do |code|
      account = Module.new.module_eval("#{code}\nAccount", __FILE__, __LINE__)
      instance = account.new
      singleton = %i[build secret_factory audit].to_h { |m| [m, [account.respond_to?(m), account.send(m)]] }
      instances = %i[balance statement pin summary compare_key].to_h { |m| [m, [instance.respond_to?(m), instance.send(m)]] }
      singleton.merge(instances)
    end

    original = profile.call(source)
    assert_equal(
      {
        build: [false, :build], secret_factory: [false, :secret_factory], audit: [false, :audit],
        balance: [false, :balance], statement: [false, :statement], pin: [false, :pin],
        summary: [true, :summary], compare_key: [false, :compare_key]
      },
      original
    )

    mutations = Rbymtnts::Generator.for_mutators(["visibility_removal"]).generate("lib/account.rb", source)
    expected_changes = [
      [3, {build: [true, :build]}],
      [4, {secret_factory: [true, :secret_factory]}],
      [8, {balance: [true, :balance]}],
      [8, {statement: [true, :statement]}],
      [9, {pin: [true, :pin]}],
      [11, {summary: [false, :summary]}],
      [13, {compare_key: [true, :compare_key]}],
      [16, {audit: [true, :audit]}]
    ]
    assert_equal expected_changes.map(&:first), mutations.map(&:start_line)
    mutations.zip(expected_changes).each do |mutation, (_line, changes)|
      assert_equal original.merge(changes), profile.call(mutation.apply(source)), "Unexpected profile after #{mutation.location_label}"
    end
  end

  def test_visibility_removal_preserves_bom_crlf_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFclass Account口座", "  private :残高, :暗証 # 秘密", "  private :a,", "    :b",
      "  private(:c, # 注記", "    :d)", "  private :e, \\", "    :f", "  private(:g \\", "    , :h)",
      "  private(def 明細; end, # 注記", "  )", "  private", "  def x; end", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    generator = Rbymtnts::Generator.for_mutators(["visibility_removal"])
    crlf_mutations = generator.generate("lib/crlf.rb", crlf_source)
    expected = [
      ["private :残高, :暗証", "private :暗証"],
      ["private :残高, :暗証", "private :残高"],
      ["private :a,", "private :b,"],
      ["    :b\r\n", "    :a\r\n"],
      ["private(:c, # 注記", "private(# 注記"],
      ["    :d)", "    )"],
      ["private :e, \\", "private :f, \\"],
      ["    :f\r\n", "    :e\r\n"],
      ["private(:g \\", "private(:h \\"],
      ["    , :h)", "    , )"],
      ["private(def 明細; end, # 注記\r\n  )", "def 明細; end # 注記\r\n  "],
      ["  private\r\n  def x", "  \r\n  def x"]
    ]
    assert_equal(
      expected.map { |from, to| replace_once(crlf_source, from.b, to.b) },
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["  private :残高, :暗証 # 秘密"], crlf_mutations.first.before_lines
    assert_equal ["  private :暗証 # 秘密"], crlf_mutations.first.after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      class Account口座
        private :残高, # 金額
                :暗証
        private(def 明細; "明細"; end, # 金額
        )
        private(:甲, :乙 # 金額
        )
      end
    RUBY
    # Byte-level matching keeps non-UTF-8 sources free of regexp encoding warnings.
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc.rb", euc_source) }
    euc_expected = [
      ["private :残高,", "private :暗証,"],
      ["          :暗証", "          :残高"],
      ["private(def 明細; \"明細\"; end, # 金額\n  )", "def 明細; \"明細\"; end # 金額\n  "],
      ["private(:甲, :乙", "private(:乙"],
      ["private(:甲, :乙", "private(:甲"]
    ]
    assert_equal(
      euc_expected.map { |from, to| replace_once(euc_source.b, from.encode("EUC-JP").b, to.encode("EUC-JP").b) },
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    euc_mutations.each { |m| assert Prism.parse(m.apply(euc_source.b), version: Rbymtnts::Generator::PRISM_VERSION).success? }
    assert_equal "def 明細; \"明細\"; end # 金額\n  ", euc_mutations.fetch(2).replacement

    sjis_source = "# encoding: shift_jis\nclass Account口座\n  public :残高, :暗証\nend\n".encode("Shift_JIS")
    sjis_mutations = generator.generate("lib/sjis.rb", sjis_source)
    assert_equal(
      [
        sjis_source.sub("public :残高, :暗証".encode("Shift_JIS"), "public :暗証".encode("Shift_JIS")).b,
        sjis_source.sub("public :残高, :暗証".encode("Shift_JIS"), "public :残高".encode("Shift_JIS")).b
      ],
      sjis_mutations.map { |m| m.apply(sjis_source.b) }
    )

    # Bytes that are invalid in the source encoding inside comments do not stop generation.
    invalid_source = "class A\n  private :a, # caf\xE9\n    :b\n  private(def c; end, # caf\xE9\n  )\n  private(:d, :e # caf\xE9\n  )\nend\n".b
    invalid_mutations = generator.generate("lib/invalid.rb", invalid_source)
    invalid_expected = [
      ["private :a,", "private :b,"],
      ["    :b\n", "    :a\n"],
      ["private(def c; end, # caf\xE9\n  )", "def c; end # caf\xE9\n  "],
      ["private(:d, :e", "private(:e"],
      ["private(:d, :e", "private(:d"]
    ]
    assert_equal(
      invalid_expected.map { |from, to| replace_once(invalid_source, from.b, to.b) },
      invalid_mutations.map { |m| m.apply(invalid_source) }
    )
  end

  CONCERN_DECLARATION_MUTATORS = %w[mixin_removal declaration_removal attr_accessor visibility_removal].freeze

  class RailsContextProbe
    include Rbymtnts::Mutators::RailsContext

    public :rails_model_class?, :rails_controller_class?, :rails_concern?, :rails_controller_concern?,
      :extract_concern_blocks
  end

  def test_rails_context_recognizes_models_and_controllers_by_explicit_direct_superclass
    source = <<~RUBY
      class User < ApplicationRecord
        class Preference
          include Settings
        end
      end
      class Account < ::ApplicationRecord; end
      class LegacyRecord < ActiveRecord::Base; end
      class RootRecord < ::ActiveRecord::Base; end
      module Admin
        class Item < ApplicationRecord; end
      end
      class PostsController < ApplicationController
        class Form; end
      end
      class RootController < ::ApplicationController; end
      class BaseController < ActionController::Base; end
      class RootBaseController < ::ActionController::Base; end
      class ApiController < ActionController::API; end
      class RootApiController < ::ActionController::API; end

      Model = ActiveRecord::Base
      class AliasedModel < Model; end
      AR = ActiveRecord
      class AliasedNamespace < AR::Base; end
      class CustomBase < BaseRecord; end
      class Indirect < User; end
      class IndirectController < PostsController; end
      class NamespacedBase < Admin::ApplicationRecord; end
      class DeeperBase < ActiveRecord::Base::Child; end
      class PrefixedBase < Lib::ActiveRecord::Base; end
      class SelfScoped < self::ApplicationRecord; end
      class Wrapped < (ApplicationRecord); end
      class Migration < ActiveRecord::Migration[7.1]; end
      class Metal < ActionController::Metal; end
      class Reopened; end
      class << self; end
      module ApplicationRecord; end
    RUBY

    probe = RailsContextProbe.new
    kinds = {}
    each_namespace_node(Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION).value) do |node|
      name = node.is_a?(Prism::SingletonClassNode) ? "<< self" : node.constant_path.slice
      kinds[name] = [probe.rails_model_class?(node), probe.rails_controller_class?(node)]
    end

    models = %w[User Account LegacyRecord RootRecord Item]
    controllers = %w[PostsController RootController BaseController RootBaseController ApiController RootApiController]
    others = %w[
      Preference Admin Form AliasedModel AliasedNamespace CustomBase Indirect IndirectController NamespacedBase
      DeeperBase PrefixedBase SelfScoped Wrapped Migration Metal Reopened ApplicationRecord
    ] + ["<< self"]
    expected = models.to_h { |name| [name, [true, false]] }
      .merge(controllers.to_h { |name| [name, [false, true]] })
      .merge(others.to_h { |name| [name, [false, false]] })
    assert_equal expected.sort, kinds.sort
  end

  def test_rails_context_recognizes_custom_controller_superclasses_and_controller_concerns
    controller_source = <<~RUBY
      class Api::V1::FiltersController < Api::BaseController; end
      class RootAdminController < ::Admin::BaseController; end
      class IndirectController < PostsController; end
      class CustomWebController < CustomWeb::Base; end
      class MetalController < ActionController::Metal; end
      class User < ApplicationRecord; end
      class SelfScoped < self::BaseController; end
      class Wrapped < (BaseController); end
      class Indexed < Api::BaseController[1]; end
      class PlainClass; end
    RUBY
    parsed_controllers = Prism.parse(controller_source, version: Rbymtnts::Generator::PRISM_VERSION).value

    classify = lambda do |probe, root = parsed_controllers|
      matched = []
      each_namespace_node(root) do |node|
        next if node.is_a?(Prism::SingletonClassNode)

        matched << node.constant_path.slice if probe.rails_controller_class?(node)
      end
      matched
    end

    in_controllers_probe = RailsContextProbe.new(file_path: "app/controllers/api/v1/filters_controller.rb")
    assert_equal "app/controllers/api/v1/filters_controller.rb", in_controllers_probe.rails_file_path
    assert_equal %w[Api::V1::FiltersController RootAdminController IndirectController], classify.call(in_controllers_probe)
    assert_equal %w[Api::V1::FiltersController RootAdminController IndirectController],
      classify.call(RailsContextProbe.new(file_path: "./app/controllers/posts_controller.rb"))

    [
      nil,
      "app/models/filter.rb",
      "app/controllers_helper/filters_controller.rb",
      "lib/app/controllers/filters_controller.rb",
      "/app/controllers/filters_controller.rb",
      "lib/flow_controller.rb"
    ].each do |non_controller_path|
      assert_empty classify.call(RailsContextProbe.new(file_path: non_controller_path)),
        "Expected no heuristic *Controller match for #{non_controller_path.inspect}"
    end

    configured_probe = RailsContextProbe.new(
      rails_controller_superclasses: ["CustomWeb::Base", "::ActionController::Metal"],
      file_path: "packs/web/custom_controller.rb"
    )
    assert_equal %w[CustomWebController MetalController], classify.call(configured_probe)

    euc_base = "Custom基底Base".encode("EUC-JP")
    euc_source = "# encoding: euc-jp\nclass PostsController < Custom基底Base; end\nclass Other < Other別Base; end\n".encode("EUC-JP")
    euc_probe = RailsContextProbe.new(rails_controller_superclasses: [euc_base])
    assert_equal ["PostsController"], classify.call(euc_probe, Prism.parse(euc_source, version: Rbymtnts::Generator::PRISM_VERSION).value)

    extended_only = Object.new.extend(Rbymtnts::Mutators::RailsContext)
    refute extended_only.send(:rails_controller_class?, parsed_controllers.statements.body.first)

    concern_source = <<~RUBY
      module Authenticatable
        extend ActiveSupport::Concern

        def require_user!
          head :unauthorized
        end
      end

      module BracedConcern
        extend ::ActiveSupport::Concern
        included { before_action :auth }

        module NestedPlain
          def helper = nil
        end
      end

      module MultiExtendConcern
        extend Helpers, ActiveSupport::Concern
      end

      module IncludedNotExtended
        include ActiveSupport::Concern
      end

      module ReceiverExtend
        self.extend ActiveSupport::Concern
      end

      module AliasedExtend
        Concern = ActiveSupport::Concern
        extend Concern
      end

      module PlainModule
        def helper = nil
      end

      class ClassWithConcern
        extend ActiveSupport::Concern
      end
    RUBY
    parsed_concerns = Prism.parse(concern_source, version: Rbymtnts::Generator::PRISM_VERSION).value
    concern_flags = lambda do |file_path|
      probe = RailsContextProbe.new(file_path: file_path)
      result = {}
      each_namespace_node(parsed_concerns) do |node|
        result[node.constant_path.slice] = [probe.rails_concern?(node), probe.rails_controller_concern?(node)]
      end
      result
    end

    true_concerns = %w[Authenticatable BracedConcern MultiExtendConcern]
    non_concerns = %w[NestedPlain IncludedNotExtended ReceiverExtend AliasedExtend PlainModule ClassWithConcern]

    ["app/controllers/concerns/authenticatable.rb", "./app/controllers/api/authenticatable.rb"].each do |ctrl_path|
      expected_ctrl = true_concerns.to_h { |n| [n, [true, true]] }.merge(non_concerns.to_h { |n| [n, [false, false]] })
      assert_equal expected_ctrl.sort, concern_flags.call(ctrl_path).sort
    end

    [nil, "app/models/concerns/trackable.rb", "lib/trackable.rb", "app/controllers_helper/c.rb"].each do |other_path|
      expected_other = true_concerns.to_h { |n| [n, [true, false]] }.merge(non_concerns.to_h { |n| [n, [false, false]] })
      assert_equal expected_other.sort, concern_flags.call(other_path).sort
    end

    non_array_err = assert_raises(ArgumentError) do
      Rbymtnts::Mutators::RailsContext.parse_controller_superclasses("Api::Base")
    end
    assert_equal "rails_controller_superclasses must be an Array", non_array_err.message

    [
      123, "", "::", "::::Api::Base", "Api::", "Api::::Base", "foo", "Api::base",
      "self::Base", "(Api::Base)", "Api :: Base", "Api::Base # comment", "Api::Base\n",
      "BEGIN", "A\xFF".b, (+"A\xFF").force_encoding("UTF-8")
    ].each do |invalid_path|
      assert_nil Rbymtnts::Mutators::RailsContext.parse_constant_path(invalid_path),
        "Expected nil for #{invalid_path.inspect}"
      err = assert_raises(ArgumentError) do
        Rbymtnts::Mutators.build(["boolean"], rails_controller_superclasses: [invalid_path])
      end
      assert_equal "Invalid controller superclass constant path: #{invalid_path.inspect}", err.message
    end
  end

  def test_rails_context_extracts_concern_blocks_and_kinds_in_source_order
    source = <<~RUBY
      module Trackable
        include BeforeExtend
        extend ActiveSupport::Concern
        included do
          include First
        rescue NameError
          include Rescued
        end
        class_methods { attr_reader :second }
        included(Base) do
          include WithArgument
        end
        included do
        end
        self.included do
          include WithReceiver
        end
        included(&block)
        included
      end
    RUBY

    probe = RailsContextProbe.new
    concern = Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    blocks = probe.extract_concern_blocks(concern)
    assert_equal [[4, :included], [9, :class_methods], [13, :included]],
      blocks.map { |call, (block, kind)| [call.location.start_line, kind] }
    blocks.each { |call, (block, _kind)| assert_same call.block, block }
    assert_empty probe.extract_concern_blocks(Prism.parse("class Host\n  extend ActiveSupport::Concern\n  included { include A }\nend\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
  end

  def test_concern_included_and_class_methods_declarations_are_mutated_like_class_body_declarations
    source = <<~RUBY
      module Trackable
        extend ActiveSupport::Concern
        include ModuleLevel

        included do
          include Auditable
          extend Finders
          prepend Instrumented
          delegate :name, to: :owner
          alias_method :label, :name
          attr_reader :tag
          attr_accessor :note
          private :secret
          protected
          def compare_key; end
        end

        class_methods do
          extend ClassFinders
          alias_method :lookup, :find
          attr_writer :config
          private_class_method :build
          public
        end
      end

      module Braced
        extend ::ActiveSupport::Concern
        included { include BracedMixin }
        class_methods { attr_reader :braced }
      end

      module WithParameters
        extend Helpers, ActiveSupport::Concern
        included do |base|
          include ParameterMixin
        end
      end

      module Rescuing
        extend ActiveSupport::Concern
        included do
          include BeforeRescue
        rescue NameError
          include InRescue
        else
          include InElse
        ensure
          include InEnsure
        end
        included do
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(CONCERN_DECLARATION_MUTATORS).generate("lib/trackable.rb", source)

    assert_equal(
      [
        [2, "mixin_removal", "extend ActiveSupport::Concern", ""],
        [3, "mixin_removal", "include ModuleLevel", ""],
        [6, "mixin_removal", "include Auditable", ""],
        [7, "mixin_removal", "extend Finders", ""],
        [8, "mixin_removal", "prepend Instrumented", ""],
        [19, "mixin_removal", "extend ClassFinders", ""],
        [9, "declaration_removal", "delegate :name, to: :owner", ""],
        [10, "declaration_removal", "alias_method :label, :name", ""],
        [20, "declaration_removal", "alias_method :lookup, :find", ""],
        [11, "attr_accessor", "attr_reader :tag", ""],
        [12, "attr_accessor", "attr_accessor :note", ""],
        [12, "attr_accessor", "attr_accessor", "attr_reader"],
        [12, "attr_accessor", "attr_accessor", "attr_writer"],
        [21, "attr_accessor", "attr_writer :config", ""],
        [13, "visibility_removal", "private :secret", ""],
        [14, "visibility_removal", "protected", ""],
        [22, "visibility_removal", "private_class_method :build", ""],
        [23, "visibility_removal", "public", ""],
        [28, "mixin_removal", "extend ::ActiveSupport::Concern", ""],
        [29, "mixin_removal", "include BracedMixin", ""],
        [30, "attr_accessor", "attr_reader :braced", ""],
        [34, "mixin_removal", "extend Helpers, ActiveSupport::Concern", ""],
        [36, "mixin_removal", "include ParameterMixin", ""],
        [41, "mixin_removal", "extend ActiveSupport::Concern", ""],
        [43, "mixin_removal", "include BeforeRescue", ""],
        [45, "mixin_removal", "include InRescue", ""],
        [47, "mixin_removal", "include InElse", ""],
        [49, "mixin_removal", "include InEnsure", ""]
      ],
      mutations.map { |m| [m.start_line, m.mutator, m.original, m.replacement] }
    )
    assert mutations.all? { |m| m.method_scope.nil? }
    mutations.each { |m| assert Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{m.apply(source)}" }
    assert_includes mutations.map { |m| m.apply(source) }, source.sub("    include Auditable\n", "    \n")
    assert_includes mutations.map { |m| m.apply(source) }, source.sub("included { include BracedMixin }", "included {  }")
  end

  def test_concern_blocks_exclude_same_name_blocks_alias_constants_nested_dsl_and_other_classes
    source = <<~RUBY
      module IncludedConcern
        extend
        include ActiveSupport::Concern
        prepend ActiveSupport::Concern
        included do
          include ViaInclude
        end
      end

      module PlainDsl
        included do
          include NotConcern
          private :not_concern
        end
        class_methods do
          attr_reader :not_concern
        end
      end

      module LateExtend
        included do
          include BeforeExtend
        end
        extend ActiveSupport::Concern
        class_methods do
          include AfterExtend
        end
      end

      module AliasedConcern
        Concern = ActiveSupport::Concern
        extend Concern
        included do
          include ViaAlias
        end
      end

      module PrefixedConcern
        extend Lib::ActiveSupport::Concern
        included do
          include ViaPrefixed
        end
      end

      class ConcernClass
        extend ActiveSupport::Concern
        included do
          include InClass
        end
      end

      module SingletonExtend
        class << self
          extend ActiveSupport::Concern
        end
        included do
          include ViaSingleton
        end
      end

      module WrongCalls
        extend ActiveSupport::Concern
        included(Base) do
          include WithArgument
        end
        self.included do
          include WithReceiver
        end
        base.class_methods do
          include WithOtherReceiver
        end
        included(&block)
        prepended do
          include InPrepended
        end
        x = included do
          include AsValue
        end
        included do
          include Modified
        end if flag

        included do
          with_options if: :flag do
            include InWithOptions
          end
          has_many :items do
            include InAssociation
          end
          included do
            include InNestedIncluded
          end
          class_methods do
            include InNestedClassMethods
          end
          def helper
            include InDef
          end
          include Conditional if flag
          self.include SelfReceiver
          private attr_reader :dynamic
        end

        module Inner
          included do
            include LeakedToInnerModule
          end
        end

        class Helper
          included do
            include LeakedToClass
          end
        end
      end

      module Container
        module InnerConcern
          extend ActiveSupport::Concern
          included do
            include InnerMixin
          end
        end
        included do
          include LeakedToContainer
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(CONCERN_DECLARATION_MUTATORS).generate("lib/excluded.rb", source)

    # Only module-level mixins (existing class-body targets) and the declarations in blocks
    # that follow `extend ActiveSupport::Concern` directly in the same module are mutated.
    assert_equal(
      [
        "include ActiveSupport::Concern",
        "prepend ActiveSupport::Concern",
        "extend ActiveSupport::Concern",
        "include AfterExtend",
        "extend Concern",
        "extend Lib::ActiveSupport::Concern",
        "extend ActiveSupport::Concern",
        "extend ActiveSupport::Concern",
        "extend ActiveSupport::Concern",
        "extend ActiveSupport::Concern",
        "include InnerMixin"
      ],
      mutations.map(&:original)
    )
    assert_equal [3, 4, 24, 26, 32, 39, 46, 54, 62, 119, 121], mutations.map(&:start_line)
  end

  def test_concern_block_declarations_produce_the_same_mutations_as_class_body_declarations
    declarations = <<~RUBY
      include A; extend B # keep
      prepend(C)
      include(
        M1,
        M2
      )
      delegate :a, :b, to: :c
      alias_method :x, :y
      attr_accessor :p, :q
      attr_reader :r
      attr_writer :w
      private :s, :t
      private :u,
              :v
      private(:k, # note
              :l)
      private def m; end
      protected
      def n; end
      public
      private_class_method :o
      include const_get(<<~MOD)
        Heredoc
      MOD
      attr_accessor const_get(<<~ATTR)
        heredoc
      ATTR
      include Conditional if flag
      self.include SelfReceiver
      x = include Assigned
      include WithBlock do
      end
      private attr_reader :dynamic
      module_function :mf
    RUBY
    indented = declarations.gsub(/^(?=.)/, "    ")
    wrappers = {
      "class body" => "module Wrapper\n  module Shim; end\n  class Host\n#{indented}  end\nend\n",
      "included" => "module Wrapper\n  extend ActiveSupport::Concern\n  included do\n#{indented}  end\nend\n",
      "class_methods" => "module Wrapper\n  extend ActiveSupport::Concern\n  class_methods do\n#{indented}  end\nend\n",
      "included braces" => "module Wrapper\n  extend ::ActiveSupport::Concern\n  included {\n#{indented}  }\nend\n"
    }
    generator = Rbymtnts::Generator.for_mutators(CONCERN_DECLARATION_MUTATORS)
    summaries = wrappers.transform_values do |source|
      generator.generate("lib/wrapper.rb", source).reject { |m| m.start_line == 2 }.map do |m|
        mutated = m.apply(source)
        assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{mutated}"
        # Compare the declaration lines only; the wrapper lines differ by design.
        body = mutated.lines[3...-2].join
        [m.mutator, m.start_line, m.end_line, m.original, m.replacement, m.before_lines, m.after_lines, m.method_scope, body]
      end
    end

    class_body = summaries.fetch("class body")
    assert_equal 23, class_body.size
    summaries.each { |wrapper, summary| assert_equal class_body, summary, "Different mutations in #{wrapper}" }
  end

  def test_concern_block_declarations_preserve_bom_crlf_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFmodule Tracking追跡", "  extend ActiveSupport::Concern", "  included do", "    include 監査; extend 検索 # 注記",
      "    private :残高,", "            :暗証", "  end", "  class_methods do", "    attr_accessor :設定 # 注記", "  end", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = Rbymtnts::Generator.for_mutators(CONCERN_DECLARATION_MUTATORS).generate("lib/crlf.rb", crlf_source)
    crlf_expected = [
      ["  extend ActiveSupport::Concern\r\n", "  \r\n"],
      ["include 監査; extend", "; extend"],
      ["; extend 検索 #", ";  #"],
      ["    attr_accessor :設定 # 注記", "     # 注記"],
      ["attr_accessor :設定", "attr_reader :設定"],
      ["attr_accessor :設定", "attr_writer :設定"],
      ["private :残高,", "private :暗証,"],
      ["            :暗証\r\n", "            :残高\r\n"]
    ]
    assert_equal(
      crlf_expected.map { |from, to| replace_once(crlf_source, from.b, to.b) },
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["    include 監査; extend 検索 # 注記"], crlf_mutations.fetch(1).before_lines
    assert_equal ["    ; extend 検索 # 注記"], crlf_mutations.fetch(1).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      module Tracking追跡
        extend ActiveSupport::Concern
        included do
          delegate :名前, to: :所有者 # 委譲
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(CONCERN_DECLARATION_MUTATORS).generate("lib/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, "  extend ActiveSupport::Concern\n".b, "  \n".b),
        replace_once(euc_source.b, "delegate :名前, to: :所有者 #".encode("EUC-JP").b, " #".b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["    delegate :名前, to: :所有者 # 委譲"], euc_mutations.fetch(1).before_lines
  end

  def test_rails_validation_removal_removes_each_standard_validation_declaration_whole
    source = <<~RUBY
      class User < ApplicationRecord
        validates :name, presence: true, length: { maximum: 20 }, if: :active?, on: :create
        validates! :token, presence: true
        validate :check_owner, unless: -> { admin? }
        validate do
          errors.add(:base, <<~MSG) if banned?
            banned
          MSG
        end
        validate { errors.add(:base, "blocked") if blocked? }
        validate(&:check_quota)
        validates_with QuotaValidator, fields: [:quota]
        validates_each :first_name, :last_name do |record, attr, value|
          record.errors.add(attr, "lower") if value&.match?(/\\A[a-z]/)
        end
        validates_associated :profile
        validates_absence_of :deleted_at
        validates_acceptance_of :terms
        validates_comparison_of :ends_at, greater_than: :starts_at
        validates_confirmation_of :password
        validates_exclusion_of :role, in: %w[root]
        validates_format_of :code, with: /\\A[A-Z]+\\z/
        validates_inclusion_of :plan, in: %w[free paid]
        validates_length_of :bio, maximum: 100
        validates_size_of :tags, maximum: 3
        validates_numericality_of :age, only_integer: true
        validates_presence_of :email
        validates_uniqueness_of :email, case_sensitive: false
        validates(
          :nickname,
          presence: true # required
        )
        validates :a, presence: true; validates :b, presence: true # pair
        validates :c, format: { with: /c/, message: "bad" } # trailing
      rescue NameError
        validates :in_rescue, presence: true
      end

      class Account < ::ApplicationRecord
        validates :root_relative, presence: true
      end

      class LegacyRecord < ActiveRecord::Base
        validates :legacy, presence: true
      end

      module Trackable
        extend ActiveSupport::Concern

        included do
          validates :concern_note, presence: true
          validate { errors.add(:concern_flag, "set") if concern_flag }
        rescue NameError
          validates :concern_in_rescue, presence: true
        else
          validates :concern_in_else, presence: true
        ensure
          validates :concern_in_ensure, presence: true
        end
        included do
        end
      end

      module Braced
        extend ::ActiveSupport::Concern
        included { validates_presence_of :braced }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal]).generate("app/models/user.rb", source)

    expected = [
      [2, "validates :name, presence: true, length: { maximum: 20 }, if: :active?, on: :create"],
      [3, "validates! :token, presence: true"],
      [4, "validate :check_owner, unless: -> { admin? }"],
      [5, "validate do\n    errors.add(:base, <<~MSG) if banned?\n      banned\n    MSG\n  end"],
      [10, "validate { errors.add(:base, \"blocked\") if blocked? }"],
      [11, "validate(&:check_quota)"],
      [12, "validates_with QuotaValidator, fields: [:quota]"],
      [13, "validates_each :first_name, :last_name do |record, attr, value|\n    record.errors.add(attr, \"lower\") if value&.match?(/\\A[a-z]/)\n  end"],
      [16, "validates_associated :profile"],
      [17, "validates_absence_of :deleted_at"],
      [18, "validates_acceptance_of :terms"],
      [19, "validates_comparison_of :ends_at, greater_than: :starts_at"],
      [20, "validates_confirmation_of :password"],
      [21, "validates_exclusion_of :role, in: %w[root]"],
      [22, "validates_format_of :code, with: /\\A[A-Z]+\\z/"],
      [23, "validates_inclusion_of :plan, in: %w[free paid]"],
      [24, "validates_length_of :bio, maximum: 100"],
      [25, "validates_size_of :tags, maximum: 3"],
      [26, "validates_numericality_of :age, only_integer: true"],
      [27, "validates_presence_of :email"],
      [28, "validates_uniqueness_of :email, case_sensitive: false"],
      [29, "validates(\n    :nickname,\n    presence: true # required\n  )"],
      [33, "validates :a, presence: true"],
      [33, "validates :b, presence: true"],
      [34, "validates :c, format: { with: /c/, message: \"bad\" }"],
      [36, "validates :in_rescue, presence: true"],
      [40, "validates :root_relative, presence: true"],
      [44, "validates :legacy, presence: true"],
      [51, "validates :concern_note, presence: true"],
      [52, "validate { errors.add(:concern_flag, \"set\") if concern_flag }"],
      [54, "validates :concern_in_rescue, presence: true"],
      [56, "validates :concern_in_else, presence: true"],
      [58, "validates :concern_in_ensure, presence: true"],
      [66, "validates_presence_of :braced"]
    ]
    assert_equal expected, mutations.map { |m| [m.start_line, m.original] }
    # Each declaration is removed whole, once, so options such as if:/on: are never removed on their own.
    expected.each do |line, original|
      mutation = mutations.find { |m| m.start_line == line && m.original == original }
      assert_equal "rails_validation_removal", mutation.mutator
      assert_equal "", mutation.replacement
      assert_nil mutation.method_scope
      assert_equal source.sub(original) { "" }, mutation.apply(source)
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
    pair = mutations.select { |m| m.start_line == 33 }.map { |m| m.after_lines }
    assert_equal [["  ; validates :b, presence: true # pair"], ["  validates :a, presence: true;  # pair"]], pair
    assert_equal ["   # trailing"], mutations.find { |m| m.start_line == 34 }.after_lines
  end

  ACTIVE_MODEL_VALIDATION_NAMES = %w[
    validates validates! validate validates_with validates_each validates_absence_of validates_acceptance_of
    validates_comparison_of validates_confirmation_of validates_exclusion_of validates_format_of
    validates_inclusion_of validates_length_of validates_size_of validates_numericality_of validates_presence_of
  ].freeze

  # Which declarations each ActiveModel module defines was checked against activemodel 8.1.
  def test_rails_validation_and_callback_mutators_target_only_the_declarations_of_the_included_active_model_modules
    validations = ACTIVE_MODEL_VALIDATION_NAMES
    callbacks = %w[before_validation after_validation]
    active_record_only = %w[validates_associated validates_uniqueness_of before_save after_commit after_initialize]
    declarations = (validations + callbacks + active_record_only).map { |name| "#{name} :name, if: :flag?" }
    generators = %w[rails_validation_removal rails_validation_option rails_callback_removal rails_callback_option symbol_literal]
      .to_h { |name| [name, Rbymtnts::Generator.for_mutators([name])] }

    {
      "ActiveModel::Validations" => validations,
      "ActiveModel::API" => validations,
      "ActiveModel::Model" => validations,
      "::ActiveModel::Model" => validations,
      "ActiveModel::Validations::Callbacks" => callbacks,
      "ActiveModel::Attributes::Normalization" => callbacks,
      "ActiveModel::Attributes, ActiveModel::Model, ::ActiveModel::Validations::Callbacks" => validations + callbacks,
      "ActiveModel::Attributes" => [],
      "ActiveModel::Callbacks" => [],
      "Validations" => [],
      "Lib::ActiveModel::Model" => []
    }.each do |modules, targets|
      source = "class SignupForm < BaseForm\n  include #{modules}\n#{declarations.map { |line| "  #{line}\n" }.join}end\n"
      generate = ->(name) { generators.fetch(name).generate("app/forms/signup_form.rb", source) }
      declared = ->(names) { declarations.select { |line| names.include?(line.split.first) } }

      assert_equal declared.call(targets & validations), generate.call("rails_validation_removal").map(&:original), modules
      assert_equal declared.call(targets & callbacks), generate.call("rails_callback_removal").map(&:original), modules
      {"rails_validation_option" => validations, "rails_callback_option" => callbacks}.each do |name, names|
        changed = generate.call(name).map { |m| [m.start_line, m.original, m.replacement] }
        expected = declarations.each_index.select { |index| (targets & names).include?(declarations[index].split.first) }
        assert_equal expected.map { |index| [index + 3, ", if: :flag?", ""] }, changed, "#{name} #{modules}"
      end
      # The attribute is a name only in the declarations the class has
      named = generate.call("symbol_literal").select { |m| m.original == ":name" }.map(&:start_line)
      assert_equal declarations.each_index.reject { |index| targets.include?(declarations[index].split.first) }.map { |index| index + 3 },
        named, modules
    end
  end

  def test_rails_validation_and_callback_removal_find_active_model_only_in_direct_receiverless_includes_of_the_same_class
    source = <<~RUBY
      class SignupForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        validates :form_control, presence: true
        before_validation :form_control
        scope :active, -> { all }

        class Row
          validates :nested, presence: true
          before_validation :nested
        end
      end

      class Extended
        extend ActiveModel::Model
        prepend ActiveModel::Validations::Callbacks
        validates :extended, presence: true
        before_validation :extended
      end

      class Indirect
        Other.include ActiveModel::Model
        include ActiveModel::Model if ENV["FORM"]
        include
        def self.setup = include(ActiveModel::Validations::Callbacks)
        validates :indirect, presence: true
        before_validation :indirect
      end

      module Validatable
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        validates :plain_module, presence: true
        before_validation :plain_module
      end

      class User < ApplicationRecord
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        validates_uniqueness_of :model_control
        before_save :model_control
      end

      class PostsController < ApplicationController
        include ActiveModel::Validations::Callbacks
        before_action :controller_control
        before_validation :controller_control
        before_save :controller_model_callback
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal rails_callback_removal rails_scope_removal])
      .generate("app/forms/signup_form.rb", source)
    assert_equal(
      [
        "validates :form_control, presence: true", "before_validation :form_control",
        "validates_uniqueness_of :model_control", "before_save :model_control",
        "before_action :controller_control", "before_validation :controller_control"
      ],
      mutations.map(&:original)
    )
  end

  def test_rails_validation_removal_skips_non_standard_names_nested_dsl_and_non_rails_classes
    source = <<~RUBY
      class User < ApplicationRecord
        validates :model_control, presence: true
        validates_email_format_of :email
        validates_timeliness_of :born_on
        validates_presence :name
        validate_each :name
        validate
        validates()
        def self.validates_slug_of(*attrs) = validates_format_of(*attrs, with: /\\A[a-z-]+\\z/)
        validates_slug_of :slug
        with_options if: :strict? do
          validates :in_with_options, presence: true
        end
        with_options(on: :create) { |o| o.validates :yielded, presence: true }
        validates :modified, presence: true if Rails.env.production?
        validates :rescued, presence: true rescue nil
        self.validates :with_receiver, presence: true
        ActiveRecord::Base.validates :other_receiver, presence: true
        x = validates :assigned, presence: true
        validates :heredoc_message, presence: { message: <<~MSG }
          required
        MSG
        def check
          validates :in_def, presence: true
          validate { errors.add(:base, "x") }
        end
        class << self
          validates :in_singleton, presence: true
        end
        class Nested
          validates :in_nested_class, presence: true
        end
        module Helpers
          validates :in_nested_module, presence: true
        end
        scope :active, -> { validates :in_lambda, presence: true }
      end

      class SignupForm
        include ActiveModel::Attributes
        validates :active_model_without_validations, presence: true
      end

      class Widget < BaseRecord
        validates :custom_base, presence: true
      end

      class Admin < User
        validates :indirect, presence: true
      end

      class Prefixed < Lib::ApplicationRecord
        validates :prefixed, presence: true
      end

      class PostsController < ApplicationController
        validates :controller, presence: true
      end

      class Rule
        def self.validates(*) = nil
        validates :plain_ruby_dsl, presence: true
        validate { :plain_ruby_block }
      end

      module Trackable
        extend ActiveSupport::Concern
        validates :module_body, presence: true

        class_methods do
          validates :in_class_methods, presence: true
        end

        included(base) do
          validates :included_with_argument, presence: true
        end

        included do
          validates :concern_control, presence: true
          with_options if: :flag do
            validates :in_concern_with_options, presence: true
          end
        end

        module Inner
          included do
            validates :leaked_to_inner_module, presence: true
          end
        end
      end

      module PlainIncluded
        included do
          validates :not_a_concern, presence: true
        end
      end

      validates :top_level, presence: true
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal]).generate("app/models/user.rb", source)

    # Only the control declarations written directly in the model body and the concern's included block remain.
    assert_equal [[2, "validates :model_control, presence: true"], [79, "validates :concern_control, presence: true"]],
      mutations.map { |m| [m.start_line, m.original] }
  end

  def test_rails_validation_removal_keeps_definitions_and_skips_class_body_locals_other_dsl_shapes_and_heredoc_overlaps
    source = <<~RUBY
      class User < ApplicationRecord
        validate def name_must_be_titlecase
          errors.add(:name) unless name == name.capitalize
        end
        validate(def code_must_be_upper = code == code.upcase || errors.add(:code)) # keep
        validates *ATTRIBUTES, presence: true
        validates :lambda_local, presence: true, if: -> { limit = 3; size > limit }
        validates :block_local, presence: true, if: proc { limit = 3; size > limit }
        validates :code, format: { with: (code_re = /\\A[A-Z]+\\z/) }
        validates :alt_code, format: { with: code_re }
        validates :multi, inclusion: { in: (a, b = 1, 2) }
        validates :named_capture, format: { with: (/(?<prefix>[A-Z]+)/ =~ "ABC") ? /x/ : /y/ }
        validates :pattern_capture, inclusion: { in: (CONFIG => {kinds:}; kinds) }
        validates :rescue_target, inclusion: { in: (begin; [1]; rescue => error; [error]; end) }
        validates :local_or_write, length: { maximum: (lim ||= 3) }
        validates :local_operator_write, length: { maximum: (lim += 1) }
        validates :local_and_write, length: { maximum: (lim &&= 2) }
        validates :outer_local, length: { maximum: [5].each { |v| lim = v }.first }
        validates :outer_local_in_lambda, length: { maximum: -> { lim = 4 }.call }
        validates :lambda_ivar, presence: true, if: -> { @memo ||= true }
        validates :constant, length: { maximum: (MAX_BIO = 100) }
        validates :setter, length: { maximum: (self.max_len = 3) }
        validates :nested_def, inclusion: { in: (def self.kinds(value = (inner = 1)) = inner; [1]) }
        validates :class_body_local, inclusion: { in: (class Kinds; local = 1; end; [Kinds]) }
        validates :module_body_local, inclusion: { in: (module Modes; local = 1; end; [Modes]) }
        validates :singleton_body_local, inclusion: { in: (class << self; local = 1; end; [1]) }
        validates_each :block_argument, &(checker = ->(record, attribute, value) {})
        validates_each :block_argument_reuse, &checker
        validates_each :lambda_block_argument, &->(record, attribute, value) { size = value.size; record.errors.add(attribute) if size > 3 }
        validate(&:check_quota)
        validate { total = items.size; errors.add(:items) if total > 3 }
        validates_each(:items) { |record, attribute, value| count = value.size; record.errors.add(attribute) if count > 3 }
        validates :braced_options, { presence: true }
        validates({ required: { one_of: [:id] } })
        validate def self.class_check = nil, if: :flag?
        validate(def with_block = nil) { true }
        validates required: { one_of: [:id, :slug] }
        validates! presence: true
        validates_presence_of message: "blank"
        validates_each { |record, attribute, value| }
        validates_with if: :flag?
        validate if: :flag?
        validate
        foo(<<~X); validate do
          heredoc body
        X
          errors.add(:a)
        end
        bar(<<~X); validates :single_line, presence: true
          other body
        X
        validates :interpolated, presence: { message: <<~MSG }
          Name \#{name} is
          required
        MSG
        validates :raw, format: { with: Regexp.new(<<~'RE'.strip) }
          \\A[a-z]+
        RE
        validate (def paren_check = nil)
        validate ((def double_paren_check = nil))
        validate (def paren_with_option = nil), if: :flag?
        validates :keyword_def, presence: true, if: def needs_keyword_def? = true
        validates :lambda_def, presence: true, if: -> { def lazy_check = nil }
        validates :superclass_local, inclusion: { in: (class Kinds2 < (base = Object); end; [1]) }
        validates :constant_path_local, inclusion: { in: (module (ns = Object)::Modes2; end; [1]) }
        validates :singleton_expression_local, inclusion: { in: (class << (target = Object.new); end; [1]) }
        validates :def_receiver_local, inclusion: { in: (def (receiver = Object.new).kind = 1; [1]) }
        validates :nested_class_def, inclusion: { in: (class Kinds3; def kind = 1; end; [1]) }
        validates :singleton_def, inclusion: { in: (class << self; def kinds = %w[a b]; end; kinds) }
        validates :class_path_local, inclusion: { in: (class (path = Object)::Kinds4; end; [1]) }
        validate { def runtime_helper = nil; errors.add(:base) unless runtime_helper.nil? }
        validates :module_def, inclusion: { in: (module Modes3; def self.kinds = [1]; end; Modes3.kinds) }
        validates :nested_body_block_local, inclusion: { in: (class Kinds5; local = 0; [1].each { |v| local = v }; end; [1]) }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal]).generate("app/models/user.rb", source)

    assert_equal(
      [
        [2, "validate ", ""],
        [6, "validates *ATTRIBUTES, presence: true", ""],
        # Locals that stay inside a lambda or block
        [7, "validates :lambda_local, presence: true, if: -> { limit = 3; size > limit }", ""],
        [8, "validates :block_local, presence: true, if: proc { limit = 3; size > limit }", ""],
        [10, "validates :alt_code, format: { with: code_re }", ""],
        # Side effects other than class-body locals are removed with the declaration
        [20, "validates :lambda_ivar, presence: true, if: -> { @memo ||= true }", ""],
        [21, "validates :constant, length: { maximum: (MAX_BIO = 100) }", ""],
        [22, "validates :setter, length: { maximum: (self.max_len = 3) }", ""],
        [24, "validates :class_body_local, inclusion: { in: (class Kinds; local = 1; end; [Kinds]) }", ""],
        [25, "validates :module_body_local, inclusion: { in: (module Modes; local = 1; end; [Modes]) }", ""],
        [26, "validates :singleton_body_local, inclusion: { in: (class << self; local = 1; end; [1]) }", ""],
        [28, "validates_each :block_argument_reuse, &checker", ""],
        [29, "validates_each :lambda_block_argument, &->(record, attribute, value) { size = value.size; record.errors.add(attribute) if size > 3 }", ""],
        [30, "validate(&:check_quota)", ""],
        # Locals in the declaration's own block are not arguments
        [31, "validate { total = items.size; errors.add(:items) if total > 3 }", ""],
        [32, "validates_each(:items) { |record, attribute, value| count = value.size; record.errors.add(attribute) if count > 3 }", ""],
        [33, "validates :braced_options, { presence: true }", ""],
        [49, "validates :single_line, presence: true", ""],
        [59, "validate ", ""],
        [60, "validate ", ""],
        # The declaration's own block runs at validation time, not in the class body
        [71, "validate { def runtime_helper = nil; errors.add(:base) unless runtime_helper.nil? }", ""],
        # Blocks inside a nested class body stay in that body's scope
        [73, "validates :nested_body_block_local, inclusion: { in: (class Kinds5; local = 0; [1].each { |v| local = v }; end; [1]) }", ""]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    assert_equal ["  def name_must_be_titlecase"], mutations.fetch(0).after_lines
    assert_equal ["  (def paren_check = nil)"], mutations.fetch(-4).after_lines
    assert_equal ["  ((def double_paren_check = nil))"], mutations.fetch(-3).after_lines
    mutations.each { |m| assert Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{m.apply(source)}" }
  end

  def test_rails_validation_removal_preserves_bom_crlf_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFclass User利用者 < ApplicationRecord", "  validates :名前, presence: true # 必須", "  validate do", "    errors.add(:base, \"禁止\") if 禁止?",
      "  end", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal]).generate("app/models/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "validates :名前, presence: true #".b, " #".b),
        replace_once(crlf_source, "validate do\r\n    errors.add(:base, \"禁止\") if 禁止?\r\n  end".b, "".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["  validates :名前, presence: true # 必須"], crlf_mutations.fetch(0).before_lines
    assert_equal ["   # 必須"], crlf_mutations.fetch(0).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      module Tracking追跡
        extend ActiveSupport::Concern
        included do
          validates_presence_of :名前 # 検証
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal]).generate("app/models/euc.rb", euc_source) }
    assert_equal(
      [replace_once(euc_source.b, "validates_presence_of :名前 #".encode("EUC-JP").b, " #".b)],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["    validates_presence_of :名前 # 検証"], euc_mutations.fetch(0).before_lines
  end

  def test_rails_callback_removal_removes_each_controller_and_model_callback_declaration_whole
    source = <<~RUBY
      class PostsController < ApplicationController
        before_action :authenticate, only: [:show], if: :html?
        after_action :log_request
        around_action :wrap_in_transaction, except: :index
        prepend_before_action :set_locale
        prepend_after_action :track_view
        prepend_around_action :measure
        append_before_action :load_post
        append_after_action :clear_cache
        append_around_action :with_timezone
        skip_before_action :verify_authenticity_token, only: :create
        skip_after_action :log_request, raise: false
        skip_around_action :wrap_in_transaction
        before_action do
          head :forbidden unless allowed?(<<~MSG)
            denied
          MSG
        end
        after_action { response.headers["X-Done"] = "1" }
        around_action ->(controller, action) { action.call }
        before_action(&:touch_session)
        before_action AuthCallback.new, :second_check
        before_action(
          :multi_line,
          only: :show # kept
        )
        before_action :pair_one; after_action :pair_two # pair
        skip_before_action :braced_skip, { only: :index }
      rescue NameError
        before_action :in_rescue
      end

      class ApiController < ActionController::API
        before_action :api_auth
      end

      class BaseController < ::ActionController::Base
        skip_before_action :base_skip
      end

      class User < ApplicationRecord
        before_validation :normalize_email, on: :create
        after_validation :log_errors
        before_save :encrypt
        around_save :audit
        after_save :reindex, if: :saved_change_to_name?
        before_create :assign_token
        around_create :wrap_create
        after_create :welcome
        before_update :stamp
        around_update :wrap_update
        after_update :notify
        before_destroy :check_destroyable, prepend: true
        around_destroy :wrap_destroy
        after_destroy :cleanup
        after_commit :publish, on: [:create, :update]
        after_rollback :revert
        after_create_commit :announce
        after_update_commit :refresh
        after_destroy_commit :purge
        after_save_commit :sync
        after_initialize :set_defaults, if: :new_record?
        after_find :decrypt
        after_touch :bump
        before_save do
          self.name = name.strip
        end
        after_commit -> { Rails.logger.info("committed") }
        after_initialize { self.status ||= "draft" }
        before_save CallbackObject.new
        around_save ->(record, block) { block.call }
        after_save :pair_three; after_save :pair_four # pair
      rescue NameError
        after_save :model_in_rescue
      end

      class LegacyRecord < ActiveRecord::Base
        after_find :legacy
      end

      module Trackable
        extend ActiveSupport::Concern

        included do
          before_action :concern_action
          skip_before_action :concern_skip
          after_save :concern_save
          before_validation { self.code ||= "x" }
        end
      end

      module Braced
        extend ::ActiveSupport::Concern
        included { after_commit :braced }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal]).generate("app/controllers/posts_controller.rb", source)

    expected = [
      [2, "before_action :authenticate, only: [:show], if: :html?"],
      [3, "after_action :log_request"],
      [4, "around_action :wrap_in_transaction, except: :index"],
      [5, "prepend_before_action :set_locale"],
      [6, "prepend_after_action :track_view"],
      [7, "prepend_around_action :measure"],
      [8, "append_before_action :load_post"],
      [9, "append_after_action :clear_cache"],
      [10, "append_around_action :with_timezone"],
      [11, "skip_before_action :verify_authenticity_token, only: :create"],
      [12, "skip_after_action :log_request, raise: false"],
      [13, "skip_around_action :wrap_in_transaction"],
      [14, "before_action do\n    head :forbidden unless allowed?(<<~MSG)\n      denied\n    MSG\n  end"],
      [19, "after_action { response.headers[\"X-Done\"] = \"1\" }"],
      [20, "around_action ->(controller, action) { action.call }"],
      [21, "before_action(&:touch_session)"],
      [22, "before_action AuthCallback.new, :second_check"],
      [23, "before_action(\n    :multi_line,\n    only: :show # kept\n  )"],
      [27, "before_action :pair_one"],
      [27, "after_action :pair_two"],
      [28, "skip_before_action :braced_skip, { only: :index }"],
      [30, "before_action :in_rescue"],
      [34, "before_action :api_auth"],
      [38, "skip_before_action :base_skip"],
      [42, "before_validation :normalize_email, on: :create"],
      [43, "after_validation :log_errors"],
      [44, "before_save :encrypt"],
      [45, "around_save :audit"],
      [46, "after_save :reindex, if: :saved_change_to_name?"],
      [47, "before_create :assign_token"],
      [48, "around_create :wrap_create"],
      [49, "after_create :welcome"],
      [50, "before_update :stamp"],
      [51, "around_update :wrap_update"],
      [52, "after_update :notify"],
      [53, "before_destroy :check_destroyable, prepend: true"],
      [54, "around_destroy :wrap_destroy"],
      [55, "after_destroy :cleanup"],
      [56, "after_commit :publish, on: [:create, :update]"],
      [57, "after_rollback :revert"],
      [58, "after_create_commit :announce"],
      [59, "after_update_commit :refresh"],
      [60, "after_destroy_commit :purge"],
      [61, "after_save_commit :sync"],
      [62, "after_initialize :set_defaults, if: :new_record?"],
      [63, "after_find :decrypt"],
      [64, "after_touch :bump"],
      [65, "before_save do\n    self.name = name.strip\n  end"],
      [68, "after_commit -> { Rails.logger.info(\"committed\") }"],
      [69, "after_initialize { self.status ||= \"draft\" }"],
      [70, "before_save CallbackObject.new"],
      [71, "around_save ->(record, block) { block.call }"],
      [72, "after_save :pair_three"],
      [72, "after_save :pair_four"],
      [74, "after_save :model_in_rescue"],
      [78, "after_find :legacy"],
      [85, "before_action :concern_action"],
      [86, "skip_before_action :concern_skip"],
      [87, "after_save :concern_save"],
      [88, "before_validation { self.code ||= \"x\" }"],
      [94, "after_commit :braced"]
    ]
    assert_equal expected, mutations.map { |m| [m.start_line, m.original] }
    # Each declaration is removed whole, once, so options such as only:/if:/on: are never removed on their own.
    expected.each do |line, original|
      mutation = mutations.find { |m| m.start_line == line && m.original == original }
      assert_equal "rails_callback_removal", mutation.mutator
      assert_equal "", mutation.replacement
      assert_nil mutation.method_scope
      assert_equal source.sub(original) { "" }, mutation.apply(source)
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
    pair = mutations.select { |m| m.start_line == 27 }.map { |m| m.after_lines }
    assert_equal [["  ; after_action :pair_two # pair"], ["  before_action :pair_one;  # pair"]], pair
  end

  def test_rails_callback_removal_skips_other_names_shapes_nested_dsl_and_non_rails_classes
    source = <<~RUBY
      class PostsController < ApplicationController
        before_action :controller_control
        before_save :model_callback_in_controller
        after_commit :model_commit_in_controller
        before_filter :removed_in_rails_5
        skip_action_callback :removed_in_rails_5
        set_callback :process_action, :before, :set_callback_call
        skip_callback :process_action, :before, :skip_callback_call
        define_callbacks :publish
        before_publish :custom_callback
        before_action
        before_action only: :show
        before_action({ only: :show })
        skip_before_action { :ignored_block }
        skip_before_action(&:ignored_block_argument)
        skip_after_action only: :index
        self.before_action :with_receiver
        ApplicationController.before_action :other_receiver
        before_action :modified if Rails.env.production?
        before_action :rescued rescue nil
        with_options only: :show do
          before_action :in_with_options
        end
        x = before_action :assigned
        def setup
          before_action :in_def
        end
        class << self
          before_action :in_singleton
        end
        class Nested
          before_action :in_nested_class
        end
        module Helpers
          before_action :in_nested_module
        end
        scope = -> { before_action :in_lambda }
      end

      class User < ApplicationRecord
        after_save :model_control
        before_action :controller_callback_in_model
        skip_before_action :controller_skip_in_model
        define_model_callbacks :publish
        before_publish :custom_model_callback
        after_publish :custom_model_callback
        set_callback :save, :before, :set_callback_call
        skip_callback :save, :before, :skip_callback_call
        before_commit :internal_before_commit
        before_initialize :not_a_callback
        before_touch :not_a_callback
        after_save
        after_save if: :flag?
        after_commit on: :create
        before_save({ if: :flag? })
        after_save :modified if Rails.env.production?
        self.after_save :with_receiver
        with_options if: :flag? do
          after_save :in_with_options
        end
        def save_hook
          after_save :in_def
        end
      end

      class Job
        def self.before_save(*) = nil
        before_save :plain_ruby_dsl
        before_action :plain_ruby_action
      end

      class SignupForm
        include ActiveModel::Model
        before_validation :active_model_without_callbacks
      end

      class Admin < User
        after_save :indirect_model
      end

      class Widget < BaseRecord
        after_save :custom_base
      end

      class AdminPostsController < Admin::BaseController
        before_action :indirect_controller
      end

      class Prefixed < Lib::ApplicationController
        before_action :prefixed
      end

      module Trackable
        extend ActiveSupport::Concern
        before_action :module_body
        after_save :module_body

        class_methods do
          after_save :in_class_methods
        end

        included(base) do
          before_action :included_with_argument
        end

        included do
          before_action :concern_control
          with_options if: :flag? do
            after_save :in_concern_with_options
          end
        end

        module Inner
          included do
            after_save :leaked_to_inner_module
          end
        end
      end

      module PlainIncluded
        included do
          before_action :not_a_concern
        end
      end

      before_action :top_level
      after_save :top_level
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal])
    expected_outside_controllers = [
      [2, "before_action :controller_control"],
      [41, "after_save :model_control"],
      [107, "before_action :concern_control"]
    ]
    expected_in_controllers = [
      [2, "before_action :controller_control"],
      [41, "after_save :model_control"],
      [86, "before_action :indirect_controller"],
      [90, "before_action :prefixed"],
      [107, "before_action :concern_control"]
    ]

    assert_equal expected_in_controllers, generator.generate("app/controllers/posts_controller.rb", source).map { |m| [m.start_line, m.original] }
    assert_equal expected_outside_controllers, generator.generate("lib/posts_controller.rb", source).map { |m| [m.start_line, m.original] }
  end

  def test_rails_callback_removal_targets_custom_base_controllers_under_app_controllers_or_configured_superclasses
    mastodon_filter_source = <<~RUBY
      class Api::V1::FiltersController < Api::BaseController
        before_action -> { doorkeeper_authorize! :read, :"read:filters" }, except: [:create, :update, :destroy]
        before_action -> { doorkeeper_authorize! :write, :"write:filters" }, only: [:create, :update, :destroy]
        before_action :require_user!
        before_action :set_filter, only: [:show, :update, :destroy]
        after_save :ignored_model_callback_in_controller
      end
    RUBY

    non_rails_controller_source = <<~RUBY
      class FlowController < BaseController
        def self.before_action(*) = nil
        before_action :prepare_step
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal])
    controller_mutations = generator.generate("app/controllers/api/v1/filters_controller.rb", mastodon_filter_source)
    assert_equal(
      [
        [2, 'before_action -> { doorkeeper_authorize! :read, :"read:filters" }, except: [:create, :update, :destroy]'],
        [3, 'before_action -> { doorkeeper_authorize! :write, :"write:filters" }, only: [:create, :update, :destroy]'],
        [4, "before_action :require_user!"],
        [5, "before_action :set_filter, only: [:show, :update, :destroy]"]
      ],
      controller_mutations.map { |m| [m.start_line, m.original] }
    )

    assert_empty generator.generate("lib/flow_controller.rb", non_rails_controller_source)
    assert_empty generator.generate("app/services/filters_controller.rb", mastodon_filter_source)

    custom_pack_source = <<~RUBY
      class Billing::InvoicesController < CustomWeb::Base
        before_action :authenticate_merchant!
        skip_before_action :verify_ip, only: :webhook
      end
    RUBY
    assert_empty generator.generate("packs/billing/controllers/invoices_controller.rb", custom_pack_source)

    configured_generator = Rbymtnts::Generator.for_mutators(
      %w[rails_callback_removal],
      rails_controller_superclasses: ["CustomWeb::Base"]
    )
    assert_equal(
      [
        [2, "before_action :authenticate_merchant!"],
        [3, "skip_before_action :verify_ip, only: :webhook"]
      ],
      configured_generator.generate("packs/billing/controllers/invoices_controller.rb", custom_pack_source).map { |m| [m.start_line, m.original] }
    )

    default_configured = Rbymtnts::Generator.new(
      mutators: Rbymtnts::Generator.default_mutators(rails_controller_superclasses: ["::CustomWeb::Base"])
    )
    callback_removals = default_configured.generate("packs/billing/controllers/invoices_controller.rb", custom_pack_source)
      .select { |m| m.mutator == "rails_callback_removal" }
    assert_equal [2, 3], callback_removals.map(&:start_line)
  end

  def test_rails_callback_removal_keeps_definitions_and_skips_class_body_locals_and_heredoc_overlaps
    source = <<~RUBY
      class User < ApplicationRecord
        before_save def normalize_name
          self.name = name.strip
        end
        after_commit (def publish_later = nil)
        after_save def self.class_hook = nil, if: :flag?
        after_save :keyword_def, if: def needs_hook? = true
        before_save :local_condition, if: (enabled = true)
        after_save :reuses_local, if: -> { enabled }
        after_save :lambda_local, if: -> { limit = 3; limit > 1 }
        around_save :wrapped, &(wrapper = ->(record, block) { block.call })
        after_save { total = 1; self.count = total }
        bar(<<~X); after_save :single_line
          other body
        X
        foo(<<~X); before_save do
          heredoc body
        X
          self.name = "x"
        end
        after_commit :interpolated, if: -> { <<~SQL.present? }
          SELECT 1
        SQL
      end

      class PostsController < ApplicationController
        before_action def authenticate
          head :unauthorized
        end
        around_action :keyword_def_action, if: def html? = true
        before_action :local_action, only: (actions = %i[show])
        after_action :reuses_actions, only: actions
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal]).generate("app/models/user.rb", source)

    assert_equal(
      [
        [2, "before_save ", ""],
        [5, "after_commit ", ""],
        [9, "after_save :reuses_local, if: -> { enabled }", ""],
        # Locals that stay inside a lambda or the declaration's own block
        [10, "after_save :lambda_local, if: -> { limit = 3; limit > 1 }", ""],
        [12, "after_save { total = 1; self.count = total }", ""],
        [13, "after_save :single_line", ""],
        [27, "before_action ", ""],
        [32, "after_action :reuses_actions, only: actions", ""]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    assert_equal ["  def normalize_name"], mutations.fetch(0).after_lines
    assert_equal ["  (def publish_later = nil)"], mutations.fetch(1).after_lines
    assert_equal ["  def authenticate"], mutations.fetch(6).after_lines
    mutations.each { |m| assert Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{m.apply(source)}" }
  end

  def test_rails_callback_removal_preserves_bom_crlf_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFclass Posts投稿Controller < ApplicationController", "  before_action :認証, only: :show # 必須", "  after_save :保存",
      "  around_action do |controller, action|", "    action.call # 計測", "  end", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal]).generate("app/controllers/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "before_action :認証, only: :show #".b, " #".b),
        replace_once(crlf_source, "around_action do |controller, action|\r\n    action.call # 計測\r\n  end".b, "".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["  before_action :認証, only: :show # 必須"], crlf_mutations.fetch(0).before_lines
    assert_equal ["   # 必須"], crlf_mutations.fetch(0).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      module Tracking追跡
        extend ActiveSupport::Concern
        included do
          after_save :記録 # 保存後
          skip_before_action :認証
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal]).generate("app/models/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, "after_save :記録 #".encode("EUC-JP").b, " #".b),
        replace_once(euc_source.b, "    skip_before_action :認証\n".encode("EUC-JP").b, "    \n".b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["    after_save :記録 # 保存後"], euc_mutations.fetch(0).before_lines
  end

  def test_rails_scope_removal_removes_each_scope_and_default_scope_declaration_whole
    source = <<~RUBY
      class User < ApplicationRecord
        scope :active, -> { where(active: true) }
        scope :named, ->(name) { where(name: name) }
        scope(:recent, -> { order(created_at: :desc) })
        scope :published, lambda { where.not(published_at: nil) }
        scope :visible, proc { where(hidden: false) }
        scope "by_role", ->(role) { where(role:) }
        scope :finder, PublishedQuery.new
        scope :with_extension, -> { all } do
          def labels = map(&:name)
        end
        scope :with_block_argument, -> { all }, &EXTENSION
        scope :multi_line,
          -> { where(a: 1).order(:b) } # kept
        scope :pair_one, -> { all }; scope :pair_two, -> { none } # pair
        default_scope { where(deleted_at: nil) }
        default_scope -> { order(:position) }
        default_scope(all_queries: true) { where(tenant_id: 1) }
        default_scope -> { where(kind: "a") }, all_queries: true
        default_scope do
          where(<<~SQL)
            archived = 0
          SQL
        end
        default_scope(&DEFAULT_FILTER)
        default_scope PublishedQuery.new
        default_scope(IGNORED_BODY) { where(active: true) }
      rescue NameError
        scope :in_rescue, -> { all }
      end

      class LegacyRecord < ::ActiveRecord::Base
        scope :legacy, -> { all }
        default_scope { where(legacy: true) }
      end

      module Visible
        extend ActiveSupport::Concern

        included do
          scope :visible_in_concern, -> { where(visible: true) }
          default_scope { order(:id) }
        end
      end

      module Braced
        extend ::ActiveSupport::Concern
        included { scope :braced, -> { all } }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_scope_removal]).generate("app/models/user.rb", source)

    expected = [
      [2, "scope :active, -> { where(active: true) }"],
      [3, "scope :named, ->(name) { where(name: name) }"],
      [4, "scope(:recent, -> { order(created_at: :desc) })"],
      [5, "scope :published, lambda { where.not(published_at: nil) }"],
      [6, "scope :visible, proc { where(hidden: false) }"],
      [7, "scope \"by_role\", ->(role) { where(role:) }"],
      [8, "scope :finder, PublishedQuery.new"],
      [9, "scope :with_extension, -> { all } do\n    def labels = map(&:name)\n  end"],
      [12, "scope :with_block_argument, -> { all }, &EXTENSION"],
      [13, "scope :multi_line,\n    -> { where(a: 1).order(:b) }"],
      [15, "scope :pair_one, -> { all }"],
      [15, "scope :pair_two, -> { none }"],
      [16, "default_scope { where(deleted_at: nil) }"],
      [17, "default_scope -> { order(:position) }"],
      [18, "default_scope(all_queries: true) { where(tenant_id: 1) }"],
      [19, "default_scope -> { where(kind: \"a\") }, all_queries: true"],
      [20, "default_scope do\n    where(<<~SQL)\n      archived = 0\n    SQL\n  end"],
      [25, "default_scope(&DEFAULT_FILTER)"],
      [26, "default_scope PublishedQuery.new"],
      # The block replaces the argument
      [27, "default_scope(IGNORED_BODY) { where(active: true) }"],
      [29, "scope :in_rescue, -> { all }"],
      [33, "scope :legacy, -> { all }"],
      [34, "default_scope { where(legacy: true) }"],
      [41, "scope :visible_in_concern, -> { where(visible: true) }"],
      [42, "default_scope { order(:id) }"],
      [48, "scope :braced, -> { all }"]
    ]
    assert_equal expected, mutations.map { |m| [m.start_line, m.original] }
    # Each declaration is removed whole, once, so its body, extension block and options are never removed on their own.
    expected.each do |line, original|
      mutation = mutations.find { |m| m.start_line == line && m.original == original }
      assert_equal "rails_scope_removal", mutation.mutator
      assert_equal "", mutation.replacement
      assert_nil mutation.method_scope
      assert_equal source.sub(original) { "" }, mutation.apply(source)
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
    pair = mutations.select { |m| m.start_line == 15 }.map { |m| m.after_lines }
    assert_equal [["  ; scope :pair_two, -> { none } # pair"], ["  scope :pair_one, -> { all };  # pair"]], pair
    assert_equal ["   # kept"], mutations.find { |m| m.start_line == 13 }.after_lines
  end

  def test_rails_scope_removal_skips_class_methods_query_calls_other_shapes_nested_dsl_and_non_rails_classes
    source = <<~RUBY
      class User < ApplicationRecord
        scope :control, -> { all }
        def self.active = where(active: true)
        def self.default_scope = where(deleted_at: nil)
        class << self
          def recent = order(:id)
          scope :in_singleton, -> { all }
        end
        where(active: true)
        order(:id)
        named_scope :rails_2_api, conditions: { active: true }
        scopes :plural
        unscoped
        scope
        scope :missing_body
        scope :block_only do
          where(a: 1)
        end
        scope :extra, -> { all }, :third
        scope :keyword_option, if: :flag?
        scope :with_keywords, -> { all }, if: :flag?
        scope :hash_body, { active: true }
        scope({ name: :a }, -> { all })
        scope(*SCOPE_ARGS)
        scope :splat_body, *BODIES
        default_scope
        default_scope all_queries: true
        default_scope({ active: true })
        default_scope(*FILTERS)
        default_scope -> { all }, -> { none }
        default_scope(:extra, :arguments) { all }
        default_scope def active_only = where(active: true)
        default_scope (def all_rows = all)
        self.scope :with_receiver, -> { all }
        User.default_scope { all }
        scope :modified, -> { all } if Rails.env.production?
        scope :rescued, -> { all } rescue nil
        x = scope :assigned, -> { all }
        with_options if: :flag? do
          scope :in_with_options, -> { all }
        end
        def setup
          scope :in_def, -> { all }
          default_scope { all }
        end
        class Nested
          scope :in_nested_class, -> { all }
        end
        module Helpers
          default_scope { all }
        end
      end

      class Query
        def self.scope(*) = nil
        scope :plain_ruby, -> { all }
        default_scope { all }
      end

      class SearchForm
        include ActiveModel::Model
        scope :active_model, -> { all }
      end

      class Admin < User
        scope :indirect, -> { all }
      end

      class Widget < BaseRecord
        default_scope { all }
      end

      class PostsController < ApplicationController
        scope :in_controller, -> { all }
      end

      Rails.application.routes.draw do
        scope :admin, -> { true } do
          resources :posts
        end
      end

      module Visible
        extend ActiveSupport::Concern
        scope :module_body, -> { all }

        class_methods do
          scope :in_class_methods, -> { all }
        end

        included(base) do
          scope :included_with_argument, -> { all }
        end

        included do
          scope :concern_control, -> { all }
          with_options if: :flag? do
            default_scope { all }
          end
        end

        module Inner
          included do
            scope :leaked_to_inner_module, -> { all }
          end
        end
      end

      module PlainIncluded
        included do
          scope :not_a_concern, -> { all }
        end
      end

      scope :top_level, -> { all }
      default_scope { all }
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_scope_removal]).generate("app/models/user.rb", source)

    # Only the control declarations written directly in the model body and the concern's included block remain.
    assert_equal(
      [[2, "scope :control, -> { all }"], [96, "scope :concern_control, -> { all }"]],
      mutations.map { |m| [m.start_line, m.original] }
    )
  end

  def test_rails_scope_removal_skips_class_body_locals_and_method_definitions_and_heredoc_overlaps
    source = <<~RUBY
      class User < ApplicationRecord
        scope :local_body, (ordered = -> { order(:id) })
        scope :reuses_local, ordered
        scope :lambda_local, -> { limit = 3; limit(limit) }
        scope :defined_in_arguments, def self.finder = all
        scope :defined_before_body, (def helper = 1; -> { all })
        scope :defines_in_extension, -> { all } do
          def in_extension = nil
        end
        bar(<<~X); scope :single_line, -> { all }
          other body
        X
        foo(<<~X); default_scope do
          heredoc body
        X
          all
        end
        scope :interpolated, -> { where(<<~SQL) }
          a = 1
        SQL
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_scope_removal]).generate("app/models/user.rb", source)

    assert_equal(
      [
        [3, "scope :reuses_local, ordered"],
        # Locals that stay inside a lambda, and methods defined on the scope's extension module
        [4, "scope :lambda_local, -> { limit = 3; limit(limit) }"],
        [7, "scope :defines_in_extension, -> { all } do\n    def in_extension = nil\n  end"],
        [10, "scope :single_line, -> { all }"]
      ],
      mutations.map { |m| [m.start_line, m.original] }
    )
    mutations.each { |m| assert Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{m.apply(source)}" }
  end

  def test_rails_scope_removal_preserves_bom_crlf_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFclass Post投稿 < ApplicationRecord", "  scope :公開, -> { where(状態: \"公開\") } # 一覧", "  default_scope do",
      "    order(:作成日) # 新しい順", "  end", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = Rbymtnts::Generator.for_mutators(%w[rails_scope_removal]).generate("app/models/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "scope :公開, -> { where(状態: \"公開\") } #".b, " #".b),
        replace_once(crlf_source, "default_scope do\r\n    order(:作成日) # 新しい順\r\n  end".b, "".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["  scope :公開, -> { where(状態: \"公開\") } # 一覧"], crlf_mutations.fetch(0).before_lines
    assert_equal ["   # 一覧"], crlf_mutations.fetch(0).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      module Visibility公開範囲
        extend ActiveSupport::Concern
        included do
          scope :公開, -> { where(状態: "公開") } # 一覧
          default_scope { order(:番号) }
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(%w[rails_scope_removal]).generate("app/models/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, "scope :公開, -> { where(状態: \"公開\") } #".encode("EUC-JP").b, " #".b),
        replace_once(euc_source.b, "    default_scope { order(:番号) }\n".encode("EUC-JP").b, "    \n".b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["    scope :公開, -> { where(状態: \"公開\") } # 一覧"], euc_mutations.fetch(0).before_lines
  end

  def test_rails_persistence_is_optional_and_selectable
    refute_includes Rbymtnts::Generator.default_mutators.map(&:name), "rails_persistence"
    assert_equal %w[rails_persistence], Rbymtnts::Mutators.build(%w[rails_persistence]).map(&:name)

    source = "def call(user)\n  user.save!\nend\n"
    assert_empty Rbymtnts::Generator.new.generate("app/services/a.rb", source).select { |m| m.mutator == "rails_persistence" }
    assert_equal [["save!", "save"]],
      Rbymtnts::Generator.for_mutators(["rails_persistence"]).generate("app/services/a.rb", source).map { |m| [m.original, m.replacement] }
  end

  def test_rails_persistence_replaces_only_the_call_name_of_each_bang_persistence_call
    source = <<~RUBY
      class Importer
        def call(user, rows, scope)
          user.save!
          user.save!(validate: false)
          user&.save!
          user::save!
          User.create!(name: rows.first)
          User.create! name: "a", email: "b"
          User.create!(rows) { |record| record.source = :import }
          user.update!(name: "c")
          user&.update! name: "d"
          user.destroy!
          scope.find_or_create_by!(name: "e") do |record|
            record.source = :import
          end
          User.create_or_find_by!(email: "f")
          scope.where(name: "g").first_or_create!(&:touch)
          save!
          create!(name: "h")
          update! name: "i"
          destroy! rescue nil
          first_or_create! { |record| record.source = :import }
          User
            .where(name: "j")
            .find_or_create_by!(email: "k")
          user.save!.then { :saved }
          user.save! && notify(user)
          return user.update!(name: "l") if rows.any?
        end
      end

      Rails.application.executor.wrap { User.create!(name: "outside") }
      Struct.new(:x) { def go(o) = o.save! }
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["rails_persistence"]).generate("app/services/importer.rb", source)
    expected = [
      ["    user.save!\n", "    user.save\n"],
      ["user.save!(validate: false)", "user.save(validate: false)"],
      ["user&.save!", "user&.save"],
      ["user::save!", "user::save"],
      ["User.create!(name: rows.first)", "User.create(name: rows.first)"],
      ["User.create! name: \"a\", email: \"b\"", "User.create name: \"a\", email: \"b\""],
      ["User.create!(rows) { |record|", "User.create(rows) { |record|"],
      ["user.update!(name: \"c\")", "user.update(name: \"c\")"],
      ["user&.update! name: \"d\"", "user&.update name: \"d\""],
      ["user.destroy!", "user.destroy"],
      ["scope.find_or_create_by!(name: \"e\") do", "scope.find_or_create_by(name: \"e\") do"],
      ["User.create_or_find_by!(email: \"f\")", "User.create_or_find_by(email: \"f\")"],
      ["first_or_create!(&:touch)", "first_or_create(&:touch)"],
      ["    save!\n", "    save\n"],
      ["    create!(name: \"h\")", "    create(name: \"h\")"],
      ["    update! name: \"i\"", "    update name: \"i\""],
      ["    destroy! rescue nil", "    destroy rescue nil"],
      ["    first_or_create! { |record|", "    first_or_create { |record|"],
      [".find_or_create_by!(email: \"k\")", ".find_or_create_by(email: \"k\")"],
      ["user.save!.then", "user.save.then"],
      ["user.save! && notify", "user.save && notify"],
      ["user.update!(name: \"l\")", "user.update(name: \"l\")"],
      ["User.create!(name: \"outside\")", "User.create(name: \"outside\")"],
      ["o.save! }", "o.save }"]
    ]
    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }

    # The mutated call keeps its arguments and block and only loses the `!`; with no conflicting
    # local variable in scope it also keeps its original receiver and call operator.
    original_calls = persistence_calls(source)
    mutations.each do |mutation|
      mutated_calls = persistence_calls(mutation.apply(source))
      changed = original_calls.zip(mutated_calls).reject { |before, after| before == after }
      assert_equal 1, changed.size, "Expected one changed call for #{mutation.original} on line #{mutation.start_line}"
      before, after = changed.first
      expected_call = before.merge(name: before[:name].to_s.delete_suffix("!").to_sym)
      assert_equal expected_call, after
    end
  end

  def test_rails_persistence_keeps_receiverless_calls_calling_the_method_when_a_local_has_the_shortened_name
    source = <<~RUBY
      def calls = (@calls ||= [])
      %i[save save! update update! destroy destroy! create create!].each do |name|
        define_method(name) { |*args, &block| calls << [name, *args, block&.call] }
      end

      def run(save, update: true, destroy: [:d], block: -> { :blk })
        save!
        save! -1
        save! [1]
        save! &block
        update! if update
        destroy! *destroy
        [:block].each { |create| create!(create) }
        [:block].each { |create| create! { create } }
        calls
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["rails_persistence"]).generate("lib/shadow.rb", source)
    assert_equal(
      [
        ["  save!\n", "  self.save\n"],
        ["save! -1", "self.save -1"],
        ["save! [1]", "self.save [1]"],
        ["save! &block", "self.save &block"],
        ["update! if", "self.update if"],
        ["destroy! *destroy", "self.destroy *destroy"],
        ["create!(create)", "create(create)"],
        ["create! { create }", "create { create }"]
      ].map { |from, to| replace_once(source, from, to) },
      mutations.map { |m| m.apply(source) }
    )

    run = ->(code) { Class.new { class_eval(code) }.new.run(:local) }
    original_calls = nil
    _, original_warnings = capture_io { original_calls = run.call(source) }
    assert_equal [[:save!, nil], [:save!, -1, nil], [:save!, [1], nil], [:save!, :blk], [:update!, nil], [:destroy!, :d, nil], [:create!, :block, nil], [:create!, :block]], original_calls

    # Each mutant still calls the method, now in its non-bang form, with the same arguments and block,
    # and `self.` adds no warning beyond the original's ambiguous-argument warnings
    mutations.each_with_index do |mutation, index|
      mutated_calls = nil
      _, warnings = capture_io { mutated_calls = run.call(mutation.apply(source)) }
      assert_equal original_warnings, warnings
      expected_calls = original_calls.dup
      expected_calls[index] = [expected_calls[index].first.to_s.delete_suffix("!").to_sym, *expected_calls[index].drop(1)]
      assert_equal expected_calls, mutated_calls, "Unexpected calls for #{mutation.original} on line #{mutation.start_line}"
    end
  end

  def test_rails_persistence_separates_the_shortened_name_from_a_directly_following_token
    source = <<~RUBY
      def call(user, other)
        user.save!if other
        save!unless other
        user.save!Foo
        user.save!or other
        user.save!other
        save!!other
        user.save!?a
        user.destroy!_x
        user.update!1
        user.create!あ
        other ? user.save!: nil
        save![0]
        save!.then { :saved }
        save!-1
        user.save!::Foo
        user.save!(true)
        { a: user.save!}
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["rails_persistence"]).generate("lib/call.rb", source)
    expected = [
      ["user.save!if", "user.save if"],
      ["save!unless", "save unless"],
      ["user.save!Foo", "user.save Foo"],
      ["user.save!or", "user.save or"],
      ["user.save!other", "user.save other"],
      ["save!!other", "save !other"],
      ["user.save!?a", "user.save ?a"],
      ["user.destroy!_x", "user.destroy _x"],
      ["user.update!1", "user.update 1"],
      ["user.create!あ", "user.create あ"],
      ["user.save!: nil", "user.save: nil"],
      ["save![0]", "save[0]"],
      ["save!.then", "save.then"],
      ["save!-1", "save-1"],
      ["user.save!::Foo", "user.save::Foo"],
      ["user.save!(true)", "user.save(true)"],
      ["user.save!}", "user.save}"]
    ]
    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source).force_encoding("UTF-8") }

    # Each mutation parses into the same tree, except that one bang call becomes the non-bang call.
    original_shape = node_shape(source)
    mutations.each do |mutation|
      mutated = mutation.apply(source).force_encoding("UTF-8")
      mutated_shape = node_shape(mutated)
      line = mutated.lines[mutation.start_line - 1]
      assert_equal original_shape.size, mutated_shape.size, "Unexpected parse of #{line.inspect}"
      changed = original_shape.zip(mutated_shape).reject { |before, after| before == after }
      plain = mutation.original.delete_suffix("!")
      assert_equal [["Prism::CallNode:#{mutation.original}", "Prism::CallNode:#{plain}"]], changed, "Unexpected parse of #{line.inspect}"
    end
  end

  def test_rails_persistence_excludes_definitions_symbols_and_other_names
    source = <<~RUBY
      class Record
        def save!; super; end
        def self.create!(**) = new
        def update!(*) = true
        define_method(:destroy!) { true }
        alias_method :persist!, :save!
        alias store! save!

        def call(user)
          user.save
          user.create
          user.update(name: "a")
          user.destroy
          User.find_or_create_by(name: "a")
          User.create_or_find_by(name: "a")
          User.first_or_create
          User.find_by!(id: 1)
          user.reset!
          user.reload!
          user.saved!
          user.save_all!
          user.update_columns(name: "a")
          user.update_attribute(:name, "a")
          User.insert!(name: "a")
          User.upsert!(name: "a")
          User.destroy_all
          User.update_all(name: "a")
          user.touch
          user.method(:save!)
          user.send(:save!)
          user.public_send(:update!, name: "a")
          user.try(:destroy!)
          users.each(&:save!)
          user.respond_to?(:create!)
          "user.save!"
          :"first_or_create!"
          # user.save!
          user.save!=other
          user.sentinel!
          user.save!
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["rails_persistence"]).generate("app/models/record.rb", source)

    # Only the last line is a target; `user.save!=other` is `user.save != other`.
    assert_equal [[40, "save!", "save"]], mutations.map { |m| [m.start_line, m.original, m.replacement] }
  end

  def test_rails_persistence_preserves_bom_crlf_comments_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFclass Import取込", "  def 実行(利用者)", "    利用者.save! # 保存", "    利用者.update!(名前: \"山田\")", "  end", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    generator = Rbymtnts::Generator.for_mutators(["rails_persistence"])
    crlf_mutations = generator.generate("app/services/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "利用者.save! #".b, "利用者.save #".b),
        replace_once(crlf_source, "利用者.update!(".b, "利用者.update(".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["    利用者.save! # 保存"], crlf_mutations.fetch(0).before_lines
    assert_equal ["    利用者.save # 保存"], crlf_mutations.fetch(0).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      def 実行(利用者)
        利用者.create!(名前: "山田") # 作成
        利用者.destroy!漢字
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("app/services/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, "利用者.create!(".encode("EUC-JP").b, "利用者.create(".encode("EUC-JP").b),
        replace_once(euc_source.b, "利用者.destroy!漢字".encode("EUC-JP").b, "利用者.destroy 漢字".encode("EUC-JP").b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["  利用者.create(名前: \"山田\") # 作成"], euc_mutations.fetch(0).after_lines

    sjis_source = "# encoding: shift_jis\ndef 実行(利用者) = 利用者.save!(\"表\")\n".encode("Shift_JIS")
    assert_equal(
      [sjis_source.sub("save!", "save").b],
      generator.generate("app/services/sjis.rb", sjis_source).map { |m| m.apply(sjis_source.b) }
    )

    # Bytes that are invalid in the source encoding inside comments do not stop generation.
    invalid_source = "def call(user)\n  user.save! # caf\xE9\nend\n".b
    assert_equal(
      [replace_once(invalid_source, "user.save!".b, "user.save".b)],
      generator.generate("app/services/invalid.rb", invalid_source).map { |m| m.apply(invalid_source) }
    )
  end

  def test_argument_removal_and_argument_swap_are_optional_and_selectable
    default_names = Rbymtnts::Generator.default_mutators.map(&:name)
    refute_includes default_names, "argument_removal"
    refute_includes default_names, "argument_swap"
    assert_equal %w[argument_removal argument_swap], Rbymtnts::Mutators.build(%w[argument_removal argument_swap]).map(&:name)

    source = "def call(a, b) = send_mail(a, b)\n"
    assert_empty Rbymtnts::Generator.new.generate("lib/a.rb", source).select { |m| m.mutator.start_with?("argument_") }
    assert_equal [["argument_removal", "a, "], ["argument_removal", ", b"]],
      Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/a.rb", source).map { |m| [m.mutator, m.original] }
    assert_equal [["argument_swap", "a, b", "b, a"]],
      Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/a.rb", source).map { |m| [m.mutator, m.original, m.replacement] }
  end

  def test_argument_removal_removes_each_positional_and_keyword_argument_one_at_a_time
    source = <<~RUBY
      class Runner
        def run(a, b, c, r, o, blk)
          one(a)
          two(a, b)
          three a, b, c
          keywords(a, k: b, "s" => c)
          shorthand(a, b:)
          hash_argument({k: a}, b)
          obj&.safe(a, b)
          obj::colon a, b
          with_block(a, b) { |x| x }
          command_block a, b do |x| x end
          command_shorthand a, b:, k: c
          splats(a, *r, b, **o, &blk)
          forward_block a, &blk
          trailing(a, b,)
          sole_trailing(a,)
          multi(
            a, # first
            b,
            c
          )
          command a, # first
            b
          yield a, b
          yield(a)
          obj.(a, b)
          Integer a
          multiline([
            a
          ], b)
          spaced(a , b)
          continued a \\
            , b
          valid?(a, b)
          save!(a, b)
          raise ArgumentError,
            "too deep" if a
          command_block a,
            b do |x| x end
          yield(
            a,
            b
          )
          yield(a,
                b)
          endless 1..,
            b
          keyword_endless k: 1..,
            j: b
          fail ArgumentError,
            "glued"if a
          glued a, b if c
          glued a, "m"if c
        end

        def initialize(a, b, &blk)
          super(a)
          super a, b
          super(a, &blk)
          super(a) { |x| x }
        end

        def anonymous(a, *, **)
          splat_first *, a
          double_splat_first **, k: a
          a
        end

        def relay(a, ...) = target(a, ...)
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/runner.rb", source)
    expected = [
      ["one(a)", "one()"],
      ["two(a, b)", "two(b)"],
      ["two(a, b)", "two(a)"],
      ["three a, b, c", "three(b, c)"],
      ["three a, b, c", "three a, c"],
      ["three a, b, c", "three a, b"],
      ["keywords(a, k: b,", "keywords(k: b,"],
      ["k: b, \"s\"", "\"s\""],
      [", \"s\" => c)", ")"],
      ["shorthand(a, b:)", "shorthand(b:)"],
      ["shorthand(a, b:)", "shorthand(a)"],
      ["hash_argument({k: a}, b)", "hash_argument(b)"],
      ["hash_argument({k: a}, b)", "hash_argument({k: a})"],
      ["obj&.safe(a, b)", "obj&.safe(b)"],
      ["obj&.safe(a, b)", "obj&.safe(a)"],
      ["obj::colon a, b", "obj::colon(b)"],
      ["obj::colon a, b", "obj::colon a"],
      ["with_block(a, b) {", "with_block(b) {"],
      ["with_block(a, b) {", "with_block(a) {"],
      ["command_block a, b do", "command_block(b) do"],
      ["command_block a, b do", "command_block a do"],
      ["command_shorthand a, b:, k: c", "command_shorthand(b:, k: c)"],
      ["command_shorthand a, b:, k: c", "command_shorthand a, k: c"],
      # Left last without parentheses, `b:` would take the next line as its value
      ["command_shorthand a, b:, k: c", "command_shorthand(a, b:)"],
      ["splats(a, *r,", "splats(*r,"],
      ["*r, b, **o", "*r, **o"],
      ["forward_block a, &blk", "forward_block(&blk)"],
      ["trailing(a, b,)", "trailing(b,)"],
      ["trailing(a, b,)", "trailing(a,)"],
      ["sole_trailing(a,)", "sole_trailing()"],
      ["    a, # first\n", "    # first\n"],
      ["    b,\n      c\n", "    \n      c\n"],
      ["      c\n    )", "      \n    )"],
      ["command a, # first\n      b\n", "command(# first\n      b)\n"],
      ["command a, # first\n      b\n", "command a # first\n      \n"],
      ["yield a, b", "yield(b)"],
      ["yield a, b", "yield a"],
      ["yield(a)", "yield()"],
      ["obj.(a, b)", "obj.(b)"],
      ["obj.(a, b)", "obj.(a)"],
      ["Integer a", "Integer()"],
      # A multi-line argument goes as a whole
      ["multiline([\n      a\n    ], b)", "multiline(b)"],
      ["multiline([\n      a\n    ], b)", "multiline([\n      a\n    ])"],
      ["spaced(a , b)", "spaced(b)"],
      ["spaced(a , b)", "spaced(a)"],
      ["continued a \\\n      , b\n", "continued(b)\n"],
      ["continued a \\\n      , b\n", "continued a \\\n       \n"],
      # Calls whose names end in `?` or `!`
      ["valid?(a, b)", "valid?(b)"],
      ["valid?(a, b)", "valid?(a)"],
      ["save!(a, b)", "save!(b)"],
      ["save!(a, b)", "save!(a)"],
      # When code follows the last argument on its line, the line joins the previous argument's line
      ["raise ArgumentError,\n      \"too deep\"", "raise(\n      \"too deep\")"],
      ["raise ArgumentError,\n      \"too deep\" if a", "raise ArgumentError if a"],
      ["command_block a,\n      b do", "command_block(\n      b) do"],
      ["command_block a,\n      b do", "command_block a do"],
      # `yield` takes no trailing comma
      ["yield(\n      a,\n", "yield(\n      \n"],
      ["yield(\n      a,\n      b\n", "yield(\n      a\n      \n"],
      ["yield(a,\n          b)", "yield(\n          b)"],
      ["yield(a,\n          b)", "yield(a)"],
      # An endless range left last without parentheses would take the next line as its end
      ["endless 1..,\n      b", "endless(\n      b)"],
      ["endless 1..,\n      b", "endless(1..\n      )"],
      ["keyword_endless k: 1..,\n      j: b", "keyword_endless(\n      j: b)"],
      ["keyword_endless k: 1..,\n      j: b", "keyword_endless(k: 1..\n      )"],
      # Code right after the removed argument does not join the previous argument
      ["fail ArgumentError,\n      \"glued\"if a", "fail(\n      \"glued\")if a"],
      ["fail ArgumentError,\n      \"glued\"if a", "fail ArgumentError if a"],
      ["glued a, b if c", "glued(b) if c"],
      ["glued a, b if c", "glued a if c"],
      ["glued a, \"m\"if c", "glued(\"m\")if c"],
      ["glued a, \"m\"if c", "glued a if c"],
      ["super(a)\n", "super()\n"],
      ["super a, b", "super(b)"],
      ["super a, b", "super a"],
      ["super(a, &blk)", "super(&blk)"],
      ["super(a) { |x| x }", "super() { |x| x }"],
      # An anonymous splat left last without parentheses would take the next line as its operand
      ["splat_first *, a", "splat_first(*)"],
      ["double_splat_first **, k: a", "double_splat_first(**)"],
      # Other arguments of a call forwarding `...`
      ["target(a, ...)", "target(...)"]
    ]
    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }

    # Each mutation parses into the same calls, except that one call (still a call, `super` with
    # explicit arguments, or `yield`) has lost exactly one argument and keeps its other arguments
    # and block
    original_calls = argument_calls(source)
    mutations.each do |mutation|
      before, after = changed_argument_call(original_calls, mutation, source)
      removed = before[:arguments].each_index.select { |index| before[:arguments].dup.tap { |list| list.delete_at(index) } == after[:arguments] }
      refute_empty removed, "Expected #{after[:arguments].inspect} to be #{before[:arguments].inspect} without one argument"
    end
  end

  def test_argument_removal_preserves_multiline_empty_comments_eof_and_closed_preceding_arguments
    generator = Rbymtnts::Generator.for_mutators(["argument_removal"])

    empty_comment_source = "command a,\n  b #\n"
    assert_equal(
      ["command(\n  b) #\n", "command a\n   #\n"],
      generator.generate("lib/a.rb", empty_comment_source).map { |m| m.apply(empty_comment_source) }
    )

    eof_without_newline_source = "command a,\n  b"
    assert_equal(
      ["command(\n  b)", "command a\n  "],
      generator.generate("lib/b.rb", eof_without_newline_source).map { |m| m.apply(eof_without_newline_source) }
    )

    closed_preceding_source = "command :sym, b\ncommand (1..2), b\ncommand a * 2, b\n"
    assert_equal(
      [
        "command(b)\ncommand (1..2), b\ncommand a * 2, b\n",
        "command :sym\ncommand (1..2), b\ncommand a * 2, b\n",
        "command :sym, b\ncommand(b)\ncommand a * 2, b\n",
        "command :sym, b\ncommand (1..2)\ncommand a * 2, b\n",
        "command :sym, b\ncommand (1..2), b\ncommand(b)\n",
        "command :sym, b\ncommand (1..2), b\ncommand a * 2\n"
      ],
      generator.generate("lib/c.rb", closed_preceding_source).map { |m| m.apply(closed_preceding_source) }
    )
  end

  def test_argument_swap_swaps_each_pair_of_positional_arguments_once
    source = <<~RUBY
      class Runner
        def run(a, b, c, d, r, o, blk)
          two(a, b)
          four(a, b, c, d)
          three a, b, c
          keywords(a, b, k: c, j: d)
          same(a, a, b)
          same_command a, a, b
          hash_argument({k: a}, b)
          obj&.safe(a, b)
          with_block(a, b) { |x| x }
          command_block a, b do |x| x end
          splats(a, *r, b, **o, &blk)
          multi(
            a, # first
            b
          )
          command a, # first
            b
          yield a, b
          obj.(a, b)
          one(a, k: b)
          valid?(a, b)
          save!(a, b)
        end

        def initialize(a, b)
          super(a, b)
          super a, b
        end

        def relay(a, b, ...) = target(a, b, ...)
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/runner.rb", source)
    expected = [
      ["two(a, b)", "two(b, a)"],
      ["four(a, b, c, d)", "four(b, a, c, d)"],
      ["four(a, b, c, d)", "four(c, b, a, d)"],
      ["four(a, b, c, d)", "four(d, b, c, a)"],
      ["four(a, b, c, d)", "four(a, c, b, d)"],
      ["four(a, b, c, d)", "four(a, d, c, b)"],
      ["four(a, b, c, d)", "four(a, b, d, c)"],
      ["three a, b, c", "three(b, a, c)"],
      ["three a, b, c", "three(c, b, a)"],
      ["three a, b, c", "three a, c, b"],
      ["keywords(a, b,", "keywords(b, a,"],
      ["same(a, a, b)", "same(b, a, a)"],
      ["same(a, a, b)", "same(a, b, a)"],
      ["same_command a, a, b", "same_command(b, a, a)"],
      ["same_command a, a, b", "same_command a, b, a"],
      ["hash_argument({k: a}, b)", "hash_argument(b, {k: a})"],
      ["obj&.safe(a, b)", "obj&.safe(b, a)"],
      ["with_block(a, b) {", "with_block(b, a) {"],
      ["command_block a, b do", "command_block(b, a) do"],
      ["splats(a, *r, b, **o", "splats(b, *r, a, **o"],
      ["    a, # first\n      b\n", "    b, # first\n      a\n"],
      ["command a, # first\n      b\n", "command(b, # first\n      a)\n"],
      ["yield a, b", "yield(b, a)"],
      ["obj.(a, b)", "obj.(b, a)"],
      ["valid?(a, b)", "valid?(b, a)"],
      ["save!(a, b)", "save!(b, a)"],
      ["super(a, b)", "super(b, a)"],
      ["super a, b", "super(b, a)"],
      ["target(a, b, ...)", "target(b, a, ...)"]
    ]
    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }

    # Each mutation parses into the same calls, except that two positional arguments of one call have
    # traded places; keyword arguments, splats, block arguments and blocks stay where they were
    original_calls = argument_calls(source)
    mutations.each do |mutation|
      before, after = changed_argument_call(original_calls, mutation, source)
      moved = before[:arguments].each_index.reject { |index| before[:arguments][index] == after[:arguments][index] }
      assert_equal 2, moved.size
      assert_equal before[:arguments].values_at(*moved.reverse), after[:arguments].values_at(*moved)
      moved.each { |index| refute_match(/\A(?:\*|&|\w+:|"s" =>|\.\.\.)/, before[:arguments][index]) }
    end
  end

  NAME_LISTING_DECLARATIONS = %w[
    attr attr_reader attr_writer attr_accessor private public protected module_function
    private_class_method public_class_method private_constant public_constant
  ].freeze

  def test_argument_swap_swaps_names_where_their_order_or_role_can_matter
    {
      "before_action :a, :b" => ["before_action(:b, :a)"],
      "validates :a, :b, presence: true" => ["validates(:b, :a, presence: true)"],
      "def_delegator :@x, :a" => ["def_delegator(:a, :@x)"],
      "def_delegators :@x, :a" => ["def_delegators(:a, :@x)"],
      "alias_method :a, :b" => ["alias_method(:b, :a)"],
      "permit(:a, :b)" => ["permit(:b, :a)"],
      "params.permit(:a, :b)" => ["params.permit(:b, :a)"],
      # `delegate` without a literal `to:` key may be another method
      "delegate :a, :b" => ["delegate(:b, :a)"],
      "delegate :a, :b, prefix: :to" => ["delegate(:b, :a, prefix: :to)"],
      "delegate :a, :b, \"to\" => :x" => ["delegate(:b, :a, \"to\" => :x)"],
      "delegate :a, :b, **to" => ["delegate(:b, :a, **to)"],
      "delegate(:a, :b, {to: :x})" => ["delegate(:b, :a, {to: :x})", "delegate({to: :x}, :b, :a)", "delegate(:a, {to: :x}, :b)"],
      "klass.delegate :a, :b, to: :x" => ["klass.delegate(:b, :a, to: :x)"],
      "delegate :a, name, to: :x" => ["delegate(name, :a, to: :x)"],
      "send_mail :a, :b, to: :x" => ["send_mail(:b, :a, to: :x)"]
    }.each { |source, expected| assert_equal expected, argument_swaps(source), source }

    NAME_LISTING_DECLARATIONS.each do |name|
      {
        "klass.#{name} :a, :b" => ["klass.#{name}(:b, :a)"],
        "self.#{name} :a, :b" => ["self.#{name}(:b, :a)"],
        "#{name} :a, other" => ["#{name}(other, :a)"],
        "#{name} other, 'a'" => ["#{name}('a', other)"],
        "#{name} :a, (other)" => ["#{name}((other), :a)"],
        "#{name} :a, \"b\#{other}\"" => ["#{name}(\"b\#{other}\", :a)"],
        "#{name} :a, \"b\" \"\#{other}\"" => ["#{name}(\"b\" \"\#{other}\", :a)"],
        "#{name} :a, :\"b\#{other}\"" => ["#{name}(:\"b\#{other}\", :a)"],
        "#{name} :a, %i[b c]" => ["#{name}(%i[b c], :a)"]
      }.each { |source, expected| assert_equal expected, argument_swaps(source), source }
    end
  end

  def test_argument_swap_skips_pairs_of_literal_names_in_declarations_that_list_names
    declarations = NAME_LISTING_DECLARATIONS.map { |name| [name, ""] } +
      [", to: :x", ", :to => :x", ", \"to\": :x", ", allow_nil: true, to: :x", ", to: :x, **options"].map { |keywords| ["delegate", keywords] }
    declarations.each do |name, keywords|
      [
        ":a, :b, :c", "'a', \"b\"", ":a, 'b'", "(:a), :b", "(:a), ('b')", ":a, ((:b))", ":\"a b\", %q(c)", "\"a\" 'b', :c"
      ].each do |names|
        ["#{name} #{names}#{keywords}", "#{name}(#{names}#{keywords})"].each { |source| assert_empty argument_swaps(source), source }
      end

      assert_equal(
        ["#{name}(other, :a, 'b'#{keywords})", "#{name} :a, 'b', other#{keywords}"],
        argument_swaps("#{name} :a, other, 'b'#{keywords}")
      )
    end
  end

  def test_argument_removal_removes_each_name_of_declarations_that_list_names
    (NAME_LISTING_DECLARATIONS.map { |name| [name, ""] } + [["delegate", ", to: :x"]]).each do |name, keywords|
      source = "#{name} :a, 'b'#{keywords}"
      removals = Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/a.rb", source).map { |m| m.apply(source) }
      assert_equal ["#{name}('b'#{keywords})", "#{name} :a#{keywords}"], removals.first(2), source
    end
  end

  def test_argument_mutators_keep_calls_calling_the_method_with_the_remaining_arguments
    source = <<~RUBY
      class Base
        def base = @base
        def initialize(*args) = (@base = args)
      end

      class Child < Base
        def calls = (@calls ||= [])
        def record(*args) = (calls << args)

        def initialize(record = :local, x = 1, y = 2)
          super x
          record x
          record x, *[y]
          record x, -y
          record x, [y]
          record x, y
        end
      end
    RUBY

    run = lambda do |code|
      namespace = Module.new
      namespace.module_eval(code)
      child = namespace::Child.new
      [child.base, child.calls]
    end
    original = [[1], [[1], [1, 2], [1, -2], [1, [2]], [1, 2]]]
    assert_equal original, run.call(source)

    # Without parentheses, `super` would pass the method's own arguments, a bare `record` would read the
    # local variable, and `record *[y]`, `record -y` and `record [y]` would apply operators to it
    removals = Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/child.rb", source)
    assert_equal(
      [
        ["super x", "super()", [[], original[1]]],
        ["record x\n", "record()\n", [[1], [[], [1, 2], [1, -2], [1, [2]], [1, 2]]]],
        ["record x, *[y]", "record(*[y])", [[1], [[1], [2], [1, -2], [1, [2]], [1, 2]]]],
        ["record x, -y", "record(-y)", [[1], [[1], [1, 2], [-2], [1, [2]], [1, 2]]]],
        ["record x, -y", "record x", [[1], [[1], [1, 2], [1], [1, [2]], [1, 2]]]],
        ["record x, [y]", "record([y])", [[1], [[1], [1, 2], [1, -2], [[2]], [1, 2]]]],
        ["record x, [y]", "record x", [[1], [[1], [1, 2], [1, -2], [1], [1, 2]]]],
        ["record x, y", "record(y)", [[1], [[1], [1, 2], [1, -2], [1, [2]], [2]]]],
        ["record x, y", "record x", [[1], [[1], [1, 2], [1, -2], [1, [2]], [1]]]]
      ].map { |from, to, result| [replace_once(source, from, to), result] },
      removals.map { |m| [m.apply(source), run.call(m.apply(source))] }
    )

    swaps = Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/child.rb", source)
    assert_equal(
      [
        ["record x, -y", "record(-y, x)", [[1], [[1], [1, 2], [-2, 1], [1, [2]], [1, 2]]]],
        ["record x, [y]", "record([y], x)", [[1], [[1], [1, 2], [1, -2], [[2], 1], [1, 2]]]],
        ["record x, y", "record(y, x)", [[1], [[1], [1, 2], [1, -2], [1, [2]], [2, 1]]]]
      ].map { |from, to, result| [replace_once(source, from, to), result] },
      swaps.map { |m| [m.apply(source), run.call(m.apply(source))] }
    )
  end

  def test_argument_mutators_exclude_operators_setters_index_access_and_special_arguments
    source = <<~RUBY
      def run(a, b, h, blk, *, **, &)
        a + b
        a.+(b)
        a == b
        a =~ b
        !a
        not(a)
        -a
        a << b
        a.b = 1
        a&.b = 1
        a.b += 1
        a[1, 2]
        a[1, 2] = 3
        a.[](1, 2)
        only_splat(*a)
        only_double_splat(**h)
        only_block_argument(&blk)
        anonymous(*, **, &)
        no_arguments()
        no_arguments
        yield
        super
        super()
        super(&blk)
        [a, b]
        { a => b }
        defined?(a)
      end

      def forward(...) = target(...)
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[argument_removal argument_swap]).generate("lib/run.rb", source)
    assert_empty mutations.map { |m| [m.start_line, m.mutator, m.original] }
  end

  def test_argument_mutators_skip_heredocs_local_definitions_and_implicit_block_parameters
    source = <<~RUBY
      def run(a, b, s)
        heredoc(<<~TEXT, a)
          body, with a comma
        TEXT
        local(x = a, b)
        x
        capture(/(?<word>\\w+)/ =~ s, word)
        each_pair { pair(_1, _2) }
        each_item { item(it, a) }
        nested(proc { _1 }, proc { |y| z = y }, -> { it })
        [b].each { assigned(s = _1, a) }
        each_user { notify(it.email, it.name) }
        each_pair { triple(_1, _2.upcase, _2) }
        each_pair { mixed(_1 + _2, _1) }
        defined_after((y = a; def helper; end), b)
        y
        [b].each { listed([_1, def helper; end], a) }
      end

      bodies(def helper; local = 1; end, class Inner; local = 2; end)
      more_bodies(module Mixin; local = 3; end, class << self; local = 4; end)
      heads(def (owner = self).helper; end, class Child < (base = Object); end)
      more_heads(module (namespace = Object)::Mixin; end, class << (target = Object.new); end)
      superclass_after((z = 1; class Outer; end), 2)
      [owner, base, namespace, target, z]
    RUBY

    removals = Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/run.rb", source)
    assert_equal(
      [
        # The heredoc keeps its body; only the argument after it is removed
        ["heredoc(<<~TEXT, a)", "heredoc(<<~TEXT)"],
        # `x = a` and the named capture define locals read later; `_1`, `_2` and `it` with no other
        # read in the enclosing block are the block's parameters
        ["local(x = a, b)", "local(x = a)"],
        ["capture(/(?<word>\\w+)/ =~ s, word)", "capture(/(?<word>\\w+)/ =~ s)"],
        # Before Ruby 3.4, `it` is a method call rather than a block parameter, so it is removed too
        *([["item(it, a)", "item(a)"]] if RUBY_VERSION < "3.4"),
        ["item(it, a)", "item(it)"],
        # Parameters and locals of blocks inside the argument belong to those blocks
        ["nested(proc { _1 }, ", "nested("],
        ["proc { |y| z = y }, ", ""],
        [", -> { it })", ")"],
        # `s` is a local of the method, defined before the block
        ["assigned(s = _1, a)", "assigned(s = _1)"],
        # Another argument reading the same implicit parameters keeps the block's parameters
        ["notify(it.email, it.name)", "notify(it.name)"],
        ["notify(it.email, it.name)", "notify(it.email)"],
        ["triple(_1, _2.upcase, _2)", "triple(_1, _2)"],
        ["triple(_1, _2.upcase, _2)", "triple(_1, _2.upcase)"],
        # An argument holding the only read of `_2` in the enclosing block stays, though another reads `_1`
        ["mixed(_1 + _2, _1)", "mixed(_1 + _2)"],
        # A method or class definition in the same argument does not hide a local or `_1`
        ["defined_after((y = a; def helper; end), b)", "defined_after((y = a; def helper; end))"],
        ["listed([_1, def helper; end], a)", "listed([_1, def helper; end])"],
        # Locals of method, class and module bodies are their own; receivers, superclasses, namespaces
        # and `class << obj` targets are evaluated in the scope of the call
        ["bodies(def helper; local = 1; end, ", "bodies("],
        [", class Inner; local = 2; end)", ")"],
        ["more_bodies(module Mixin; local = 3; end, ", "more_bodies("],
        [", class << self; local = 4; end)", ")"],
        ["superclass_after((z = 1; class Outer; end), 2)", "superclass_after((z = 1; class Outer; end))"]
      ].map { |from, to| replace_once(source, from, to) },
      removals.map { |m| m.apply(source) }
    )

    swaps = Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/run.rb", source)
    assert_equal(
      [
        ["local(x = a, b)", "local(b, x = a)"],
        ["pair(_1, _2)", "pair(_2, _1)"],
        ["item(it, a)", "item(a, it)"],
        ["nested(proc { _1 }, proc { |y| z = y },", "nested(proc { |y| z = y }, proc { _1 },"],
        ["nested(proc { _1 }, proc { |y| z = y }, -> { it })", "nested(-> { it }, proc { |y| z = y }, proc { _1 })"],
        ["proc { |y| z = y }, -> { it }", "-> { it }, proc { |y| z = y }"],
        ["assigned(s = _1, a)", "assigned(a, s = _1)"],
        ["notify(it.email, it.name)", "notify(it.name, it.email)"],
        ["triple(_1, _2.upcase, _2)", "triple(_2.upcase, _1, _2)"],
        ["triple(_1, _2.upcase, _2)", "triple(_2, _2.upcase, _1)"],
        ["triple(_1, _2.upcase, _2)", "triple(_1, _2, _2.upcase)"],
        ["mixed(_1 + _2, _1)", "mixed(_1, _1 + _2)"],
        ["defined_after((y = a; def helper; end), b)", "defined_after(b, (y = a; def helper; end))"],
        ["listed([_1, def helper; end], a)", "listed(a, [_1, def helper; end])"],
        ["def helper; local = 1; end, class Inner; local = 2; end", "class Inner; local = 2; end, def helper; local = 1; end"],
        ["module Mixin; local = 3; end, class << self; local = 4; end", "class << self; local = 4; end, module Mixin; local = 3; end"],
        ["heads(def (owner = self).helper; end, class Child < (base = Object); end)", "heads(class Child < (base = Object); end, def (owner = self).helper; end)"],
        ["more_heads(module (namespace = Object)::Mixin; end, class << (target = Object.new); end)", "more_heads(class << (target = Object.new); end, module (namespace = Object)::Mixin; end)"],
        ["superclass_after((z = 1; class Outer; end), 2)", "superclass_after(2, (z = 1; class Outer; end))"]
      ].map { |from, to| replace_once(source, from, to) },
      swaps.map { |m| m.apply(source) }
    )
  end

  def test_argument_mutators_keep_heredoc_bodies_of_other_arguments_in_place
    source = <<~RUBY
      def run(a, b)
        log(<<~TEXT, wrap(a
        , body line
        TEXT
        ))
        call(<<~X, nest(1,
        X
        ), 2)
        X
        multi(a,
      =begin
        note
      =end
          b)
        continued(<<~X, a \\
        , x
        X
        , b)
        command <<~X, a \\
        , x
        X
        , b
        raise_after <<~X,
          body
        X
          a rescue b
        same_line <<~X, a rescue b
          body
        X
        digit_heredoc <<~1,
          body
        1
          a if b
        log <<~1
          other
        1
        yield(<<~X,
          body
        X
          a)
        later(<<~X,
          body
        X
          a,
          b
        )
        errors << Error.new(
          a,
          b
        )
        list << build(a, {
          k: b
        })
      end
    RUBY

    removals = Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/run.rb", source)
    # Not removed: `a` of `wrap`, since the `, body line` below it lies in the heredoc body and is not
    # its trailing comma, and the `wrap(...)` and `nest(...)` arguments that hold that body; removing
    # `nest(...)` would make the stray `X` on the next line the terminator. Likewise the `, x` body lines
    # after a line continuation are not the commas after `a` (or, without parentheses, before `b`). A
    # comma before an embedded document is still found.
    assert_equal(
      [
        ["  ), 2)\n", "  ))\n"],
        ["nest(1,\n", "nest(\n"],
        ["multi(a,\n", "multi(\n"],
        ["multi(a,\n=begin\n  note\n=end\n    b)", "multi(a,\n=begin\n  note\n=end\n    )"],
        ["  X\n  , b)\n", "  X\n  , )\n"],
        # Without a trailing comma in `yield`, the comma after the heredoc opener goes and its body stays;
        # `a` of `raise_after` is not removed: joining its line would cut the body out, and keeping the
        # lines apart would turn `rescue b` into a rescue clause of the method; the same goes for
        # `digit_heredoc`, whose heredoc identifier is a digit
        ["same_line <<~X, a rescue b", "same_line <<~X rescue b"],
        ["yield(<<~X,\n    body\n  X\n    a)", "yield(<<~X\n    body\n  X\n    )"],
        # A heredoc opened on an earlier line of the call has its body above, and a shift (`<<`) opens
        # no heredoc
        ["X\n    a,\n", "X\n    \n"],
        ["    a,\n    b\n  )\n  errors", "    a,\n    \n  )\n  errors"],
        ["Error.new(\n    a,\n", "Error.new(\n    \n"],
        ["    a,\n    b\n  )\n  list", "    a,\n    \n  )\n  list"],
        ["build(a, {", "build({"],
        ["build(a, {\n    k: b\n  })", "build(a)"]
      ].map { |from, to| replace_once(source, from, to) },
      removals.map { |m| m.apply(source) }
    )

    swaps = Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/run.rb", source)
    assert_equal(
      [
        replace_once(source, "multi(a,\n=begin\n  note\n=end\n    b)", "multi(b,\n=begin\n  note\n=end\n    a)"),
        replace_once(source, "continued(<<~X, a \\\n  , x\n  X\n  , b)", "continued(<<~X, b \\\n  , x\n  X\n  , a)"),
        replace_once(source, "command <<~X, a \\\n  , x\n  X\n  , b\n", "command <<~X, b \\\n  , x\n  X\n  , a\n"),
        replace_once(source, "X\n    a,\n    b\n", "X\n    b,\n    a\n"),
        replace_once(source, "Error.new(\n    a,\n    b\n", "Error.new(\n    b,\n    a\n"),
        replace_once(source, "build(a, {\n    k: b\n  })", "build({\n    k: b\n  }, a)")
      ],
      swaps.map { |m| m.apply(source) }
    )
  end

  def test_argument_mutators_preserve_bom_crlf_comments_and_non_utf8_encodings
    crlf_lines = [
      "\xEF\xBB\xBFdef 実行(利用者, 件数)", "  通知 利用者, # 宛先", "    件数", "end"
    ]
    crlf_source = crlf_lines.map { |line| "#{line}\r\n" }.join.b
    removals = Rbymtnts::Generator.for_mutators(["argument_removal"]).generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, " 利用者, # 宛先\r\n    件数\r\n".b, "(# 宛先\r\n    件数)\r\n".b),
        replace_once(crlf_source, ", # 宛先\r\n    件数\r\n".b, " # 宛先\r\n    \r\n".b)
      ],
      removals.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["  通知 利用者, # 宛先", "    件数"], removals.fetch(0).before_lines
    assert_equal ["  通知(# 宛先", "    件数)"], removals.fetch(0).after_lines
    swaps = Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/crlf.rb", crlf_source)
    assert_equal [replace_once(crlf_source, " 利用者, # 宛先\r\n    件数\r\n".b, "(件数, # 宛先\r\n    利用者)\r\n".b)],
      swaps.map { |m| m.apply(crlf_source) }

    generator = Rbymtnts::Generator.for_mutators(%w[argument_removal argument_swap])
    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      def 実行(利用者)
        表示(利用者, "山田") # 表示
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, "表示(利用者, \"山田\")".encode("EUC-JP").b, "表示(\"山田\")".encode("EUC-JP").b),
        replace_once(euc_source.b, "表示(利用者, \"山田\")".encode("EUC-JP").b, "表示(利用者)".encode("EUC-JP").b),
        replace_once(euc_source.b, "表示(利用者, \"山田\")".encode("EUC-JP").b, "表示(\"山田\", 利用者)".encode("EUC-JP").b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["\"山田\", 利用者"], [euc_mutations.fetch(2).replacement]
    assert_equal ["  表示(\"山田\", 利用者) # 表示"], euc_mutations.fetch(2).after_lines

    # 表 and 示 end with the bytes of `\` and `ｦ` in Shift_JIS, and the name still counts as a method name
    sjis_source = "# encoding: shift_jis\ndef 実行(利用者) = 表示 利用者, \"表\"\n".encode("Shift_JIS")
    assert_equal(
      [
        sjis_source.sub(" 利用者, \"表\"".encode("Shift_JIS"), "(\"表\")".encode("Shift_JIS")).b,
        sjis_source.sub(", \"表\"".encode("Shift_JIS"), "".encode("Shift_JIS")).b,
        sjis_source.sub(" 利用者, \"表\"".encode("Shift_JIS"), "(\"表\", 利用者)".encode("Shift_JIS")).b
      ],
      generator.generate("lib/sjis.rb", sjis_source).map { |m| m.apply(sjis_source.b) }
    )
  end

  COLLECTION_MUTATORS = %w[array_element_removal hash_element_removal collection_empty].freeze

  def test_collection_mutators_are_default_and_each_keeps_its_role_when_selected_alone
    assert_equal COLLECTION_MUTATORS, Rbymtnts::Generator.default_mutators.map(&:name) & COLLECTION_MUTATORS

    source = "def call(a, b) = [[a, b], {k: a, j: b}, [a], {k: b}]\n"
    removals = [
      ["array_element_removal", "[[a, b], {k: a, j: b}, [a], {k: b}]", "[{k: a, j: b}, [a], {k: b}]"],
      ["array_element_removal", "[[a, b], {k: a, j: b}, [a], {k: b}]", "[[a, b], [a], {k: b}]"],
      ["array_element_removal", "[[a, b], {k: a, j: b}, [a], {k: b}]", "[[a, b], {k: a, j: b}, {k: b}]"],
      ["array_element_removal", "[[a, b], {k: a, j: b}, [a], {k: b}]", "[[a, b], {k: a, j: b}, [a]]"],
      ["array_element_removal", "[a, b]", "[b]"],
      ["array_element_removal", "[a, b]", "[a]"]
    ]
    hash_removals = [
      ["hash_element_removal", "{k: a, j: b}", "{j: b}"],
      ["hash_element_removal", "{k: a, j: b}", "{k: a}"]
    ]
    empties = [
      ["collection_empty", "[[a, b], {k: a, j: b}, [a], {k: b}]", "[]"],
      ["collection_empty", "[a, b]", "[]"],
      ["collection_empty", "{k: a, j: b}", "{}"],
      ["collection_empty", "[a]", "[]"],
      ["collection_empty", "{k: b}", "{}"]
    ]
    expand = lambda do |expected|
      expected.map { |mutator, from, to| [mutator, replace_once(source, from, to)] }.sort
    end
    generate = lambda do |names|
      Rbymtnts::Generator.for_mutators(names).generate("lib/a.rb", source).map { |m| [m.mutator, m.apply(source)] }.sort
    end

    # Element removal needs two or more elements and never empties a literal; collection_empty only empties,
    # including single-element literals. Each produces the same mutations alone, with the others, or by default.
    assert_equal expand.call(removals), generate.call(%w[array_element_removal])
    assert_equal expand.call(hash_removals), generate.call(%w[hash_element_removal])
    assert_equal expand.call(empties), generate.call(%w[collection_empty])
    assert_equal expand.call(removals + hash_removals), generate.call(%w[array_element_removal hash_element_removal])
    assert_equal expand.call(removals + empties), generate.call(%w[array_element_removal collection_empty])
    assert_equal expand.call(removals + hash_removals + empties), generate.call(COLLECTION_MUTATORS)
    assert_equal expand.call(removals + hash_removals + empties),
      Rbymtnts::Generator.new.generate("lib/a.rb", source).select { |m| COLLECTION_MUTATORS.include?(m.mutator) }.map { |m| [m.mutator, m.apply(source)] }.sort

    # A literal node can also be mutated on its own, without the rest of its file
    array = Prism.parse("[1, 2]").value.statements.body.first
    assert_equal [["1, ", ""], [", 2", ""]], Rbymtnts::Mutators::ArrayElementRemoval.new.mutate(array).map { |location, text| [location.slice, text] }
    assert_equal [["[1, 2]", "[]"]], Rbymtnts::Mutators::CollectionEmpty.new.mutate(array).map { |location, text| [location.slice, text] }
  end

  def test_collection_mutators_remove_one_element_or_empty_the_literal_keeping_its_type
    cases = {
      "[1, 2, 3]" => [[[2, 3], [1, 3], [1, 2]], [], [[]]],
      "%w[a b]" => [[["b"], ["a"]], [], [[]]],
      "%W[a\#{1} b]" => [[["b"], ["a1"]], [], [[]]],
      "%i[a b]" => [[[:b], [:a]], [], [[]]],
      "%I[a\#{1} b]" => [[[:b], [:a1]], [], [[]]],
      "%w(a b)" => [[["b"], ["a"]], [], [[]]],
      "[[1, 2], [3]]" => [[[[3]], [[1, 2]], [[2], [3]], [[1], [3]]], [], [[], [[], [3]], [[1, 2], []]]],
      "[*[1, 2], 3]" => [[[3], [1, 2], [2, 3], [1, 3]], [], [[], [3]]],
      "[1, k: 2]" => [[[{k: 2}], [1]], [], [[]]],
      "{a: 1, \"b\" => 2, **{c: 3}}" => [[], [{"b" => 2, :c => 3}, {a: 1, c: 3}, {:a => 1, "b" => 2}], [{}, {:a => 1, "b" => 2}]],
      "{a: [1, 2], b: {c: 3, d: 4}}" => [
        [{a: [2], b: {c: 3, d: 4}}, {a: [1], b: {c: 3, d: 4}}],
        [{b: {c: 3, d: 4}}, {a: [1, 2]}, {a: [1, 2], b: {d: 4}}, {a: [1, 2], b: {c: 3}}],
        [{}, {a: [], b: {c: 3, d: 4}}, {a: [1, 2], b: {}}]
      ],
      "[1]" => [[], [], [[]]],
      "%w[a]" => [[], [], [[]]],
      "{a: 1}" => [[], [], [{}]]
    }
    cases.each do |code, expected|
      source = "VALUE = #{code}\n"
      actual = COLLECTION_MUTATORS.map do |name|
        Rbymtnts::Generator.for_mutators([name]).generate("lib/value.rb", source).map do |mutation|
          value = eval(mutation.apply(source).delete_prefix("VALUE = "), binding, __FILE__, __LINE__) # standard:disable Security/Eval
          # The result keeps the literal's type, also when emptied
          assert_instance_of eval(code, binding, __FILE__, __LINE__).class, value, "#{name} on #{code}" # standard:disable Security/Eval
          value
        end
      end
      assert_equal expected, actual, code
    end
  end

  def test_collection_mutators_cover_constants_arguments_nested_literals_splats_and_pinned_values
    source = <<~RUBY
      class Config
        PORTS = [80, 443].freeze
        HEADERS = {"Accept" => "json", "Host" => HOST}
        def call(a, r, o, v, ids = [1, 2])
          use([a, r], {k: a, j: r})
          use [a, *r], k: {**o, j: a}
          case v
          in ^([a, r]) then a
          end
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/config.rb", source)
    assert_equal(
      [
        [2, "array_element_removal", "  PORTS = [443].freeze"],
        [2, "array_element_removal", "  PORTS = [80].freeze"],
        [2, "collection_empty", "  PORTS = [].freeze"],
        [3, "hash_element_removal", "  HEADERS = {\"Host\" => HOST}"],
        [3, "hash_element_removal", "  HEADERS = {\"Accept\" => \"json\"}"],
        [3, "collection_empty", "  HEADERS = {}"],
        [4, "array_element_removal", "  def call(a, r, o, v, ids = [2])"],
        [4, "array_element_removal", "  def call(a, r, o, v, ids = [1])"],
        [4, "collection_empty", "  def call(a, r, o, v, ids = [])"],
        [5, "array_element_removal", "    use([r], {k: a, j: r})"],
        [5, "array_element_removal", "    use([a], {k: a, j: r})"],
        [5, "collection_empty", "    use([], {k: a, j: r})"],
        [5, "hash_element_removal", "    use([a, r], {j: r})"],
        [5, "hash_element_removal", "    use([a, r], {k: a})"],
        [5, "collection_empty", "    use([a, r], {})"],
        [6, "array_element_removal", "    use [*r], k: {**o, j: a}"],
        [6, "array_element_removal", "    use [a], k: {**o, j: a}"],
        [6, "collection_empty", "    use [], k: {**o, j: a}"],
        [6, "hash_element_removal", "    use [a, *r], k: {j: a}"],
        [6, "hash_element_removal", "    use [a, *r], k: {**o}"],
        [6, "collection_empty", "    use [a, *r], k: {}"],
        # A pinned expression is a value, unlike the pattern around it
        [8, "array_element_removal", "    in ^([r]) then a"],
        [8, "array_element_removal", "    in ^([a]) then a"],
        [8, "collection_empty", "    in ^([]) then a"]
      ],
      mutations.map { |m| [m.start_line, m.mutator, m.after_lines.join("\n")] }
    )
  end

  def test_collection_mutators_exclude_empty_literals_keyword_arguments_implicit_hashes_patterns_and_bracketless_arrays
    source = <<~RUBY
      def call(a, b, v)
        nothing = [], {}, %w[], %i[]
        keywords(k: a, j: b)
        keywords k: a, j: b
        pair = a, b
        first, second = a, *b
        rest = *b
        case v
        in [1, 2] then a
        in [*, 3, *] then a
        in {k: 1, j: 2} then b
        in Point[x, y] then x
        in %w[a b] | [%i[c d], *] then a
        in {k: %W[e f]} then b
        end
        v => %i[g h]
        a if v in %w[i j]
        v => {k:, j:}
        [k, j]
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/a.rb", source)
    # Word arrays written in a pattern are value patterns and stay too. Only the bracketed array at the
    # end is mutated, whose elements are local variables defined by the pattern
    assert_equal [[19, "array_element_removal", "k, "], [19, "array_element_removal", ", j"], [19, "collection_empty", "[k, j]"]],
      mutations.map { |m| [m.start_line, m.mutator, m.original] }

    # Code that a pattern evaluates as a value is mutated: pinned expressions, guard conditions, lambda
    # bodies and interpolations, as well as the bodies of `in` clauses, the values matched with `=>` and
    # `in`, and the bodies of `if` and `unless` outside patterns
    values = <<~'RUBY'
      case v
      in ^([1]) if [2].include?(v) then [3]
      in %w[a] | (%i[b] | [%W[c], *]) unless {k: 4}.empty? then v
      in ->(y) { [5].include?(y) } | "#{[6].join}" then v
      in {k: %w[d] => z} then z
      end
      [7] => [x]
      {k: 8} in {k:}
      use [9] if c
      use({k: 10}) unless c
      [11] if c
    RUBY
    assert_equal(
      [
        [2, "[2]"], [2, "[1]"], [2, "[3]"], [3, "{k: 4}"], [4, "[5]"], [4, "[6]"],
        [7, "[7]"], [8, "{k: 8}"], [9, "[9]"], [10, "{k: 10}"], [11, "[11]"]
      ],
      Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/a.rb", values).map { |m| [m.start_line, m.original] }
    )

    # Word arrays in find patterns, in patterns with an `if` guard and at the ends of range patterns are
    # part of the pattern too
    patterns = <<~RUBY
      case v
      in [*, %w[a b], *] then 1
      in %i[c d] if [12, 13].any? then 2
      in %w[e]..%w[f] then 3
      in ..%w[g h] then 4
      end
      v in (%w[i j]..)
    RUBY
    assert_equal(
      [[3, "12, "], [3, ", 13"], [3, "[12, 13]"]],
      Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/a.rb", patterns).map { |m| [m.start_line, m.original] }
    )

    # The literals of patterns are found anew in each file a generator reads
    generator = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS)
    assert_equal ["[1]"], generator.generate("lib/a.rb", "X = [1]\n").map(&:original)
    assert_empty generator.generate("lib/b.rb", "v => %w[a b]\n")
    assert_equal ["%w[a b]"], generator.generate("lib/c.rb", "X = %w[a b]\n").select { |m| m.mutator == "collection_empty" }.map(&:original)

    # An implicit hash in an array is one element of it: it is emptied with the array, not by itself
    implicit = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/a.rb", "use [k: 1, j: 2]\n")
    assert_equal [["collection_empty", "[k: 1, j: 2]", "[]"]], implicit.map { |m| [m.mutator, m.original, m.replacement] }
  end

  def test_collection_mutators_keep_trailing_commas_comments_separators_and_other_lines
    source = <<~RUBY
      LIST = [
        1, # one, first
        2,
        3 # three
      ]
      TRAILING = [1, 2,]
      PAIRS = {
        a: 1,
        b: 2, # two
      }
      WORDS = %w[
        alpha\tbeta
        gamma
      ]
      TIGHT = [1,2]
      LINES = %i[
        one
        two
      ]
      SPACED = [1\t,
        2]
      DOC = [1, 2
      =begin
      note
      =end
      ]
      NESTED = {
        a: 1,
        b: {
          c: 2,
        }, # b
      }
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/a.rb", source)
    assert_equal(
      [
        ["array_element_removal", 2, 2, "1, ", "  # one, first"],
        ["array_element_removal", 3, 3, "2,", "  "],
        # The last element on a line of its own goes alone; the comma before it stays as a trailing comma
        ["array_element_removal", 4, 4, "3", "   # three"],
        # Emptying keeps the line breaks and comments between the elements, so later lines stay where they are
        ["collection_empty", 1, 5, "[\n  1, # one, first\n  2,\n  3 # three\n]", "LIST = [\n   # one, first\n  \n   # three\n]"],
        ["array_element_removal", 6, 6, "1, ", "TRAILING = [2,]"],
        ["array_element_removal", 6, 6, ", 2", "TRAILING = [1,]"],
        ["collection_empty", 6, 6, "[1, 2,]", "TRAILING = []"],
        ["hash_element_removal", 8, 8, "a: 1,", "  "],
        ["hash_element_removal", 9, 9, "b: 2,", "   # two"],
        ["collection_empty", 7, 10, "{\n  a: 1,\n  b: 2, # two\n}", "PAIRS = {\n  \n   # two\n}"],
        # Word arrays: the whitespace before the next element on the line goes with an element, or after the previous one
        ["array_element_removal", 12, 12, "alpha\t", "  beta"],
        ["array_element_removal", 12, 12, "\tbeta", "  alpha"],
        ["array_element_removal", 13, 13, "gamma", "  "],
        ["collection_empty", 11, 14, "%w[\n  alpha\tbeta\n  gamma\n]", "WORDS = %w[\n  \n  \n]"],
        ["array_element_removal", 15, 15, "1,", "TIGHT = [2]"],
        ["array_element_removal", 15, 15, ",2", "TIGHT = [1]"],
        ["collection_empty", 15, 15, "[1,2]", "TIGHT = []"],
        ["array_element_removal", 17, 17, "one", "  "],
        ["array_element_removal", 18, 18, "two", "  "],
        ["collection_empty", 16, 19, "%i[\n  one\n  two\n]", "LINES = %i[\n  \n  \n]"],
        ["array_element_removal", 20, 20, "1\t,", "SPACED = ["],
        ["array_element_removal", 21, 21, "2", "  ]"],
        # The blanks before a comma stay with the line break after it
        ["collection_empty", 20, 21, "[1\t,\n  2]", "SPACED = [\t\n  ]"],
        ["array_element_removal", 22, 22, "1, ", "DOC = [2"],
        ["array_element_removal", 22, 22, ", 2", "DOC = [1"],
        # An embedded document before the closing stays
        ["collection_empty", 22, 26, "[1, 2\n=begin\nnote\n=end\n]", "DOC = [\n=begin\nnote\n=end\n]"],
        ["hash_element_removal", 28, 28, "a: 1,", "  "],
        ["hash_element_removal", 29, 31, "b: {\n    c: 2,\n  },", "   # b"],
        # The line breaks within an element stay too, where they were
        ["collection_empty", 27, 32, "{\n  a: 1,\n  b: {\n    c: 2,\n  }, # b\n}", "NESTED = {\n  \n  \n\n # b\n}"],
        ["collection_empty", 29, 31, "{\n    c: 2,\n  }", "  b: {\n    \n  }, # b"]
      ],
      mutations.map { |m| [m.mutator, m.start_line, m.end_line, m.original, m.after_lines.join("\n")] }
    )
    # Nothing else changes, and each result still parses
    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert_equal source.byteslice(0, mutation.start_offset), mutated.byteslice(0, mutation.start_offset)
      assert_equal source.byteslice(mutation.end_offset..), mutated.byteslice((mutation.start_offset + mutation.replacement_bytes.bytesize)..)
      assert Prism.parse_success?(mutated), mutated
    end
  end

  def test_collection_mutators_skip_heredocs_local_definitions_and_implicit_block_parameters
    source = <<~RUBY
      def call(a, items)
        texts = [<<~A, a]
          body
        A
        nested = [<<~B, [a,
          body
        B
          a]]
        pairs = {k: <<~C, j: a}
          body
        C
        local = [(x = a), x]
        marks = [a,
          "<<b"
        ]
        items.map { [_1, a] }
        items.map { [_1, _2] }
        items.map { [it] }
        items.map { [it.id, it.name] }
        [items.map { _1 }, a]
        items.map { [_1 * _1, a] }
        items.map { [_1 + _2, _1] }
        items.map { [_1 * _1, _1] }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/a.rb", source)
    assert_equal(
      [
        # The heredoc stays, and the literal holding it is not emptied, since its body lies below the line
        [2, "array_element_removal", ", a"],
        # The inner array spans the heredoc body opened before it on its first line, so it is not emptied
        [5, "array_element_removal", "a,"],
        [8, "array_element_removal", "a"],
        [9, "hash_element_removal", ", j: a"],
        # A local variable defined in the literal stays for element removal when read by a later element,
        # while emptying the whole literal removes both the definition and its only read
        [12, "array_element_removal", ", x"],
        [12, "collection_empty", "[(x = a), x]"],
        # `<<b` may open a heredoc whose body would lie below its line, so the comma-less gap after it is
        # not removed with the last element. The literal holds no heredoc, so it is still emptied
        [13, "array_element_removal", "a,"],
        [13, "collection_empty", "[a,\n    \"<<b\"\n  ]"],
        # An element holding the only read of an implicit parameter in the enclosing block stays, since the block's parameters would change
        [16, "array_element_removal", ", a"],
        # Before Ruby 3.4, `it` is a method call rather than a block parameter
        *([[18, "collection_empty", "[it]"]] if RUBY_VERSION < "3.4"),
        [19, "array_element_removal", "it.id, "],
        [19, "array_element_removal", ", it.name"],
        *([[19, "collection_empty", "[it.id, it.name]"]] if RUBY_VERSION < "3.4"),
        # Inside the block's own scope, `_1` belongs to that block
        [20, "array_element_removal", "items.map { _1 }, "],
        [20, "array_element_removal", ", a"],
        [20, "collection_empty", "[items.map { _1 }, a]"],
        # Reading a parameter twice does not make the element share it
        [21, "array_element_removal", ", a"],
        # The first element holds the only read of `_2` in the enclosing block; `_1` is read by both
        [22, "array_element_removal", ", _1"],
        [23, "array_element_removal", "_1 * _1, "],
        [23, "array_element_removal", ", _1"]
      ],
      mutations.map { |m| [m.start_line, m.mutator, m.original] }
    )
  end

  def test_collection_mutators_share_identical_results_with_visibility_removal
    source = "class A\n  private %i[a b]\n  def a; end\n  def b; end\nend\n"
    removals = ["  private %i[b]", "  private %i[a]"]
    with_visibility = Rbymtnts::Generator.for_mutators(%w[array_element_removal collection_empty visibility_removal]).generate("lib/a.rb", source)
    # visibility_removal runs on the call before the array, so the identical removals are attributed to it once
    assert_equal(
      [["visibility_removal", removals[0]], ["visibility_removal", removals[1]], ["collection_empty", "  private %i[]"]],
      with_visibility.map { |m| [m.mutator, m.after_lines.join] }
    )
    without = Rbymtnts::Generator.for_mutators(%w[array_element_removal collection_empty]).generate("lib/a.rb", source)
    assert_equal(
      [["array_element_removal", removals[0]], ["array_element_removal", removals[1]], ["collection_empty", "  private %i[]"]],
      without.map { |m| [m.mutator, m.after_lines.join] }
    )
  end

  def test_collection_mutators_preserve_bom_crlf_comments_and_non_utf8_encodings
    crlf_source = "\xEF\xBB\xBF名前 = [\r\n  \"太郎\", # 一\r\n  \"花子\"\r\n]\r\n".b
    mutations = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "  \"太郎\", # 一\r\n".b, "  # 一\r\n".b),
        replace_once(crlf_source, "  \"花子\"\r\n".b, "  \r\n".b),
        replace_once(crlf_source, "[\r\n  \"太郎\", # 一\r\n  \"花子\"\r\n]".b, "[\r\n   # 一\r\n  \r\n]".b)
      ],
      mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["  \"太郎\", # 一"], mutations.fetch(0).before_lines
    assert_equal ["  # 一"], mutations.fetch(0).after_lines
    # The line breaks within an element keep their carriage returns
    nested_source = "x = [{\r\n  a: 1\r\n}, # a\r\n  2]\r\n"
    emptied = Rbymtnts::Generator.for_mutators(["collection_empty"]).generate("lib/crlf.rb", nested_source)
    assert_equal ["x = [\r\n\r\n # a\r\n  ]\r\n", "x = [{\r\n  \r\n}, # a\r\n  2]\r\n"], emptied.map { |m| m.apply(nested_source) }
    same_line_source = "x = [{\r\n  a: 1\r\n}, 2]\r\n"
    emptied = Rbymtnts::Generator.for_mutators(["collection_empty"]).generate("lib/crlf.rb", same_line_source)
    assert_equal ["x = [\r\n\r\n]\r\n", "x = [{\r\n  \r\n}, 2]\r\n"], emptied.map { |m| m.apply(same_line_source) }

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      表 = {名前: "山田", 年齢: 3} # 表
      語 = %w[山田 太郎]
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/euc.rb", euc_source) }
    euc = ->(text) { text.encode("EUC-JP").b }
    assert_equal(
      [
        replace_once(euc_source.b, euc.call("{名前: \"山田\", 年齢: 3}"), euc.call("{年齢: 3}")),
        replace_once(euc_source.b, euc.call("{名前: \"山田\", 年齢: 3}"), euc.call("{名前: \"山田\"}")),
        replace_once(euc_source.b, euc.call("{名前: \"山田\", 年齢: 3}"), euc.call("{}")),
        replace_once(euc_source.b, euc.call("%w[山田 太郎]"), euc.call("%w[太郎]")),
        replace_once(euc_source.b, euc.call("%w[山田 太郎]"), euc.call("%w[山田]")),
        replace_once(euc_source.b, euc.call("%w[山田 太郎]"), euc.call("%w[]"))
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["表 = {年齢: 3} # 表"], euc_mutations.fetch(0).after_lines
    assert_equal "山田 ", euc_mutations.fetch(3).original
  end

  def test_case_branch_is_default_and_mutates_only_case_when
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "case_branch"

    source = "def kind(x) = case x when 1 then :one when 2, 3 then :few end\n"
    solo = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", source).map { |m| [m.mutator, m.apply(source)] }
    assert_equal(
      [
        ["case_branch", "def kind(x) = case x  when 2, 3 then :few end\n"],
        ["case_branch", "def kind(x) = case x when 1 then :one  end\n"],
        ["case_branch", "def kind(x) = case x when 1 then :one when 3 then :few end\n"],
        ["case_branch", "def kind(x) = case x when 1 then :one when 2 then :few end\n"]
      ],
      solo
    )
    # No other default mutator gives the same results, so none of them is deduplicated away by default
    assert_equal solo, Rbymtnts::Generator.new.generate("lib/a.rb", source).select { |m| m.mutator == "case_branch" }.map { |m| [m.mutator, m.apply(source)] }

    mutator = Rbymtnts::Mutators::CaseBranch.new
    case_node = Prism.parse("case x\nwhen 1 then a\nwhen 2 then b\nend").value.statements.body.first
    assert_equal [["when 1 then a", ""], ["when 2 then b", ""]], mutator.mutate(case_node).map { |location, text| [location.slice, text] }
    # case/in is pattern matching, another node, which is left alone like if
    ["case x\nin 1 | 2 then a\nin Integer => n then n\nelse b\nend\n", "case x\nin 1 then a\nend\n", "if a then b else c end\n"].each do |code|
      assert_equal [], mutator.mutate(Prism.parse(code).value.statements.body.first), code
      assert_equal [], Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", code), code
    end
  end

  def test_case_branch_removes_each_clause_and_each_condition_and_keeps_else
    source = <<~RUBY
      ->(x) {
        case x
        when 1, 2 then :small
        when 3
          :three
        when *[4, 5]; :listed
        else
          :other
        end
      }
    RUBY
    subjectless = <<~RUBY
      ->(x) {
        case
        when x < 0 then :negative
        when x == 0, x == 10 then :round
        else :positive
        end
      }
    RUBY
    inputs = [1, 2, 3, 4, 5, 6]
    expected = [
      # Without a clause, its values reach the next clauses or else
      ["  when 1, 2 then :small\n", "  \n", %i[other other three listed listed other]],
      ["when 1, 2", "when 2", %i[other small three listed listed other]],
      ["when 1, 2", "when 1", %i[small other three listed listed other]],
      ["  when 3\n    :three\n", "  \n    \n", %i[small small other listed listed other]],
      ["  when *[4, 5]; :listed\n", "  \n", %i[small small three other other other]]
    ]
    subjectless_inputs = [-1, 0, 10, 5]
    subjectless_expected = [
      ["  when x < 0 then :negative\n", "  \n", %i[positive round round positive]],
      ["  when x == 0, x == 10 then :round\n", "  \n", %i[negative positive positive positive]],
      ["when x == 0, x == 10", "when x == 10", %i[negative positive round positive]],
      ["when x == 0, x == 10", "when x == 0", %i[negative round positive positive]]
    ]
    {source => [inputs, expected], subjectless => [subjectless_inputs, subjectless_expected]}.each do |code, (values, cases)|
      evaluate = ->(text) { values.map(&eval(text, binding, __FILE__, __LINE__)) } # standard:disable Security/Eval
      mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/kind.rb", code)
      assert_equal cases.map { |from, to, _| replace_once(code, from, to) }, mutations.map { |m| m.apply(code) }
      assert_equal cases.map(&:last), mutations.map { |m| evaluate.call(m.apply(code)) }
      # else stays, and removing a clause keeps the line count
      mutations.each do |mutation|
        assert_includes mutation.apply(code), "else"
        assert_equal code.count("\n"), mutation.apply(code).count("\n")
      end
    end

    # A clause without a body goes too, so its values reach else rather than giving nil
    empty = "case x\nwhen 0\nwhen 1 then :one\nelse :other\nend\n"
    assert_equal(
      ["case x\n\nwhen 1 then :one\nelse :other\nend\n", "case x\nwhen 0\n\nelse :other\nend\n"],
      Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", empty).map { |m| m.apply(empty) }
    )
  end

  def test_case_branch_turns_the_body_of_a_single_clause_into_nil_instead_of_reaching_else
    cases = [
      # [code, the body turned into nil, results for 1 and 2 before and after]
      ["case x\nwhen 1 then :one\nelse :other\nend", "case x\nwhen 1 then nil\nelse :other\nend", [:one, :other], [nil, :other]],
      ["case x\nwhen 1 then :one\nend", "case x\nwhen 1 then nil\nend", [:one, nil], [nil, nil]],
      ["case x; when 1; :one; else :other; end", "case x; when 1; nil; else :other; end", [:one, :other], [nil, :other]],
      ["case x when 1 then :one else :other end", "case x when 1 then nil else :other end", [:one, :other], [nil, :other]],
      ["case\nwhen x == 1\n  :one\nelse\n  :other\nend", "case\nwhen x == 1\n  nil\nelse\n  :other\nend", [:one, :other], [nil, :other]],
      # Line breaks and comments between the statements and in them stay
      ["case x\nwhen 1\n  log << :hit # hit\n  # checked\n  log << :seen; :one\nelse\n  :other\nend",
        "case x\nwhen 1\n  nil # hit\n  # checked\n  \nelse\n  :other\nend", [:one, :other], [nil, :other]],
      ["case x\nwhen 1 then\n  [\n    :one\n  ].first\nelse :other\nend", "case x\nwhen 1 then\n  nil\n\n\nelse :other\nend", [:one, :other], [nil, :other]],
      # A nested case is the body of the outer single clause
      ["case x\nwhen 1\n  case y\n  when 2 then :two\n  when 3 then :three\n  end\nelse :other\nend",
        "case x\nwhen 1\n  nil\n\n\n\nelse :other\nend", [:two, :other], [nil, :other]]
    ]
    evaluate = lambda do |text|
      [1, 2].map { |value| eval("->(x, y = 2, log = []) {\n#{text}\n}", binding, __FILE__, __LINE__).call(value) } # standard:disable Security/Eval
    end
    cases.each do |code, mutated, before, after|
      assert_equal before, evaluate.call(code), code
      body_mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", code).select { |m| m.replacement.start_with?("nil") }
      assert_equal [mutated], body_mutations.map { |m| m.apply(code) }, code
      assert_equal after, evaluate.call(mutated), code
      assert_equal code.count("\n"), mutated.count("\n"), code
    end

    nested = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", cases.last.first)
    assert_equal(
      [
        "case x\nwhen 1\n  nil\n\n\n\nelse :other\nend",
        "case x\nwhen 1\n  case y\n  \n  when 3 then :three\n  end\nelse :other\nend",
        "case x\nwhen 1\n  case y\n  when 2 then :two\n  \n  end\nelse :other\nend"
      ],
      nested.map { |m| m.apply(cases.last.first) }
    )

    # The conditions of the only clause are removed too; the clause itself never is
    multi = "case x\nwhen 1, 2 then :low\nelse :other\nend\n"
    assert_equal(
      ["case x\nwhen 2 then :low\nelse :other\nend\n", "case x\nwhen 1 then :low\nelse :other\nend\n", "case x\nwhen 1, 2 then nil\nelse :other\nend\n"],
      Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", multi).map { |m| m.apply(multi) }
    )
    # An empty body is already nil, and a nil body is unchanged
    ["case x\nwhen 1\nelse :other\nend\n", "case x\nwhen 1 then nil\nelse :other\nend\n", "case x\nwhen 1 then\nend\n"].each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", code), code
    end
  end

  def test_case_branch_keeps_line_breaks_comments_and_conditions_apart_from_the_body
    source = <<~RUBY
      ->(x) {
        case x
        when :a, # first
             :b # second
          :ab
        when :c,
             :d then :cd
        when :e then "e
      e"
        end
      }
    RUBY
    expected = [
      ["  when :a, # first\n       :b # second\n    :ab\n", "   # first\n        # second\n    \n", [nil, nil, :cd, :cd, "e\ne"]],
      # The first condition goes with its comma, keeping the comment and the line break after it
      ["  when :a, # first\n", "  when # first\n", [nil, :ab, :cd, :cd, "e\ne"]],
      # The last goes with the comma before it, even on a line of its own: a comma left at the end of a
      # line would make the next line a condition
      ["  when :a, # first\n       :b # second\n", "  when :a # first\n        # second\n", [:ab, nil, :cd, :cd, "e\ne"]],
      ["  when :c,\n       :d then :cd\n", "  \n       \n", [:ab, :ab, nil, nil, "e\ne"]],
      ["  when :c,\n", "  when \n", [:ab, :ab, nil, :cd, "e\ne"]],
      ["  when :c,\n       :d then :cd\n", "  when :c\n        then :cd\n", [:ab, :ab, :cd, nil, "e\ne"]],
      # Line breaks inside the code of a removed clause stay too
      ["  when :e then \"e\ne\"\n", "  \n\n", [:ab, :ab, :cd, :cd, nil]]
    ]
    mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/label.rb", source)
    assert_equal expected.map { |from, to, _| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }
    evaluate = ->(text) { %i[a b c d e].map(&eval(text, binding, __FILE__, __LINE__)) } # standard:disable Security/Eval
    assert_equal [:ab, :ab, :cd, :cd, "e\ne"], evaluate.call(source)
    assert_equal expected.map(&:last), mutations.map { |m| evaluate.call(m.apply(source)) }
    mutations.each { |m| assert_equal source.count("\n"), m.apply(source).count("\n") }
    assert_equal [[3, 5], [3, 3], [3, 4], [6, 7], [6, 6], [6, 7], [8, 9]], mutations.map { |m| [m.start_line, m.end_line] }

    # A line continuation in a removed clause keeps its line break without the backslash
    continued = "case x\nwhen 1 \\\n  then :one\nwhen 2 then :two\nend\n"
    assert_equal(
      ["case x\n \n  \nwhen 2 then :two\nend\n", "case x\nwhen 1 \\\n  then :one\n\nend\n"],
      Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", continued).map { |m| m.apply(continued) }
    )
  end

  def test_case_branch_skips_heredocs_local_definitions_implicit_block_parameters_and_embedded_documents
    source = <<~RUBY
      def call(x, items, log)
        case x
        when 1 then log.push(<<~TEXT)
          one
        TEXT
        when <<~KEY, 2
          two
        KEY
          :two
        when 3 then y = 3
        when (z = 4), 5 then :four
        when 6
      =begin
      note
      =end
          :six
        when 7,
          <<~SEVEN
            seven
          SEVEN
          :seven
        when 8 then :eight
        when <<~LIST,
          a, b; c
        LIST
          9
          :nine
        end
        log.push(<<~MSG, case x when 9
          message
        MSG
          :nine
        when 10 then :ten end)
        [y, z]
      end

      def implicit(items)
        items.map { case it when 1 then it when 2 then :two end }
        items.map { case _1 when 1 then _2 when 2 then :two end }
        items.map { case :k when 1 then it when 2 then :two end }
        items.map { case 1 when 1 then it end }
        items.map { case _1 when 1, _2 then :a end }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/call.rb", source)
    before_it_param = RUBY_VERSION < "3.4"
    assert_equal(
      [
        # The condition after a heredoc on its line goes, but not the heredoc's clause or condition
        [6, ", 2"],
        [11, ", 5"],
        [17, "7,"],
        [22, "when 8 then :eight"],
        # The last condition 9 would go with the comma before it, which is across the body of a heredoc, so it stays
        # A clause that starts on the line of a heredoc opened before it would take the heredoc's body
        [33, "when 10 then :ten"],
        # `it` is still read by the subject, and the second clause reads no implicit parameter
        [38, "when 1 then it"],
        [38, "when 2 then :two"],
        [39, "when 2 then :two"],
        # Before Ruby 3.4, `it` is a method call rather than the block's parameter
        *([[40, "when 1 then it"]] if before_it_param),
        [40, "when 2 then :two"],
        *([[41, "it"]] if before_it_param),
        [42, "1, "],
        [42, ":a"]
      ],
      mutations.map { |m| [m.start_line, m.original] }
    )
  end

  def test_case_branch_removes_each_of_many_conditions_and_every_statement_of_a_clause
    evaluate = lambda do |text|
      [1, 2, 3, 4].map { |value| eval("->(x, log = []) {\n#{text}\n}", binding, __FILE__, __LINE__).call(value) } # standard:disable Security/Eval
    end
    cases = {
      # Every condition of three, on one line or on lines of their own
      "case x\nwhen 1, 2, 3 then :a\nelse :b\nend\n" => [
        ["case x\nwhen 2, 3 then :a\nelse :b\nend\n", %i[b a a b]],
        ["case x\nwhen 1, 3 then :a\nelse :b\nend\n", %i[a b a b]],
        ["case x\nwhen 1, 2 then :a\nelse :b\nend\n", %i[a a b b]],
        ["case x\nwhen 1, 2, 3 then nil\nelse :b\nend\n", [nil, nil, nil, :b]]
      ],
      "case x\nwhen 1,\n     2,\n     3\n  :a\nelse :b\nend\n" => [
        ["case x\nwhen \n     2,\n     3\n  :a\nelse :b\nend\n", %i[b a a b]],
        ["case x\nwhen 1,\n     \n     3\n  :a\nelse :b\nend\n", %i[a b a b]],
        ["case x\nwhen 1,\n     2\n     \n  :a\nelse :b\nend\n", %i[a a b b]],
        ["case x\nwhen 1,\n     2,\n     3\n  nil\nelse :b\nend\n", [nil, nil, nil, :b]]
      ],
      # Every statement of a removed clause goes, not only the first
      "case x\nwhen 1 then :a\nwhen 2\n  log << 2\n  :b\nelse :c\nend\n" => [
        ["case x\n\nwhen 2\n  log << 2\n  :b\nelse :c\nend\n", %i[c b c c]],
        ["case x\nwhen 1 then :a\n\n  \n  \nelse :c\nend\n", %i[a c c c]]
      ]
    }
    cases.each do |code, expected|
      mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", code)
      assert_equal expected.map(&:first), mutations.map { |m| m.apply(code) }, code
      assert_equal expected.map(&:last), mutations.map { |m| evaluate.call(m.apply(code)) }, code
    end
  end

  def test_case_branch_skips_undetectable_last_clauses_later_heredocs_local_bodies_and_heredoc_bodies_between_conditions
    cases = {
      # Without else, or with an else giving nil, a last clause giving nil with literal conditions gives the
      # same nil when it or its condition is gone, so only the earlier clause goes
      "case x\nwhen 1 then :a\nwhen 2, 3 # ignored\nend\n" => ["case x\n\nwhen 2, 3 # ignored\nend\n"],
      "case x\nwhen 1 then :a\nwhen 2, 3 then nil\nelse\nend\n" => ["case x\n\nwhen 2, 3 then nil\nelse\nend\n"],
      "case x\nwhen 1, 2\nend\n" => [],
      "case x\nwhen 1, 2 then nil\nelse nil\nend\n" => [],
      # So do all such clauses at the end, not only the last
      "case x\nwhen 1 then :a\nwhen 2, 3 then nil\nwhen 4\nend\n" => ["case x\n\nwhen 2, 3 then nil\nwhen 4\nend\n"],
      "case x\nwhen 1, 2 then nil\nwhen 3 then nil\nend\n" => [],
      # A clause giving nil before one that does not stays
      "case x\nwhen 1\nwhen 2 then :b\nwhen 3\nend\n" => ["case x\n\nwhen 2 then :b\nwhen 3\nend\n", "case x\nwhen 1\n\nwhen 3\nend\n"],
      # Literals of every kind and ranges of them, however many clauses hold them
      "case x\nwhen 1 then :a\nwhen :b, \"c\", nil, 1.5, 2r, 3i, true, false, 1..2, ..\"z\" then nil\nwhen 3\nwhen 4\nend\n" => [
        "case x\n\nwhen :b, \"c\", nil, 1.5, 2r, 3i, true, false, 1..2, ..\"z\" then nil\nwhen 3\nwhen 4\nend\n"
      ],
      # Other conditions can raise or have side effects, whether they are left out or newly reached, so a
      # clause holding one stays, and so do the clauses before it
      "def f(x)\n  case\n  when x.is_a?(Integer) then :int\n  when x.nil? then nil\n  when x.empty? then nil\n  end\nend\n" => [
        "def f(x)\n  case\n  \n  when x.nil? then nil\n  when x.empty? then nil\n  end\nend\n",
        "def f(x)\n  case\n  when x.is_a?(Integer) then :int\n  \n  when x.empty? then nil\n  end\nend\n",
        "def f(x)\n  case\n  when x.is_a?(Integer) then :int\n  when x.nil? then nil\n  \n  end\nend\n"
      ],
      "case x\nwhen 1 then :a\nwhen f, 2\nwhen 3\nend\n" => [
        "case x\n\nwhen f, 2\nwhen 3\nend\n",
        "case x\nwhen 1 then :a\n\nwhen 3\nend\n",
        "case x\nwhen 1 then :a\nwhen 2\nwhen 3\nend\n",
        "case x\nwhen 1 then :a\nwhen f\nwhen 3\nend\n"
      ],
      "case x\nwhen 1 then :a\nwhen String\nend\n" => ["case x\n\nwhen String\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen /b/\nend\n" => ["case x\n\nwhen /b/\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen y..2\nend\n" => ["case x\n\nwhen y..2\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen 2...y\nend\n" => ["case x\n\nwhen 2...y\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen \"\#{y}\"\nend\n" => ["case x\n\nwhen \"\#{y}\"\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen 2, f then nil\nend\n" => [
        "case x\n\nwhen 2, f then nil\nend\n",
        "case x\nwhen 1 then :a\n\nend\n",
        "case x\nwhen 1 then :a\nwhen f then nil\nend\n",
        "case x\nwhen 1 then :a\nwhen 2 then nil\nend\n"
      ],
      "def f(x, m)\n  case x\n  when 1 then :a\n  when m\n  end\nend\n" => [
        "def f(x, m)\n  case x\n  \n  when m\n  end\nend\n",
        "def f(x, m)\n  case x\n  when 1 then :a\n  \n  end\nend\n"
      ],
      "case x\nwhen f, g\nend\n" => ["case x\nwhen g\nend\n", "case x\nwhen f\nend\n"],
      "case x\nwhen 1 then :a\nwhen *M\nend\n" => ["case x\n\nwhen *M\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen A::B\nend\n" => ["case x\n\nwhen A::B\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen `y`\nend\n" => ["case x\n\nwhen `y`\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      "case x\nwhen 1 then :a\nwhen :\"\#{y}\"\nend\n" => ["case x\n\nwhen :\"\#{y}\"\nend\n", "case x\nwhen 1 then :a\n\nend\n"],
      # Another else value, or a last body that is not nil, keeps the last clause and its conditions
      "case x\nwhen 1 then :a\nwhen 2, 3\nelse :other\nend\n" => [
        "case x\n\nwhen 2, 3\nelse :other\nend\n",
        "case x\nwhen 1 then :a\n\nelse :other\nend\n",
        "case x\nwhen 1 then :a\nwhen 3\nelse :other\nend\n",
        "case x\nwhen 1 then :a\nwhen 2\nelse :other\nend\n"
      ],
      "case x\nwhen 1\nwhen 2 then :b\nend\n" => ["case x\n\nwhen 2 then :b\nend\n", "case x\nwhen 1\n\nend\n"],
      # A later clause holding a heredoc stays; removing it would leave the heredoc's body behind as code
      "case x\nwhen 1 then :a\nwhen 2 then foo(<<~T)\n  body\nT\nend\n" => ["case x\n\nwhen 2 then foo(<<~T)\n  body\nT\nend\n"],
      # The only clause's body defining a local read after the case stays
      "def f(x)\n  case x\n  when 1 then y = 2\n  end\n  y\nend\n" => [],
      # The body of a heredoc opened on the line of the condition before the last one lies between them,
      # even when it holds only separators (`<<""` ends at an empty line)
      "foo(<<\"\", case x when 1,\n, ;\n\n  2 then :x\nwhen 3 then :y end)\n" => [
        "foo(<<\"\", case x when \n, ;\n\n  2 then :x\nwhen 3 then :y end)\n",
        "foo(<<\"\", case x when 1,\n, ;\n\n  2 then :x\n end)\n"
      ],
      # An embedded document between the conditions is neither a comment nor a separator, so the last stays
      "case x\nwhen 1,\n=begin\na, b\n=end\n  2 then :a\nelse :b\nend\n" => [
        "case x\nwhen \n=begin\na, b\n=end\n  2 then :a\nelse :b\nend\n",
        "case x\nwhen 1,\n=begin\na, b\n=end\n  2 then nil\nelse :b\nend\n"
      ]
    }
    cases.each do |code, expected|
      assert_equal expected, Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/a.rb", code).map { |m| m.apply(code) }, code
    end
  end

  def test_case_branch_preserves_bom_crlf_comments_and_non_utf8_encodings
    crlf_source = "\xEF\xBB\xBF区分 = case 値\r\nwhen 1, # 一\r\n  2\r\n  \"小\"\r\nelse\r\n  \"他\"\r\nend\r\n".b
    mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "when 1, # 一\r\n".b, "when # 一\r\n".b),
        replace_once(crlf_source, "when 1, # 一\r\n  2\r\n".b, "when 1 # 一\r\n  \r\n".b),
        replace_once(crlf_source, "  \"小\"\r\n".b, "  nil\r\n".b)
      ],
      mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["when 1 # 一", "  "], mutations.fetch(1).after_lines
    removed = "x = case 値\r\nwhen 1 # 一\r\n  \"小\"\r\nwhen 2 then \"中\"\r\nend\r\n"
    assert_equal(
      ["x = case 値\r\n # 一\r\n  \r\nwhen 2 then \"中\"\r\nend\r\n", "x = case 値\r\nwhen 1 # 一\r\n  \"小\"\r\n\r\nend\r\n"].map(&:b),
      Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/crlf.rb", removed).map { |m| m.apply(removed) }
    )
    # Without comments too, and inside the removed code, every kept line break keeps its carriage return
    plain = "case x\r\nwhen 1\r\n  :one\r\nwhen 2 then [\r\n  :two\r\n].first\r\nend\r\n"
    assert_equal(
      ["case x\r\n\r\n  \r\nwhen 2 then [\r\n  :two\r\n].first\r\nend\r\n", "case x\r\nwhen 1\r\n  :one\r\n\r\n\r\n\r\nend\r\n"].map(&:b),
      Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/crlf.rb", plain).map { |m| m.apply(plain) }
    )
    single = "case x\r\nwhen 1 then [\r\n  :one\r\n].first\r\nelse :b\r\nend\r\n"
    assert_equal(
      ["case x\r\nwhen 1 then nil\r\n\r\n\r\nelse :b\r\nend\r\n".b],
      Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/crlf.rb", single).map { |m| m.apply(single) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      区分 = case 値
             when "一", "二" # 少
               "少"
             when "三"
               "多"
             end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(["case_branch"]).generate("lib/euc.rb", euc_source) }
    euc = ->(text) { text.encode("EUC-JP").b }
    assert_equal(
      [
        replace_once(euc_source.b, euc.call("when \"一\", \"二\" # 少\n         \"少\"\n"), euc.call(" # 少\n         \n")),
        replace_once(euc_source.b, euc.call("\"一\", "), euc.call("")),
        replace_once(euc_source.b, euc.call(", \"二\""), euc.call("")),
        replace_once(euc_source.b, euc.call("when \"三\"\n         \"多\"\n"), euc.call("\n         \n"))
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal " # 少\n         ", euc_mutations.fetch(0).replacement
    assert_equal ["       when \"一\" # 少"], euc_mutations.fetch(2).after_lines
  end

  def test_rescue_body_is_default_and_mutates_only_rescue_bodies
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "rescue_body"

    source = <<~RUBY
      class Store
        def fetch(key)
          @data.fetch(key)
        rescue KeyError => e
          log(e)
          default
        rescue TypeError then raise
        end

        def parse(text) = Integer(text) rescue 0
      end
    RUBY
    solo = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/store.rb", source)
    assert_equal(
      [
        replace_once(source, "    log(e)\n    default\n", "    nil\n    \n"),
        replace_once(source, "then raise", "then nil"),
        replace_once(source, "rescue 0", "rescue nil")
      ],
      solo.map { |m| m.apply(source) }
    )
    assert_equal ["Store#fetch", "Store#fetch", "Store#parse"], solo.map(&:method_scope)
    # No other default mutator gives the same results (statement_removal removes `log(e)` alone, and
    # method_body the whole method), so none of them is deduplicated away by default
    assert_equal(
      solo.map { |m| m.apply(source) },
      Rbymtnts::Generator.new.generate("lib/store.rb", source).select { |m| m.mutator == "rescue_body" }.map { |m| m.apply(source) }
    )

    # The bodies are mutated from the node that starts their scope of local variables, once each
    mutator = Rbymtnts::Mutators::RescueBody.new
    program = Prism.parse("begin\n  a\nrescue\n  b\nend\n").value
    assert_equal [["b", "nil"]], mutator.mutate(program).map { |location, text| [location.slice, text] }
    assert_equal [], mutator.mutate(program.statements.body.first)
    # Code without rescue is left alone, ensure included
    ["begin\n  a\nensure\n  b\nend\n", "def f\n  a\nensure\n  b\nend\n", "if a then b else c end\n", "case a\nwhen 1 then b\nend\n"].each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/a.rb", code), code
    end
  end

  def test_rescue_body_turns_each_clause_into_nil_and_keeps_the_caught_exceptions_else_and_ensure
    source = <<~RUBY
      ->(input, log) {
        begin
          log << :try
          raise KeyError if input == :key
          raise IOError if input == :io
          raise ArgumentError if input == :arg
          :ok
        rescue KeyError, IndexError => e
          log << e.class
          :missing
        rescue IOError
          raise
        rescue ArgumentError
          retry if log.count(:try) < 2
          :gave_up
        else
          log << :else
          :done
        ensure
          log << :ensure
        end
      }
    RUBY
    # The value or the exception, and what was done on the way, for a run without an exception and one
    # with each exception
    run = lambda do |code|
      callable = eval(code, binding, __FILE__, __LINE__) # standard:disable Security/Eval
      %i[none key io arg].map do |input|
        log = []
        result = begin
          callable.call(input, log)
        rescue => e
          [:raised, e.class]
        end
        [result, log]
      end
    end
    assert_equal(
      [
        [:done, %i[try else ensure]],
        [:missing, [:try, KeyError, :ensure]],
        [[:raised, IOError], %i[try ensure]],
        [:gave_up, %i[try try ensure]]
      ],
      run.call(source)
    )

    mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/fetch.rb", source)
    expected = [
      # The exception is still caught, so it gives nil instead of the fallback, and ensure still runs
      ["    log << e.class\n    :missing\n", "    nil\n    \n", [nil, %i[try ensure]], 1],
      # It is no longer raised again
      ["    raise\n  rescue ArgumentError", "    nil\n  rescue ArgumentError", [nil, %i[try ensure]], 2],
      # Nor retried
      ["    retry if log.count(:try) < 2\n    :gave_up\n", "    nil\n    \n", [nil, %i[try ensure]], 3]
    ]
    assert_equal expected.map { |from, to, _, _| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }
    original = run.call(source)
    expected.zip(mutations).each do |(_, _, changed, index), mutation|
      results = run.call(mutation.apply(source))
      # Only the run with the exception that clause catches changes; the run without an exception still
      # goes through else
      assert_equal original.each_with_index.map { |result, i| (i == index) ? changed : result }, results, mutation.original
      assert_equal source.count("\n"), mutation.apply(source).count("\n")
    end
  end

  def test_rescue_body_mutates_bodies_of_methods_blocks_lambdas_classes_modules_and_rescue_modifiers
    # Everything after `rescue` up to `end` is its body, so the rescue clauses of a class or module body come last
    source = <<~RUBY
      module Feed
        class << self
          setup
        rescue NameError; retry
        end

        class Reader
          def each(items)
            items.each do |item|
              yield parse(item)
            rescue ParseError
              next :skip
            end
            handler = -> do
              run
            rescue StandardError => e
              return e
            end
            begin
              handler.call
            rescue Timeout::Error
              begin
                reconnect
              rescue IOError
                close
              end
            end
          end

          def size = count rescue -1

          def first
            value = items.first rescue default_item
            value.name rescue value.to_s rescue ""
          end

          read_config
        rescue Errno::ENOENT => e
          raise ConfigError, e.message
        end

        load_plugins
      rescue LoadError then warn("no plugins")
      end
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/feed.rb", source)
    assert_equal(
      [
        [43, nil, "warn(\"no plugins\")"],
        [4, nil, "retry"],
        [39, nil, "raise ConfigError, e.message"],
        # The bodies in a method come before those in its blocks and lambdas, and an outer body holding
        # another rescue clause before that clause's body
        [22, "Feed::Reader#each", "begin\n          reconnect\n        rescue IOError\n          close\n        end"],
        [25, "Feed::Reader#each", "close"],
        [12, "Feed::Reader#each", "next :skip"],
        [17, "Feed::Reader#each", "return e"],
        [30, "Feed::Reader#size", "-1"],
        [33, "Feed::Reader#first", "default_item"],
        [34, "Feed::Reader#first", "value.to_s"],
        [34, "Feed::Reader#first", "\"\""]
      ],
      mutations.map { |m| [m.start_line, m.method_scope, m.original] }
    )
    # Every body becomes nil on its own, keeping its line breaks; the clauses and modifiers stay
    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert_equal "nil", mutation.replacement.delete("\n ")
      assert_equal source.count("\n"), mutated.count("\n")
      assert_equal source.scan(/\brescue\b/).size - mutation.original.scan(/\brescue\b/).size, mutated.scan(/\brescue\b/).size
    end
    assert_includes mutations.fetch(3).apply(source), "      rescue Timeout::Error\n        nil\n\n\n\n\n      end\n"
  end

  def test_rescue_body_keeps_line_breaks_and_comments_and_puts_those_of_a_modifier_before_nil
    source = <<~RUBY
      def sync(log)
        push
      rescue IOError => e # offline
        log << e # keep it
        # then give up
        log << :given_up; \\
          :offline
      end
    RUBY
    assert_equal(
      [replace_once(source, "  log << e # keep it\n  # then give up\n  log << :given_up; \\\n    :offline\n", "  nil # keep it\n  # then give up\n   \n    \n")],
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/sync.rb", source).map { |m| m.apply(source) }
    )

    # A comment stays whole, with the separators and a backslash at its end
    commented = "begin\n  a\nrescue\n  log # a, b; c \\\n  b\nend\n"
    assert_equal(
      ["begin\n  a\nrescue\n  nil # a, b; c \\\n  \nend\n"],
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/commented.rb", commented).map { |m| m.apply(commented) }
    )

    # A line break left after nil would end the fallback there, and what follows on its last line would
    # start a statement: here a rescue clause of the method, which rescues with log.push(:second) as the
    # exception class list
    modifier = <<~RUBY
      def fallback(log)
        (raise "a") rescue log.push(
          :first
        ) rescue log.push(:second)
        raise "b"
      end
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/fallback.rb", modifier)
    assert_equal(
      [
        replace_once(modifier, "rescue log.push(\n    :first\n  ) rescue", "rescue \n\nnil rescue"),
        replace_once(modifier, "rescue log.push(:second)", "rescue nil")
      ],
      mutations.map { |m| m.apply(modifier) }
    )
    run = lambda do |code|
      log = []
      error = assert_raises(StandardError) { Class.new { class_eval(code, __FILE__, __LINE__) }.new.fallback(log) } # standard:disable Security/Eval
      [log, error.message]
    end
    assert_equal [[:first], "b"], run.call(modifier)
    assert_equal [[], "b"], run.call(mutations.fetch(0).apply(modifier))
    assert_equal [[:first], "b"], run.call(mutations.fetch(1).apply(modifier))
    mutated_def = Prism.parse(mutations.fetch(0).apply(modifier)).value.statements.body.first
    assert_instance_of Prism::StatementsNode, mutated_def.body
  end

  def test_rescue_body_skips_empty_and_nil_bodies_heredocs_and_embedded_documents
    cases = {
      # An empty body or one of only nil already gives nil
      "begin\n  a\nrescue\nend\n" => [],
      "begin\n  a\nrescue => e\n  # ignored\nend\n" => [],
      "begin\n  a\nrescue IOError then nil\nend\n" => [],
      "begin\n  a\nrescue\n  nil; nil\nend\n" => [],
      "a rescue nil\n" => [],
      "def f = a rescue nil\n" => [],
      # A top-level return nil (outside def/->) or a body with a preceding statement still changes
      "begin\n  a\nrescue\n  return nil\nend\n" => ["begin\n  a\nrescue\n  nil\nend\n"],
      "begin\n  a\nrescue\n  log\n  nil\nend\n" => ["begin\n  a\nrescue\n  nil\n  \nend\n"],
      # A body or a fallback holding a heredoc stays; removing it would leave the heredoc's body behind as code
      "begin\n  a\nrescue\n  warn(<<~MSG)\n    failed\n  MSG\nend\n" => [],
      "begin\n  a\nrescue\n  warn <<~MSG, :x\n    failed\n  MSG\n  b\nend\n" => [],
      "a rescue warn(<<~MSG)\n  failed\nMSG\n" => [],
      # So does a fallback spanning the body of a heredoc opened before it on its line, but not one on that line
      "x = foo(<<~MSG) rescue bar(\n  failed\nMSG\n  1\n)\n" => [],
      "x = foo(<<~MSG) rescue bar\n  failed\nMSG\n" => ["x = foo(<<~MSG) rescue nil\n  failed\nMSG\n"],
      # An embedded document between the statements is neither a comment nor a separator
      "begin\n  a\nrescue\n  b\n=begin\nnote\n=end\n  c\nend\n" => [],
      "begin\n  a\nrescue\n  b\n=begin\nnote\n=end\nend\n" => ["begin\n  a\nrescue\n  nil\n=begin\nnote\n=end\nend\n"]
    }
    cases.each do |code, expected|
      assert_equal expected, Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/a.rb", code).map { |m| m.apply(code) }, code
    end
  end

  def test_rescue_body_skips_equivalent_parentheses_return_and_next_bodies
    skipped = [
      # Empty parentheses and nil/() compounds in rescue clauses and modifiers
      "begin\n  a\nrescue\n  ()\nend\n",
      "begin\n  a\nrescue\n  (())\nend\n",
      "begin\n  a\nrescue\n  (nil)\nend\n",
      "begin\n  a\nrescue\n  (nil; ())\nend\n",
      "begin\n  a\nrescue\n  nil\n  ()\n  (nil)\nend\n",
      "a rescue ()\n",
      "a rescue (())\n",
      "a rescue (nil)\n",
      "a rescue (nil; ())\n",
      "def f = a rescue ()\n",
      # Return-directly-connected BeginNode in DefNode and LambdaNode with return / return nil / return ()
      "def f\n  a\nrescue\n  return\nend\n",
      "def f\n  a\nrescue\n  return nil\nend\n",
      "def f\n  a\nrescue\n  return ()\nend\n",
      "def f\n  a\nrescue\n  return()\nend\n",
      "def f\n  a\nrescue\n  return (nil; ())\nend\n",
      "def f\n  a\nrescue\n  nil\n  ()\n  return nil\nend\n",
      "def f\n  a\nrescue A\n  return\nrescue B\n  return nil\nend\n",
      "def f\n  a\nrescue\n  return nil\nensure\n  cleanup\nend\n",
      "def f\n  a\nrescue\n  return nil\nelse\n  :ok\nensure\n  cleanup\nend\n",
      "def f\n  x\n  begin\n    a\n  rescue\n    return nil\n  end\nend\n",
      "def f\n  x\n  (begin\n    a\n  rescue\n    return\n  end)\nend\n",
      "def f = (begin; a; rescue; return nil; end)\n",
      "-> do\n  a\nrescue\n  return\nend\n",
      "-> {\n  x\n  (begin\n    a\n  rescue\n    return nil\n  end)\n}\n",
      "-> do\n  a\nrescue\n  return nil\nensure\n  cleanup\nend\n",
      # Return-directly-connected BeginNode in BlockNode and LambdaNode with next / next nil / next ()
      "items.each do |item|\n  parse(item)\nrescue ParseError\n  next\nend\n",
      "items.each do\n  a\nrescue\n  next nil\nend\n",
      "items.each do\n  a\nrescue\n  next ()\nend\n",
      "items.each do\n  a\nrescue\n  next()\nend\n",
      "items.each do\n  a\nrescue\n  nil\n  ()\n  next (nil)\nend\n",
      "items.each do\n  a\nrescue A\n  next\nrescue B\n  next nil\nend\n",
      "items.each do\n  a\nrescue\n  next nil\nensure\n  cleanup\nend\n",
      "items.each {\n  x\n  (begin\n    a\n  rescue\n    next nil\n  end)\n}\n",
      "-> do\n  a\nrescue\n  next\nend\n",
      "-> {\n  x\n  (begin\n    a\n  rescue\n    next nil\n  end)\n}\n",
      "-> do\n  a\nrescue\n  next nil\nensure\n  cleanup\nend\n"
    ]
    skipped.each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/a.rb", code), code
    end

    mutated = {
      # Parenthesized or multi-statement bodies with non-nil expressions
      "begin\n  a\nrescue\n  (b)\nend\n" => ["begin\n  a\nrescue\n  nil\nend\n"],
      "begin\n  a\nrescue\n  (b; nil)\nend\n" => ["begin\n  a\nrescue\n  nil\nend\n"],
      "begin\n  a\nrescue\n  (nil; b)\nend\n" => ["begin\n  a\nrescue\n  nil\nend\n"],
      "begin\n  a\nrescue\n  b\n  ()\nend\n" => ["begin\n  a\nrescue\n  nil\n  \nend\n"],
      "a rescue (b; nil)\n" => ["a rescue nil\n"],
      "a rescue (nil; b)\n" => ["a rescue nil\n"],
      # Non-local return in BlockNode and loop-scoped next in DefNode
      "items.each do\n  a\nrescue\n  return\nend\n" => ["items.each do\n  a\nrescue\n  nil\nend\n"],
      "items.each do\n  a\nrescue\n  return nil\nend\n" => ["items.each do\n  a\nrescue\n  nil\nend\n"],
      "def f\n  while cond\n    begin\n      a\n    rescue\n      next nil\n    end\n  end\nend\n" => ["def f\n  while cond\n    begin\n      a\n    rescue\n      nil\n    end\n  end\nend\n"],
      # Preceding side effects, non-nil or multi/splat exit arguments, or non-trailing return
      "def f\n  a\nrescue => e\n  log(e)\n  return nil\nend\n" => ["def f\n  a\nrescue => e\n  nil\n  \nend\n"],
      "def f\n  a\nrescue\n  nil\n  log\n  return nil\nend\n" => ["def f\n  a\nrescue\n  nil\n  \n  \nend\n"],
      "def f\n  a\nrescue => e\n  return e\nend\n" => ["def f\n  a\nrescue => e\n  nil\nend\n"],
      "def f\n  a\nrescue\n  return nil, nil\nend\n" => ["def f\n  a\nrescue\n  nil\nend\n"],
      "def f\n  a\nrescue\n  return *nil\nend\n" => ["def f\n  a\nrescue\n  nil\nend\n"],
      "def f\n  a\nrescue\n  return\n  nil\nend\n" => ["def f\n  a\nrescue\n  nil\n  \nend\n"],
      "items.each do\n  a\nrescue => e\n  log(e)\n  next nil\nend\n" => ["items.each do\n  a\nrescue => e\n  nil\n  \nend\n"],
      "items.each do\n  a\nrescue\n  next 0\nend\n" => ["items.each do\n  a\nrescue\n  nil\nend\n"],
      "items.each do\n  a\nrescue\n  next nil, nil\nend\n" => ["items.each do\n  a\nrescue\n  nil\nend\n"],
      "items.each do\n  a\nrescue\n  next *nil\nend\n" => ["items.each do\n  a\nrescue\n  nil\nend\n"],
      # Explicit begin followed by another statement, inside loops/conditionals/ensure/nested begin/defaults, or rescue modifier
      "def f\n  begin\n    a\n  rescue\n    return nil\n  end\n  after\nend\n" => ["def f\n  begin\n    a\n  rescue\n    nil\n  end\n  after\nend\n"],
      "def f\n  (begin\n    a\n  rescue\n    return nil\n  end; after)\nend\n" => ["def f\n  (begin\n    a\n  rescue\n    nil\n  end; after)\nend\n"],
      "def f\n  begin\n    a\n  rescue\n    return nil\n  end while cond\nend\n" => ["def f\n  begin\n    a\n  rescue\n    nil\n  end while cond\nend\n"],
      "def f\n  if cond\n    begin\n      a\n    rescue\n      return nil\n    end\n  end\nend\n" => ["def f\n  if cond\n    begin\n      a\n    rescue\n      nil\n    end\n  end\nend\n"],
      "def f\n  a\nrescue\n  nil\nensure\n  begin\n    cleanup\n  rescue\n    return nil\n  end\nend\n" => ["def f\n  a\nrescue\n  nil\nensure\n  begin\n    cleanup\n  rescue\n    nil\n  end\nend\n"],
      "def f\n  begin\n    a\n  rescue Inner\n    return nil\n  end\nrescue Outer\n  nil\nelse\n  :ok\nend\n" => ["def f\n  begin\n    a\n  rescue Inner\n    nil\n  end\nrescue Outer\n  nil\nelse\n  :ok\nend\n"],
      "def f(x = (begin; a; rescue; return nil; end))\n  x\nend\n" => ["def f(x = (begin; a; rescue; nil; end))\n  x\nend\n"],
      "def f\n  a rescue return\nend\n" => ["def f\n  a rescue nil\nend\n"],
      "def f\n  a rescue return nil\nend\n" => ["def f\n  a rescue nil\nend\n"],
      "items.each do\n  begin\n    a\n  rescue\n    next nil\n  end\n  after\nend\n" => ["items.each do\n  begin\n    a\n  rescue\n    nil\n  end\n  after\nend\n"],
      "items.each do\n  while cond\n    begin\n      a\n    rescue\n      next nil\n    end\n  end\nend\n" => ["items.each do\n  while cond\n    begin\n      a\n    rescue\n      nil\n    end\n  end\nend\n"],
      "items.each do\n  until cond\n    begin\n      a\n    rescue\n      next nil\n    end\n  end\nend\n" => ["items.each do\n  until cond\n    begin\n      a\n    rescue\n      nil\n    end\n  end\nend\n"],
      "items.each do\n  for x in xs\n    begin\n      a\n    rescue\n      next nil\n    end\n  end\nend\n" => ["items.each do\n  for x in xs\n    begin\n      a\n    rescue\n      nil\n    end\n  end\nend\n"],
      "items.each do\n  begin\n    a\n  rescue\n    next nil\n  end while cond\nend\n" => ["items.each do\n  begin\n    a\n  rescue\n    nil\n  end while cond\nend\n"],
      "items.each { a rescue next nil }\n" => ["items.each { a rescue nil }\n"]
    }
    mutated.each do |code, expected|
      assert_equal expected, Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/a.rb", code).map { |m| m.apply(code) }, code
    end
  end

  def test_rescue_body_skips_bodies_that_first_define_a_local_read_after_them_or_hold_the_only_implicit_parameter_reads
    source = <<~RUBY
      def load(path, retries = 0)
        data = nil
        begin
          data = read(path)
        rescue IOError
          data = {}
        rescue KeyError => e
          e = wrap(e)
          retries += 1
        rescue TypeError
          message = "bad"
        rescue ArgumentError
          message = "worse"
          [1].each { |x| fresh = x }
        rescue IndexError => e
          text = e.message
          log(text)
        rescue RangeError
          reason = "far"
          log(reason)
        end
        result = compute rescue fallback = 1
        other = compute rescue result
        [1].each { warn reason }
        [data, message, fallback, other]
      end

      def total(items)
        sum = 0
        items.each do |item|
          sum += item.price
        rescue NoMethodError
          sum += 0
        rescue TypeError
          kept = 1
        rescue KeyError
          missing = item
          next
        end
        missing
      end

      def poll
        state = begin
          fetch
        rescue Timeout::Error
          state = :timeout
        end
        begin
          fetch
        rescue IOError
          pending = true
          log(pending)
        end while pending
        state
      end

      def implicit(items)
        items.map { Integer(_1) rescue _1 }
        items.map { foo rescue _1 }
        items.map { foo rescue it }
        items.map { Integer(it) rescue it.to_s }
        items.map { _1 + (foo rescue _2) }
      end
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/load.rb", source)
    before_it_param = RUBY_VERSION < "3.4"
    assert_equal(
      [
        # Assigned before: by the statements of begin, the exception variable, a parameter, an earlier clause
        [6, "data = {}"],
        [8, "e = wrap(e)\n    retries += 1"],
        # The clause with the first `message = ` goes, since the next clause assigns it again before the reads
        # of it after the begin. The clause first assigning `reason`, read in it and in a block after it, and
        # the fallback first assigning `fallback` stay: those reads would become method calls
        [11, "message = \"bad\""],
        [13, "message = \"worse\"\n    [1].each { |x| fresh = x }"],
        # A local first assigned and read only in the body goes with it
        [16, "text = e.message\n    log(text)"],
        [23, "result"],
        # A local of the method assigned in a block was defined before it. One of the block itself is first
        # assigned there, and the read of `missing` after the block is another local's, a method call
        [33, "sum += 0"],
        [35, "kept = 1"],
        [37, "missing = item\n    next"],
        # Assigned before by the assignment of the begin's value; the local first assigned in a body of a
        # begin with a `while` modifier is read by its condition after the body
        [47, "state = :timeout"],
        [59, "_1"],
        # `it` and `_1` stay when the fallback holds their only read in the block, which would lose its parameter;
        # before Ruby 3.4, `it` is a method call rather than the block's parameter
        *([[61, "it"]] if before_it_param),
        [62, "it.to_s"]
      ],
      mutations.map { |m| [m.start_line, m.original] }
    )
  end

  def test_rescue_body_counts_reads_in_receivers_superclasses_and_singleton_targets_but_not_in_nested_bodies
    source = <<~RUBY
      class Report
        begin
          require "csv"
        rescue LoadError
          format = :text
        rescue NameError
          engine = Object.new
        rescue TypeError
          base = Object
        rescue ArgumentError
          owner = Object.new
        rescue IndexError
          outer = Module.new
        rescue RangeError
          space = Module.new
        end

        def render(format) = format
        def engine.name = :engine
        class Sub < base
          format = 1
          format
        end
        module Mixin
          format = 2
          format
        end
        class << owner
          format = 3
          format
        end
        class outer::Item; end
        module space::Helpers; end
      end
    RUBY
    # The reads of `format` in the method, class and module bodies are their own locals, but the receiver,
    # superclass, singleton class target and the namespaces of class and module names are read in the class body
    assert_equal(
      ["format = :text"],
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/report.rb", source).map(&:original)
    )
  end

  def test_rescue_body_mutates_rescue_in_parameter_defaults
    source = <<~RUBY
      def load(value = (fetch rescue :default))
        value
      end
    RUBY
    assert_equal(
      [[":default", "nil"]],
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/load.rb", source).map { |m| [m.original, m.replacement] }
    )
  end

  def test_rescue_body_counts_every_kind_of_parameter_and_assignment_as_defining_a_local
    # Each body assigns one parameter read after it, which stays a local without the body, so each is mutated
    params = <<~RUBY
      def call(req, opt = 1, *rest, key:, okey: 2, **opts, &blk)
        work
      rescue A then req = 1
      rescue B then opt = 1
      rescue C then rest = 1
      rescue D then key = 1
      rescue E then okey = 1
      rescue F then opts = 1
      rescue G then blk = 1
      ensure
        log(req, opt, rest, key, okey, opts, blk)
      end

      def each(items)
        items.each do |item, (pair_a, pair_b); local|
          work
        rescue A then item = 1
        rescue B then pair_b = 1
        rescue C then local = 1
        ensure
          log(item, pair_b, local)
        end
      end
    RUBY
    assert_equal(
      %w[req opt rest key okey opts blk item pair_b local].map { |name| "#{name} = 1" },
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/call.rb", params).map(&:original)
    )

    # An operator, `||=` or `&&=` assignment defines the local too when it is the first, and later reads of it
    # read the local
    assignments = <<~RUBY
      def count(items)
        total = 0
        begin
          work
        rescue A then total += 1
        rescue B then misses += 1
        rescue C then cache ||= {}
        rescue D then flag &&= false
        rescue E then note = :e
        rescue F then label = :f
        end
        log(note)
        note = :later
        label = :later
        [misses, cache, flag, note, label]
      end
    RUBY
    # A later assignment keeps the local defined only for the reads after it: `note` is read before its
    # assignment after the begin, and `label` is not
    assert_equal(
      ["total += 1", "label = :f"],
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/count.rb", assignments).map(&:original)
    )

    # Assignments in a block or lambda, which would assign a local of its own without the body, and in
    # nested method, class, module and singleton class bodies do not define the local for the reads after
    # them. Of two later assignments, the first one counts
    later = <<~RUBY
      def call(items)
        begin
          work
        rescue A then msg = :a
        rescue B then other = :b
        rescue C then handler = :c
        end
        items.each { msg = :seen }
        callback = -> { handler = :seen }
        def helper = (other = 1)
        [msg, other, handler, callback]
      end

      def log_twice
        begin
          work
        rescue D then text = :d
        end
        text = :first
        log(text)
        text = :second
      end

      class Report
        begin
          require "csv"
        rescue LoadError
          format = :text
        end
        def render = (format = 1)
        class Sub; format = 2; end
        module Mixin; format = 3; end
        class << self; format = 4; end
        format
      end
    RUBY
    assert_equal(
      ["text = :d"],
      Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/later.rb", later).map(&:original)
    )
  end

  def test_rescue_body_preserves_bom_crlf_comments_and_non_utf8_encodings
    crlf_source = "\xEF\xBB\xBFdef 読む\r\n  開く\r\nrescue IOError # 失敗\r\n  記録 # 一\r\n  \"既定\"\r\nend\r\n値 = 読む rescue [\r\n  \"空\"\r\n]\r\n".b
    mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        # The program's own modifier comes before the method's clause
        replace_once(crlf_source, "rescue [\r\n  \"空\"\r\n]".b, "rescue \r\n\r\nnil".b),
        replace_once(crlf_source, "  記録 # 一\r\n  \"既定\"\r\n".b, "  nil # 一\r\n  \r\n".b)
      ],
      mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["値 = 読む rescue ", "", "nil"], mutations.fetch(0).after_lines
    assert_equal ["  nil # 一", "  "], mutations.fetch(1).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      def 読む
        開く
      rescue IOError # 失敗
        "既定" # 値
      end
      値 = 読む rescue "空"
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/euc.rb", euc_source) }
    euc = ->(text) { text.encode("EUC-JP").b }
    assert_equal(
      [
        replace_once(euc_source.b, euc.call("rescue \"空\""), euc.call("rescue nil")),
        replace_once(euc_source.b, euc.call("  \"既定\" # 値"), euc.call("  nil # 値"))
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal ["\"空\"", "\"既定\""], euc_mutations.map(&:original)
    assert_equal ["  nil # 値"], euc_mutations.fetch(1).after_lines
  end

  def test_symbol_literal_is_optional_and_replaces_each_value_symbol_keeping_its_delimiters
    refute_includes Rbymtnts::Generator.default_mutators.map(&:name), "symbol_literal"
    assert_equal %w[symbol_literal], Rbymtnts::Mutators.build(%w[symbol_literal]).map(&:name)

    source = <<~'RUBY'
      class Order
        STATES = %i[draft paid].freeze
        LABELS = %I[open closed#{1}]

        def initialize(kind = :retail, mode: :fast)
          @state = :draft
          @notes = {kind => :"to do", :legacy => %s(old), level: :high}
        end

        def paid? = @state == :paid
        def pending? = (:draft != @state)
        def status = (return :unknown if @state.nil?; @state)
        def advance(event) = (case event; when :pay then :paid; end)
        def matches?(value) = (case value; in {state: :paid} | [:paid, *] then true; else false; end)
        def tag(key) = notify(@notes[:legacy], key, priority: :low)
        def label = :"#{@state}" == :draft.to_s ? "draft: #{:x}" : throw(:halt)
        def operators = [:+, :<=>, :[]=, :ok?, :name=, :@state, :@@count, :$stdout, :Const]
      end
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["symbol_literal"]).generate("lib/order.rb", source)
    # Symbols in %i/%I lose no colon and gain none; quoted and %s symbols keep their delimiters
    assert_equal(
      [
        [2, "draft", "__rbymtnts__"], [2, "paid", "__rbymtnts__"], [3, "open", "__rbymtnts__"],
        [5, ":retail", ":__rbymtnts__"], [5, ":fast", ":__rbymtnts__"],
        [6, ":draft", ":__rbymtnts__"],
        [7, ":\"to do\"", ":\"__rbymtnts__\""], [7, "%s(old)", "%s(__rbymtnts__)"], [7, ":high", ":__rbymtnts__"],
        [10, ":paid", ":__rbymtnts__"], [11, ":draft", ":__rbymtnts__"], [12, ":unknown", ":__rbymtnts__"],
        [13, ":pay", ":__rbymtnts__"], [13, ":paid", ":__rbymtnts__"],
        [14, ":paid", ":__rbymtnts__"], [14, ":paid", ":__rbymtnts__"],
        [15, ":legacy", ":__rbymtnts__"], [15, ":low", ":__rbymtnts__"],
        [16, ":draft", ":__rbymtnts__"], [16, ":x", ":__rbymtnts__"], [16, ":halt", ":__rbymtnts__"],
        [17, ":+", ":__rbymtnts__"], [17, ":<=>", ":__rbymtnts__"], [17, ":[]=", ":__rbymtnts__"],
        [17, ":ok?", ":__rbymtnts__"], [17, ":name=", ":__rbymtnts__"], [17, ":@state", ":__rbymtnts__"],
        [17, ":@@count", ":__rbymtnts__"], [17, ":$stdout", ":__rbymtnts__"], [17, ":Const", ":__rbymtnts__"]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    assert_equal [nil, nil, nil, "Order#initialize", "Order#initialize"], mutations.first(5).map(&:method_scope)
    assert_equal ["  STATES = %i[__rbymtnts__ paid].freeze"], mutations.fetch(0).after_lines
    assert_equal ["  LABELS = %I[__rbymtnts__ closed\#{1}]"], mutations.fetch(2).after_lines
    assert_equal ["    @notes = {kind => :\"__rbymtnts__\", :legacy => %s(old), level: :high}"], mutations.fetch(6).after_lines

    # Each result still parses, and the replaced symbol has the value :__rbymtnts__ in place of the original
    mutations.each do |m|
      mutated = m.apply(source)
      assert Prism.parse(mutated).success?, "Expected valid Ruby:\n#{mutated}"
      before = Prism.parse(source).value
      after = Prism.parse(mutated).value
      originals = symbol_values(before)
      changed = originals.zip(symbol_values(after)).reject { |a, b| a == b }
      assert_equal 1, changed.size, "Expected one changed symbol for #{m.original} on line #{m.start_line}"
      assert_equal "__rbymtnts__", changed.first.last
    end

    # A node is only mutated once the program around it has been read
    mutator = Rbymtnts::Mutators::SymbolLiteral.new
    program = Prism.parse("x = :a\n").value
    symbol = program.statements.body.first.value
    assert_equal [], mutator.mutate(symbol)
    assert_equal [], mutator.mutate(program)
    assert_equal [[":a", ":__rbymtnts__"]], mutator.mutate(symbol).map { |location, text| [location.slice, text] }
  end

  def test_symbol_literal_excludes_keys_keywords_block_arguments_alias_undef_interpolated_and_same_value_symbols
    source = <<~'RUBY'
      class Config
        DEFAULTS = {mode: 1, :level => 2, "kind": 3, "x y": 4}
        alias :size :length
        alias count length
        undef :dup, clone
        def options(mode:, level: 2) = DEFAULTS.merge(mode:, level: level, **{size: 1})
        def names(items) = items.map(&:name).select(&:"valid?")
        def match(value) = (case value; in {mode:, level: Integer} then true; end)
        def build(name) = notify(kind: 1, "label": 2, :rank => 3)
        def dynamic(name) = [:"#{name}_id", %I[a#{name} b#{name}], :"plain#{1}"]
        def same = [:__rbymtnts__, :"__rbymtnts__", :"\x5F_rbymtnts__", %s(__rbymtnts__), %i[__rbymtnts__]]
        def kept = :value
      end
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["symbol_literal"]).generate("lib/config.rb", source)
    assert_equal [[12, ":value"]], mutations.map { |m| [m.start_line, m.original] }
  end

  # The calls whose arguments name methods, variables or constants, with any receiver or none.
  SYMBOL_FIRST_NAME_CALLS = %w[
    send __send__ public_send try try! respond_to?
    method public_method singleton_method instance_method public_instance_method
    define_method define_singleton_method
    method_defined? public_method_defined? private_method_defined? protected_method_defined?
    instance_variable_get instance_variable_set instance_variable_defined? remove_instance_variable
    class_variable_get class_variable_set class_variable_defined? remove_class_variable
    const_get const_set const_defined? const_source_location remove_const autoload autoload?
    local_variable_get local_variable_set local_variable_defined? delegate_missing_to
    to_enum enum_for run_callbacks reset_callbacks trace_var untrace_var
    redefine_method redefine_singleton_method silence_redefinition_of_method
    remove_possible_method remove_possible_singleton_method
  ].freeze
  SYMBOL_ALL_NAME_CALLS = %w[
    attr attr_reader attr_writer attr_accessor
    private public protected module_function private_class_method public_class_method
    private_constant public_constant deprecate_constant
    alias_method remove_method undef_method ruby2_keywords
    def_delegator def_delegators def_instance_delegator def_instance_delegators
    def_single_delegator def_single_delegators delegate instance_delegate single_delegate
    class_attribute mattr_reader mattr_writer mattr_accessor cattr_reader cattr_writer cattr_accessor
    thread_mattr_reader thread_mattr_writer thread_mattr_accessor
    thread_cattr_reader thread_cattr_writer thread_cattr_accessor
    attr_internal attr_internal_reader attr_internal_writer attr_internal_accessor
    alias_attribute define_callbacks define_model_callbacks define_attribute_methods config_accessor deprecate
  ].freeze

  def test_symbol_literal_excludes_the_name_positions_of_known_calls_with_any_receiver
    generator = Rbymtnts::Generator.for_mutators(["symbol_literal"])
    mutated = ->(code) { generator.generate("lib/a.rb", code).map(&:original) }

    # The first positional argument is a name; the arguments after it and the keyword values are values
    SYMBOL_FIRST_NAME_CALLS.each do |name|
      ["#{name}(:n1, :v1, k: :v2)", "obj.#{name} :n1, :v1, k: :v2", "obj&.#{name}((:n1), :v1, k: :v2)"].each do |code|
        assert_equal %w[:v1 :v2], mutated.call(code), code
      end
      assert_equal %w[:v1 :v2], mutated.call("#{name}(:n1, &:n2) if :v1 == #{name}(:n3, :v2)"), name
      # A splat or an expression in the first position is not looked into
      assert_equal %w[:v1 :v2], mutated.call("#{name}(*[:v1], :v2)"), name
      assert_equal %w[:v1 :v2 :v3], mutated.call("#{name}((:v1; :v2), :v3)"), name
      assert_equal %w[:v1], mutated.call("#{name}((), :v1)"), name
    end

    # Every positional argument is a name, and so is each element of an array literal given as one,
    # splatted or not; the keyword values are values
    SYMBOL_ALL_NAME_CALLS.each do |name|
      [
        "#{name} :n1, (:n2), %i[n3 n4], [:n5], *%i[n6], *[:n7], k: :v1", "self.#{name}(:n1, :n2, k: :v1)",
        "Foo.#{name} :n1, %i[n2], k: :v1", "obj&.#{name}(:n1, [:n2], k: :v1)"
      ].each do |code|
        assert_equal %w[:v1], mutated.call(code), code
      end
      # So are the elements of array literals used as hash keys (Forwardable's `delegate [:a] => :@x`);
      # the hash values are values, as keyword values are
      ["#{name} [:n1, :n2] => :v1, %i[n3] => :v2, :n4 => :v3", "#{name}(:n1, {[:n2] => :v1, **o}, **o, k: :v2)"].each do |code|
        assert_equal code.include?(":v3") ? %w[:v1 :v2 :v3] : %w[:v1 :v2], mutated.call(code), code
      end
      # Without arguments there is nothing to name
      assert_equal %w[:v1], mutated.call("#{name}\nobj.#{name}\nx = :v1"), name
      # Arrays nested deeper, splats of anything but an array literal, and parentheses around more than
      # one statement are values
      assert_equal %w[:v1 :v2 :v3 :v4], mutated.call("#{name} [[:v1]], *list(:v2), (:v3; :v4), ()"), name
    end

    # Array literal hash keys elsewhere, including those of a first-position call, are values
    assert_equal(
      %w[:v1 :v2 :v3 :v4 :v5 v6],
      mutated.call("h = {[:v1, :v2] => 1}\nfoo([:v3] => :v4)\nsend(:n1, [:v5] => 1)\nobj.try(:n2, %i[v6] => 1)")
    )

    # set_callback and skip_callback name a callback chain and methods, except for the kind in the
    # second position
    assert_equal(
      %w[:before :v1 :after :v2 :around :v3 :v4 :v5],
      mutated.call(<<~RUBY)
        set_callback :n1, :before, :n2, if: :v1
        set_callback(:n3, :after, :n4) { :v2 }
        obj.skip_callback :n5, :around, :n6, :n7
        skip_callback :n8, :n9
        set_callback :n10, :n11, :before
        set_callback :n12, :n13, :n14 if :v3 == :v4
        callbacks(:v5)
      RUBY
    )

    # Without a block, the last positional argument of inject and reduce names the method that
    # combines the elements; with one, every argument is a value
    assert_equal(
      %w[:v1 :v2 :v3 :v4],
      mutated.call("a.inject(:n1)\na.reduce(:v1, :n2)\na.inject(:v2) { _1 }\na.reduce(:v3, &:n3)\ninject :n4\nreduce(:v4, :n5, **{})")
    )

    # Struct.new and Data.define name the members; other receivers and names are not looked into
    assert_equal(
      %w[:v1 :v2 :v3 :v4 :v5],
      mutated.call(<<~RUBY)
        S = Struct.new(:n1, %i[n2], keyword_init: :v1)
        T = ::Struct.new "Point", :n3
        D = Data.define(:n4, :n5)
        E = ::Data.define :n6
        F = Foo::Struct.new(:v2)
        G = Struct.define(:v3)
        H = Data.new(:v4)
        I = Struct.with(:v5)
      RUBY
    )

    # Unknown DSLs, and names that only look like the known ones, take values
    assert_equal(
      %w[:v1 :v2 :v3 :v4 :v5 :v6],
      mutated.call("sends(:v1)\nattribute :v2\nhelper_method :v3\nhas_many :v4\nrespond_to :v5\nobj.send_message(:v6)")
    )
  end

  # Rails declarations whose first positional argument names something, and those whose positional
  # arguments all do.
  SYMBOL_MODEL_FIRST_NAME_CALLS = %w[
    scope belongs_to has_one has_many has_and_belongs_to_many has_one_attached has_many_attached
    has_rich_text attribute enum serialize store composed_of delegated_type
    has_secure_password has_secure_token generates_token_for
  ].freeze
  SYMBOL_MODEL_ALL_NAME_CALLS = %w[
    validates validates! validate validates_with validates_each validates_associated
    validates_absence_of validates_acceptance_of validates_comparison_of validates_confirmation_of
    validates_exclusion_of validates_format_of validates_inclusion_of validates_length_of
    validates_size_of validates_numericality_of validates_presence_of validates_uniqueness_of
    before_validation after_validation
    before_save around_save after_save before_create around_create after_create
    before_update around_update after_update before_destroy around_destroy after_destroy
    after_commit after_rollback after_create_commit after_update_commit after_destroy_commit after_save_commit
    after_initialize after_find after_touch
    store_accessor attr_readonly normalizes encrypts accepts_nested_attributes_for
  ].freeze
  SYMBOL_CONTROLLER_FIRST_NAME_CALLS = %w[layout].freeze
  SYMBOL_CONTROLLER_ALL_NAME_CALLS = %w[
    before_action after_action around_action
    prepend_before_action prepend_after_action prepend_around_action
    append_before_action append_after_action append_around_action
    skip_before_action skip_after_action skip_around_action helper_method helper
  ].freeze

  def test_symbol_literal_excludes_the_name_positions_of_rails_declarations_in_models_controllers_and_concerns
    generator = Rbymtnts::Generator.for_mutators(["symbol_literal"])
    # Each declaration as written in a model, controller or concern, with the symbols it should leave
    # alone (n...) and those it should mutate (v...)
    declarations = lambda do |firsts, alls|
      firsts.map { |name| ["#{name} :n1, :v1, if: :v2", %w[:v1 :v2]] } +
        alls.map { |name| ["#{name} :n1, (:n2), %i[n3], only: %i[v1 v2]", %w[v1 v2]] }
    end
    model = declarations.call(SYMBOL_MODEL_FIRST_NAME_CALLS, SYMBOL_MODEL_ALL_NAME_CALLS)
    controller = declarations.call(SYMBOL_CONTROLLER_FIRST_NAME_CALLS, SYMBOL_CONTROLLER_ALL_NAME_CALLS)
    {
      "class Post < ApplicationRecord" => [model, controller],
      "class Post < ::ActiveRecord::Base" => [model, controller],
      "class PostsController < ApplicationController" => [controller, model],
      "class PostsController < ActionController::API" => [controller, model]
    }.each do |header, (recognized, other)|
      recognized.each do |declaration, values|
        code = "#{header}\n  #{declaration}\nend\n"
        assert_equal values, generator.generate("app/a.rb", code).map(&:original), code
      end
      # The other kind's declarations are unknown there, so their symbols are values
      (other.map(&:first) - recognized.map(&:first)).each do |declaration|
        code = "#{header}\n  #{declaration}\nend\n"
        assert_includes generator.generate("app/a.rb", code).map(&:original), ":n1", code
      end
    end

    # A concern's included block takes both kinds
    (model + controller).each do |declaration, values|
      code = "module Taggable\n  extend ActiveSupport::Concern\n\n  included do\n    #{declaration}\n  end\nend\n"
      assert_equal values, generator.generate("app/a.rb", code).map(&:original), code
    end

    # Only receiverless declarations written directly in a recognized body are names; elsewhere
    # the same calls take values
    source = <<~RUBY
      class Post < ApplicationRecord
        has_many :n1
        self.has_many :v1
        with_options(dependent: :v2) { has_many :v3 }
        has_one :v4 if true
        def self.build = belongs_to(:v5)

        class Draft
          has_many :v6
        end
      end

      class Admin < Post
        has_many :v7
      end

      class Widget < BaseRecord
        validates :v8
      end

      class Plain
        has_many :v9
      end

      module Trackable
        included do
          has_many :v10
        end
      end

      module Auditable
        extend ActiveSupport::Concern

        class_methods do
          has_many :v11
        end

        included do
          has_many :n2
        end
      end
    RUBY
    assert_equal %w[:v1 :v2 :v3 :v4 :v5 :v6 :v7 :v8 :v9 :v10 :v11], generator.generate("app/a.rb", source).map(&:original)
  end

  def test_symbol_literal_adds_active_model_declarations_to_those_of_models_and_controllers_only
    source = <<~RUBY
      class User < ApplicationRecord
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        include ActiveModel::Attributes
        include ActiveModel::Attributes::Normalization
        before_save :n1
        scope :n2, -> { all }
      end

      class PostsController < ApplicationController
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        include ActiveModel::Attributes
        include ActiveModel::Attributes::Normalization
        before_action :n3
        layout :n4
        validates :n5
        before_validation :n6
        attribute :n9
        normalizes :n10
      end

      class SignupForm
        include ActiveModel::Model
        include ActiveModel::Validations::Callbacks
        include ActiveModel::Attributes
        include ActiveModel::Attributes::Normalization
        validates :n7
        before_validation :n8
        attribute :n11
        normalizes :n12
        before_save :v1
        scope :v2, -> { all }
      end
    RUBY
    generator = Rbymtnts::Generator.for_mutators(["symbol_literal"])
    assert_equal %w[:v1 :v2], generator.generate("app/a.rb", source).map(&:original)
  end

  def test_symbol_literal_protects_controller_declaration_names_in_custom_base_controllers
    source = <<~RUBY
      class Api::V1::FiltersController < Api::BaseController
        layout :api_layout, only: :index
        helper_method :current_account, %i[logged_in?]
        helper :formatting
        before_action :require_user!, only: [:show, :update]
        skip_before_action :verify_authenticity_token, raise: :strict
        has_many :unprotected_model_dsl_in_controller
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["symbol_literal"])
    assert_equal(
      %w[:index :show :update :strict :unprotected_model_dsl_in_controller],
      generator.generate("app/controllers/api/v1/filters_controller.rb", source).map(&:original)
    )

    assert_equal(
      %w[
        :api_layout :index :current_account logged_in? :formatting
        :require_user! :show :update :verify_authenticity_token :strict
        :unprotected_model_dsl_in_controller
      ],
      generator.generate("lib/filters_controller.rb", source).map(&:original)
    )

    configured_generator = Rbymtnts::Generator.for_mutators(
      ["symbol_literal"],
      rails_controller_superclasses: ["Api::BaseController"]
    )
    assert_equal(
      %w[:index :show :update :strict :unprotected_model_dsl_in_controller],
      configured_generator.generate("lib/filters_controller.rb", source).map(&:original)
    )
  end

  def test_symbol_literal_keeps_an_operator_symbol_apart_from_the_code_after_it
    source = "a = :+if x\nb = x ? :-: :*\nc = :!unless x\nd = :\"q\"if x\ne = [:a, :b?]\nf = :<=>==x\ng = :a?? 1 : 2\n"
    mutations = Rbymtnts::Generator.for_mutators(["symbol_literal"]).generate("lib/a.rb", source)
    assert_equal(
      [
        "a = :__rbymtnts__ if x", "b = x ? :__rbymtnts__ : :*", "b = x ? :-: :__rbymtnts__",
        "c = :__rbymtnts__ unless x", "d = :\"__rbymtnts__\"if x", "e = [:__rbymtnts__, :b?]", "e = [:a, :__rbymtnts__]",
        "f = :__rbymtnts__ ==x", "g = :__rbymtnts__ ? 1 : 2"
      ],
      mutations.map { |m| m.after_lines.join("\n") }
    )
    mutations.each do |m|
      mutated = m.apply(source)
      assert_equal node_shape(source), node_shape(mutated), mutated
    end
  end

  def test_symbol_literal_results_are_its_own_and_leave_the_other_mutators_alone
    source = <<~RUBY
      class Order < ApplicationRecord
        STATES = %i[draft paid]
        has_many :items, dependent: :destroy
        validates :total, presence: true
        private :helper

        def paid? = state == :paid
        def tags = [:a, :b].map { |tag| tag.to_s }
        def notify = send(:deliver, :email, retries: 3)
      end
    RUBY
    solo = Rbymtnts::Generator.for_mutators(["symbol_literal"]).generate("app/models/order.rb", source)
    everything = Rbymtnts::Generator.for_mutators(Rbymtnts::Mutators::NAMES).generate("app/models/order.rb", source)
    others = Rbymtnts::Generator.for_mutators(Rbymtnts::Mutators::NAMES - ["symbol_literal"]).generate("app/models/order.rb", source)
    # No other mutator writes :__rbymtnts__, so none of its results is deduplicated away, and the
    # others' results stay the same
    assert_equal solo.map { |m| m.apply(source) }, everything.select { |m| m.mutator == "symbol_literal" }.map { |m| m.apply(source) }
    assert_equal others.map { |m| [m.mutator, m.apply(source)] }, everything.reject { |m| m.mutator == "symbol_literal" }.map { |m| [m.mutator, m.apply(source)] }
    assert_equal(
      [[2, "draft"], [2, "paid"], [3, ":destroy"], [7, ":paid"], [8, ":a"], [8, ":b"], [9, ":email"]],
      solo.map { |m| [m.start_line, m.original] }
    )
  end

  def test_symbol_literal_preserves_bom_crlf_comments_and_non_utf8_encodings
    crlf_source = "\xEF\xBB\xBF状態 = :下書き # 初期\r\n一覧 = %i[\r\n  有効 無効\r\n]\r\n".b
    mutations = Rbymtnts::Generator.for_mutators(["symbol_literal"]).generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, ":下書き".b, ":__rbymtnts__".b),
        replace_once(crlf_source, "有効".b, "__rbymtnts__".b),
        replace_once(crlf_source, "無効".b, "__rbymtnts__".b)
      ],
      mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["\uFEFF状態 = :__rbymtnts__ # 初期"], mutations.fetch(0).after_lines
    assert_equal ["  有効 __rbymtnts__"], mutations.fetch(2).after_lines

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      状態 = :"下書き" # 値
      判定 = 状態 == :完了 ? {名前: :山田} : %s(無)
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = Rbymtnts::Generator.for_mutators(["symbol_literal"]).generate("lib/euc.rb", euc_source) }
    euc = ->(text) { text.encode("EUC-JP").b }
    assert_equal(
      [
        replace_once(euc_source.b, euc.call(":\"下書き\""), euc.call(":\"__rbymtnts__\"")),
        replace_once(euc_source.b, euc.call(":完了"), euc.call(":__rbymtnts__")),
        replace_once(euc_source.b, euc.call(":山田"), euc.call(":__rbymtnts__")),
        replace_once(euc_source.b, euc.call("%s(無)"), euc.call("%s(__rbymtnts__)"))
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
    assert_equal [":\"下書き\"", ":完了", ":山田", "%s(無)"], euc_mutations.map(&:original)
    assert_equal ["状態 = :\"__rbymtnts__\" # 値"], euc_mutations.fetch(0).after_lines
  end

  def test_regexp_is_default_and_mutates_anchors_quantifiers_optionals_and_the_case_flag
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "regexp"

    source = <<~'RUBY'
      class Version
        PATTERN = /\A[a-z]+-\d*\z/

        def self.tag?(text) = /^v\d+(?:\.\d+)?$/i.match?(text)
      end
    RUBY
    solo = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/version.rb", source)
    assert_equal(
      [
        ['\A', "", '/[a-z]+-\d*\z/'],
        ["+", "*", '/\A[a-z]*-\d*\z/'],
        ["*", "+", '/\A[a-z]+-\d+\z/'],
        ['\z', "", '/\A[a-z]+-\d*/'],
        ["/", "/i", '/\A[a-z]+-\d*\z/i'],
        ["^", "", '/v\d+(?:\.\d+)?$/i'],
        ["+", "*", '/^v\d*(?:\.\d+)?$/i'],
        ["+", "*", '/^v\d+(?:\.\d*)?$/i'],
        ["?", "", '/^v\d+(?:\.\d+)$/i'],
        ["$", "", '/^v\d+(?:\.\d+)?/i'],
        ["/i", "/", '/^v\d+(?:\.\d+)?$/']
      ],
      solo.map { |m| [m.original, m.replacement, regexp_literal_in(m.apply(source), m.start_line)] }
    )
    assert_equal [nil] * 5 + ["Version.tag?"] * 6, solo.map(&:method_scope)
    # No other mutator changes a regular expression literal, so none is deduplicated away
    everything = Rbymtnts::Generator.for_mutators(Rbymtnts::Mutators::NAMES).generate("lib/version.rb", source)
    others = Rbymtnts::Generator.for_mutators(Rbymtnts::Mutators::NAMES - ["regexp"]).generate("lib/version.rb", source)
    assert_equal solo.map { |m| m.apply(source) }, everything.select { |m| m.mutator == "regexp" }.map { |m| m.apply(source) }
    assert_equal others.map { |m| [m.mutator, m.apply(source)] }, everything.reject { |m| m.mutator == "regexp" }.map { |m| [m.mutator, m.apply(source)] }

    mutator = Rbymtnts::Mutators::RegexpLiteral.new
    ['"\A a+ \z"', 'Regexp.new("\A a+ \z")', "/\#{a}^b+$/", '/^b+#@a/', "%r{^b+\#{a}}o", ':"a+"', "%w[^a+ b?]"].each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "#{code}\n"), code
    end
    assert_equal [], mutator.mutate(Prism.parse("/^b+$/ =~ s").value)
  end

  def test_regexp_keeps_lazy_and_possessive_markers_and_removes_them_with_an_optional
    assert_equal(
      [
        "/a*?b*+c??d?+e+/",
        "/a+?b++c??d?+e+/",
        "/a+?b*+cd?+e+/",
        "/a+?b*+c??de+/",
        "/a+?b*+c??d?+e*/",
        "/a+?b*+c??d?+e+/i"
      ],
      regexp_results("/a+?b*+c??d?+e+/")
    )
  end

  def test_regexp_leaves_escapes_classes_group_syntax_intervals_and_character_types_alone
    # Only the trailing q+ is a quantifier on an atom
    code = <<~'RE'.chomp
      /\^\$\+\*\?\\A\\z[\A^$+*?][^a]\d\w\h(?:x)(?=y)(?!z)(?<=w)(?<!v)(?<n>u)(?>t)(?#^$+*?)(?i:s)\k<n>x{2}y{1,3}z{2,}?w{,2}+v{2}*\p{^Alpha}[[:^alpha:]][a&&[^b]]\u{3042}\cA\C-a\101\0(?~ab)(?'m'c)\g<m>\g'm'q+/
    RE
    assert_equal [code.sub("q+/", "q*/"), "#{code}i"], regexp_results(code)
    assert_equal ['/\d*\s\W[0-9]/'], regexp_results('/\d+\s\W[0-9]/')
    assert_equal ['/\d*/i'], regexp_results('/\d+/i')
    assert_equal ["/[a-z]/i"], regexp_results("/[a-z]/")
    assert_equal ["/é/i"], regexp_results("/é/")
    assert_equal [], regexp_results('/\p{Alpha}\w\h.[[:alpha:]][xX][0-9a-fA-F]/')
    assert_equal ["/0[xX][0-9a-fA-F]*/"], regexp_results("/0[xX][0-9a-fA-F]+/")
    ['\x41', '\p{Upper}', "[[:upper:]]", '[\x41-\x5A]'].each do |pattern|
      assert_equal ["/#{pattern}/i"], regexp_results("/#{pattern}/"), pattern
    end
    # Parts under an inline option for i are left out, to the end of the group the option is in
    assert_equal [], regexp_results("/(?i)ab/")
    assert_equal [], regexp_results("/(?i:a)\\d(?-i)b/")
    assert_equal [], regexp_results("/(?:(?i)a)\\d(?:(?-i)b)/")
    assert_equal [], regexp_results("/(?i:(?:a))(?i)(b)(?<c>c)/")
    assert_equal [], regexp_results("/(?i:(a))/")
    assert_equal [], regexp_results("/(?:(?i)(ab))/")
    assert_equal [], regexp_results("/(?i)(?m)ab/")
    assert_equal ['/(?i:(get|post))\z/', '/\A(?i:(get|post))/'], regexp_results('/\A(?i:(get|post))\z/')
    assert_equal ["/(?-i:a)b*/i", "/(?-i:a)b+/"], regexp_results("/(?-i:a)b+/i")
    assert_equal ["/(?i:a)b/i"], regexp_results("/(?i:a)b/")
    assert_equal ["/ab(?i)cd/i"], regexp_results("/ab(?i)cd/")
    assert_equal ["/(?:(?i)a)b/i"], regexp_results("/(?:(?i)a)b/")
    assert_equal ["/(?mi:a)(?m:b)/i"], regexp_results("/(?mi:a)(?m:b)/")
    assert_equal ["/(?-i:a)(\\d)\\1/"], regexp_results("/(?-i:a)(\\d)\\1/i")
    assert_equal [], regexp_results("/(?i:(\\d)\\1)/")
  end

  def test_regexp_finds_the_ends_of_escapes_groups_classes_and_intervals_that_hold_or_precede_targets
    {
      '/\c?+/' => ['/\c?*/'],
      '/\C-?+/' => ['/\C-?*/'],
      '/\c\1019+/' => ['/\c\1019*/'],
      '/\c\x419+/' => ['/\c\x419*/'],
      '/\c\M-a+/n' => ['/\c\M-a*/n'],
      '/\M-\ca+/n' => ['/\M-\ca*/n'],
      '/\M-\c\x41+/n' => ['/\M-\c\x41*/n'],
      '/\M-\x41+/n' => ['/\M-\x41*/n'],
      '/\M-\101+/n' => ['/\M-\101*/n'],
      '/(?<n>a)\k<n+0>+/' => ['/(?<n>a)\k<n+0>*/', '/(?<n>a)\k<n+0>+/i'],
      %q{/(?<n>a)\k'n+0'+/} => [%q{/(?<n>a)\k'n+0'*/}, %q{/(?<n>a)\k'n+0'+/i}],
      '/\P{^Alpha}+/' => ['/\P{^Alpha}*/'],
      '/\x3a\u00ab\u{ab}/' => [],
      '/\x3f/' => [],
      '/\x41^2/' => ['/\x412/', '/\x41^2/i'],
      '/\b+a/' => ['/\b+a/i'],
      '/\B+\G*\K?a/' => ['/\B+\G*\K?a/i'],
      # \o and \N are literal letters in Onigmo, not {...} escapes
      '/\o{2,3}?/' => ['/\o{2,3}?/i'],
      '/\N{a+b}/' => ['/\N{a*b}/', '/\N{a+b}/i'],
      "/(?<=a)b+(?<n>c)/" => ["/(?<=a)b*(?<n>c)/", "/(?<=a)b+(?<n>c)/i"],
      "/(?<!a)b+(?<n>c)/" => ["/(?<!a)b*(?<n>c)/", "/(?<!a)b+(?<n>c)/i"],
      "/(a)(?(1)b+|c)/" => ["/(a)(?(1)b*|c)/", "/(a)(?(1)b+|c)/i"],
      '/(?#a\)b+)c+/' => ['/(?#a\)b+)c*/', '/(?#a\)b+)c+/i'],
      '/(?#\k<)[>)^]/' => [],
      '/(?#\k<)a+>$/' => ['/(?#\k<)a*>$/', '/(?#\k<)a+>/', '/(?#\k<)a+>$/i'],
      '/(?#\p{)[})^]+/' => ['/(?#\p{)[})^]*/'],
      '/(?#a\\\\)b+(c+)/' => ['/(?#a\\\\)b*(c+)/', '/(?#a\\\\)b+(c*)/', '/(?#a\\\\)b+(c+)/i'],
      "/(?#)a+/" => ["/(?#)a*/", "/(?#)a+/i"],
      "/a(?#c)+/" => ["/a(?#c)*/", "/a(?#c)+/i"],
      "/(?m)a+/" => ["/(?m)a*/", "/(?m)a+/i"],
      "/(?m:a+)/" => ["/(?m:a*)/", "/(?m:a+)/i"],
      "/(?a)(?d)(?u)a+/" => ["/(?a)(?d)(?u)a*/", "/(?a)(?d)(?u)a+/i"],
      "/(?-x)a# ^/x" => ["/(?-x)a# /x", "/(?-x)a# ^/xi"],
      "/(?-x:#^)/x" => ["/(?-x:#)/x"],
      "/(?-x:#)a/x" => ["/(?-x:#)a/xi"],
      "/a+ #\n^b+$/x" => ["/a* #\n^b+$/x", "/a+ #\nb+$/x", "/a+ #\n^b*$/x", "/a+ #\n^b+/x", "/a+ #\n^b+$/xi"],
      "/a+#/x" => ["/a*#/x", "/a+#/xi"],
      "/\\A\n?a/x" => ["/\\A\n?a/xi"],
      "/\\A\t?a/x" => ["/\\A\t?a/xi"],
      "/\\A\f?a/x" => ["/\\A\f?a/xi"],
      "/\\A\r?a/x" => ["/\\A\r?a/xi"],
      "/\n  ^\n  +a\n/x" => ["/\n  ^\n  +a\n/xi"],
      "/^\v+a/x" => ["/\v+a/x", "/^\v*a/x", "/^\v+a/xi"],
      '/(a)\1^8/' => ['/(a)\1^8/i'],
      '/(?:a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)(l)\12^3/' => ['/(?:a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)(l)\12^3/i'],
      '/\012^3/' => ['/\0123/'],
      '/\0^8/' => ['/\08/'],
      '/\0^9/' => ['/\09/'],
      '/\bfoo\b/' => ['/\bfoo\b/i'],
      '/\Ba\G\Kb/' => ['/\Ba\G\Kb/i'],
      "/a?*/" => ["/a?*/i"],
      '/\u3042^b/' => ['/\u3042b/', '/\u3042^b/i'],
      '/\u3042a+/' => ['/\u3042a*/', '/\u3042a+/i'],
      "/(?'n'\\d)/" => [],
      "/a.{1,100}?b/" => ["/a.{1,100}?b/i"],
      '/\d{10}?/' => [],
      "/a^{10}b/" => ["/a^{10}b/i"],
      "/a{12}+/" => ["/a{12}+/i"],
      "/[\\k<](?#>](^)a/" => ["/[\\k<](?#>](^)a/i"],
      "/[\\k<]a+/" => ["/[\\k<]a*/", "/[\\k<]a+/i"],
      "/[\\g'](?#'](^)a$/" => ["/[\\g'](?#'](^)a/", "/[\\g'](?#'](^)a$/i"],
      "/[a[^]x]+]/" => [],
      "%r{(?:(?x) a # ^\n)^b}" => [],
      "/(?:a(?x)b)# ^ c+$/" => [],
      "/(?:a(?-x)b)c+$/x" => [],
      "/(?:(?m)a+)/" => ["/(?:(?m)a*)/", "/(?:(?m)a+)/i"],
      '/\A(?:(?i)abc)+\z/' => ['/(?:(?i)abc)+\z/', '/\A(?:(?i)abc)*\z/', '/\A(?:(?i)abc)+/'],
      "/(a(?x: b + ))/" => ["/(a(?x: b * ))/", "/(a(?x: b + ))/i"],
      "%r{(?:(?x: a # ^\n)^b)}" => ["%r{(?:(?x: a # ^\n)b)}", "%r{(?:(?x: a # ^\n)^b)}i"],
      "%r{( # ^\n)(?: # ^\n)(?= # ^\n)(?<= # ^\n)(?<n> # ^\n)(?'m' # ^\n)(?(<n>) # ^\n)(?m: # ^\n)a+}x" =>
        ["%r{( # ^\n)(?: # ^\n)(?= # ^\n)(?<= # ^\n)(?<n> # ^\n)(?'m' # ^\n)(?(<n>) # ^\n)(?m: # ^\n)a*}x", "%r{( # ^\n)(?: # ^\n)(?= # ^\n)(?<= # ^\n)(?<n> # ^\n)(?'m' # ^\n)(?(<n>) # ^\n)(?m: # ^\n)a+}xi"],
      "%r{(?-x)(a # ^ )b}x" => ["%r{(?-x)(a #  )b}x", "%r{(?-x)(a # ^ )b}xi"],
      '/[\]^]+/' => ['/[\]^]*/'],
      "/[a[b]^c]+/" => ["/[a[b]^c]*/", "/[a[b]^c]+/i"],
      "/[^]a]^b/" => [],
      "/a{,}+/" => ["/a{,}*/", "/a{,}+/i"],
      "/x{}+/" => ["/x{}*/", "/x{}+/i"],
      "/a{2+/" => ["/a{2*/", "/a{2+/i"],
      "/^{a}#/" => ["/{a}#/", "/^{a}#/i"]
    }.each do |code, expected|
      assert_equal expected, regexp_results(code), code
    end
  end

  def test_regexp_skips_quantified_anchors_nested_quantifiers_joined_tokens_new_interpolations_and_warnings
    assert_equal ["/^*a/i"], regexp_results("/^*a/")
    assert_equal ['/\Z?a/i'], regexp_results('/\Z?a/')
    assert_equal ["/x{2}?/i"], regexp_results("/x{2}?/")
    assert_equal [], regexp_results('/\x4^1/')
    assert_equal ['/(a)\1^0/i'], regexp_results('/(a)\1^0/')
    assert_equal ["/#^{a}/i"], regexp_results("/#^{a}/")
    assert_equal ["/#?@a/i"], regexp_results("/#?@a/")
    assert_equal ["/#^a/", "/#^$a/i"], regexp_results("/#^$a/")
    # Results that the running Ruby would warn about are skipped
    assert_equal ["/(?:^a+)*/", "/(?:^a*)+/", "/(?:^a*)*/i"], regexp_results("/(?:^a*)*/")
    [nil, false].each do |verbose|
      original_verbose = $VERBOSE
      $VERBOSE = verbose
      begin
        result = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/x.rb", "x = /(?:^a*)*/\n").map(&:replacement)
        assert_equal [verbose, ["+", "+", "/i"]], [$VERBOSE, result]
      ensure
        $VERBOSE = original_verbose
      end
    end
    assert_equal ["/(?:a)+/", "/(?:a?)+/i"], regexp_results("/(?:a?)+/")
    assert_equal ["/a^*b/i"], regexp_results("/a^*b/")
    assert_equal ["/a^{2}b/i"], regexp_results("/a^{2}b/")
    assert_equal [], regexp_results('/\0^7/')
    assert_equal [], regexp_results('/\07^1/')
    assert_equal ["/a{2^,3}/i"], regexp_results("/a{2^,3}/")
    assert_equal ["/(?:a)+b+/", "/(?:a?)+b*/", "/(?:a?)+b+/i"], regexp_results("/(?:a?)+b+/")
    assert_equal ["/(?:a*)+(?:b+)*/", "/(?:a*)*(?:b+)*/i"], regexp_results("/(?:a*)*(?:b+)*/")
    assert_equal ['/(?<p>a\g<p>*b)+\z/', '/\A(?<p>a\g<p>*b)*\z/', '/\A(?<p>a\g<p>*b)+/', '/\A(?<p>a\g<p>*b)+\z/i'], regexp_results('/\A(?<p>a\g<p>*b)+\z/')
    # Patterns Ruby itself rejects or whose structure is not certain are left alone silently
    assert_equal [], regexp_results('/\g<0>?a+/')
    assert_equal ['/a*\g^<b/', '/a+\g^<b/i'], regexp_results('/a+\g^<b/')
    assert_equal ['/(?<b>\d)a*\g^<b>/', '/(?<b>\d)a+\g^<b>/i'], regexp_results('/(?<b>\d)a+\g^<b>/')
    assert_equal ['/(?<b>\d)a*\k^<b>/', '/(?<b>\d)a+\k^<b>/i'], regexp_results('/(?<b>\d)a+\k^<b>/')
    assert_equal [%q{/(?<b>\d)a*\k^'b'/}, %q{/(?<b>\d)a+\k^'b'/i}], regexp_results(%q{/(?<b>\d)a+\k^'b'/})
    assert_equal ["/a\r^\n/i"], regexp_results("/a\r^\n/")
    assert_equal ['/(?<=[[:alpha:]]\W)id/'], regexp_results('/(?<=[[:alpha:]]\W)id$/')
    assert_equal ['/(?<=[[:alpha:]]\W)id+/i', '/\A(?<=[[:alpha:]]\W)id*/i', '/\A(?<=[[:alpha:]]\W)id+/'], regexp_results('/\A(?<=[[:alpha:]]\W)id+/i')
    assert_equal [], regexp_results("/[^]a]^b+/")
    bracket = Prism.parse("x = /[]a]^b+/\n", version: "3.3").value.statements.body.first.value
    assert_equal [], Rbymtnts::Mutators::RegexpLiteral.new.mutate(bracket)
    nested = Prism.parse("x = /[x[]a]^b+]/\n", version: "3.3").value.statements.body.first.value
    assert_equal [], Rbymtnts::Mutators::RegexpLiteral.new.mutate(nested)
  end

  def test_regexp_finds_positions_in_percent_literals_multibyte_text_and_extended_mode
    assert_equal ["%r{a{2}}", '%r{\Aa{2}}i'], regexp_results('%r{\Aa{2}}')
    assert_equal ["%r!x*/!", "%r!x+/!i"], regexp_results("%r!x+/!")
    assert_equal ["%r(a(b)c)", "%r(a(b)?c)i"], regexp_results("%r(a(b)?c)")
    assert_equal ['/あ*い?\z/', '/あ+い\z/', "/あ+い?/"], regexp_results('/あ+い?\z/')
    assert_equal ["/a/", '/a\Z/i'], regexp_results('/a\Z/')
    assert_equal ['/a\n?/', '/a\Z\n/', '/a\Z\n?/i'], regexp_results('/a\Z\n?/')

    source = <<~'RUBY'
      PATTERN = /
        ^ \d +   # digits, then ^ $ + * ? in a comment
        [ #]  ?  # a space or # in a class is not a comment
        (?-x: a+ b)
        $
      /x
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/pattern.rb", source)
    assert_equal(
      [
        [2, "^", ""],
        [2, "+", "*"],
        [3, "?", ""],
        [4, "+", "*"],
        [5, "$", ""],
        [6, "/x", "/xi"]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    assert_equal ['   \d +   # digits, then ^ $ + * ? in a comment'], mutations.fetch(0).after_lines
    assert_equal ["  [ #]    # a space or # in a class is not a comment"], mutations.fetch(2).after_lines
    assert_equal ["/a+ ?/xi"], regexp_results("/a+ ?/x")
    assert_equal ["/(?x) a * b # c ^/", "/(?x) a + b # c ^/i"], regexp_results("/(?x) a + b # c ^/")
  end

  def test_regexp_reads_the_pattern_ruby_compiles_and_keeps_the_literal_and_the_expression_around_it
    assert_equal ['%r#a\#^b#x', '%r#\Aa\#^b#xi'], regexp_results('%r#\Aa\#^b#x')
    assert_equal ['%r,a{1\,2}?,i'], regexp_results('%r,a{1\,2}?,')
    assert_equal [], regexp_results("/\\x4\\\n^1/")
    assert_equal ['/a\/b/', '/a\/^b/i'], regexp_results('/a\/^b/')
    # Dropping the backslash before / shifts every later position, across a newline too
    assert_equal ["/\\/a\nb+/x", "/\\/a\nb*/xi"], regexp_results("/\\/a\nb*/x")
    assert_equal ["/\\/\\d\nb+/x", "/\\/\\d\nb*/xi"], regexp_results("/\\/\\d\nb*/x")
    assert_equal ["/a\\\n/", "/a\\\n$/i"], regexp_results("/a\\\n$/")
    {"x = %r*a+*\ny = 1\n" => ["*i"], "x = %r+a*+\ny = 1\n" => ["+i"]}.each do |source, expected|
      assert_equal expected, Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", source).map(&:replacement), source
    end
    assert_equal ["%r+a+", "%r+a?+i"], regexp_results("%r+a?+")
    [
      ["def f(a)\n  puts /^ a/\n  a\nend\n", ["/i"]],
      ["def f(a)\n  puts /^=a/\n  a\nend\n", ["/i"]],
      ["def f(a)\n  puts /^\ta/\n  a\nend\n", ["/i"]],
      ["def f(a)\n  puts /^\va/\n  a\nend\n", ["/i"]],
      ["def f(a)\n  puts /^\fa/\n  a\nend\n", ["/i"]],
      ["def f(a)\n  puts /^\na/x\n  a\nend\n", ["/xi"]],
      ["def f(a)\n  puts /^\ra/x\n  a\nend\n", ["/xi"]],
      ["def f(a)\n  if /^ a/\n    a\n  end\nend\n", ["", "/i"]]
    ].each do |source, expected|
      assert_equal expected, Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", source).map(&:replacement), source
    end
    assert_equal ["", "/i"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "s =~ /^ a/\n").map(&:replacement)
    assert_equal ["/ a/x", "/^ a/xi"], regexp_results("/^ a/x")
    assert_equal ["//"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "puts /^/\n").map { |m| m.apply("puts /^/\n").split(" ").last }
    assert_equal ["puts /$ b/x\n", "puts /^ b/x\n", "puts /^$ b/xi\n"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "puts /^$ b/x\n").map { |m| m.apply("puts /^$ b/x\n") }
    assert_equal ["", "}i"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "puts %r{^ a}\n").map(&:replacement)
    assert_equal ['%r(\(a+\))', '%r(\A\(a*\))', '%r(\A\(a+\))i'], regexp_results('%r(\A\(a+\))')
    assert_equal ['%r{a\{b*}', '%r{a\{b+}i'], regexp_results('%r{a\{b+}')
    assert_equal ['/#@?ab/i'], regexp_results('/#@?ab/')
    assert_equal ['/#^\w/'], regexp_results('/#$^\w/')
    assert_equal ['/#@@\Afoo/i'], regexp_results('/#@@\Afoo/')
    flag_source = "x = %r@a#@\ny = @m\n"
    assert_equal [], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", flag_source), "%r@a\#@i would read @i"
    crlf_source = "x = /\r\n  ^a+ # c\r\n/x\r\n"
    assert_equal ["^", "+", "/x"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", crlf_source).map(&:original)
    assert_equal ["^", "+", "/"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "x = /a\\\r\n^b+/\r\n").map(&:original)
    assert_equal ["/i"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "x = /a?\\\n?b/\ny = __LINE__\n").map(&:replacement)
    assert_equal ['/\（\d+\）\z/', '/\A\（\d*\）\z/', '/\A\（\d+\）/'], regexp_results('/\A\（\d+\）\z/')
    assert_equal ['/[\あ]+$/', '/^[\あ]*$/', '/^[\あ]+/'], regexp_results('/^[\あ]+$/')
    assert_equal ['/\C-a+/', '/^\C-a*/'], regexp_results('/^\C-a+/')
    assert_equal ['/\M-\C-a+/n', '/^\M-\C-a*/n'], regexp_results('/^\M-\C-a+/n')
    assert_equal ["/a\\\\\n/", "/a\\\\\n$/i"], regexp_results("/a\\\\\n$/")
    assert_equal ["$", "/"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/a.rb", "x = /a\\\\\r\n$/\r\n").map(&:original)
    assert_silent { assert_equal ["/[0-9_]*/n"], regexp_results("/[0-9_]+/n") }
    binary_source = "# encoding: ascii-8bit\nNAME = /\\Aé\\z/\n".b
    assert_equal ['\A', '\z'], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/binary.rb", binary_source).map(&:original)
    binary_source = "# encoding: ascii-8bit\nNAME = /\\Aé\\xFF+/\n".b
    assert_equal ['\A', "+"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/binary.rb", binary_source).map(&:original)
    us_ascii_forced_binary = "# encoding: us-ascii\nNAME = /\\xFF+/\n".b
    assert_equal ["*"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/us_ascii.rb", us_ascii_forced_binary).map(&:replacement)
  end

  def test_regexp_flips_the_case_flag_only_when_the_pattern_matches_another_character_with_it
    assert_equal ['/\xEF\xBB\xBF/'], regexp_results('/\A\xEF\xBB\xBF/')
    assert_equal [], regexp_results('/\xE3\x81\x82/')
    assert_equal ['/\xC3\xA9/i'], regexp_results('/\xC3\xA9/')
    assert_equal [], regexp_results('/\xC3\xB7\x31/')
    assert_equal ['/\x31\xC3\xA9/i'], regexp_results('/\x31\xC3\xA9/')
    assert_equal ['/\u{3042 61}/i'], regexp_results('/\u{3042 61}/')
    # Escaped backslashes inside a class must not decode the following digits as an octal escape
    assert_equal [], regexp_results('/[\\\\303\\\\251]/')
    assert_equal ['/( *|\t+)\1/', '/( +|\t*)\1/', '/( +|\t+)\1/i'], regexp_results('/( +|\t+)\1/')
    ['/(\w)\1/', '/(?<n>\w)\k<n>/', "/(?'n'\\w)\\k'n'/", '/(?<d>\w)(?<p>\g<d>)\k<p>/', '/\w|(-\g<0>)\1/', '/(\d)\g<1>/',
      '/\10(1)(2)(3)(4)(5)(6)(7)(8)(9)(\w)/', '/\101/', '/\303\251/', '/\343\201\202/', "/(['\"]).\\1/"].each do |pattern|
      assert_equal ["#{pattern}i"], regexp_results(pattern), pattern
    end
    assert_equal ['/\1018$/', '/^\1018/', '/^\1018$/i'], regexp_results('/^\1018$/')
    assert_equal ["/ﬁ/i"], regexp_results("/ﬁ/")
    assert_equal ["/İ/i"], regexp_results("/İ/")
    assert_equal [], regexp_results('/\u{3042 3044}/')
    assert_equal [], regexp_results('/[a-zA-Z]:[^\x00-\x7F]/')
    assert_equal ['/\A[A-Za-z\p{Han}]*\z/'], regexp_results('/\A[A-Za-z\p{Han}]+\z/').grep(/\*/)
    assert_equal [], regexp_results('/\A[ぁ-んァ-ヶーa-zA-Z0-9]+\z/').grep(%r{/i\z})
    ['/\p{L}/', '/\p{Emoji}/', "/[a-zA-Z]/u", '/\p{Greek}/', '/\p{Lt}/'].each do |pattern|
      assert_equal [], regexp_results(pattern), pattern
    end
    assert_equal ["/[à-ÿ]/i"], regexp_results("/[à-ÿ]/")
    ['/[\u00e0]/', '/[\u{c0}]/', '/[\xC3\xA9]/', '/[\303\200]/', '/[\u{e9}]/'].each do |pattern|
      assert_equal ["#{pattern}i"], regexp_results(pattern), pattern
    end
    latin1 = "# encoding: iso-8859-1\nx = /^[\\xC0-\\xDE]+$/\n"
    assert_equal ["", "*", "", "/i"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/latin1.rb", latin1).map(&:replacement)
    assert_equal ["/ni"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/x.rb", "x = /\\xFFa/n\n").map(&:replacement)
    assert_equal ["/i"], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/binary.rb", "# encoding: ascii-8bit\nx = /éa/\n".b).map(&:replacement)
    ["/À/", "/ა/", "/[^ᾀ]/"].each { |pattern| assert_equal ["#{pattern}i"], regexp_results(pattern), pattern }
    assert_equal ['/\u00e9/i'], regexp_results('/\u00e9/')
    assert_equal ['/\xA3\xC1*/e', '/\xA3\xC1+/ei'], regexp_results('/\xA3\xC1+/e')
    assert_equal [], regexp_results('/\xC3\xA9/e')
    assert_equal ['/\x82\x60*/s', '/\x82\x60+/si'], regexp_results('/\x82\x60+/s')
    assert_equal ['/\x82\x4F*/s'], regexp_results('/\x82\x4F+/s')
    {"/^\\xE3\\x81\\x82+$/u" => ["", "*", ""], "/\\xC3\\xA9/u" => ["/ui"]}.each do |code, expected|
      source = "# encoding: euc-jp\nx = #{code}\n".encode("EUC-JP")
      assert_equal expected, Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/euc.rb", source).map(&:replacement), code
    end
    {"/ａ/" => ["/"], "/\\u3042/" => [], "/\\u00e9/" => ["/"]}.each do |code, expected|
      source = "# encoding: euc-jp\nx = #{code}\n".encode("EUC-JP")
      assert_equal expected.map { |closing| "#{closing}i" }, Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/euc.rb", source).map(&:replacement), code
    end
    {"us-ascii" => ["/\\A\\xFF+\\z/", ["", "*", ""]], "euc-jp" => ["/\\p{Lu}+\\u{2603}/", ["*", "/i"]], "iso-8859-1" => ["/\\p{Lu}+\\u{2603}/", ["*", "/i"]]}.each do |encoding, (code, expected)|
      source = "# encoding: #{encoding}\nx = #{code}\n"
      assert_equal expected, Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/#{encoding}.rb", source).map(&:replacement), encoding
    end
    ["windows-1251", "iso-8859-1"].each_with_index do |encoding, index|
      source = "# encoding: #{encoding}\nx = /\\xF7/\n"
      assert_equal [["/i"], []][index], Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/#{encoding}.rb", source).map(&:replacement), encoding
    end
    assert_silent { assert_equal ["/1]*/m"], regexp_results("/1]+/m") }
  end

  def test_regexp_flips_the_case_flag_keeping_the_other_flags
    assert_equal ["/a/mxi"], regexp_results("/a/mx")
    assert_equal ["/a/mx"], regexp_results("/a/mix")
    assert_equal ["/a/mxo"], regexp_results("/a/imxo")
    assert_equal ["/a/"], regexp_results("/a/ii")
    assert_equal ["%r{a}"], regexp_results("%r{a}i")
    assert_equal ["/a/ni"], regexp_results("/a/n")
    assert_equal ["/a/ui"], regexp_results("/a/u")
  end

  def test_regexp_results_change_matches_for_extra_characters_empty_input_and_case
    code = '/\A(?:ab+c*d?)\z|^e$/'
    expectations = {
      '/(?:ab+c*d?)\z|^e$/' => "xab",
      '/\A(?:ab*c*d?)\z|^e$/' => "a",
      '/\A(?:ab+c+d?)\z|^e$/' => "ab",
      '/\A(?:ab+c*d)\z|^e$/' => "ab",
      '/\A(?:ab+c*d?)|^e$/' => "abx",
      '/\A(?:ab+c*d?)\z|e$/' => "xe",
      '/\A(?:ab+c*d?)\z|^e/' => "ex",
      '/\A(?:ab+c*d?)\z|^e$/i' => "AB"
    }
    assert_equal expectations.keys, regexp_results(code)
    original = compiled_regexp(code)
    expectations.each do |mutated, input|
      refute_equal original.match?(input), compiled_regexp(mutated).match?(input), "#{mutated} on #{input.inspect}"
    end
    assert_equal true, original.match?("abcd")
    assert_equal false, original.match?("")
    assert_equal true, compiled_regexp("/a*/").match?("")
    assert_equal false, compiled_regexp("/a+/").match?("")
  end

  def test_regexp_mutates_bare_conditions_named_captures_and_when_clauses_and_compiles_quietly
    source = <<~'RUBY'
      def parse(line)
        return :comment if /^#/
        if /(?<year>\d+)-(?<month>\d+)/ =~ line
          [year, month]
        else
          case line
          when /\Aok\z/i then :ok
          end
        end
      end
    RUBY
    mutations = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/parse.rb", source)
    assert_equal(
      [
        [2, "^", ""],
        [3, "+", "*"],
        [3, "+", "*"],
        [7, '\A', ""],
        [7, '\z', ""],
        [7, "/i", "/"]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    original_warnings = ruby_compile_warnings(source)
    mutations.each { |m| assert_equal original_warnings, ruby_compile_warnings(m.apply(source)), m.apply(source) }
  end

  def test_regexp_preserves_bom_crlf_comments_and_non_utf8_encodings
    crlf_source = "\xEF\xBB\xBF名前 = /\\A名+\\z/ # 判定\r\n".b
    mutations = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "/\\A名".b, "/名".b),
        replace_once(crlf_source, "名+".b, "名*".b),
        replace_once(crlf_source, "+\\z/".b, "+/".b)
      ],
      mutations.map { |m| m.apply(crlf_source) }
    )
    assert_equal ["\uFEFF名前 = /\\A名*\\z/ # 判定"], mutations.fetch(1).after_lines

    sjis_source = <<~RUBY.encode("Shift_JIS")
      # encoding: Shift_JIS
      判定 = /^表+示?$/ # 値
      末尾 = /a表/
    RUBY
    sjis_mutations = []
    assert_silent { sjis_mutations = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/sjis.rb", sjis_source) }
    sjis = ->(text) { text.encode("Shift_JIS").b }
    assert_equal(
      [
        replace_once(sjis_source.b, sjis.call("/^表"), sjis.call("/表")),
        replace_once(sjis_source.b, sjis.call("表+"), sjis.call("表*")),
        replace_once(sjis_source.b, sjis.call("示?"), sjis.call("示")),
        replace_once(sjis_source.b, sjis.call("$/"), sjis.call("/")),
        replace_once(sjis_source.b, sjis.call("a表/"), sjis.call("a表/i"))
      ],
      sjis_mutations.map { |m| m.apply(sjis_source.b) }
    )
    assert_equal ["判定 = /^表*示?$/ # 値"], sjis_mutations.fetch(1).after_lines

    euc_source = <<~'RUBY'.encode("EUC-JP")
      # encoding: euc-jp
      判定 = /\A表a+\z/i
    RUBY
    euc_mutations = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/euc.rb", euc_source)
    assert_equal ['\A', "+", '\z', "/i"], euc_mutations.map(&:original)
    assert_equal ["判定 = /\\A表a+\\z/"], euc_mutations.fetch(3).after_lines
  end

  def test_call_name_swap_mutators_handle_hash_and_keyword_shorthand_consistently
    source = <<~RUBY
      def run
        { map:, find:, count:, saved: save! }
        fetch(first:, map:, find:, size:, created: create!(name: "x"))
        { map: map }
      end
    RUBY

    expected_by_mutator = {
      "method_call" => [
        replace_once(source, "{ map:,", "{ map: each,"),
        replace_once(source, "fetch(first:,", "fetch(first: last,"),
        replace_once(source, "first:, map:,", "first:, map: each,"),
        replace_once(source, "{ map: map }", "{ map: each }")
      ],
      "alias_swap" => [
        replace_once(source, "{ map:,", "{ map: collect,"),
        replace_once(source, "first:, map:,", "first:, map: collect,"),
        replace_once(source, "{ map: map }", "{ map: collect }")
      ],
      "find_detect_swap" => [
        replace_once(source, "find:, count:", "find: detect, count:"),
        replace_once(source, "find:, size:", "find: detect, size:")
      ],
      "cardinality_swap" => [
        replace_once(source, "count:, saved:", "count: size, saved:"),
        replace_once(source, "count:, saved:", "count: length, saved:"),
        replace_once(source, "size:, created:", "size: count, created:"),
        replace_once(source, "size:, created:", "size: length, created:")
      ],
      "rails_persistence" => [
        replace_once(source, "saved: save!", "saved: save"),
        replace_once(source, 'created: create!(name: "x")', 'created: create(name: "x")')
      ]
    }

    expected_by_mutator.each do |mutator_name, expected|
      generator = Rbymtnts::Generator.for_mutators([mutator_name])
      # Run a second file through the same generator to verify per-ProgramNode state resets cleanly.
      generator.generate("lib/first.rb", "def a; { map:, find:, count: }; end\n")
      actual = generator.generate("lib/second.rb", source).map { |m| m.apply(source) }
      assert_equal expected, actual, "Unexpected mutations for #{mutator_name}"
      actual.each do |mutated|
        assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?,
          "Expected valid Ruby for #{mutator_name}:\n#{mutated}"
      end
    end

    # Direct mutate(call_node) without a preceding ProgramNode still mutates ordinary calls cleanly
    # and does not add `self.` because no enclosing lexical scope is known.
    direct_call = Prism.parse("xs.map(&:to_s)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [[direct_call.message_loc, "each"]], Rbymtnts::Mutators::MethodCall.new.mutate(direct_call)

    bare_program = Prism.parse("count = 1\nsize\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    bare_size = bare_program.statements.body.last
    fresh_cardinality = Rbymtnts::Mutators::CardinalitySwap.new
    assert_equal [[bare_size.message_loc, "count"], [bare_size.message_loc, "length"]], fresh_cardinality.mutate(bare_size)

    # A mutator that previously scanned another ProgramNode also does not attach `self.` to an unrelated direct CallNode.
    other_program = Prism.parse("count = 1\nsize\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    fresh_cardinality.mutate(other_program)
    assert_equal [[bare_size.message_loc, "count"], [bare_size.message_loc, "length"]], fresh_cardinality.mutate(bare_size)
  end

  def test_call_name_swap_mutators_qualify_with_self_when_shadowed_by_in_scope_local
    cases = [
      ["method_call", "map", "each", true],
      ["alias_swap", "map", "collect", true],
      ["find_detect_swap", "find", "detect", true],
      ["cardinality_swap", "size", "count", true],
      ["rails_persistence", "save!", "save", false]
    ]

    cases.each do |mutator_name, orig, target, supports_shorthand|
      shorthand_lines = supports_shorthand ? "  { #{orig}: }\n  fetch(#{orig}:)\n" : ""
      source = <<~RUBY
        def run(#{target}, x, a, blk)
          #{orig}
          #{orig}.to_s
          #{target} = #{orig}
        #{shorthand_lines}  #{orig} -1
          #{orig} *a
          #{orig} [1]
          #{orig} &blk
          #{orig} x
          #{orig} x do
            1
          end
          #{orig} if #{target}
          [1].tap { #{orig} }
        end
      RUBY

      mutations = Rbymtnts::Generator.for_mutators([mutator_name]).generate("lib/shadow.rb", source)
        .select { |m| m.replacement.include?(target) }
      expected_count = supports_shorthand ? 13 : 11
      assert_equal expected_count, mutations.size, "Unexpected mutation count for #{mutator_name}"

      mutations.each do |mutation|
        assert_includes mutation.replacement, "self.#{target}", "Expected `self.` for #{mutator_name} on line #{mutation.start_line}: #{mutation.replacement.inspect}"
        mutated = mutation.apply(source)
        parsed = Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION)
        assert parsed.success?, "Expected valid Ruby for #{mutator_name}:\n#{mutated}"

        matching_calls = []
        walk = ->(n) do
          if n.is_a?(Prism::CallNode) && n.name == target.to_sym && n.location.start_line == mutation.start_line
            matching_calls << n
          end
          n.compact_child_nodes.each(&walk)
        end
        walk.call(parsed.value)
        assert_equal 1, matching_calls.size, "Expected CallNode(:#{target}) on line #{mutation.start_line} for #{mutator_name}:\n#{mutated}"
        assert_instance_of Prism::SelfNode, matching_calls.first.receiver
      end
    end

    # Same-line assignment (`target = orig`) shadows the RHS even without a parameter declaration.
    cases.each do |mutator_name, orig, target, _supports_shorthand|
      source = "def run\n  #{target} = #{orig}\nend\n"
      mutations = Rbymtnts::Generator.for_mutators([mutator_name]).generate("lib/rhs.rb", source)
        .select { |m| m.replacement.include?(target) }
      assert_equal ["def run\n  #{target} = self.#{target}\nend\n"], mutations.map { |m| m.apply(source) },
        "Expected RHS self-qualification for #{mutator_name}"
      rhs = Prism.parse(mutations.first.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.body.body.first.value
      assert_instance_of Prism::CallNode, rhs
      assert_equal target.to_sym, rhs.name
    end

    # Outer block local definitions shadow calls inside nested blocks.
    cases.each do |mutator_name, orig, target, _supports_shorthand|
      source = "def run\n  #{target} = 1\n  [1].each { #{orig} }\nend\n"
      mutations = Rbymtnts::Generator.for_mutators([mutator_name]).generate("lib/outer.rb", source)
        .select { |m| m.replacement.include?(target) }
      assert_equal ["def run\n  #{target} = 1\n  [1].each { self.#{target} }\nend\n"], mutations.map { |m| m.apply(source) },
        "Expected outer-scope self-qualification for #{mutator_name}"
    end

    # RailsPersistence keeps FUSING_BYTE spacing both with and without an in-scope local variable.
    fusing_shadowed = "def run(save, cond)\n  save!if cond\n  save!!cond\nend\n"
    fusing_muts = Rbymtnts::Generator.for_mutators(["rails_persistence"]).generate("lib/fusing.rb", fusing_shadowed)
    assert_equal [
      replace_once(fusing_shadowed, "save!if cond", "self.save if cond"),
      replace_once(fusing_shadowed, "save!!cond", "self.save !cond")
    ], fusing_muts.map { |m| m.apply(fusing_shadowed) }

    # Multi-target mutators (cardinality_swap) qualify only the shadowed replacement name.
    partial_source = "def run(count)\n  size\n  { size: }\nend\n"
    partial_muts = Rbymtnts::Generator.for_mutators(["cardinality_swap"]).generate("lib/partial.rb", partial_source)
    assert_equal [
      replace_once(partial_source, "  size\n", "  self.count\n"),
      replace_once(partial_source, "  size\n", "  length\n"),
      replace_once(partial_source, "{ size: }", "{ size: self.count }"),
      replace_once(partial_source, "{ size: }", "{ size: length }")
    ], partial_muts.map { |m| m.apply(partial_source) }

    # Reusing one Generator across multiple files updates @lexical_index on every ProgramNode.
    cases.each do |mutator_name, orig, target, _supports_shorthand|
      generator = Rbymtnts::Generator.for_mutators([mutator_name])
      unshadowed_file = "def run\n  #{orig}\nend\n"
      shadowed_file = "def run(#{target})\n  #{orig}\nend\n"

      first_muts = generator.generate("lib/file1.rb", unshadowed_file).select { |m| m.replacement.include?(target) }
      second_muts = generator.generate("lib/file2.rb", shadowed_file).select { |m| m.replacement.include?(target) }
      third_muts = generator.generate("lib/file3.rb", unshadowed_file).select { |m| m.replacement.include?(target) }

      assert_equal [target], first_muts.map(&:replacement), "Unexpected first-file mutation for #{mutator_name}"
      assert_equal ["self.#{target}"], second_muts.map(&:replacement), "Unexpected second-file mutation for #{mutator_name}"
      assert_equal [target], third_muts.map(&:replacement), "Unexpected third-file mutation for #{mutator_name}"
    end
  end

  def test_call_name_swap_mutators_omit_self_when_not_shadowed_or_unambiguous
    cases = [
      ["method_call", "map", "each"],
      ["alias_swap", "map", "collect"],
      ["find_detect_swap", "find", "detect"],
      ["cardinality_swap", "size", "count"],
      ["rails_persistence", "save!", "save"]
    ]

    cases.each do |mutator_name, orig, target|
      source = <<~RUBY
        def run(xs, blk)
          #{orig}
          #{target} = 1
          xs.#{orig}
          self.#{orig}
          #{orig}()
          #{orig}(1)
          #{orig}(&blk)
          #{orig} { #{target} }
          #{orig} do
            #{target}
          end
        end
      RUBY

      mutations = Rbymtnts::Generator.for_mutators([mutator_name]).generate("lib/unshadowed.rb", source)
        .select { |m| m.replacement.include?(target) }
      assert_equal 8, mutations.size, "Unexpected mutation count for #{mutator_name}"
      mutations.each do |mutation|
        refute_includes mutation.replacement, "self.",
          "Did not expect `self.` for #{mutator_name} on line #{mutation.start_line}: #{mutation.replacement.inspect}"
        mutated = mutation.apply(source)
        parsed = Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION)
        assert parsed.success?, "Expected valid Ruby for #{mutator_name}:\n#{mutated}"
        calls_on_line = []
        walk = ->(n) do
          calls_on_line << n if n.is_a?(Prism::CallNode) && n.name == target.to_sym && n.location.start_line == mutation.start_line
          n.compact_child_nodes.each(&walk)
        end
        walk.call(parsed.value)
        assert_equal 1, calls_on_line.size, "Expected CallNode(:#{target}) on line #{mutation.start_line} for #{mutator_name}:\n#{mutated}"
      end
    end

    # Predicate names ending in `?` never receive `self.`.
    pred_source = "def run\n  any?\n  all?\n  blank?\n  present?\nend\n"
    pred_muts = Rbymtnts::Generator.for_mutators(["method_call"]).generate("lib/pred.rb", pred_source)
    assert_equal %w[all? any? present? blank?], pred_muts.map(&:replacement)
  end

  def test_call_name_swap_mutated_code_executes_private_methods_despite_shadowing_locals
    source = <<~RUBY
      def run(count, each, collect, detect, save)
        arg_call = size -1
        [
          size,
          { size: },
          size(-1),
          arg_call,
          map,
          find,
          save!
        ]
      end

      private

      def size(v = nil) = [:size, v]
      def count(v = nil) = [:count, v]
      def length(v = nil) = [:length, v]
      def map = :map
      def each = :each
      def collect = :collect
      def find = :find
      def detect = :detect
      def save! = :save!
      def save = :save
    RUBY

    eval_run = lambda do |code|
      result = nil
      _, warnings = capture_io { result = Class.new { class_eval(code) }.new.run(:local_count, :local_each, :local_collect, :local_detect, :local_save) }
      [result, warnings]
    end
    original, original_warnings = eval_run.call(source)
    assert_equal [[:size, nil], {size: [:size, nil]}, [:size, -1], [:size, -1], :map, :find, :save!], original

    mutator_expectations = [
      ["cardinality_swap", ->(m) { m.replacement == "self.count" && m.start_line == 2 }, [[:size, nil], {size: [:size, nil]}, [:size, -1], [:count, -1], :map, :find, :save!]],
      ["cardinality_swap", ->(m) { m.replacement == "self.count" && m.start_line == 4 }, [[:count, nil], {size: [:size, nil]}, [:size, -1], [:size, -1], :map, :find, :save!]],
      ["cardinality_swap", ->(m) { m.replacement == "size: self.count" && m.start_line == 5 }, [[:size, nil], {size: [:count, nil]}, [:size, -1], [:size, -1], :map, :find, :save!]],
      ["cardinality_swap", ->(m) { m.replacement == "count" && m.start_line == 6 }, [[:size, nil], {size: [:size, nil]}, [:count, -1], [:size, -1], :map, :find, :save!]],
      ["method_call", ->(m) { m.replacement == "self.each" }, [[:size, nil], {size: [:size, nil]}, [:size, -1], [:size, -1], :each, :find, :save!]],
      ["alias_swap", ->(m) { m.replacement == "self.collect" }, [[:size, nil], {size: [:size, nil]}, [:size, -1], [:size, -1], :collect, :find, :save!]],
      ["find_detect_swap", ->(m) { m.replacement == "self.detect" }, [[:size, nil], {size: [:size, nil]}, [:size, -1], [:size, -1], :map, :detect, :save!]],
      ["rails_persistence", ->(m) { m.replacement == "self.save" }, [[:size, nil], {size: [:size, nil]}, [:size, -1], [:size, -1], :map, :find, :save]]
    ]

    mutator_expectations.each do |mutator_name, matcher, expected|
      muts = Rbymtnts::Generator.for_mutators([mutator_name]).generate("lib/priv.rb", source)
      mutation = muts.find(&matcher)
      refute_nil mutation, "Expected matching mutation for #{mutator_name}"
      actual, warnings = eval_run.call(mutation.apply(source))
      assert_equal original_warnings, warnings
      assert_equal expected, actual, "Runtime mismatch for #{mutator_name} (#{mutation.replacement})"
    end
  end

  def test_lexical_scope_local_variable_defined_matches_prism_scoping_boundaries
    snippets = [
      # def parameter defaults and destructuring
      "def f(count = size); end",
      "def f(count: size); end",
      "def f(a = size, count = 1); end",
      "def f(a = size, count); end",
      "def f(a = size, *count); end",
      "def f(a = size, **count); end",
      "def f(a = size, &count); end",
      "def f(a: size, count: 1); end",
      "def f(count = 1, a: size); end",
      "def f(a = (count = 1), b = size); end",
      "def f((count, b)); size; end",
      "def f(a = size, (count, b)); end",
      "def f(count = size) = 1",
      # Assignment RHS and multi-assignment targets
      "count = size",
      "count += size",
      "count ||= size",
      "count &&= size",
      "a, count = size",
      "a[size], count = 1, 2",
      "count, a[size] = 1, 2",
      # MatchWriteNode
      "/(?<count>.)/ =~ size",
      "/(?<count>.)/ =~ str; size",
      "/(?<count>.)/ =~ str && size",
      "/(?<count>.)/ =~ str if size",
      "size if /(?<count>.)/ =~ str",
      # for loops
      "for count in size; end",
      "for count in xs; size; end",
      "for count in xs; end; size",
      "for a, count in size; end",
      "for obj.count in size; end",
      # BEGIN / END
      "BEGIN { count = 1 }; size",
      "count = 1; BEGIN { size }",
      "size; BEGIN { count = 1 }",
      "END { count = 1 }; size",
      "count = 1; END { size }",
      "size; END { count = 1 }",
      # Blocks, lambdas, block-local variables, and scope gates
      "count = 1; xs.each { size }",
      "xs.each { size }; count = 1",
      "xs.each { |count = size| }",
      "xs.each { |a = size; count| }",
      "count = 1; xs.each { |a = size; count| }",
      "xs.each { |; count| size }",
      "count = 1; -> { size }",
      "count = 1; def f; size; end",
      "count = 1; class A; size; end",
      "class A < (count = Object); size; end",
      "class A < (count = Object); end; size",
      "def (count = obj).f; size; end",
      "def (count = obj).f; end; size",
      # Conditionals, loops, rescue, pattern matching, defined?, heredocs
      "count = 1 if size",
      "size if (count = 1)",
      "begin; size; end while (count = 1)",
      "begin; count = 1; end while size",
      "count = 1 rescue size",
      "size rescue (count = 1)",
      "begin; rescue size => count; end",
      "begin; rescue => count; size; end",
      "begin; rescue => count; end; size",
      "case x; in count if size; end",
      "case x; in { count: }; size; end",
      "size => count",
      "x => count; size",
      "defined?(count = 1); size",
      "<<~A + (count = 1).to_s\n  \#{size}\nA\n",
      "count = 1; { size: }",
      "count = { size: }"
    ]

    find_node_at = ->(root, name, offset) do
      found = nil
      walk = ->(n) do
        if (n.is_a?(Prism::CallNode) || n.is_a?(Prism::LocalVariableReadNode)) && n.name == name && n.location.start_offset == offset
          found = n
        end
        n.compact_child_nodes.each(&walk) unless found
      end
      walk.call(root)
      found
    end

    snippets.each do |code|
      orig = Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION)
      assert orig.success?, "Fixture must parse: #{code.inspect}"
      idx = Rbymtnts::Mutators::LexicalScope::Index.build(orig.value)

      size_nodes = []
      walk = ->(n) do
        size_nodes << n if n.is_a?(Prism::CallNode) && n.name == :size
        n.compact_child_nodes.each(&walk)
      end
      walk.call(orig.value)
      refute_empty size_nodes, "Fixture must contain `size` call: #{code.inspect}"

      size_nodes.each do |size_node|
        loc = size_node.message_loc
        shorthand = code[loc.end_offset] == ":"
        mutated = if shorthand
          "#{code[0...loc.start_offset]}size: count#{code[(loc.end_offset + 1)..]}"
        else
          "#{code[0...loc.start_offset]}count#{code[loc.end_offset..]}"
        end
        target_offset = shorthand ? loc.start_offset + 6 : loc.start_offset
        mut_res = Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION)
        mut_node = find_node_at.call(mut_res.value, :count, target_offset)
        prism_defined = mut_node.is_a?(Prism::LocalVariableReadNode)
        assert_equal prism_defined, idx.local_variable_defined?(size_node, :count),
          "LexicalScope disagreed with Prism for #{code.inspect} (mutated: #{mutated.inspect})"
      end
    end

    # A definition node itself is not preceded by its own definition, and unknown nodes return false.
    prog = Prism.parse("count = 1\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    write_node = prog.statements.body.first
    idx = Rbymtnts::Mutators::LexicalScope::Index.build(prog)
    refute idx.local_variable_defined?(write_node, :count)

    other_node = Prism.parse("size\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    refute idx.local_variable_defined?(other_node, :count)
  end

  def test_generator_resolve_prism_version_falls_back_when_versions_are_unsupported
    with_prism_parse_success_stub = lambda do |accepted, &block|
      original = Prism.method(:parse_success?)
      Prism.singleton_class.send(:remove_method, :parse_success?)
      Prism.define_singleton_method(:parse_success?) do |_source, version: nil, **_kwargs|
        raise ArgumentError, "invalid version: #{version}" unless accepted.include?(version)

        true
      end
      block.call
    ensure
      if original
        Prism.singleton_class.send(:remove_method, :parse_success?) if Prism.singleton_class.method_defined?(:parse_success?, false)
        Prism.define_singleton_method(:parse_success?, original)
      end
    end

    with_prism_parse_success_stub.call(["current", "3.4", "latest"]) do
      assert_equal "current", Rbymtnts::Generator.resolve_prism_version("3.4.10")
    end
    with_prism_parse_success_stub.call(["3.4", "latest"]) do
      assert_equal "3.4", Rbymtnts::Generator.resolve_prism_version("3.4.10")
    end
    with_prism_parse_success_stub.call(["latest"]) do
      assert_equal "latest", Rbymtnts::Generator.resolve_prism_version("4.0.10")
    end
  end

  def test_rails_association_dependent_is_optional_and_rails_normalizes_removal_is_default
    default_names = Rbymtnts::Generator.default_mutators.map(&:name)
    refute_includes default_names, "rails_association_dependent"
    assert_includes default_names, "rails_normalizes_removal"
    assert_equal(
      %w[rails_association_dependent rails_normalizes_removal],
      Rbymtnts::Mutators.build(%w[rails_association_dependent rails_normalizes_removal]).map(&:name)
    )

    source = <<~RUBY
      class Account < ApplicationRecord
        has_many :webhooks, dependent: :destroy
        normalizes :username, with: ->(u) { u.squish }
      end
    RUBY

    default_mutators_hit = Rbymtnts::Generator.new.generate("app/models/account.rb", source).map(&:mutator)
    refute_includes default_mutators_hit, "rails_association_dependent"
    assert_includes default_mutators_hit, "rails_normalizes_removal"

    selected = Rbymtnts::Generator.for_mutators(%w[rails_association_dependent rails_normalizes_removal])
      .generate("app/models/account.rb", source)
    assert_equal(
      [
        ["rails_association_dependent", ", dependent: :destroy", ""],
        ["rails_association_dependent", ":destroy", ":delete_all"],
        ["rails_association_dependent", ":destroy", ":nullify"],
        ["rails_normalizes_removal", "normalizes :username, with: ->(u) { u.squish }", ""]
      ],
      selected.map { |m| [m.mutator, m.original, m.replacement] }
    )
    selected.each { |m| assert_nil m.method_scope }
  end

  def test_rails_association_dependent_removes_and_replaces_valid_dependent_options_across_models_and_concerns
    source = <<~RUBY
      class Account < ApplicationRecord
        has_many :posts, dependent: :destroy
        has_many :audit_logs, dependent: :delete_all, inverse_of: :account
        has_many :exports, inverse_of: :account, dependent: :nullify
        has_many :invoices, dependent: :restrict_with_exception
        has_many :subscriptions, dependent: :restrict_with_error
        has_many :archives, dependent: :destroy_async
        has_many :active_posts, -> { where(active: true) }, dependent: :destroy, class_name: "Post"
        has_many :scoped_splat, -> { all }, *EXTRA_SCOPE, dependent: :delete_all
        has_many :extended_posts, dependent: :destroy do
          def recent = limit(5)
        end
        has_many :forwarded_posts, dependent: :destroy, &POST_EXT
        has_many(
          :parenthesized_posts,
          dependent: :destroy, # keep line
        )
        has_many :multiline_posts,
          dependent: :destroy # keep trailing comment

        has_one :profile, dependent: :destroy
        has_one :token, dependent: :delete
        has_one :avatar, dependent: :nullify
        has_one :ledger, dependent: :restrict_with_exception
        has_one :contract, dependent: :restrict_with_error
        has_one :snapshot, dependent: :destroy_async
        has_one :notification, as: :activity, dependent: :destroy

        belongs_to :organization, dependent: :destroy, optional: true
        belongs_to :creator, :dependent => :delete
        belongs_to :tenant, "dependent": :"destroy_async"
        has_many :tight_percent, dependent:%s(destroy)
        has_many :tight_do, dependent: :"destroy"do
          def active = self
        end
      rescue NameError
        belongs_to :fallback_owner, dependent: %s(destroy)
      ensure
        belongs_to :cleanup_owner, dependent: :'delete'
      end

      class EnsureBoundaryAccount < ApplicationRecord
        has_many :tight_ensure, dependent: :"destroy"ensure
        nil
      end

      class LegacyAccount < ::ActiveRecord::Base
        has_one :card, dependent: :delete
      end

      module Followable
        extend ActiveSupport::Concern

        included do
          has_many :follows, dependent: :destroy, foreign_key: :target_account_id
        end
      end

      module BracedFollowable
        extend ::ActiveSupport::Concern
        included { belongs_to :parent_follow, dependent: :destroy }
      end

      define_method(:build_ephemeral_model) do
        class EphemeralRecord < ApplicationRecord
          has_one :session, dependent: :delete
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_association_dependent]).generate("app/models/account.rb", source)
    expected = [
      ["has_many :posts, dependent: :destroy", "has_many :posts"],
      ["has_many :posts, dependent: :destroy", "has_many :posts, dependent: :delete_all"],
      ["has_many :posts, dependent: :destroy", "has_many :posts, dependent: :nullify"],

      ["has_many :audit_logs, dependent: :delete_all, inverse_of: :account", "has_many :audit_logs, inverse_of: :account"],
      ["has_many :audit_logs, dependent: :delete_all, inverse_of: :account", "has_many :audit_logs, dependent: :destroy, inverse_of: :account"],
      ["has_many :audit_logs, dependent: :delete_all, inverse_of: :account", "has_many :audit_logs, dependent: :nullify, inverse_of: :account"],

      ["has_many :exports, inverse_of: :account, dependent: :nullify", "has_many :exports, inverse_of: :account"],
      ["has_many :exports, inverse_of: :account, dependent: :nullify", "has_many :exports, inverse_of: :account, dependent: :destroy"],
      ["has_many :exports, inverse_of: :account, dependent: :nullify", "has_many :exports, inverse_of: :account, dependent: :delete_all"],

      ["has_many :invoices, dependent: :restrict_with_exception", "has_many :invoices"],
      ["has_many :invoices, dependent: :restrict_with_exception", "has_many :invoices, dependent: :restrict_with_error"],
      ["has_many :invoices, dependent: :restrict_with_exception", "has_many :invoices, dependent: :destroy"],

      ["has_many :subscriptions, dependent: :restrict_with_error", "has_many :subscriptions"],
      ["has_many :subscriptions, dependent: :restrict_with_error", "has_many :subscriptions, dependent: :restrict_with_exception"],
      ["has_many :subscriptions, dependent: :restrict_with_error", "has_many :subscriptions, dependent: :destroy"],

      ["has_many :archives, dependent: :destroy_async", "has_many :archives"],
      ["has_many :archives, dependent: :destroy_async", "has_many :archives, dependent: :destroy"],
      ["has_many :archives, dependent: :destroy_async", "has_many :archives, dependent: :nullify"],

      ['has_many :active_posts, -> { where(active: true) }, dependent: :destroy, class_name: "Post"', 'has_many :active_posts, -> { where(active: true) }, class_name: "Post"'],
      ['has_many :active_posts, -> { where(active: true) }, dependent: :destroy, class_name: "Post"', 'has_many :active_posts, -> { where(active: true) }, dependent: :delete_all, class_name: "Post"'],
      ['has_many :active_posts, -> { where(active: true) }, dependent: :destroy, class_name: "Post"', 'has_many :active_posts, -> { where(active: true) }, dependent: :nullify, class_name: "Post"'],

      ["has_many :scoped_splat, -> { all }, *EXTRA_SCOPE, dependent: :delete_all", "has_many :scoped_splat, -> { all }, *EXTRA_SCOPE"],
      ["has_many :scoped_splat, -> { all }, *EXTRA_SCOPE, dependent: :delete_all", "has_many :scoped_splat, -> { all }, *EXTRA_SCOPE, dependent: :destroy"],
      ["has_many :scoped_splat, -> { all }, *EXTRA_SCOPE, dependent: :delete_all", "has_many :scoped_splat, -> { all }, *EXTRA_SCOPE, dependent: :nullify"],

      ["has_many :extended_posts, dependent: :destroy do", "has_many :extended_posts do"],
      ["has_many :extended_posts, dependent: :destroy do", "has_many :extended_posts, dependent: :delete_all do"],
      ["has_many :extended_posts, dependent: :destroy do", "has_many :extended_posts, dependent: :nullify do"],

      ["has_many :forwarded_posts, dependent: :destroy, &POST_EXT", "has_many :forwarded_posts, &POST_EXT"],
      ["has_many :forwarded_posts, dependent: :destroy, &POST_EXT", "has_many :forwarded_posts, dependent: :delete_all, &POST_EXT"],
      ["has_many :forwarded_posts, dependent: :destroy, &POST_EXT", "has_many :forwarded_posts, dependent: :nullify, &POST_EXT"],

      ["    :parenthesized_posts,\n    dependent: :destroy, # keep line\n", "    :parenthesized_posts,\n     # keep line\n"],
      ["    dependent: :destroy, # keep line\n", "    dependent: :delete_all, # keep line\n"],
      ["    dependent: :destroy, # keep line\n", "    dependent: :nullify, # keep line\n"],

      ["  has_many :multiline_posts,\n    dependent: :destroy # keep trailing comment\n", "  has_many :multiline_posts\n     # keep trailing comment\n"],
      ["    dependent: :destroy # keep trailing comment\n", "    dependent: :delete_all # keep trailing comment\n"],
      ["    dependent: :destroy # keep trailing comment\n", "    dependent: :nullify # keep trailing comment\n"],

      ["has_one :profile, dependent: :destroy", "has_one :profile"],
      ["has_one :profile, dependent: :destroy", "has_one :profile, dependent: :delete"],
      ["has_one :profile, dependent: :destroy", "has_one :profile, dependent: :nullify"],

      ["has_one :token, dependent: :delete", "has_one :token"],
      ["has_one :token, dependent: :delete", "has_one :token, dependent: :destroy"],
      ["has_one :token, dependent: :delete", "has_one :token, dependent: :nullify"],

      ["has_one :avatar, dependent: :nullify", "has_one :avatar"],
      ["has_one :avatar, dependent: :nullify", "has_one :avatar, dependent: :destroy"],
      ["has_one :avatar, dependent: :nullify", "has_one :avatar, dependent: :delete"],

      ["has_one :ledger, dependent: :restrict_with_exception", "has_one :ledger"],
      ["has_one :ledger, dependent: :restrict_with_exception", "has_one :ledger, dependent: :restrict_with_error"],
      ["has_one :ledger, dependent: :restrict_with_exception", "has_one :ledger, dependent: :destroy"],

      ["has_one :contract, dependent: :restrict_with_error", "has_one :contract"],
      ["has_one :contract, dependent: :restrict_with_error", "has_one :contract, dependent: :restrict_with_exception"],
      ["has_one :contract, dependent: :restrict_with_error", "has_one :contract, dependent: :destroy"],

      ["has_one :snapshot, dependent: :destroy_async", "has_one :snapshot"],
      ["has_one :snapshot, dependent: :destroy_async", "has_one :snapshot, dependent: :destroy"],
      ["has_one :snapshot, dependent: :destroy_async", "has_one :snapshot, dependent: :nullify"],

      ["has_one :notification, as: :activity, dependent: :destroy", "has_one :notification, as: :activity"],
      ["has_one :notification, as: :activity, dependent: :destroy", "has_one :notification, as: :activity, dependent: :delete"],
      ["has_one :notification, as: :activity, dependent: :destroy", "has_one :notification, as: :activity, dependent: :nullify"],

      ["belongs_to :organization, dependent: :destroy, optional: true", "belongs_to :organization, optional: true"],
      ["belongs_to :organization, dependent: :destroy, optional: true", "belongs_to :organization, dependent: :delete, optional: true"],

      ["belongs_to :creator, :dependent => :delete", "belongs_to :creator"],
      ["belongs_to :creator, :dependent => :delete", "belongs_to :creator, :dependent => :destroy"],

      ['belongs_to :tenant, "dependent": :"destroy_async"', "belongs_to :tenant"],
      ['belongs_to :tenant, "dependent": :"destroy_async"', 'belongs_to :tenant, "dependent": :"destroy"'],
      ['belongs_to :tenant, "dependent": :"destroy_async"', 'belongs_to :tenant, "dependent": :"delete"'],

      ["has_many :tight_percent, dependent:%s(destroy)", "has_many :tight_percent"],
      ["has_many :tight_percent, dependent:%s(destroy)", "has_many :tight_percent, dependent:%s(delete_all)"],
      ["has_many :tight_percent, dependent:%s(destroy)", "has_many :tight_percent, dependent:%s(nullify)"],

      ['has_many :tight_do, dependent: :"destroy"do', "has_many :tight_do do"],
      ['has_many :tight_do, dependent: :"destroy"do', 'has_many :tight_do, dependent: :"delete_all"do'],
      ['has_many :tight_do, dependent: :"destroy"do', 'has_many :tight_do, dependent: :"nullify"do'],

      ["belongs_to :fallback_owner, dependent: %s(destroy)", "belongs_to :fallback_owner"],
      ["belongs_to :fallback_owner, dependent: %s(destroy)", "belongs_to :fallback_owner, dependent: %s(delete)"],

      ["belongs_to :cleanup_owner, dependent: :'delete'", "belongs_to :cleanup_owner"],
      ["belongs_to :cleanup_owner, dependent: :'delete'", "belongs_to :cleanup_owner, dependent: :'destroy'"],

      ['has_many :tight_ensure, dependent: :"destroy"ensure', "has_many :tight_ensure ensure"],
      ['has_many :tight_ensure, dependent: :"destroy"ensure', 'has_many :tight_ensure, dependent: :"delete_all"ensure'],
      ['has_many :tight_ensure, dependent: :"destroy"ensure', 'has_many :tight_ensure, dependent: :"nullify"ensure'],

      ["has_one :card, dependent: :delete", "has_one :card"],
      ["has_one :card, dependent: :delete", "has_one :card, dependent: :destroy"],
      ["has_one :card, dependent: :delete", "has_one :card, dependent: :nullify"],

      ["has_many :follows, dependent: :destroy, foreign_key: :target_account_id", "has_many :follows, foreign_key: :target_account_id"],
      ["has_many :follows, dependent: :destroy, foreign_key: :target_account_id", "has_many :follows, dependent: :delete_all, foreign_key: :target_account_id"],
      ["has_many :follows, dependent: :destroy, foreign_key: :target_account_id", "has_many :follows, dependent: :nullify, foreign_key: :target_account_id"],

      ["belongs_to :parent_follow, dependent: :destroy", "belongs_to :parent_follow"],
      ["belongs_to :parent_follow, dependent: :destroy", "belongs_to :parent_follow, dependent: :delete"],

      ["has_one :session, dependent: :delete", "has_one :session"],
      ["has_one :session, dependent: :delete", "has_one :session, dependent: :destroy"],
      ["has_one :session, dependent: :delete", "has_one :session, dependent: :nullify"]
    ]

    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }
    mutations.each do |mutation|
      assert_equal "rails_association_dependent", mutation.mutator
      assert_nil mutation.method_scope
      refute_equal ":destroy_async", mutation.replacement
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
  end

  def test_rails_association_dependent_skips_other_options_invalid_values_serializers_and_non_model_contexts
    serializer_source = <<~RUBY
      class AccountSerializer < ActiveModel::Serializer
        has_many :statuses, dependent: :destroy
        has_one :moved_to_account, dependent: :destroy
        belongs_to :domain_block, dependent: :destroy
        attributes :id, :username
      end

      class REST::StatusSerializer < REST::BaseSerializer
        has_many :media_attachments, dependent: :destroy
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_association_dependent])
    assert_empty generator.generate("app/serializers/account_serializer.rb", serializer_source)

    source = <<~RUBY
      class Account < ApplicationRecord
        has_many :posts, inverse_of: :account, class_name: "Post", foreign_key: :author_id
        has_many :tags, through: :taggings, source: :tag
        belongs_to :report, optional: true, counter_cache: true, touch: true
        has_one :address, as: :addressable

        has_many :kept_nil, dependent: nil
        has_many :kept_false, dependent: false
        has_many :invalid_bool, dependent: true
        has_many :invalid_str, dependent: "destroy"
        has_many :dynamic_val, dependent: STRATEGY
        has_many :wrong_for_many, dependent: :delete
        has_one :wrong_for_one, dependent: :delete_all
        belongs_to :wrong_nullify, dependent: :nullify
        belongs_to :wrong_delete_all, dependent: :delete_all
        belongs_to :wrong_restrict, dependent: :restrict_with_exception
        has_many :unknown_sym, dependent: :cascade
        has_one :async_with_guard, dependent: :destroy_async, ensuring_owner_was: :active?
        has_many :async_with_leading_guard, ensuring_owner_was: :active?, dependent: :destroy_async
        belongs_to :async_with_rocket_guard, dependent: :destroy_async, :ensuring_owner_was => :active?

        has_and_belongs_to_many :roles, dependent: :destroy
        has_many_attached :files, dependent: :destroy
        attribute :flag, :boolean, default: true
        serialize :preferences, coder: JSON

        has_many
        has_many()
        has_many :no_keywords
        has_many(:braced_hash, { dependent: :destroy })
        has_many dependent: :destroy
        has_many({ bad: 1 }, dependent: :destroy)
        has_many :too, :many, :args, dependent: :destroy
        has_many :string_key, "dependent" => :destroy, inverse_of: :account
        has_many :interp_key, :"depen\#{suffix}" => :destroy
        has_many :splat_only, **ASSOC_OPTS

        self.has_many :with_self, dependent: :destroy
        Account.has_many :with_const, dependent: :destroy
        assigned = has_many :assigned_assoc, dependent: :destroy
        has_many :conditional_assoc, dependent: :destroy if Rails.env.production?

        with_options dependent: :destroy do
          has_many :inside_with_options, dependent: :destroy
        end

        def setup_associations
          has_many :inside_method, dependent: :destroy
        end

        class << self
          has_many :inside_singleton, dependent: :destroy
        end

        class NestedPlain
          has_many :inside_nested, dependent: :destroy
        end
      end

      class PostsController < ApplicationController
        has_many :in_controller, dependent: :destroy
      end

      class CustomModel < BaseRecord
        has_many :in_custom_base, dependent: :destroy
      end

      class SubAccount < Account
        has_many :in_subclass, dependent: :destroy
      end

      class FormObject
        include ActiveModel::Model
        has_many :in_form, dependent: :destroy
      end

      module Trackable
        extend ActiveSupport::Concern
        has_many :in_module_body, dependent: :destroy

        class_methods do
          has_many :in_class_methods, dependent: :destroy
        end

        included(base) do
          has_many :in_included_with_arg, dependent: :destroy
        end
      end

      module NotAConcern
        included do
          has_many :in_plain_module, dependent: :destroy
        end
      end

      has_many :at_top_level, dependent: :destroy
    RUBY

    assert_empty generator.generate("app/models/account.rb", source)
  end

  def test_rails_association_dependent_handles_heredoc_overlaps_bom_crlf_and_non_utf8_encodings
    heredoc_source = <<~RUBY
      class Account < ApplicationRecord
        note(<<~DOC); has_many :across_gap,
          gap body
        DOC
          dependent: :destroy do
          end
        note(<<~DOC); has_many :across_pair, dependent:
          pair body
        DOC
          :destroy
        later_doc = <<~DOC
          later body
        DOC
        note(<<~DOC); has_many :across_symbol, dependent: :"des\\
          symbol body
        DOC
      troy"
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_association_dependent])
    heredoc_mutations = generator.generate("app/models/account.rb", heredoc_source)
    assert_equal(
      [
        [5, ":destroy", ":delete_all"],
        [5, ":destroy", ":nullify"],
        [10, ":destroy", ":delete_all"],
        [10, ":destroy", ":nullify"]
      ],
      heredoc_mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    heredoc_mutations.each do |mutation|
      assert Prism.parse(mutation.apply(heredoc_source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end

    crlf_source = [
      "\xEF\xBB\xBFclass Account口座 < ApplicationRecord",
      "  has_many :明細, dependent: :destroy # 連動削除",
      "end"
    ].map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = generator.generate("app/models/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, ", dependent: :destroy #".b, " #".b),
        replace_once(crlf_source, "dependent: :destroy #".b, "dependent: :delete_all #".b),
        replace_once(crlf_source, "dependent: :destroy #".b, "dependent: :nullify #".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      module Archivable保管
        extend ActiveSupport::Concern
        included do
          belongs_to :親口座, dependent: :destroy # 親削除
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("app/models/concerns/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, ", dependent: :destroy #".encode("EUC-JP").b, " #".encode("EUC-JP").b),
        replace_once(euc_source.b, "dependent: :destroy #".encode("EUC-JP").b, "dependent: :delete #".encode("EUC-JP").b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_rails_normalizes_removal_removes_normalizes_declarations_in_models_and_concerns
    source = <<~RUBY
      class Account < ApplicationRecord
        normalizes :username, with: ->(u) { trimmed = u.squish; trimmed.downcase }
        normalizes :email, :recovery_email, with: ->(e) { e.strip.downcase }, apply_to_nil: true
        normalizes :phone, "with": PhoneNormalizer
        normalizes :domain, :with => :downcase.to_proc
        normalizes(:handle, with:)
        normalizes(*TEXT_COLUMNS, with: ->(v) { v.strip })
        normalizes :slug, **SLUG_NORMALIZATION
        normalizes :tag, :"wi\#{KEY_SUFFIX}" => ->(t) { t.strip }
        normalizes(
          :bio,
          with: ->(b) { b.strip } # keep bio clean
        )
        normalizes :a, with: f; normalizes :b, with: g # pair
      rescue NameError
        normalizes :fallback_code, with: ->(c) { c.upcase }
      end

      class LegacyAccount < ::ActiveRecord::Base
        normalizes :legacy_login, with: ->(v) { v.strip }
      end

      module Normalizable
        extend ActiveSupport::Concern

        included do
          normalizes :display_name, with: ->(n) { n.squish }
        end
      end

      module BracedNormalizable
        extend ::ActiveSupport::Concern
        included { normalizes :code, with: ->(c) { c.strip } }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_normalizes_removal]).generate("app/models/account.rb", source)
    expected = [
      [2, "normalizes :username, with: ->(u) { trimmed = u.squish; trimmed.downcase }"],
      [3, "normalizes :email, :recovery_email, with: ->(e) { e.strip.downcase }, apply_to_nil: true"],
      [4, 'normalizes :phone, "with": PhoneNormalizer'],
      [5, "normalizes :domain, :with => :downcase.to_proc"],
      [6, "normalizes(:handle, with:)"],
      [7, "normalizes(*TEXT_COLUMNS, with: ->(v) { v.strip })"],
      [8, "normalizes :slug, **SLUG_NORMALIZATION"],
      [9, "normalizes :tag, :\"wi\#{KEY_SUFFIX}\" => ->(t) { t.strip }"],
      [10, "normalizes(\n    :bio,\n    with: ->(b) { b.strip } # keep bio clean\n  )"],
      [14, "normalizes :a, with: f"],
      [14, "normalizes :b, with: g"],
      [16, "normalizes :fallback_code, with: ->(c) { c.upcase }"],
      [20, "normalizes :legacy_login, with: ->(v) { v.strip }"],
      [27, "normalizes :display_name, with: ->(n) { n.squish }"],
      [33, "normalizes :code, with: ->(c) { c.strip }"]
    ]

    assert_equal expected, mutations.map { |m| [m.start_line, m.original] }
    mutations.each do |mutation|
      assert_equal "rails_normalizes_removal", mutation.mutator
      assert_equal "", mutation.replacement
      assert_nil mutation.method_scope
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
  end

  # Which declaration each ActiveModel module defines was checked against activemodel 8.1.
  def test_rails_normalizes_removal_and_symbol_literal_recognize_attributes_and_normalizes_by_the_included_active_model_modules
    normalization = "normalizes :email, (:phone), %i[fax], with: :strip.to_proc"
    removal = Rbymtnts::Generator.for_mutators(["rails_normalizes_removal"])
    symbols = Rbymtnts::Generator.for_mutators(["symbol_literal"])

    {
      "ActiveModel::Attributes" => %w[attribute],
      "::ActiveModel::Attributes" => %w[attribute],
      "ActiveModel::Attributes::Normalization" => %w[normalizes],
      "::ActiveModel::Attributes::Normalization" => %w[normalizes],
      "ActiveModel::Attributes, ActiveModel::Attributes::Normalization" => %w[attribute normalizes],
      "ActiveModel::Model" => [],
      "ActiveModel::Validations::Callbacks" => [],
      "Attributes::Normalization" => [],
      "Lib::ActiveModel::Attributes" => [],
      "Comparable" => []
    }.each do |modules, provided|
      source = <<~RUBY
        class SignupForm < BaseForm
          include #{modules}
          attribute :age, :integer, default: :unknown
          #{normalization}
          normalizes :without_with
        end
      RUBY

      removed = removal.generate("app/forms/signup_form.rb", source).map { |m| [m.original, m.replacement] }
      assert_equal provided.include?("normalizes") ? [[normalization, ""]] : [], removed, modules

      names = {"attribute" => %w[:age], "normalizes" => %w[:email :phone fax :without_with]}
      expected = %w[:age :integer :unknown :email :phone fax :strip :without_with] - names.values_at(*provided).flatten
      assert_equal expected, symbols.generate("app/forms/signup_form.rb", source).map(&:original), modules
    end
  end

  def test_rails_normalizes_removal_skips_non_models_methods_invalid_shapes_locals_defs_and_heredoc_overlaps
    source = <<~RUBY
      class Account < ApplicationRecord
        normalizes :valid_control, with: ->(v) { v.strip }

        normalizes
        normalizes()
        normalizes :missing_with
        normalizes :missing_with_opt, apply_to_nil: true
        normalizes with: ->(v) { v.strip }
        normalizes({ bad: 1 }, with: ->(v) { v.strip })
        normalizes(:braced_options, { with: ->(v) { v.strip } })
        normalizes :string_with_key, "with" => ->(v) { v.strip }, apply_to_nil: true
        normalizes :block_only do |v|
          v.strip
        end
        normalizes def defined_only = nil

        attribute :include_statuses, :boolean, default: true
        serialize :settings, coder: JSON
        encrypts :secret_token
        normalize :wrong_singular, with: ->(v) { v.strip }

        self.normalizes :with_self, with: ->(v) { v.strip }
        Account.normalizes :with_const, with: ->(v) { v.strip }
        saved = normalizes :assigned, with: ->(v) { v.strip }
        normalizes :conditional_norm, with: ->(v) { v.strip } if Rails.env.production?

        normalizes :captures_local, with: (stripper = ->(v) { v.strip })
        normalizes :reuses_local, with: stripper
        normalizes :defines_helper, with: (def self.clean(v) = v.strip; method(:clean))
        normalizes :heredoc_outside, with: ->(v) { v.delete_prefix(<<~PREFIX) }
          tmp_
        PREFIX
        tag(<<~DOC); normalizes(
          doc
        DOC
          :after_heredoc_opener,
          with: ->(v) { v.strip }
        )

        with_options apply_to_nil: true do
          normalizes :in_with_options, with: ->(v) { v.strip }
        end

        def normalize_input
          normalizes :in_instance_method, with: ->(v) { v.strip }
        end

        def self.configure_normalization
          normalizes :in_class_method, with: ->(v) { v.strip }
        end

        class << self
          normalizes :in_singleton_class, with: ->(v) { v.strip }
        end

        class InnerClass
          normalizes :in_inner_class, with: ->(v) { v.strip }
        end
      end

      class AccountSerializer < ActiveModel::Serializer
        normalizes :in_serializer, with: ->(v) { v.strip }
      end

      class SignupForm
        include ActiveModel::Model
        normalizes :in_active_model, with: ->(v) { v.strip }
      end

      class PostsController < ApplicationController
        normalizes :in_controller, with: ->(v) { v.strip }
      end

      class CustomRecord < BaseRecord
        normalizes :in_custom_base, with: ->(v) { v.strip }
      end

      class SubAccount < Account
        normalizes :in_subclass, with: ->(v) { v.strip }
      end

      module Normalizable
        extend ActiveSupport::Concern
        normalizes :in_module_body, with: ->(v) { v.strip }

        class_methods do
          normalizes :in_class_methods, with: ->(v) { v.strip }
        end

        included(base) do
          normalizes :in_included_with_arg, with: ->(v) { v.strip }
        end

        included do
          normalizes :concern_control, with: ->(v) { v.strip }
          def helper_in_concern
            normalizes :in_concern_method, with: ->(v) { v.strip }
          end
        end
      end

      module PlainModule
        included do
          normalizes :in_plain_module, with: ->(v) { v.strip }
        end
      end

      normalizes :at_top_level, with: ->(v) { v.strip }
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_normalizes_removal])
    mutations = generator.generate("app/models/account.rb", source)
    assert_equal(
      [
        [2, "normalizes :valid_control, with: ->(v) { v.strip }"],
        [28, "normalizes :reuses_local, with: stripper"],
        [95, "normalizes :concern_control, with: ->(v) { v.strip }"]
      ],
      mutations.map { |m| [m.start_line, m.original] }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      class Account口座 < ApplicationRecord
        normalizes :表示名, with: ->(名) { 名.strip } # 正規化
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("app/models/euc.rb", euc_source) }
    assert_equal(
      [replace_once(euc_source.b, "normalizes :表示名, with: ->(名) { 名.strip } #".encode("EUC-JP").b, " #".encode("EUC-JP").b)],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_logical_side_removal_removes_left_and_right_sides_for_all_logical_operators
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "logical_side_removal"
    assert_equal ["logical_side_removal"], Rbymtnts::Mutators.build(["logical_side_removal"]).map(&:name)

    standalone_prog = Prism.parse("alpha && beta\n").value
    standalone = standalone_prog.statements.body.first
    direct_mutator = Rbymtnts::Mutators::LogicalSideRemoval.new
    assert_equal [], direct_mutator.mutate(standalone)
    assert_equal [], direct_mutator.mutate(Prism.parse("42\n").value.statements.body.first)
    assert_equal [], direct_mutator.mutate(standalone_prog)
    assert_equal [["alpha && beta", "alpha"], ["alpha && beta", "beta"]],
      direct_mutator.mutate(standalone).map { |loc, rep| [loc.slice, rep] }

    crossed_prog = Prism.parse("wrap(<<~DOC, a &&\n  body\nDOC\n  b)\n").value
    crossed_and = crossed_prog.statements.body.first.arguments.arguments.last
    assert_equal [], direct_mutator.mutate(crossed_prog)
    assert_equal [], direct_mutator.mutate(crossed_and)

    void_prog = Prism.parse("if a and return b then 1 end\n").value
    void_and = void_prog.statements.body.first.predicate
    assert_equal [], direct_mutator.mutate(void_prog)
    assert_equal [["a and return b", "a"]], direct_mutator.mutate(void_and).map { |loc, rep| [loc.slice, rep] }

    source = <<~RUBY
      class Policy
        BOOT_READY = env_ok? && config_ok?

        def allow_and?(a, b)
          a && b
        end

        def allow_or?(a, b)
          a || b
        end

        def keyword_and(a, b)
          a and b
        end

        def keyword_or(a, b)
          a or b
        end

        def chain(a, b, c)
          a &&
            # middle comment
            b || c
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["logical_side_removal"]).generate("lib/policy.rb", source)
    expected = [
      [2, nil, "env_ok? && config_ok?", "env_ok?"],
      [2, nil, "env_ok? && config_ok?", "config_ok?"],
      [5, "Policy#allow_and?", "a && b", "a"],
      [5, "Policy#allow_and?", "a && b", "b"],
      [9, "Policy#allow_or?", "a || b", "a"],
      [9, "Policy#allow_or?", "a || b", "b"],
      [13, "Policy#keyword_and", "a and b", "a"],
      [13, "Policy#keyword_and", "a and b", "b"],
      [17, "Policy#keyword_or", "a or b", "a"],
      [17, "Policy#keyword_or", "a or b", "b"],
      [21, "Policy#chain", "a &&\n      # middle comment\n      b || c", "a &&\n      # middle comment\n      b"],
      [21, "Policy#chain", "a &&\n      # middle comment\n      b || c", "c"],
      [21, "Policy#chain", "a &&\n      # middle comment\n      b", "a"],
      [21, "Policy#chain", "a &&\n      # middle comment\n      b", "b"]
    ]
    assert_equal expected, mutations.map { |m| [m.start_line, m.method_scope, m.original, m.replacement] }
    mutations.each do |mutation|
      assert_equal "logical_side_removal", mutation.mutator
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end
  end

  def test_logical_side_removal_preserves_precedence_and_token_boundaries_with_parentheses
    source = <<~RUBY
      class PrecedenceCases
        attr_accessor :saved, :target_record

        def grouped(a, b, c)
          (a || b) && c
        end

        def negated(a, b)
          !(a && b)
        end

        def rescue_assign(a, b)
          x = a.call and b.call rescue :recovered
        end

        def rescue_setter(a, b)
          self.saved = a.call and b.call rescue :recovered
        end

        def rescue_op_assign(a, b)
          x = 1
          x += a or b rescue :recovered
        end

        def local_shadow_call(a, b)
          tag = 10
          c1 = tag(a && -b)
          tag a && -b
          tag a && +b
          c2 = tag a && [b]
          [c1, c2, tag]
        end

        def hash_and_range_calls(a, b, c)
          wrap a && {k: 1}
          wrap a && {b => 1}, 2
          r1 = not(a && {k: 1})
          r2 = (not a && {k: 1})
          r3 = defined? a && {k: 1}
          r4 = wrap a && ..c
          [r1, r2, r3, r4]
        end

        def range_boundaries(a, b, c, z)
          [
            1..a && ..c,
            1..a && ...c,
            a.. && b || z,
            a... && b..10,
            (a.. && b rescue nil)
          ]
        end

        def tight_tokens(a, b, c, d)
          r1 = if(a)&& b; 1; end
          r2 = if a &&(b)then 2 end
          r3 = (a &&(b)rescue 3)
          r4 = (a &&(b)and c)
          r5 = (a &&(b)in Integer)
          return(a)&& b || [r1, r2, r3, r4, r5]
        end

        def void_sides(a, b)
          v1 = if a and return b then 1 end
          v2 = if a and 1 => _y then 1 end
          [v1, v2]
        end

        def rescue_call_receiver_setter(a, b)
          target_record.saved = a.call and b.call rescue :recovered
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["logical_side_removal"]).generate("lib/precedence.rb", source)
    by_line = mutations.group_by(&:start_line).transform_values { |ms| ms.map { |m| [m.original, m.replacement] } }

    assert_equal [["(a || b) && c", "(a || b)"], ["(a || b) && c", "c"], ["a || b", "a"], ["a || b", "b"]], by_line[5]
    assert_equal [["a && b", "a"], ["a && b", "b"]], by_line[9]
    assert_equal [["x = a.call and b.call", "(x = a.call)"], ["x = a.call and b.call", "b.call"]], by_line[13]
    assert_equal [["self.saved = a.call and b.call", "(self.saved = a.call)"], ["self.saved = a.call and b.call", "b.call"]], by_line[17]
    assert_equal [["x += a or b", "(x += a)"], ["x += a or b", "b"]], by_line[22]
    assert_equal [["a && -b", "a"], ["a && -b", "-b"]], by_line[27]
    assert_equal [["a && -b", "a"], ["a && -b", "(-b)"]], by_line[28]
    assert_equal [["a && +b", "a"], ["a && +b", "(+b)"]], by_line[29]
    assert_equal [["a && [b]", "a"], ["a && [b]", "([b])"]], by_line[30]
    assert_equal [["a && {k: 1}", "a"], ["a && {k: 1}", "({k: 1})"]], by_line[35]
    assert_equal [["a && {b => 1}", "a"], ["a && {b => 1}", "({b => 1})"]], by_line[36]
    assert_equal [["a && {k: 1}", "a"], ["a && {k: 1}", "{k: 1}"]], by_line[37]
    assert_equal [["a && {k: 1}", "a"], ["a && {k: 1}", "({k: 1})"]], by_line[38]
    assert_equal [["a && {k: 1}", "a"], ["a && {k: 1}", "({k: 1})"]], by_line[39]
    assert_equal [["a && ..c", "a"], ["a && ..c", "(..c)"]], by_line[40]
    assert_equal [["a && ..c", "a"], ["a && ..c", "(..c)"]], by_line[46]
    assert_equal [["a && ...c", "a"], ["a && ...c", "(...c)"]], by_line[47]
    assert_equal [["a.. && b || z", "a.. && b"], ["a.. && b || z", "z"], ["a.. && b", "(a..)"], ["a.. && b", "b"]], by_line[48]
    assert_equal [["a... && b", "(a...)"], ["a... && b", "b"]], by_line[49]
    assert_equal [["a.. && b", "(a..)"], ["a.. && b", "b"]], by_line[50]
    assert_equal [["(a)&& b", "(a)"], ["(a)&& b", "(b)"]], by_line[55]
    assert_equal [["a &&(b)", "(a)"], ["a &&(b)", "(b)"]], by_line[56]
    assert_equal [["a &&(b)", "(a)"], ["a &&(b)", "(b)"]], by_line[57]
    assert_equal [["a &&(b)and c", "a &&(b)"], ["a &&(b)and c", "c"], ["a &&(b)", "(a)"], ["a &&(b)", "(b)"]], by_line[58]
    assert_equal [["a &&(b)", "(a)"], ["a &&(b)", "(b)"]], by_line[59]
    assert_equal [["(a)&& b || [r1, r2, r3, r4, r5]", "(a)&& b"], ["(a)&& b || [r1, r2, r3, r4, r5]", "[r1, r2, r3, r4, r5]"], ["(a)&& b", "(a)"], ["(a)&& b", "(b)"]], by_line[60]
    assert_equal [["a and return b", "a"]], by_line[64]
    assert_equal [["a and 1 => _y", "a"]], by_line[65]
    assert_equal [["target_record.saved = a.call and b.call", "(target_record.saved = a.call)"], ["target_record.saved = a.call and b.call", "b.call"]], by_line[70]

    mutations.each do |mutation|
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
    end

    setter_keep_left = mutations.find { |m| m.start_line == 17 && m.replacement == "(self.saved = a.call)" }
    mod = Module.new
    mod.module_eval(setter_keep_left.apply(source), __FILE__, __LINE__) # standard:disable Security/Eval
    obj = mod::PrecedenceCases.new
    obj.saved = :initial
    assert_equal :recovered, obj.rescue_setter(-> { raise "boom" }, -> { :unused })
    assert_equal :initial, obj.saved

    call_recv_keep_left = mutations.find { |m| m.start_line == 70 && m.replacement == "(target_record.saved = a.call)" }
    call_recv_mod = Module.new
    call_recv_mod.module_eval(call_recv_keep_left.apply(source), __FILE__, __LINE__) # standard:disable Security/Eval
    holder = call_recv_mod::PrecedenceCases.new
    holder.target_record = holder
    holder.saved = :initial
    assert_equal :recovered, holder.rescue_call_receiver_setter(-> { raise "boom" }, -> { :unused })
    assert_equal :initial, holder.saved
  end

  def test_logical_side_removal_rejects_sides_that_change_the_structure_around_them
    generator = Rbymtnts::Generator.for_mutators(["logical_side_removal"])
    replacements = ->(source) { generator.generate("lib/structure.rb", source).map { |m| [m.original, m.replacement] } }

    # `not() ? b : c` would negate only `()` instead of the whole conditional.
    assert_equal [[":a && ()", ":a"]], replacements.call("not:a && () ? b : c")
    # `elsey` would be a call in the `if` branch.
    assert_equal [["(x)&&y", "(x)"], ["(x)&&y", "(y)"]], replacements.call("if c\n  a\nelse(x)&&y\nend")
  end

  def test_logical_side_removal_protects_local_variable_bindings_and_implicit_block_parameters
    source = <<~'RUBY'
      class ScopeGuard
        def lhs_bindings(s, pair)
          r1 = (m = /a/.match(s)) && m[0] == "a"
          pre = nil
          r2 = (pre = /b/.match(s)) && pre[0] == "b"
          r3 = /(?<named>c)/ =~ s && named == "c"
          r4 = (pair in [elem]) && elem > 0
          r5 = (pair => {key:}; true) && key > 0
          r6 = (memo ||= compute) && memo > 0
          op_lhs = 0
          r7 = (op_lhs += 1) && op_lhs > 0
          and_lhs = true
          r8 = (and_lhs &&= compute) && and_lhs
          (later = compute) && ready?
          later_use = later
          (compound_later = 1) && ready?
          compound_later += 2
          (and_later = true) && ready?
          and_later &&= check
          (or_later = nil) && ready?
          or_later ||= fallback
          (hash_later = 1) && ready?
          shorthand = {hash_later:}
          (block_later = 1) && ready?
          [1].each { |n| send_item(block_later, n) }
          found = nil
          outer_block = [1, 2].any? { |n| (found = n) > 1 } && found.even?
          lam_found = nil
          outer_lambda = (-> { lam_found = 1 }.call) && lam_found
          inner_block = [1, 2].all? { |n| local_only = n + 1; local_only > 0 } && ready?
          lam_shadow = 1
          inner_lambda = (->(; lam_shadow) { lam_shadow = 2 }.call) && ready?
          unused_res = (_unused = step1) && step2
          [r1, r2, r3, r4, r5, r6, r7, r8, later_use, shorthand, outer_block, outer_lambda, inner_block, inner_lambda, lam_shadow, unused_res]
        end

        def rhs_bindings(flag, req_param, param_val = 0, *rest, req_kw:, opt_kw: 1, **kw, &blk)
          ready? && (first_rhs = compute)
          use(first_rhs)
          ready? && bare_rhs = compute
          use(bare_rhs)
          ready? && (first_or ||= compute)
          use(first_or)
          acc = 0
          flag && (acc += 1)
          flag && (req_param = 2)
          flag && (param_val = 2)
          flag && (rest = [1])
          flag && (req_kw = 2)
          flag && (opt_kw = 2)
          flag && (kw = {a: 1})
          flag && (blk = nil)
          (mod_order = 1) if flag && (mod_order = 2)
          [1].each { |x; blk_loc| flag && (blk_loc = x); use(blk_loc) }
          [acc, req_param, param_val, rest, req_kw, opt_kw, kw, blk, mod_order]
        end

        def isolated_vs_outer_scopes(items)
          (shared_name = Object.new) && ready?
          def shared_name.tag = :ok

          (super_base = Object) && ready?
          klass = Class.new(super_base)

          (sclass_target = Object.new) && ready?
          class << sclass_target
            :singleton
          end

          (isolated_only = 1) && ready?
          def helper_with_same_name
            isolated_only = 2
            isolated_only
          end
          klass
        end

        class IsolatedSub
          (mod_ns = Module.new) && ready?
          module mod_ns::ChildMod
          end

          (cls_only_var = 1) && ready?
          class Nested
            cls_only_var = 2
            cls_only_var
          end

          (mod_only_var = 1) && ready?
          module NestedMod
            mod_only_var = 3
            mod_only_var
          end

          (sclass_only_var = 1) && ready?
          class << self
            sclass_only_var = 4
            sclass_only_var
          end

          inline_var = 0
          (def (def_recv = Object.new).tag; inline_var = 4; inline_var; end) && def_recv.nil?
          (def plain_def; inline_var = 5; inline_var; end) && ready?
          (class (cls_ns = Module.new)::Sub; inline_var = 6; inline_var; end) && cls_ns
          (class SubWithBase < (cls_base = Object); inline_var = 6; inline_var; end) && cls_base
          (class PlainSub; inline_var = 7; inline_var; end) && ready?
          (module (mod_holder = Module.new)::SubMod; inline_var = 8; inline_var; end) && mod_holder
          (module PlainMod; inline_var = 8; inline_var; end) && ready?
          (class << (sclass_holder = Object.new); inline_var = 9; inline_var; end) && sclass_holder
          (class << Object.new; inline_var = 9; inline_var; end) && ready?
          inline_var
        end

        def anonymous_params(*, **, &)
          a && b
        end

        def implicit_params(items, pairs, flag)
          prefix_1 = 1
          _10_suffix = 2
          s0 = items.select { prefix_1 > 0 && _10_suffix > 0 }
          s1 = items.select { _1 > 0 && flag }
          s2 = items.select { _1 > 0 && _1 < 10 }
          s3 = pairs.select { _1 > 0 && _2 > 0 }
          s4 = [-> { _1 > 0 && _2 > 0 }, -> { _1 < 0 && _2 < 0 }]
          s5 = [1].map { _1 } && flag
          s6 = items.select { (_1 > 0 && flag) || _1 == -1 }
          s7 = items.select { it.positive? && flag }
          s8 = items.select { it.positive? && it.even? }
          s9 = [1].map { it } && flag
          [s0, s1, s2, s3, s4, s5, s6, s7, s8, s9]
        end

        def non_byte_order_bindings(flag, io)
          deliver(<<~BODY, recipient)
            #{(recipient = resolve_user) && flag}
          BODY
          id = nil
          q = <<~SQL.gsub(":id") { id.to_s }
            #{(id = resolve_id) && "id = :id"}
          SQL
          post_hd = <<~DOC if hd_cond || flag
            #{(hd_cond = resolve_cond) && "ok"}
          DOC
          arr1 = [<<~DOC, rhs_hd]
            #{flag && (rhs_hd = 1)}
          DOC
          arr2 = [<<~DOC, later_hd = 0]
            #{flag && (later_hd = 1)}
            #{later_hd}
          DOC
          m_res = /(?<rx_named>c)/ =~ ((flag && (rx_named = "c")) && rx_named)
          u = nil
          render(u.name) if (u = current_user) && flag
          un = nil
          render(un) unless (un = current_user) || flag
          line = nil
          process(line.chomp) while (line = io.gets) && flag
          ut = nil
          process(ut) until (ut = io.gets) || flag
          op_p = 0
          send_val(op_p += 1) if (op_p = 2) && flag
          and_p = true
          send_val(and_p &&= check) if (and_p = init) && flag
          or_p = nil
          send_val(or_p ||= fallback) if (or_p = init) && flag
          ready? && (first_op += 1)
          use(first_op)
          ready? && (first_and &&= check)
          use(first_and)
          [1].each do |*b_rest, **b_kw, &b_blk|
            flag && (b_rest = [])
            flag && (b_kw = {})
            flag && (b_blk = nil)
            [b_rest, b_kw, b_blk]
          end
          (u_ord = 1) unless flag || (u_ord = 2)
          (w_ord = 1) while flag && (w_ord = 2)
          (ut_ord = 1) until flag || (ut_ord = 2)
          d_res = (direct = compute) && direct
          i_res = (internal = step1; internal) && step2
          [q, post_hd, arr1, arr2, m_res, rx_named, u_ord, w_ord, ut_ord, d_res, i_res]
        end

        def cycles_closures_and_compound_lex_reads(flag, io, items, slots, list)
          target = nil
          deliver = -> { send_to(target) }
          (target = resolve) && deliver.call

          prev = nil
          items.each do |item|
            compare(prev, item)
            (prev = item) && log(flag)
          end

          u_cb = nil
          [1].each { render(u_cb) } if (u_cb = current_user) && flag

          cb_state = :init
          check(cb_state)
          make_cb { (cb_state = :done) && notify }

          cb_x = 0
          make_cb { cb_x += 1 and step2 }
          (only_in_lhs = 1; [1].map { only_in_lhs }) && step2
          noop(1, 2, 3, 4, 5, 6, 7, 8, 9, 10) if (only_in_pred = 1; [1].map { only_in_pred }) && flag
          ready? && (_rhs_unused = 1)
          m2_res = (m2 = 0; m2 = transform(m2)) && m2

          w_done = false
          while w_done == false
            (w_done = transform(w_done)) && notify(flag)
          end

          loop_cw = 0
          until flag
            loop_cw += 1 and step2
          end

          until flag
            (_loop_unused = 1) && step2
          end

          idx = nil
          for slots[idx] in (idx = 0) && list
            :ok
          end

          ep = init
          begin
            req(ep)
          rescue
            (ep = bak) && log(flag)
            retry
          end

          mod_ep = :primary
          req(mod_ep) rescue ((mod_ep = :backup) && log(flag); retry)

          items.each do |redo_item|
            if redo_item > 0
              use(redo_item)
            else
              (redo_item = -redo_item) && log(flag)
              redo
            end
          end

          redo_lam = ->(lam_x) do
            return lam_x if lam_x > 0
            (lam_x = 1) && log(flag)
            redo
          end

          [1].each do
            seen ||= false
            break if seen
            (seen = true) && log(flag)
            redo
          end

          (ready? && (post_rhs = 1)) if check(post_rhs)
          post_cw = <<~DOC if (cw_hd += 1) > 0
            #{(cw_hd = 1) && "ok"}
          DOC
          begin
            (bw = 9) && step
          end while (bw += 1) < 10
          u_done = false
          until u_done
            (u_done = io.eof?) && notify(flag)
          end
          [m2_res, redo_lam, post_cw]
        end

        def fwd_all(flag, req, opt = 0, *rest, rkw:, okw: 0, **kwrest)
          (req = 1) && step1
          (opt = 2) && step1
          (rest = [3]) && step1
          (rkw = 4) && step1
          (okw = 5) && step1
          (kwrest = {a: 6}) && step1
          flag && (req = 7)
          super
        end

        def fwd_in_closure(token)
          runner = -> { super }
          (token = :overridden) && validate
          runner.call
        end

        def fwd_non_forwarded((d_a, d_b), *, **, &blk)
          (d_a = 1) && step1
          (d_b = 2) && step1
          (blk = nil) && step1
          super
        end

        def fwd_no_params
          (_no_p = 1) && step1
          super
        end

        define_method(:fwd_in_define_method) do |dm_x|
          (_dm_u = 1) && step1
          super
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["logical_side_removal"]).generate("lib/scope_guard.rb", source)
    by_line = mutations.group_by(&:start_line).transform_values { |ms| ms.map(&:replacement) }

    assert_equal ["(m = /a/.match(s))"], by_line[3]
    assert_equal ["(pre = /b/.match(s))"], by_line[5]
    assert_equal ["/(?<named>c)/ =~ s"], by_line[6]
    assert_equal ["(pair in [elem])"], by_line[7]
    assert_equal ["(pair => {key:}; true)"], by_line[8]
    assert_equal ["(memo ||= compute)"], by_line[9]
    assert_equal ["(op_lhs += 1)"], by_line[11]
    assert_equal ["(and_lhs &&= compute)"], by_line[13]
    assert_equal ["(later = compute)"], by_line[14]
    assert_equal ["(compound_later = 1)"], by_line[16]
    assert_equal ["(and_later = true)"], by_line[18]
    assert_equal ["(or_later = nil)"], by_line[20]
    assert_equal ["(hash_later = 1)"], by_line[22]
    assert_equal ["(block_later = 1)"], by_line[24]
    assert_equal ["[1, 2].any? { |n| (found = n) > 1 }"], by_line[27]
    assert_equal ["(-> { lam_found = 1 }.call)"], by_line[29]
    assert_equal ["[1, 2].all? { |n| local_only = n + 1; local_only > 0 }", "ready?"], by_line[30]
    assert_equal ["(->(; lam_shadow) { lam_shadow = 2 }.call)", "ready?"], by_line[32]
    assert_equal ["(_unused = step1)", "step2"], by_line[33]

    assert_equal ["(first_rhs = compute)"], by_line[38]
    assert_equal ["bare_rhs = compute"], by_line[40]
    assert_equal ["(first_or ||= compute)"], by_line[42]
    assert_equal ["flag", "(acc += 1)"], by_line[45]
    assert_equal ["flag", "(req_param = 2)"], by_line[46]
    assert_equal ["flag", "(param_val = 2)"], by_line[47]
    assert_equal ["flag", "(rest = [1])"], by_line[48]
    assert_equal ["flag", "(req_kw = 2)"], by_line[49]
    assert_equal ["flag", "(opt_kw = 2)"], by_line[50]
    assert_equal ["flag", "(kw = {a: 1})"], by_line[51]
    assert_equal ["flag", "(blk = nil)"], by_line[52]
    assert_equal ["flag", "(mod_order = 2)"], by_line[53]
    assert_equal ["flag", "(blk_loc = x)"], by_line[54]

    assert_equal ["(shared_name = Object.new)"], by_line[59]
    assert_equal ["(super_base = Object)"], by_line[62]
    assert_equal ["(sclass_target = Object.new)"], by_line[65]
    assert_equal ["(isolated_only = 1)", "ready?"], by_line[70]
    assert_equal ["(mod_ns = Module.new)"], by_line[79]
    assert_equal ["(cls_only_var = 1)", "ready?"], by_line[83]
    assert_equal ["(mod_only_var = 1)", "ready?"], by_line[89]
    assert_equal ["(sclass_only_var = 1)", "ready?"], by_line[95]
    assert_equal ["(def (def_recv = Object.new).tag; inline_var = 4; inline_var; end)"], by_line[102]
    assert_equal ["(def plain_def; inline_var = 5; inline_var; end)", "ready?"], by_line[103]
    assert_equal ["(class (cls_ns = Module.new)::Sub; inline_var = 6; inline_var; end)"], by_line[104]
    assert_equal ["(class SubWithBase < (cls_base = Object); inline_var = 6; inline_var; end)"], by_line[105]
    assert_equal ["(class PlainSub; inline_var = 7; inline_var; end)", "ready?"], by_line[106]
    assert_equal ["(module (mod_holder = Module.new)::SubMod; inline_var = 8; inline_var; end)"], by_line[107]
    assert_equal ["(module PlainMod; inline_var = 8; inline_var; end)", "ready?"], by_line[108]
    assert_equal ["(class << (sclass_holder = Object.new); inline_var = 9; inline_var; end)"], by_line[109]
    assert_equal ["(class << Object.new; inline_var = 9; inline_var; end)", "ready?"], by_line[110]
    assert_equal ["a", "b"], by_line[115]

    assert_equal ["prefix_1 > 0", "_10_suffix > 0"], by_line[121]
    assert_equal ["_1 > 0"], by_line[122]
    assert_equal ["_1 > 0", "_1 < 10"], by_line[123]
    assert_nil by_line[124]
    assert_nil by_line[125]
    assert_equal ["[1].map { _1 }", "flag"], by_line[126]
    assert_equal ["(_1 > 0 && flag)", "_1 == -1", "_1 > 0", "flag"], by_line[127]
    if RUBY_VERSION >= "3.4"
      assert_equal ["it.positive?"], by_line[128]
    else
      assert_equal ["it.positive?", "flag"], by_line[128]
    end
    assert_equal ["it.positive?", "it.even?"], by_line[129]
    assert_equal ["[1].map { it }", "flag"], by_line[130]

    assert_equal ["(recipient = resolve_user)"], by_line[136]
    assert_equal ["(id = resolve_id)"], by_line[140]
    assert_equal ["hd_cond", "flag"], by_line[142]
    assert_equal ["(hd_cond = resolve_cond)"], by_line[143]
    assert_equal ["(rhs_hd = 1)"], by_line[146]
    assert_equal ["(later_hd = 1)"], by_line[149]
    assert_equal ["(flag && (rx_named = \"c\"))", "(rx_named = \"c\")"], by_line[152]
    assert_equal ["(u = current_user)"], by_line[154]
    assert_equal ["(un = current_user)"], by_line[156]
    assert_equal ["(line = io.gets)"], by_line[158]
    assert_equal ["(ut = io.gets)"], by_line[160]
    assert_equal ["(op_p = 2)"], by_line[162]
    assert_equal ["(and_p = init)"], by_line[164]
    assert_equal ["(or_p = init)"], by_line[166]
    assert_equal ["(first_op += 1)"], by_line[167]
    assert_equal ["(first_and &&= check)"], by_line[169]
    assert_equal ["flag", "(b_rest = [])"], by_line[172]
    assert_equal ["flag", "(b_kw = {})"], by_line[173]
    assert_equal ["flag", "(b_blk = nil)"], by_line[174]
    assert_equal ["flag", "(u_ord = 2)"], by_line[177]
    assert_equal ["flag", "(w_ord = 2)"], by_line[178]
    assert_equal ["flag", "(ut_ord = 2)"], by_line[179]
    assert_equal ["(direct = compute)"], by_line[180]
    assert_equal ["(internal = step1; internal)", "step2"], by_line[181]

    assert_equal ["(target = resolve)"], by_line[188]
    assert_equal ["(prev = item)"], by_line[193]
    assert_equal ["(u_cb = current_user)"], by_line[197]
    assert_equal ["(cb_state = :done)"], by_line[201]
    assert_equal ["cb_x += 1", "step2"], by_line[204]
    assert_equal ["(only_in_lhs = 1; [1].map { only_in_lhs })", "step2"], by_line[205]
    assert_equal ["(only_in_pred = 1; [1].map { only_in_pred })", "flag"], by_line[206]
    assert_equal ["ready?", "(_rhs_unused = 1)"], by_line[207]
    assert_equal ["(m2 = 0; m2 = transform(m2))"], by_line[208]
    assert_equal ["(w_done = transform(w_done))"], by_line[212]
    assert_equal ["loop_cw += 1", "step2"], by_line[217]
    assert_equal ["(_loop_unused = 1)", "step2"], by_line[221]
    assert_equal ["(idx = 0)"], by_line[225]
    assert_equal ["(ep = bak)"], by_line[233]
    assert_equal ["(mod_ep = :backup)"], by_line[238]
    assert_equal ["(redo_item = -redo_item)"], by_line[244]
    assert_equal ["(lam_x = 1)"], by_line[251]
    assert_equal ["(seen = true)"], by_line[258]
    assert_equal ["(post_rhs = 1)"], by_line[262]
    assert_equal ["(cw_hd = 1)"], by_line[264]
    assert_equal ["(bw = 9)"], by_line[267]
    assert_equal ["(u_done = io.eof?)"], by_line[271]

    assert_equal ["(req = 1)"], by_line[277]
    assert_equal ["(opt = 2)"], by_line[278]
    assert_equal ["(rest = [3])"], by_line[279]
    assert_equal ["(rkw = 4)"], by_line[280]
    assert_equal ["(okw = 5)"], by_line[281]
    assert_equal ["(kwrest = {a: 6})"], by_line[282]
    assert_equal ["flag", "(req = 7)"], by_line[283]
    assert_equal ["(token = :overridden)"], by_line[289]
    assert_equal ["(d_a = 1)", "step1"], by_line[294]
    assert_equal ["(d_b = 2)", "step1"], by_line[295]
    assert_equal ["(blk = nil)", "step1"], by_line[296]
    assert_equal ["(_no_p = 1)", "step1"], by_line[301]
    assert_equal ["(_dm_u = 1)", "step1"], by_line[306]

    mutations.each do |mutation|
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
    end

    end_source = <<~RUBY
      status = :boot
      END { report_exit(status) }
      (status = :ready) && run_app
      post_unused = :init
      END { report_exit(:done) }
      (post_unused = :ready) && run_app
      cfg ||= :default
      boot(cfg)
      BEGIN { (cfg = :from_begin) && setup_env }
      n_cfg = :uninit if false
      BEGIN { use(n_cfg); BEGIN { (n_cfg = :inner) && setup_inner } }
      BEGIN { (_begin_unused = 1) && setup_unused }
    RUBY
    end_mutations = Rbymtnts::Generator.for_mutators(["logical_side_removal"]).generate("lib/end_guard.rb", end_source)
    assert_equal(
      [
        [3, "(status = :ready)"],
        [6, "(post_unused = :ready)"],
        [6, "run_app"],
        [9, "(cfg = :from_begin)"],
        [11, "(n_cfg = :inner)"],
        [12, "(_begin_unused = 1)"],
        [12, "setup_unused"]
      ],
      end_mutations.map { |m| [m.start_line, m.replacement] }
    )
  end

  def test_logical_side_removal_protects_heredocs_and_preserves_bom_crlf_and_non_utf8_encodings
    source = <<~'RUBY'
      def run_heredocs(a, b)
        check(<<~SQL) && execute
          SELECT 1
        SQL

        ready? && check(<<~SQL)
          SELECT 2
        SQL

        ready? &&
          check(<<~SQL)
          SELECT 3
        SQL

        check(<<~SQL) &&
          SELECT 4
        SQL
          execute

        wrap(<<~DOC, a &&
          body
        DOC
          b)

        wrap(<<~DOC, a && b)
          body
        DOC

        wrap("<<~FAKE", a &&
          b)

        (
          check(<<~SQL)
            SELECT 5
          SQL
        ) && execute

        <<~SQL
          SELECT 6
        SQL
          .strip && execute

        <<"" && execute

        msg = <<~DOC
          #{a && b}
        DOC

        check(<<~A) && check(<<~B)
          a
        A
          b
        B
        msg
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["logical_side_removal"])
    mutations = generator.generate("lib/heredocs.rb", source)
    assert_equal(
      [
        [2, "check(<<~SQL)"],
        [6, "check(<<~SQL)"],
        [10, "check(<<~SQL)"],
        [25, "a"],
        [25, "b"],
        [29, "a"],
        [29, "b"],
        [32, "(\n    check(<<~SQL)\n      SELECT 5\n    SQL\n  )"],
        [38, "<<~SQL\n    SELECT 6\n  SQL\n    .strip"],
        [43, "<<\"\""],
        [46, "a"],
        [46, "b"]
      ],
      mutations.map { |m| [m.start_line, m.replacement] }
    )
    mutations.each do |mutation|
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
    end

    same_delimiter_source = <<~RUBY
      def repeated_heredocs(a, b)
        q1 = check(<<~SQL) &&
          SELECT 1
        SQL
          execute_one
        q2 = <<~SQL +
          SELECT 2
        SQL
          " LIMIT 1"

        r1 = wrap(<<~DOC, a &&
          first body
        DOC
          b)
        r2 = <<~DOC +
          second body
        DOC
          "tail"
        [q1, q2, r1, r2]
      end
    RUBY
    assert_equal [], generator.generate("lib/repeated_heredocs.rb", same_delimiter_source)

    end_section_source = <<~RUBY
      def heredocs_before_end_data(a, b)
        check(<<~SQL) &&
          SELECT 1
        SQL
          execute
        wrap(<<~DOC, a &&
          body
        DOC
          b)
      end
      __END__
        SQL
        DOC
    RUBY
    assert_equal [], generator.generate("lib/end_section_heredocs.rb", end_section_source)

    crlf_source = "\xEF\xBB\xBF判定 = 有効 && 許可 # 条件\r\n".b
    crlf_mutations = generator.generate("lib/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, "有効 && 許可".b, "有効".b),
        replace_once(crlf_source, "有効 && 許可".b, "許可".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      結果 = (値 = 甲 and 乙 rescue nil) # 優先度
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, "値 = 甲 and 乙".encode("EUC-JP").b, "(値 = 甲)".encode("EUC-JP").b),
        replace_once(euc_source.b, "値 = 甲 and 乙".encode("EUC-JP").b, "乙".encode("EUC-JP").b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_range_boundary_swaps_inclusive_and_exclusive_operators_for_bounded_and_beginless_ranges
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "range_boundary"
    assert_equal ["range_boundary"], Rbymtnts::Mutators.build(["range_boundary"]).map(&:name)

    direct_mutator = Rbymtnts::Mutators::RangeBoundary.new
    assert_equal [], direct_mutator.mutate(Prism.parse("42\n").value.statements.body.first)
    assert_equal [["..", "..."]], direct_mutator.mutate(Prism.parse("1..5\n").value.statements.body.first).map { |loc, rep| [loc.slice, rep] }

    source = <<~RUBY
      class HttpWindow
        CLIENT_ERROR = 400..499
        SUCCESS = 200...300

        def bounded(start_date, end_date)
          [
            start_date..end_date,
            0.0...1.0,
            "a".."z",
            :a...:z,
            start_date..
              end_date
          ]
        end

        def beginless(limit, items)
          [..limit, ...limit, items[..3], items[...3]]
        end

        def nested_dots
          [1.....2, 1......2, $...10, $....10]
        end

        def pattern_and_case(code)
          label = case code
          when 100..199 then :info
          when ...0 then :negative
          end
          matched = case code
          in 1..10 then :small
          in ..0 then :non_positive
          else :other
          end
          [label, matched]
        end

        def heredoc_bounds
          <<~A..<<~B
            alpha
          A
            omega
          B
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["range_boundary"])
    mutations = generator.generate("lib/http_window.rb", source)
    expected = [
      [2, nil, "..", "..."],
      [3, nil, "...", ".."],
      [7, "HttpWindow#bounded", "..", "..."],
      [8, "HttpWindow#bounded", "...", ".."],
      [9, "HttpWindow#bounded", "..", "..."],
      [10, "HttpWindow#bounded", "...", ".."],
      [11, "HttpWindow#bounded", "..", "..."],
      [17, "HttpWindow#beginless", "..", "..."],
      [17, "HttpWindow#beginless", "...", ".."],
      [17, "HttpWindow#beginless", "..", "..."],
      [17, "HttpWindow#beginless", "...", ".."],
      [21, "HttpWindow#nested_dots", "...", ".. "],
      [21, "HttpWindow#nested_dots", "..", "..."],
      [21, "HttpWindow#nested_dots", "...", ".. "],
      [21, "HttpWindow#nested_dots", "...", ".."],
      [21, "HttpWindow#nested_dots", "..", "..."],
      [21, "HttpWindow#nested_dots", "...", ".."],
      [26, "HttpWindow#pattern_and_case", "..", "..."],
      [27, "HttpWindow#pattern_and_case", "...", ".."],
      [30, "HttpWindow#pattern_and_case", "..", "..."],
      [31, "HttpWindow#pattern_and_case", "..", "..."],
      [38, "HttpWindow#heredoc_bounds", "..", "..."]
    ]

    assert_equal expected, mutations.map { |m| [m.start_line, m.method_scope, m.original, m.replacement] }
    mutations.each do |mutation|
      assert_equal "range_boundary", mutation.mutator
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
    end

    assert_includes mutations.fetch(11).apply(source), "1.. ..2"
    assert_includes mutations.fetch(12).apply(source), "1......2"
    assert_includes mutations.fetch(13).apply(source), "1.. ...2"
    assert_includes mutations.fetch(14).apply(source), "1.....2"

    mod_orig = Module.new
    mod_orig.module_eval(source, __FILE__, __LINE__) # standard:disable Security/Eval
    assert mod_orig::HttpWindow::CLIENT_ERROR.cover?(499)
    refute mod_orig::HttpWindow::SUCCESS.cover?(300)

    mod_mut0 = Module.new
    mod_mut0.module_eval(mutations.fetch(0).apply(source), __FILE__, __LINE__) # standard:disable Security/Eval
    refute mod_mut0::HttpWindow::CLIENT_ERROR.cover?(499)

    mod_mut1 = Module.new
    mod_mut1.module_eval(mutations.fetch(1).apply(source), __FILE__, __LINE__) # standard:disable Security/Eval
    assert mod_mut1::HttpWindow::SUCCESS.cover?(300)

    crlf_source = "\xEF\xBB\xBF期間 = 1..10 # 範囲\r\n".b
    crlf_mutations = generator.generate("lib/crlf.rb", crlf_source)
    assert_equal [replace_once(crlf_source, "1..10".b, "1...10".b)], crlf_mutations.map { |m| m.apply(crlf_source) }

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      上限 = ...10 # 先頭省略
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc.rb", euc_source) }
    assert_equal [replace_once(euc_source.b, "...10".encode("EUC-JP").b, "..10".encode("EUC-JP").b)],
      euc_mutations.map { |m| m.apply(euc_source.b) }
  end

  def test_range_boundary_skips_endless_ranges_flip_flops_and_forwarding_syntax
    source = <<~RUBY
      class ExcludedRanges
        ENDLESS_INCLUSIVE = (1..)
        ENDLESS_EXCLUSIVE = (1...)

        def slices(items, offset)
          [items[offset..], items[offset...], (0..), (0...)]
        end

        def branching(value)
          a = case value
          when 100.. then :high
          when 50... then :mid
          end
          b = case value
          in 100.. then :high
          in 50... then :mid
          else :low
          end
          [a, b]
        end

        def flip_flops(lines)
          out = []
          lines.each do |line|
            out << line if (line == :start)..(line == :stop)
            out << line if (line == :open)...(line == :close)
          end
          out
        end

        def forward(...)
          target(...)
        end
      end
    RUBY

    assert_empty Rbymtnts::Generator.for_mutators(["range_boundary"]).generate("lib/excluded_ranges.rb", source)
  end

  def test_rails_ar_order_reverses_symbol_and_string_directions_in_keyword_and_hash_arguments
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "rails_ar_order"
    assert_equal ["rails_ar_order"], Rbymtnts::Mutators.build(["rails_ar_order"]).map(&:name)

    direct_mutator = Rbymtnts::Mutators::RailsArOrder.new
    assert_equal "rails_ar_order", direct_mutator.name
    assert_equal [], direct_mutator.mutate(Prism.parse("42\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
    assert_equal [], direct_mutator.mutate(Prism.parse("where(id: :desc)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
    assert_equal [], direct_mutator.mutate(Prism.parse("order(id: :invalid)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
    assert_equal [[":desc", ":asc"]],
      direct_mutator.mutate(Prism.parse("order(id: :desc)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first).map { |loc, rep| [loc.slice, rep] }

    source = <<~RUBY
      class FeedSorter
        def self.apply(relation)
          [
            relation.order(id: :desc),
            relation.reorder(created_at: :asc, id: :desc),
            relation.order({rank: :ASC, score: :DESC}),
            relation.reorder(:name => :"asc", "items.id" => :'desc', :code => %s(asc)),
            relation.order(posts: {published_at: :desc, id: :asc}),
            relation.order(({priority: (:desc)})),
            relation.order(id: "desc", title: 'ASC', tag: "\\x64esc"),
            order(id: :asc),
            reorder(id: :desc),
            relation&.order(id: :desc),
            relation
              .where(active: true)
              .order(id: :asc)
              .limit(5)
          ]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["rails_ar_order"])
    mutations = generator.generate("app/queries/feed_sorter.rb", source)
    expected = [
      [4, "FeedSorter.apply", ":desc", ":asc"],
      [5, "FeedSorter.apply", ":asc", ":desc"],
      [5, "FeedSorter.apply", ":desc", ":asc"],
      [6, "FeedSorter.apply", ":ASC", ":DESC"],
      [6, "FeedSorter.apply", ":DESC", ":ASC"],
      [7, "FeedSorter.apply", ':"asc"', ':"desc"'],
      [7, "FeedSorter.apply", ":'desc'", ":'asc'"],
      [7, "FeedSorter.apply", "%s(asc)", "%s(desc)"],
      [8, "FeedSorter.apply", ":desc", ":asc"],
      [8, "FeedSorter.apply", ":asc", ":desc"],
      [9, "FeedSorter.apply", ":desc", ":asc"],
      [10, "FeedSorter.apply", "desc", "asc"],
      [10, "FeedSorter.apply", "ASC", "DESC"],
      [10, "FeedSorter.apply", '"\\x64esc"', '"asc"'],
      [11, "FeedSorter.apply", ":asc", ":desc"],
      [12, "FeedSorter.apply", ":desc", ":asc"],
      [13, "FeedSorter.apply", ":desc", ":asc"],
      [16, "FeedSorter.apply", ":asc", ":desc"]
    ]

    assert_equal expected, mutations.map { |m| [m.start_line, m.method_scope, m.original, m.replacement] }
    mutations.each do |mutation|
      assert_equal "rails_ar_order", mutation.mutator
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
      assert RubyVM::InstructionSequence.compile(mutated)
    end

    eval_source = <<~RUBY
      class MiniSorter
        def self.sorted_ids(rows)
          sort_with(rows, order(id: :desc))
        end

        def self.order(spec) = spec

        def self.sort_with(rows, applied)
          key, dir = applied.first
          sorted = rows.sort_by { |r| r.fetch(key) }
          (dir == :desc || dir == "desc") ? sorted.reverse.map { |r| r[:id] } : sorted.map { |r| r[:id] }
        end
      end
    RUBY
    eval_muts = generator.generate("lib/mini_sorter.rb", eval_source)
    assert_equal 1, eval_muts.size

    mod_orig = Module.new
    mod_orig.module_eval(eval_source, __FILE__, __LINE__) # standard:disable Security/Eval
    assert_equal [3, 2, 1], mod_orig::MiniSorter.sorted_ids([{id: 2}, {id: 1}, {id: 3}])

    mod_mut = Module.new
    mod_mut.module_eval(eval_muts.fetch(0).apply(eval_source), __FILE__, __LINE__) # standard:disable Security/Eval
    assert_equal [1, 2, 3], mod_mut::MiniSorter.sorted_ids([{id: 2}, {id: 1}, {id: 3}])
  end

  def test_rails_ar_order_reverses_sql_direction_keywords_preserving_case_and_encodings
    source = <<~'RUBY'
      class SqlOrderSample
        def apply(relation, table, col, role, status)
          [
            relation.order("created_at DESC"),
            relation.order("created_at asc"),
            relation.reorder("created_at Asc, id Desc"),
            relation.order("score aSc, rank dEsC"),
            relation.order("created_at ASC", "id DESC"),
            relation.order(("published_at DESC")),
            relation.order("COALESCE(published_at, created_at) DESC NULLS LAST"),
            relation.order("CASE WHEN status = 'DESC' THEN 0 ELSE 1 END ASC"),
            relation.order("ROW_NUMBER() OVER (ORDER BY score DESC) ASC"),
            relation.order("1 DESC"),
            relation.order(Arel.sql("id DESC")),
            relation.reorder(::Arel.sql("CASE WHEN status = ? THEN 0 ELSE 1 END ASC", status)),
            relation.order(Arel.sql("#{table}.id DESC")),
            relation.order("#{table}.created_at DESC"),
            relation.order("#{col} asc"),
            relation.order(%("#{table}"."#{col}" DESC)),
            relation.order("CASE WHEN role = '#{role}' THEN 0 ELSE 1 END ASC"),
            relation.order("\"users\".\"desc\" ASC"),
            relation.order("\"desc\" desc, id"),
            relation.order(<<~SQL),
              created_at DESC,
              id asc
            SQL
            relation&.reorder("updated_at DESC"),
            relation.order("'' DESC, \"\" ASC, `` DESC, [] ASC"),
            relation.order("id /**/ DESC, name --\n ASC"),
            relation.order("created_at " "DESC"),
            relation.order("#{table}.created_at DESC, " \
              "#{table}.id ASC"),
            relation.order("created_at #{col} " "DESC"),
            relation.order(Arel.sql("#{table}.score DESC, " \
              "id asc"))
          ]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["rails_ar_order"])
    mutations = generator.generate("app/queries/sql_order_sample.rb", source)
    expected = [
      [4, "SqlOrderSample#apply", "DESC", "ASC"],
      [5, "SqlOrderSample#apply", "asc", "desc"],
      [6, "SqlOrderSample#apply", "Asc", "Desc"],
      [6, "SqlOrderSample#apply", "Desc", "Asc"],
      [7, "SqlOrderSample#apply", "aSc", "desc"],
      [7, "SqlOrderSample#apply", "dEsC", "asc"],
      [8, "SqlOrderSample#apply", "ASC", "DESC"],
      [8, "SqlOrderSample#apply", "DESC", "ASC"],
      [9, "SqlOrderSample#apply", "DESC", "ASC"],
      [10, "SqlOrderSample#apply", "DESC", "ASC"],
      [11, "SqlOrderSample#apply", "ASC", "DESC"],
      [12, "SqlOrderSample#apply", "DESC", "ASC"],
      [12, "SqlOrderSample#apply", "ASC", "DESC"],
      [13, "SqlOrderSample#apply", "DESC", "ASC"],
      [14, "SqlOrderSample#apply", "DESC", "ASC"],
      [15, "SqlOrderSample#apply", "ASC", "DESC"],
      [16, "SqlOrderSample#apply", "DESC", "ASC"],
      [17, "SqlOrderSample#apply", "DESC", "ASC"],
      [18, "SqlOrderSample#apply", "asc", "desc"],
      [19, "SqlOrderSample#apply", "DESC", "ASC"],
      [20, "SqlOrderSample#apply", "ASC", "DESC"],
      [21, "SqlOrderSample#apply", "ASC", "DESC"],
      [22, "SqlOrderSample#apply", "desc", "asc"],
      [24, "SqlOrderSample#apply", "DESC", "ASC"],
      [25, "SqlOrderSample#apply", "asc", "desc"],
      [27, "SqlOrderSample#apply", "DESC", "ASC"],
      [28, "SqlOrderSample#apply", "DESC", "ASC"],
      [28, "SqlOrderSample#apply", "ASC", "DESC"],
      [28, "SqlOrderSample#apply", "DESC", "ASC"],
      [28, "SqlOrderSample#apply", "ASC", "DESC"],
      [29, "SqlOrderSample#apply", "DESC", "ASC"],
      [29, "SqlOrderSample#apply", "ASC", "DESC"],
      [30, "SqlOrderSample#apply", "DESC", "ASC"],
      [31, "SqlOrderSample#apply", "DESC", "ASC"],
      [32, "SqlOrderSample#apply", "ASC", "DESC"],
      [33, "SqlOrderSample#apply", "DESC", "ASC"],
      [34, "SqlOrderSample#apply", "DESC", "ASC"],
      [35, "SqlOrderSample#apply", "asc", "desc"]
    ]

    assert_equal expected, mutations.map { |m| [m.start_line, m.method_scope, m.original, m.replacement] }
    mutations.each do |mutation|
      assert_equal "rails_ar_order", mutation.mutator
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
      assert RubyVM::InstructionSequence.compile(mutated)
    end

    assert_includes mutations.fetch(21).apply(source), '"\\"users\\".\\"desc\\" DESC"'
    assert_includes mutations.fetch(22).apply(source), '"\\"desc\\" asc, id"'

    crlf_source = "\xEF\xBB\xBFUser.order(\"created_at DESC\") # 並び順\r\n".b
    crlf_mutations = generator.generate("lib/crlf_order.rb", crlf_source)
    assert_equal [replace_once(crlf_source, "DESC".b, "ASC".b)], crlf_mutations.map { |m| m.apply(crlf_source) }

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      User.order("名前 ASC")
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc_order.rb", euc_source) }
    assert_equal [replace_once(euc_source.b, "ASC".encode("EUC-JP").b, "DESC".encode("EUC-JP").b)],
      euc_mutations.map { |m| m.apply(euc_source.b) }

    sjis_source = <<~RUBY.encode("Shift_JIS")
      # encoding: shift_jis
      User.order("表 DESC")
    RUBY
    sjis_mutations = []
    assert_silent { sjis_mutations = generator.generate("lib/sjis_order.rb", sjis_source) }
    assert_equal [replace_once(sjis_source.b, "DESC".encode("Shift_JIS").b, "ASC".encode("Shift_JIS").b)],
      sjis_mutations.map { |m| m.apply(sjis_source.b) }
  end

  def test_rails_ar_order_looks_only_through_parentheses_around_a_single_statement
    generator = Rbymtnts::Generator.for_mutators(["rails_ar_order"])

    ["order((({id: :desc})))", "order(id: ((:desc)))", 'order(Arel.sql((("id DESC"))))'].each do |source|
      assert_equal 1, generator.generate("lib/nested.rb", source).size, source
    end

    [
      "order(({id: :desc}; 1))", "order((1; {id: :desc}))",
      "order(id: (:desc; 1))", "order(id: (1; :desc))", "order(id: ())",
      'order(Arel.sql(("id DESC"; 1)))', 'order(Arel.sql((1; "id DESC")))', "order(Arel.sql(()))"
    ].each do |source|
      assert_equal [], generator.generate("lib/compound.rb", source), source
    end
  end

  def test_rails_ar_order_skips_column_names_blocks_and_non_order_calls
    source = <<~'RUBY'
      class ExcludedOrders
        ASC = "id ASC"
        DESC = "id DESC"

        def skipped(relation, desc, asc, opts, blk)
          [
            relation.where(id: :desc),
            relation.sort_by_key(id: :asc),
            relation.order,
            relation.order(),
            relation.order(()),
            relation.order((1; :desc)),
            relation.order(id: :desc) { |x| x },
            relation.order(id: :desc, &blk),
            relation.order(:desc, :asc),
            relation.order(desc:, asc:),
            relation.order(**opts),
            relation.order(**{id: :desc}),
            relation.order(id: :Asc),
            relation.order(id: "Asc"),
            relation.order(id: 1),
            relation.order(id: <<~DIR),
              desc
            DIR
            relation.order("desc"),
            relation.order("asc"),
            relation.order("items.desc"),
            relation.order("items.desc NULLS LAST"),
            relation.order("LOWER(desc)"),
            relation.order("ORDER BY desc"),
            relation.order("NOT desc"),
            relation.order("active AND desc"),
            relation.order("active OR desc"),
            relation.order("id ascending"),
            relation.order("id cascadesc"),
            relation.order("CASE WHEN desc IS NULL THEN 1 ELSE 0 END"),
            relation.order("CASE WHEN desc = 1 THEN 1 ELSE 0 END"),
            relation.order('"desc", `asc`, [desc], "", ``, [], \'\''),
            relation.order("CASE WHEN status = 'DESC' THEN 1 ELSE 0 END"),
            relation.order("CASE " \
              "WHEN label = '#{opts}" \
              " DESC, other' THEN 0 ELSE 1 END"),
            relation.order("id -- DESC"),
            relation.order("id --\n, desc"),
            relation.order("id -- DESC\n, name"),
            relation.order("id /* DESC */"),
            relation.order("/* #{opts} " \
              "id DESC, other */ name"),
            relation.order("id /**/"),
            relation.order("id /* unclosed DESC"),
            relation.order("id 'unclosed DESC"),
            relation.order('id "unclosed DESC'),
            relation.order("id `unclosed DESC"),
            relation.order("id [unclosed DESC"),
            relation.order("id + DESC"),
            relation.order("id DESC EXTRA"),
            relation.order("id DESC #{opts}"),
            relation.order("id DESC 1"),
            relation.order("id DE" "SC"),
            relation.order("#{opts}desc"),
            relation.order("id \x44ESC"),
            relation.order("\xFF DESC"),
            relation.order("valid #{opts} \xFF DESC"),
            relation.order("#{opts}"),
            relation.order(<<~ASC),
              #{opts}
              DESC
            ASC
            relation.order(<<~DESC),
              id
              ASC
            DESC
            relation.order(Other.sql("id DESC")),
            relation.order(Arel.grouping("id DESC")),
            relation.order(Arel.sql),
            relation.order(Arel.sql(123)),
            relation.order(Arel.sql("id DESC") { |x| x })
          ]
        end

        def column_named_desc_with_real_direction(relation)
          [
            relation.order(desc: :asc),
            relation.order("desc ASC"),
            relation.order("id DESC, desc"),
            relation.order("description DESC")
          ]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["rails_ar_order"])
    mutations = generator.generate("app/queries/excluded_orders.rb", source)
    assert_equal(
      [
        ["ExcludedOrders#column_named_desc_with_real_direction", ":asc", ":desc"],
        ["ExcludedOrders#column_named_desc_with_real_direction", "ASC", "DESC"],
        ["ExcludedOrders#column_named_desc_with_real_direction", "DESC", "ASC"],
        ["ExcludedOrders#column_named_desc_with_real_direction", "DESC", "ASC"]
      ],
      mutations.map { |m| [m.method_scope, m.original, m.replacement] }
    )
    assert_includes mutations.fetch(0).apply(source), "relation.order(desc: :desc)"
    assert_includes mutations.fetch(1).apply(source), 'relation.order("desc DESC")'
    assert_includes mutations.fetch(2).apply(source), 'relation.order("id ASC, desc")'
    assert_includes mutations.fetch(3).apply(source), 'relation.order("description ASC")'
  end

  def test_rails_ar_query_rewrites_where_not_and_removes_chained_distinct_unscoped_limit_and_offset
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "rails_ar_query"
    assert_equal ["rails_ar_query"], Rbymtnts::Mutators.build(["rails_ar_query"]).map(&:name)

    direct_mutator = Rbymtnts::Mutators::RailsArQuery.new
    assert_equal "rails_ar_query", direct_mutator.name
    assert_equal [], direct_mutator.mutate(Prism.parse("42\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
    prog_not = Prism.parse("User.where.not(a: 1)\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    assert_equal [], direct_mutator.mutate(prog_not)
    assert_equal [[".not", ""]],
      direct_mutator.mutate(prog_not.statements.body.first).map { |loc, rep| [loc.slice, rep] }
    prog_lim = Prism.parse("User.limit(10)\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    assert_equal [], direct_mutator.mutate(prog_lim)
    assert_equal [[".limit(10)", ""]],
      direct_mutator.mutate(prog_lim.statements.body.first).map { |loc, rep| [loc.slice, rep] }

    source = <<~RUBY
      class QueryBuilder
        def self.filtered(relation, max_items, start_at)
          a = relation.where.not(deleted_at: nil)
          b = where.not(archived: true)
          c = relation.where.not "status = ?", "banned"
          d = relation.where().not(muted: true)
          e = relation.distinct
          f = relation.distinct()
          g = relation.distinct(true)
          h = relation.unscoped
          i = relation.unscoped()
          j = relation.limit(max_items)
          k = relation.limit 5
          l = relation.offset(start_at)
          m = relation.offset 10
          n = relation.unscoped.where.not(banned: true).distinct.limit(20).offset(5).order(:id)
          [a, b, c, d, e, f, g, h, i, j, k, l, m, n]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["rails_ar_query"])
    mutations = generator.generate("app/queries/query_builder.rb", source)
    expected = [
      [3, "QueryBuilder.filtered", ".not", ""],
      [4, "QueryBuilder.filtered", ".not", ""],
      [5, "QueryBuilder.filtered", ".not", ""],
      [6, "QueryBuilder.filtered", "().not", ""],
      [7, "QueryBuilder.filtered", ".distinct", ""],
      [8, "QueryBuilder.filtered", ".distinct()", ""],
      [9, "QueryBuilder.filtered", ".distinct(true)", ""],
      [10, "QueryBuilder.filtered", ".unscoped", ""],
      [11, "QueryBuilder.filtered", ".unscoped()", ""],
      [12, "QueryBuilder.filtered", ".limit(max_items)", ""],
      [13, "QueryBuilder.filtered", ".limit 5", ""],
      [14, "QueryBuilder.filtered", ".offset(start_at)", ""],
      [15, "QueryBuilder.filtered", ".offset 10", ""],
      [16, "QueryBuilder.filtered", ".offset(5)", ""],
      [16, "QueryBuilder.filtered", ".limit(20)", ""],
      [16, "QueryBuilder.filtered", ".distinct", ""],
      [16, "QueryBuilder.filtered", ".not", ""],
      [16, "QueryBuilder.filtered", ".unscoped", ""]
    ]

    assert_equal expected, mutations.map { |m| [m.start_line, m.method_scope, m.original, m.replacement] }
    mutations.each do |mutation|
      assert_equal "rails_ar_query", mutation.mutator
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
      assert RubyVM::InstructionSequence.compile(mutated)
    end

    eval_source = <<~RUBY
      class MiniRel
        def initialize(rows, default_active: true)
          @rows = rows
          @default_active = default_active
        end

        def unscoped = MiniRel.new(@rows, default_active: false)

        def where(cond = :__chain__)
          return WhereChain.new(self) if cond == :__chain__

          select_rows { |r| cond.all? { |k, v| r[k] == v } }
        end

        def where_not(cond)
          select_rows { |r| !cond.all? { |k, v| r[k] == v } }
        end

        def distinct = MiniRel.new(active_rows.uniq, default_active: false)
        def offset(n) = MiniRel.new(active_rows.drop(n), default_active: false)
        def limit(n) = MiniRel.new(active_rows.take(n), default_active: false)
        def ids = active_rows.map { |r| r[:id] }

        private

        def active_rows
          @default_active ? @rows.select { |r| r[:active] } : @rows
        end

        def select_rows(&pred)
          MiniRel.new(active_rows.select(&pred), default_active: false)
        end

        class WhereChain
          def initialize(rel) = @rel = rel
          def not(cond) = @rel.where_not(cond)
        end
      end

      module SampleQueries
        def self.run(rel)
          rel.unscoped.where.not(muted: true).distinct.offset(1).limit(2).ids
        end
      end
    RUBY

    rows = [
      {id: 1, active: false, muted: false},
      {id: 2, active: true, muted: true},
      {id: 3, active: true, muted: false},
      {id: 3, active: true, muted: false},
      {id: 4, active: true, muted: false},
      {id: 5, active: true, muted: false}
    ]
    eval_muts = generator.generate("lib/sample_queries.rb", eval_source)
    assert_equal 5, eval_muts.size

    mod_orig = Module.new
    mod_orig.module_eval(eval_source, __FILE__, __LINE__) # standard:disable Security/Eval
    orig_result = mod_orig::SampleQueries.run(mod_orig::MiniRel.new(rows))
    assert_equal [3, 4], orig_result

    eval_muts.each do |mutation|
      mod_mut = Module.new
      mod_mut.module_eval(mutation.apply(eval_source), __FILE__, __LINE__) # standard:disable Security/Eval
      mut_result = mod_mut::SampleQueries.run(mod_mut::MiniRel.new(rows))
      refute_equal orig_result, mut_result, "Expected behavioral change for #{mutation.original.inspect}"
    end
  end

  def test_rails_ar_query_preserves_valid_syntax_across_multiline_chains_safe_navigation_and_token_boundaries
    source = <<~RUBY
      class SyntaxChains
        def leading_dot(relation, cond, other)
          a = relation
            .where(active: true) # keep comment
            # keep standalone comment
            .unscoped
            .where
            .not(
              banned: true
            )
            .distinct
            .offset(
              5
            )
            .limit(10)
          b = relation
            .where(active: true)
            .limit(10) if cond
          c = relation
            .unscoped # dropped when joining modifier
            .limit(10)if cond
          d = wrap(
            relation
              .where(active: true)
              .limit(10),
            other: other
          )
          e = [
            relation
              .unscoped,
            other
          ]
          f = [
            relation
              .limit(10),
          ]
          [a, b, c, d, e, f]
        end

        def trailing_dot(relation)
          x = relation.
            unscoped.
            where.
            not(banned: true).
            distinct.
            offset(5).
            limit(10)
          y = relation.
            unscoped
            .distinct
          z = relation&.
            unscoped.
            distinct
          [x, y, z]
        end

        def safe_nav(relation)
          [
            relation&.where&.not(deleted_at: nil),
            relation&.where.not(deleted_at: nil),
            relation.where&.not(deleted_at: nil),
            relation&.unscoped&.distinct&.offset(5)&.limit(10)&.to_a
          ]
        end

        def same_line_heredoc(relation)
          [
            relation.where.not("body = ?", <<~SQL),
              archived
            SQL
            [<<~TXT, relation.limit(10)]
              note
            TXT
          ]
        end

        def token_boundaries(relation, other, cond)
          x = relation.limit(10)if cond
          y = relation!.limit(10)== other
          [x, y]
        end

        def compact_end(rel) = begin; rel.limit(10)end
      end
    RUBY

    direct_mutator = Rbymtnts::Mutators::RailsArQuery.new
    parsed_prog = Prism.parse(source, version: Rbymtnts::Generator::PRISM_VERSION).value
    stack = [parsed_prog]
    while (current = stack.pop)
      direct_mutator.mutate(current).each do |loc, rep|
        mutated = Rbymtnts::Mutation.replace_bytes(source.b, loc.start_offset, loc.end_offset, rep.b)
        assert Prism.parse_success?(mutated, version: Rbymtnts::Generator::PRISM_VERSION),
          "Direct mutate returned invalid syntax for #{loc.slice.inspect} -> #{rep.inspect}"
      end
      stack.concat(current.compact_child_nodes.reverse)
    end

    generator = Rbymtnts::Generator.for_mutators(["rails_ar_query"])
    mutations = generator.generate("app/queries/syntax_chains.rb", source)
    assert_equal 32, mutations.size

    col0_source = "rel # keep col0 comment\n.limit(10)\n.offset(5)\n"
    col0_mutations = generator.generate("app/queries/col0.rb", col0_source)
    assert_equal [[2, 2, ".limit(10)", "#"], [3, 3, ".offset(5)", ""]],
      col0_mutations.map { |m| [m.start_line, m.end_line, m.original, m.replacement] }.sort_by(&:first)

    mutations.each do |mutation|
      assert_equal "rails_ar_query", mutation.mutator
      refute_includes ["\n".b, "\r".b], source.b.byteslice(mutation.start_offset, 1),
        "start_offset must not point at newline byte: #{mutation.inspect}"
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?,
        "Syntax error in Prism for #{mutation.inspect}:\n#{mutated}"
      assert RubyVM::InstructionSequence.compile(mutated)
    end

    unscoped_mut = mutations.find { |m| m.start_line == 6 && m.end_line == 6 }
    assert_equal [".unscoped", "#"], [unscoped_mut.original, unscoped_mut.replacement]
    assert_includes unscoped_mut.apply(source), ".where(active: true) # keep comment\n      # keep standalone comment\n      #\n      .where"

    where_not_mut = mutations.find { |m| m.start_line == 7 && m.end_line == 8 }
    assert_equal ["where\n      .not", "where"], [where_not_mut.original, where_not_mut.replacement]

    multiline_offset_mut = mutations.find { |m| m.start_line == 12 && m.end_line == 14 }
    assert_equal [".offset(\n        5\n      )", "#\n#\n#"], [multiline_offset_mut.original, multiline_offset_mut.replacement]

    end_limit_mut = mutations.find { |m| m.start_line == 15 && m.end_line == 15 }
    assert_equal [".limit(10)", ""], [end_limit_mut.original, end_limit_mut.replacement]

    join_space_mut = mutations.find { |m| m.start_line == 20 && m.end_line == 21 && m.original.include?(".limit(10)") }
    assert_equal ["d # dropped when joining modifier\n      .limit(10)", "d "],
      [join_space_mut.original, join_space_mut.replacement]

    comma_call_mut = mutations.find { |m| m.start_line == 24 && m.end_line == 25 }
    assert_equal [")\n        .limit(10)", ")"], [comma_call_mut.original, comma_call_mut.replacement]

    comma_array_mut = mutations.find { |m| m.start_line == 29 && m.end_line == 30 }
    assert_equal ["n\n        .unscoped", "n"], [comma_array_mut.original, comma_array_mut.replacement]

    trailing_comma_mut = mutations.find { |m| m.start_line == 34 && m.end_line == 35 }
    assert_equal ["n\n        .limit(10)", "n"], [trailing_comma_mut.original, trailing_comma_mut.replacement]

    trailing_muts = mutations.select { |m| m.method_scope == "SyntaxChains#trailing_dot" }
    assert_equal(
      [
        [46, 47, ".\n      limit(10)", ""],
        [46, 46, "offset(5).", ""],
        [45, 45, "distinct.", ""],
        [43, 44, ".\n      not", ""],
        [42, 42, "unscoped.", ""],
        [50, 50, ".distinct", ""],
        [48, 49, ".\n      unscoped", ""],
        [52, 53, ".\n      distinct", ""],
        [51, 52, "&.\n      unscoped", ""]
      ],
      trailing_muts.map { |m| [m.start_line, m.end_line, m.original, m.replacement] }
    )

    heredoc_muts = mutations.select { |m| m.method_scope == "SyntaxChains#same_line_heredoc" }
    assert_equal [[68, 68, ".not", ""], [71, 71, ".limit(10)", ""]],
      heredoc_muts.map { |m| [m.start_line, m.end_line, m.original, m.replacement] }

    boundary_muts = mutations.select { |m| m.method_scope == "SyntaxChains#token_boundaries" || m.method_scope == "SyntaxChains#compact_end" }
    assert_equal [[".limit(10)", " "], [".limit(10)", " "], [".limit(10)", " "]],
      boundary_muts.map { |m| [m.original, m.replacement] }
    assert_includes boundary_muts.fetch(0).apply(source), "x = relation if cond"
    assert_includes boundary_muts.fetch(1).apply(source), "y = relation! == other"
    assert_includes boundary_muts.fetch(2).apply(source), "begin; rel end"

    directive_source = <<~RUBY
      def chain_with_directives(relation)
        a = relation
          .where(active: true) # rbymtnts:disable -- must not disable next line
          .unscoped # rbymtnts:disable rails_ar_query -- keep unscoped only
          .distinct
          # rbymtnts:disable-next-line rails_ar_query -- keep offset only
          .offset(1)
          .limit(2)
        b = relation.
          unscoped. # rbymtnts:disable rails_ar_query -- keep trailing unscoped only
          distinct.
          limit(2)
        [a, b]
      end
    RUBY
    directives = Rbymtnts::CommentDirectives.parse(directive_source, file_path: "app/queries/directives.rb")
    active_dirs, ignored_dirs = generator.generate_with_ignored("app/queries/directives.rb", directive_source) do |m|
      directives.ignore_match(m)
    end
    assert_equal(
      [
        [8, 8, ".limit(2)", ""],
        [5, 5, ".distinct", "#"],
        [11, 12, ".\n    limit(2)", ""],
        [11, 11, "distinct.", ""]
      ],
      active_dirs.map { |m| [m.start_line, m.end_line, m.original, m.replacement] }
    )
    assert_equal(
      [
        [7, 6, ".offset(1)"],
        [4, 4, ".unscoped"],
        [10, 10, "unscoped."]
      ],
      ignored_dirs.map { |ig| [ig.mutation.start_line, ig.directive_line, ig.mutation.original] }
    )

    diff_filtered, diff_ignored = generator.generate_filtered(
      "app/queries/directives.rb",
      directive_source,
      line_ranges: [3..4, 10..10]
    ) { false }
    assert_equal 0, diff_ignored
    assert_equal [[4, 4, ".unscoped"], [10, 10, "unscoped."]],
      diff_filtered.map { |m| [m.start_line, m.end_line, m.original] }

    crlf_source = "\xEF\xBB\xBFrel\r\n  .where\r\n  .not(a: 1)\r\n  .limit(10)\r\n  .offset(5)\r\n".b
    crlf_mutations = generator.generate("lib/crlf_query.rb", crlf_source)
    assert_equal 3, crlf_mutations.size
    assert_equal(
      [
        "#{+"\xEF\xBB\xBF".b}rel\r\n  .where\r\n  .not(a: 1)\r\n  .limit(10)\r\n  \r\n".b,
        "#{+"\xEF\xBB\xBF".b}rel\r\n  .where\r\n  .not(a: 1)\r\n  #\r\n  .offset(5)\r\n".b,
        "#{+"\xEF\xBB\xBF".b}rel\r\n  .where(a: 1)\r\n  .limit(10)\r\n  .offset(5)\r\n".b
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      集合.where.not(削除: true).limit(5)
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc_query.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, ".limit(5)".encode("EUC-JP").b, "".b),
        replace_once(euc_source.b, ".not".encode("EUC-JP").b, "".b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_rails_ar_query_skips_eager_loading_non_ar_calls_blocks_and_unsafe_arguments
    source = <<~RUBY
      class ExcludedQueries
        def eager_loading_and_non_ar(relation, items)
          [
            relation.includes(:posts),
            relation.preload(:profile),
            relation.eager_load(:comments),
            relation.includes(:posts).preload(:profile).eager_load(:comments),
            items.select { |x| x > 0 },
            items.reject { |x| x < 0 },
            relation.joins(:posts),
            relation.where(active: true),
            relation.pluck(:id),
            relation.group(:role),
            relation.having("count(*) > 1")
          ]
        end

        def blocks_receivers_and_arity(relation, where, args, blk)
          [
            relation.unscoped { relation.all },
            relation.distinct { |x| x },
            relation.limit(10) { |x| x },
            relation.limit(10, &blk),
            relation.where { 1 }.not(a: 1),
            relation.where(&blk).not(a: 1),
            relation.where.not(a: 1) { |x| x },
            distinct,
            unscoped,
            limit(10),
            offset(5),
            relation::limit(10),
            where.not(a: 1),
            (relation.where).not(a: 1),
            relation.where.or(relation),
            relation.having.not(a: 1),
            relation.having
              .not(a: 1),
            relation.where.not,
            relation.where(a: 1).not(b: 2),
            relation.unscoped(true),
            relation.distinct(1, 2),
            relation.distinct(on: :id),
            relation.limit,
            relation.limit(),
            relation.limit(1, 2),
            relation.limit(max: 10),
            relation.limit(*args),
            relation.offset,
            relation.offset(),
            relation.offset(1, 2),
            relation.offset(x: 1, y: 2)
          ]
        end

        def forward(...)
          target.limit(...)
        end

        class EmptyScope; end

        def scope_heredoc_and_precedence_guards(relation, limits)
          where = [10] if false
          local_shadow_where = where().not [0]
          local_shadow_where_symbol = where().not :a
          empty_proc = proc {}
          assigned = relation.limit(n = 10)
          sole_numbered = -> { relation.limit(_1) }
          max_numbered_lambda = -> { [_1, relation.limit(_2)] }
          mixed_numbered_block = limits.map { [_1, relation.limit(_1 + _2)] }
          sole_it = -> { relation.offset(it) }
          in_arg_heredoc = relation.limit(<<~NUM.to_i)
            10
          NUM
          crossed_empty_delim = [<<"", relation.where
          keep_me

            .not(a: 1)]

          crossed_empty_chain = [<<"", relation.
          keep_me

            limit(10)]

          crossed_where_parens = [<<~TXT, relation.where(
            body
          TXT
          ).not(a: 1)]
          crossed_where_not = [<<~TXT, relation.where
            body
          TXT
            .not(a: 1)]
          crossed_limit_parens = [<<~TXT, relation.limit(
            body
          TXT
            10)]
          crossed_trailing_chain = [<<~TXT, relation.
            body
          TXT
            limit(10)]
          subtraction = rel_method.limit(10) -1
          chained_subtraction = obj.bar.limit(10) -1
          shared_numbered = limits.map { relation.where(id: _1).limit(_1) }
          sibling_numbered = limits.map { tmp = _1; [tmp, relation.limit(_1)] }
          shared_lambda = -> { relation.where(id: _1).limit(_1) }
          shared_it = limits.map { relation.where(id: it).offset(it) }
          [where, local_shadow_where, local_shadow_where_symbol, empty_proc, assigned, n, sole_numbered, max_numbered_lambda, mixed_numbered_block, sole_it, in_arg_heredoc, crossed_empty_delim, crossed_empty_chain, crossed_where_parens, crossed_where_not, crossed_limit_parens, crossed_trailing_chain, subtraction, chained_subtraction, shared_numbered, sibling_numbered, shared_lambda, shared_it]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["rails_ar_query"])
    mutations = generator.generate("app/queries/excluded_queries.rb", source)
    assert_equal(
      [
        *([["ExcludedQueries#scope_heredoc_and_precedence_guards", ".offset(it)", ""]] if RUBY_VERSION < "3.4"),
        ["ExcludedQueries#scope_heredoc_and_precedence_guards", ".limit(_1)", ""],
        ["ExcludedQueries#scope_heredoc_and_precedence_guards", ".limit(_1)", ""],
        ["ExcludedQueries#scope_heredoc_and_precedence_guards", ".limit(_1)", ""],
        ["ExcludedQueries#scope_heredoc_and_precedence_guards", ".offset(it)", ""]
      ],
      mutations.map { |m| [m.method_scope, m.original, m.replacement] }
    )
    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
      prev_verbose = $VERBOSE
      begin
        $VERBOSE = nil
        assert RubyVM::InstructionSequence.compile(mutated)
      ensure
        $VERBOSE = prev_verbose
      end
    end
  end

  def test_rails_validation_option_and_rails_callback_option_are_default_and_deduplicate_with_collection_empty
    default_names = Rbymtnts::Generator.default_mutators.map(&:name)
    assert_includes default_names, "rails_validation_option"
    assert_includes default_names, "rails_callback_option"
    assert_equal(
      %w[rails_validation_option rails_callback_option],
      Rbymtnts::Mutators.build(%w[rails_validation_option rails_callback_option]).map(&:name)
    )

    source = <<~RUBY
      class Follow < ApplicationRecord
        validates :account_id, uniqueness: { scope: :target_account_id }, if: :active?
        before_validation :set_uri, on: :create
      end
    RUBY

    default_generated = Rbymtnts::Generator.new.generate("app/models/follow.rb", source)
    default_hit = default_generated.map(&:mutator)
    assert_includes default_hit, "rails_validation_option"
    assert_includes default_hit, "rails_callback_option"
    assert_equal 1, default_generated.count { |m| m.replacement == "{}" }

    selected = Rbymtnts::Generator.for_mutators(%w[rails_validation_option rails_callback_option])
      .generate("app/models/follow.rb", source)
    assert_equal(
      [
        ["rails_validation_option", ", if: :active?", ""],
        ["rails_validation_option", "{ scope: :target_account_id }", "{}"],
        ["rails_callback_option", ", on: :create", ""],
        ["rails_callback_option", ":create", ":update"]
      ],
      selected.map { |m| [m.mutator, m.original, m.replacement] }
    )
    selected.each { |m| assert_nil m.method_scope }
  end

  def test_rails_validation_option_mutates_conditions_contexts_and_uniqueness_scope_preserving_syntax
    source = <<~RUBY
      class Account < ApplicationRecord
        validates :website, presence: true, if: :website?
        validates! :token, presence: true, unless: :guest?, on: :create
        validate :check_quota, if: -> { active? }, on: :update
        validate if: :strict_mode? do
          errors.add(:base, :invalid)
        end
        validate(on: :create) { errors.add(:base, :invalid) }
        validate on: :update, &:verify_state
        validates_with CustomValidator, if: :enabled?
        validates_each :tags, unless: :skip_tags? do |record, attr, val|
          record.errors.add(attr) if val.nil?
        end
        validates_associated :profile, on: :create
        validates_absence_of :legacy_id, if: :modern?
        validates_acceptance_of :terms, on: :create
        validates_comparison_of :end_at, greater_than: :start_at, unless: :open_ended?
        validates_confirmation_of :password, if: :password_required?
        validates_exclusion_of :subdomain, in: %w[admin], on: :update
        validates_format_of :code, with: /\\A[a-z]+\\z/, if: :code?
        validates_inclusion_of :role, in: %w[member owner], unless: :system?
        validates_length_of :bio, maximum: 500, if: :bio?
        validates_size_of :handle, minimum: 2, unless: :anonymous?
        validates_numericality_of :quota, only_integer: true, on: :create
        validates_presence_of :email, if: :human?
        validates_uniqueness_of :slug, scope: :organization_id, if: :published?

        validates :account_id, uniqueness: { scope: :target_account_id }
        validates :handle_lc, uniqueness: { scope: [:domain, :tenant_id], case_sensitive: false }
        validates :external_id, uniqueness: { case_sensitive: false, scope: :provider_id }
        validates :scoped_parens, uniqueness: ({ scope: :group_id })
        validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :create }
        validates :password, length: { minimum: 8, if: :enforce_len?, on: :update }
        validates :published_slug, presence: true, on: :publish
        validates :multi_ctx, presence: true, on: [:create, :update]

        validates :delim_sym, presence: true, "if": :check_a?, 'unless': :check_b?, :on => %s(create)
        validates :quoted_on, presence: true, on: :"update"
        validates :paren_on, presence: true, on: (:create)
        validates :tight_percent, presence: true, on:%s(update)
        validates_each :tight_do, on: :"create"do |r, a, _v|
          r.errors.add(a)
        end
        validates :braced_opts, { presence: true, if: :braced?, on: :create }
        validates :braced_uniq, { uniqueness: { scope: :braced_org_id } }
        validate({ unless: :skip_braced? }) { errors.add(:base) }

        on = :create
        scope = :workspace_id
        validates(:punned_attr, presence: true, on:, uniqueness: { scope: })
        _ = [on, scope]

        validates :unparen_multiline,
          presence: true,
          if: :multiline_if? # keep trailing comment
        validates(
          :paren_trailing_comma,
          uniqueness: {
            scope: :blog_id, # inner comment
          },
          on: :create, # outer comment
        )
        validates(
          :multi_elem_trailing_comma,
          uniqueness: {
            case_sensitive: false,
            scope: :tenant_id,
          },
        )
        validates :splat_mix, presence: true, **EXTRA_RULES, if: :splat_cond?
      rescue NameError
        validates :rescued_attr, presence: true, if: :rescued?
      ensure
        validates :ensured_attr, presence: true, unless: :ensured?
      end

      class EnsureBoundaryModel < ApplicationRecord
        validates :tight_ensure, presence: true, on: :"create"ensure
        nil
      end

      class LegacyRecord < ::ActiveRecord::Base
        validates :legacy_code, uniqueness: { scope: :legacy_group_id }, on: :update
      end

      module Sluggable
        extend ActiveSupport::Concern

        included do
          validates :concern_slug, uniqueness: { scope: :parent_id }, if: :sluggable?
        end
      end

      module BracedSluggable
        extend ::ActiveSupport::Concern
        included { validates_presence_of :braced_slug, unless: :draft? }
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_validation_option]).generate("app/models/account.rb", source)
    expected = [
      ["validates :website, presence: true, if: :website?", "validates :website, presence: true"],

      ["validates! :token, presence: true, unless: :guest?, on: :create", "validates! :token, presence: true, on: :create"],
      ["validates! :token, presence: true, unless: :guest?, on: :create", "validates! :token, presence: true, unless: :guest?"],
      ["validates! :token, presence: true, unless: :guest?, on: :create", "validates! :token, presence: true, unless: :guest?, on: :update"],

      ["validate :check_quota, if: -> { active? }, on: :update", "validate :check_quota, on: :update"],
      ["validate :check_quota, if: -> { active? }, on: :update", "validate :check_quota, if: -> { active? }"],
      ["validate :check_quota, if: -> { active? }, on: :update", "validate :check_quota, if: -> { active? }, on: :create"],

      ["validate if: :strict_mode? do", "validate() do"],

      ["validate(on: :create) { errors.add(:base, :invalid) }", "validate() { errors.add(:base, :invalid) }"],
      ["validate(on: :create) { errors.add(:base, :invalid) }", "validate(on: :update) { errors.add(:base, :invalid) }"],

      ["validate on: :update, &:verify_state", "validate(&:verify_state)"],
      ["validate on: :update, &:verify_state", "validate on: :create, &:verify_state"],

      ["validates_with CustomValidator, if: :enabled?", "validates_with CustomValidator"],
      ["validates_each :tags, unless: :skip_tags? do |record, attr, val|", "validates_each :tags do |record, attr, val|"],

      ["validates_associated :profile, on: :create", "validates_associated :profile"],
      ["validates_associated :profile, on: :create", "validates_associated :profile, on: :update"],

      ["validates_absence_of :legacy_id, if: :modern?", "validates_absence_of :legacy_id"],

      ["validates_acceptance_of :terms, on: :create", "validates_acceptance_of :terms"],
      ["validates_acceptance_of :terms, on: :create", "validates_acceptance_of :terms, on: :update"],

      ["validates_comparison_of :end_at, greater_than: :start_at, unless: :open_ended?", "validates_comparison_of :end_at, greater_than: :start_at"],
      ["validates_confirmation_of :password, if: :password_required?", "validates_confirmation_of :password"],

      ["validates_exclusion_of :subdomain, in: %w[admin], on: :update", "validates_exclusion_of :subdomain, in: %w[admin]"],
      ["validates_exclusion_of :subdomain, in: %w[admin], on: :update", "validates_exclusion_of :subdomain, in: %w[admin], on: :create"],

      ['validates_format_of :code, with: /\A[a-z]+\z/, if: :code?', 'validates_format_of :code, with: /\A[a-z]+\z/'],
      ["validates_inclusion_of :role, in: %w[member owner], unless: :system?", "validates_inclusion_of :role, in: %w[member owner]"],
      ["validates_length_of :bio, maximum: 500, if: :bio?", "validates_length_of :bio, maximum: 500"],
      ["validates_size_of :handle, minimum: 2, unless: :anonymous?", "validates_size_of :handle, minimum: 2"],

      ["validates_numericality_of :quota, only_integer: true, on: :create", "validates_numericality_of :quota, only_integer: true"],
      ["validates_numericality_of :quota, only_integer: true, on: :create", "validates_numericality_of :quota, only_integer: true, on: :update"],

      ["validates_presence_of :email, if: :human?", "validates_presence_of :email"],

      ["validates_uniqueness_of :slug, scope: :organization_id, if: :published?", "validates_uniqueness_of :slug, if: :published?"],
      ["validates_uniqueness_of :slug, scope: :organization_id, if: :published?", "validates_uniqueness_of :slug, scope: :organization_id"],

      ["validates :account_id, uniqueness: { scope: :target_account_id }", "validates :account_id, uniqueness: {}"],
      ["validates :handle_lc, uniqueness: { scope: [:domain, :tenant_id], case_sensitive: false }", "validates :handle_lc, uniqueness: { case_sensitive: false }"],
      ["validates :external_id, uniqueness: { case_sensitive: false, scope: :provider_id }", "validates :external_id, uniqueness: { case_sensitive: false }"],
      ["validates :scoped_parens, uniqueness: ({ scope: :group_id })", "validates :scoped_parens, uniqueness: ({})"],

      ["validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :create }", "validates! :strict_email, uniqueness: { if: :verify_uniq?, unless: :imported?, on: :create }"],
      ["validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :create }", "validates! :strict_email, uniqueness: { scope: :org_id, unless: :imported?, on: :create }"],
      ["validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :create }", "validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, on: :create }"],
      ["validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :create }", "validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported? }"],
      ["validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :create }", "validates! :strict_email, uniqueness: { scope: :org_id, if: :verify_uniq?, unless: :imported?, on: :update }"],

      ["validates :password, length: { minimum: 8, if: :enforce_len?, on: :update }", "validates :password, length: { minimum: 8, on: :update }"],
      ["validates :password, length: { minimum: 8, if: :enforce_len?, on: :update }", "validates :password, length: { minimum: 8, if: :enforce_len? }"],
      ["validates :password, length: { minimum: 8, if: :enforce_len?, on: :update }", "validates :password, length: { minimum: 8, if: :enforce_len?, on: :create }"],

      ["validates :published_slug, presence: true, on: :publish", "validates :published_slug, presence: true"],
      ["validates :multi_ctx, presence: true, on: [:create, :update]", "validates :multi_ctx, presence: true"],

      ["validates :delim_sym, presence: true, \"if\": :check_a?, 'unless': :check_b?, :on => %s(create)", "validates :delim_sym, presence: true, 'unless': :check_b?, :on => %s(create)"],
      ["validates :delim_sym, presence: true, \"if\": :check_a?, 'unless': :check_b?, :on => %s(create)", "validates :delim_sym, presence: true, \"if\": :check_a?, :on => %s(create)"],
      ["validates :delim_sym, presence: true, \"if\": :check_a?, 'unless': :check_b?, :on => %s(create)", "validates :delim_sym, presence: true, \"if\": :check_a?, 'unless': :check_b?"],
      ["validates :delim_sym, presence: true, \"if\": :check_a?, 'unless': :check_b?, :on => %s(create)", "validates :delim_sym, presence: true, \"if\": :check_a?, 'unless': :check_b?, :on => %s(update)"],

      ['validates :quoted_on, presence: true, on: :"update"', "validates :quoted_on, presence: true"],
      ['validates :quoted_on, presence: true, on: :"update"', 'validates :quoted_on, presence: true, on: :"create"'],

      ["validates :paren_on, presence: true, on: (:create)", "validates :paren_on, presence: true"],
      ["validates :paren_on, presence: true, on: (:create)", "validates :paren_on, presence: true, on: (:update)"],

      ["validates :tight_percent, presence: true, on:%s(update)", "validates :tight_percent, presence: true"],
      ["validates :tight_percent, presence: true, on:%s(update)", "validates :tight_percent, presence: true, on:%s(create)"],

      ['validates_each :tight_do, on: :"create"do |r, a, _v|', "validates_each :tight_do do |r, a, _v|"],
      ['validates_each :tight_do, on: :"create"do |r, a, _v|', 'validates_each :tight_do, on: :"update"do |r, a, _v|'],

      ["validates :braced_opts, { presence: true, if: :braced?, on: :create }", "validates :braced_opts, { presence: true, on: :create }"],
      ["validates :braced_opts, { presence: true, if: :braced?, on: :create }", "validates :braced_opts, { presence: true, if: :braced? }"],
      ["validates :braced_opts, { presence: true, if: :braced?, on: :create }", "validates :braced_opts, { presence: true, if: :braced?, on: :update }"],

      ["validates :braced_uniq, { uniqueness: { scope: :braced_org_id } }", "validates :braced_uniq, { uniqueness: {} }"],

      ["validate({ unless: :skip_braced? }) { errors.add(:base) }", "validate({}) { errors.add(:base) }"],

      ["validates(:punned_attr, presence: true, on:, uniqueness: { scope: })", "validates(:punned_attr, presence: true, uniqueness: { scope: })"],
      ["validates(:punned_attr, presence: true, on:, uniqueness: { scope: })", "validates(:punned_attr, presence: true, on:, uniqueness: {})"],

      ["    presence: true,\n    if: :multiline_if? # keep trailing comment\n", "    presence: true\n     # keep trailing comment\n"],

      ["    },\n    on: :create, # outer comment\n", "    },\n     # outer comment\n"],
      ["    on: :create, # outer comment\n", "    on: :update, # outer comment\n"],
      ["    uniqueness: {\n      scope: :blog_id, # inner comment\n    },\n", "    uniqueness: {\n       # inner comment\n    },\n"],

      ["      case_sensitive: false,\n      scope: :tenant_id,\n", "      case_sensitive: false,\n      \n"],

      ["validates :splat_mix, presence: true, **EXTRA_RULES, if: :splat_cond?", "validates :splat_mix, presence: true, **EXTRA_RULES"],
      ["validates :rescued_attr, presence: true, if: :rescued?", "validates :rescued_attr, presence: true"],
      ["validates :ensured_attr, presence: true, unless: :ensured?", "validates :ensured_attr, presence: true"],

      ['validates :tight_ensure, presence: true, on: :"create"ensure', "validates :tight_ensure, presence: true ensure"],
      ['validates :tight_ensure, presence: true, on: :"create"ensure', 'validates :tight_ensure, presence: true, on: :"update"ensure'],

      ["validates :legacy_code, uniqueness: { scope: :legacy_group_id }, on: :update", "validates :legacy_code, uniqueness: { scope: :legacy_group_id }"],
      ["validates :legacy_code, uniqueness: { scope: :legacy_group_id }, on: :update", "validates :legacy_code, uniqueness: { scope: :legacy_group_id }, on: :create"],
      ["validates :legacy_code, uniqueness: { scope: :legacy_group_id }, on: :update", "validates :legacy_code, uniqueness: {}, on: :update"],

      ["validates :concern_slug, uniqueness: { scope: :parent_id }, if: :sluggable?", "validates :concern_slug, uniqueness: { scope: :parent_id }"],
      ["validates :concern_slug, uniqueness: { scope: :parent_id }, if: :sluggable?", "validates :concern_slug, uniqueness: {}, if: :sluggable?"],

      ["validates_presence_of :braced_slug, unless: :draft?", "validates_presence_of :braced_slug"]
    ]

    assert_equal expected.map { |from, to| replace_once(source, from, to) }, mutations.map { |m| m.apply(source) }
    mutations.each do |mutation|
      assert_equal "rails_validation_option", mutation.mutator
      assert_nil mutation.method_scope
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutated
      assert RubyVM::InstructionSequence.compile(mutated)
    end
  end

  def test_rails_validation_option_skips_boolean_numeric_non_models_locals_defs_and_heredoc_overlaps
    source = <<~RUBY
      class Account < ApplicationRecord
        validates :control, presence: true, if: :control?

        validates :bool_and_num,
          presence: true,
          allow_nil: true,
          allow_blank: false,
          strict: true,
          length: { minimum: 5, maximum: 20, allow_nil: true },
          numericality: { greater_than: 0, only_integer: true },
          uniqueness: { case_sensitive: false }

        validates :non_uniqueness_scope, custom_validator: { scope: :tenant_id }
        validates_with ScopedValidator, scope: :tenant_id, config: { if: :inner_config?, on: :create }
        validates :if_create_sym, presence: true, if: :create, unless: :update
        validates :quoted_custom_ctx, presence: true, on: :"publish"
        validates_presence_of :plain_attr_without_options
        validates(*PLAIN_ATTRS)
        validate { errors.add(:base, :plain_block) }

        validates :nil_noops, presence: true, if: nil, unless: (nil), on: nil, uniqueness: { scope: nil }
        validates :string_keys, presence: true, "if" => :a?, "on" => :create, uniqueness: { "scope" => :org_id }
        validates :interp_keys, presence: true, :"i\#{SUFFIX}" => :a?, :"uniquen\#{SUFFIX}" => { scope: :org_id }
        validates :splat_only, **VALIDATION_OPTS
        validates :uniqueness_bool, uniqueness: true
        validates :uniqueness_splat_subhash, uniqueness: { **UNIQ_OPTS }

        validates
        validates()
        validates if: :no_attr?
        validates({ if: :no_attr? })
        validate if: :no_method_or_block?
        validate({ if: :no_method_or_block? })
        validates_each { |r, a, v| }
        validates_presence_of
        self.validates :with_self, presence: true, if: :a?
        Account.validates :with_const, presence: true, if: :a?
        assigned = validates :assigned_attr, presence: true, if: :a?
        validates :conditional_decl, presence: true, if: :a? if Rails.env.production?

        validates :captures_local, presence: true, if: (local_pred = -> { true })
        validates :reuses_local, presence: true, if: local_pred
        validates :scope_local, uniqueness: { scope: (scope_col = :org_id) }
        validates :scope_local_multi, uniqueness: { scope: (scope_col2 = :org_id), case_sensitive: false }
        validates :reuses_scope_local, uniqueness: { scope: [scope_col, scope_col2] }
        validates :defines_helper, presence: true, if: def inline_pred? = true
        validates :defines_lambda_helper, presence: true, if: -> { def lazy_pred? = true }
        validates :scope_defines_helper, uniqueness: { scope: def inline_scope = :org_id }
        validates :scope_defines_multi, uniqueness: { scope: def inline_scope2 = :org_id, case_sensitive: false }

        validates :heredoc_in_if, presence: true, if: -> { <<~SQL.present? }
          SELECT 1
        SQL
        note(<<~DOC); validates :across_gap,
          gap body
        DOC
          if: :after_gap? do
          end
        note(<<~DOC); validates :across_on_pair, presence: true, on:
          pair body
        DOC
          :create
        note(<<~DOC); validates :across_subhash, uniqueness: { scope: :org_id\\
          , subhash gap
        DOC
          , case_sensitive: false }
        note(<<~DOC); validates :across_symbol, presence: true, on: :"cre\\
          sym body
        DOC
      ate"

        with_options if: :in_with_options? do
          validates :nested_opt, presence: true, if: :inner?
        end

        def instance_method
          validates :in_method, presence: true, if: :a?
        end

        class << self
          validates :in_singleton, presence: true, if: :a?
        end

        class PlainInner
          validates :in_plain_inner, presence: true, if: :a?
        end
      end

      class PostsController < ApplicationController
        validates :in_controller, presence: true, if: :a?
      end

      class AccountSerializer < ActiveModel::Serializer
        validates :in_serializer, presence: true, if: :a?
      end

      class SignupForm
        include ActiveModel::Attributes
        validates :active_model_without_validations, presence: true, if: :a?
      end

      class SubAccount < Account
        validates :in_subclass, presence: true, if: :a?
      end

      class CustomBase < BaseRecord
        validates :in_custom_base, presence: true, if: :a?
      end

      module Validatable
        extend ActiveSupport::Concern
        validates :in_module_body, presence: true, if: :a?

        class_methods do
          validates :in_class_methods, presence: true, if: :a?
        end

        included(base) do
          validates :in_included_with_arg, presence: true, if: :a?
        end

        included do
          validates :unshared_num_param, presence: true, if: _1.nil?
          validates :unshared_hash_param, uniqueness: { scope: _1, case_sensitive: false }
          validates :unshared_single_hash_param, uniqueness: { scope: _1 }
        end

        included do
          validates :shared_num_param, presence: _1, if: _1.nil?
          validates :shared_hash_param, uniqueness: { scope: _1, message: _1 }
        end
      end

      module PlainModule
        included do
          validates :in_plain_module, presence: true, if: :a?
        end
      end

      validates :at_top_level, presence: true, if: :a?
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_validation_option])
    mutations = generator.generate("app/models/account.rb", source)
    assert_equal(
      [
        [2, ", if: :control?", ""],
        [15, "if: :create, ", ""],
        [15, ", unless: :update", ""],
        [16, ', on: :"publish"', ""],
        [42, ", if: local_pred", ""],
        [45, "{ scope: [scope_col, scope_col2] }", "{}"],
        [62, ":create", ":update"],
        [123, ", if: _1.nil?", ""],
        [124, "scope: _1, ", ""],
        [125, "{ scope: _1 }", "{}"],
        [129, ", if: _1.nil?", ""],
        [130, "scope: _1, ", ""]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )
    mutations.each do |mutation|
      assert Prism.parse(mutation.apply(source), version: Rbymtnts::Generator::PRISM_VERSION).success?
    end

    crlf_source = [
      "\xEF\xBB\xBFclass Account口座 < ApplicationRecord",
      "  validates :名前, uniqueness: { scope: :組織_id }, on: :create # 一意",
      "end"
    ].map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = generator.generate("app/models/crlf.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, ", on: :create #".b, " #".b),
        replace_once(crlf_source, "on: :create #".b, "on: :update #".b),
        replace_once(crlf_source, "{ scope: :組織_id }".b, "{}".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      module Checkable検証
        extend ActiveSupport::Concern
        included do
          validates :表示名, presence: true, if: :有効? # 条件
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("app/models/concerns/euc.rb", euc_source) }
    assert_equal(
      [replace_once(euc_source.b, ", if: :有効? #".encode("EUC-JP").b, " #".encode("EUC-JP").b)],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_rails_callback_option_mutates_controller_model_and_concern_options_including_custom_controllers
    controller_source = <<~RUBY
      class Api::V1::FiltersController < Api::BaseController
        before_action :authenticate!, only: :index
        after_action :track_view, except: [:create, :update], if: :html?
        around_action :measure_time, only: %i[show edit], unless: :internal?
        prepend_before_action :check_ip, except: :health
        prepend_after_action :flush_headers, if: :streaming?
        prepend_around_action :with_locale, only: [:index]
        append_before_action :load_context, unless: :skip_context?
        append_after_action :audit_log, only: :destroy
        append_around_action :wrap_tx, except: :index
        skip_before_action :verify_authenticity_token, only: :webhook, raise: false
        skip_after_action :set_cache, except: [:show]
        skip_around_action :with_timezone, if: :utc_only?

        before_action only: :show do
          authorize_show!
        end
        before_action(except: :index) { authorize_non_index! }
        before_action only: :edit, &:authorize_edit!

        before_action :delim_keys, "only": :show, "if": :json?
        after_action :rocket_keys, :except => %i[index show]
        around_action :percent_key, %s(only) => :update
        before_action :both_present, only: [:index, :show], except: :show
        before_action :splat_and_only, **EXTRA_ACTION_OPTS, only: :show
        before_action :plain_without_options
        before_action { plain_block_callback! }
        before_action :braced_opts, { only: :index, if: :braced? }
        before_action({ except: :destroy }) { check_braced! }

        only = :index
        except = [:new, :create]
        before_action(:punned_action, only:)
        before_action :tight_punned, except:do
          check_tight!
        end
        _ = [only, except]

        before_action :unparen_multiline,
          only: [:show, :update],
          if: :multiline_guard? # keep comment
        before_action(
          :paren_trailing_comma,
          only: [:create, :destroy], # keep trailing
        )
      end

      class StandardController < ApplicationController
        before_action :require_login, only: :show
      end

      class BaseActionController < ActionController::Base
        after_action :record_metric, except: :index
      end

      class ApiBaseController < ActionController::API
        before_action :check_token, unless: :public_endpoint?
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_callback_option])
    ctrl_mutations = generator.generate("app/controllers/api/v1/filters_controller.rb", controller_source)
    expected_ctrl = [
      ["before_action :authenticate!, only: :index", "before_action :authenticate!"],
      ["before_action :authenticate!, only: :index", "before_action :authenticate!, except: :index"],

      ["after_action :track_view, except: [:create, :update], if: :html?", "after_action :track_view, if: :html?"],
      ["after_action :track_view, except: [:create, :update], if: :html?", "after_action :track_view, only: [:create, :update], if: :html?"],
      ["after_action :track_view, except: [:create, :update], if: :html?", "after_action :track_view, except: [:create, :update]"],

      ["around_action :measure_time, only: %i[show edit], unless: :internal?", "around_action :measure_time, unless: :internal?"],
      ["around_action :measure_time, only: %i[show edit], unless: :internal?", "around_action :measure_time, except: %i[show edit], unless: :internal?"],
      ["around_action :measure_time, only: %i[show edit], unless: :internal?", "around_action :measure_time, only: %i[show edit]"],

      ["prepend_before_action :check_ip, except: :health", "prepend_before_action :check_ip"],
      ["prepend_before_action :check_ip, except: :health", "prepend_before_action :check_ip, only: :health"],

      ["prepend_after_action :flush_headers, if: :streaming?", "prepend_after_action :flush_headers"],

      ["prepend_around_action :with_locale, only: [:index]", "prepend_around_action :with_locale"],
      ["prepend_around_action :with_locale, only: [:index]", "prepend_around_action :with_locale, except: [:index]"],

      ["append_before_action :load_context, unless: :skip_context?", "append_before_action :load_context"],

      ["append_after_action :audit_log, only: :destroy", "append_after_action :audit_log"],
      ["append_after_action :audit_log, only: :destroy", "append_after_action :audit_log, except: :destroy"],

      ["append_around_action :wrap_tx, except: :index", "append_around_action :wrap_tx"],
      ["append_around_action :wrap_tx, except: :index", "append_around_action :wrap_tx, only: :index"],

      ["skip_before_action :verify_authenticity_token, only: :webhook, raise: false", "skip_before_action :verify_authenticity_token, raise: false"],
      ["skip_before_action :verify_authenticity_token, only: :webhook, raise: false", "skip_before_action :verify_authenticity_token, except: :webhook, raise: false"],

      ["skip_after_action :set_cache, except: [:show]", "skip_after_action :set_cache"],
      ["skip_after_action :set_cache, except: [:show]", "skip_after_action :set_cache, only: [:show]"],

      ["skip_around_action :with_timezone, if: :utc_only?", "skip_around_action :with_timezone"],

      ["before_action only: :show do", "before_action() do"],
      ["before_action only: :show do", "before_action except: :show do"],

      ["before_action(except: :index) { authorize_non_index! }", "before_action() { authorize_non_index! }"],
      ["before_action(except: :index) { authorize_non_index! }", "before_action(only: :index) { authorize_non_index! }"],

      ["before_action only: :edit, &:authorize_edit!", "before_action(&:authorize_edit!)"],
      ["before_action only: :edit, &:authorize_edit!", "before_action except: :edit, &:authorize_edit!"],

      ['before_action :delim_keys, "only": :show, "if": :json?', 'before_action :delim_keys, "if": :json?'],
      ['before_action :delim_keys, "only": :show, "if": :json?', 'before_action :delim_keys, "except": :show, "if": :json?'],
      ['before_action :delim_keys, "only": :show, "if": :json?', 'before_action :delim_keys, "only": :show'],

      ["after_action :rocket_keys, :except => %i[index show]", "after_action :rocket_keys"],
      ["after_action :rocket_keys, :except => %i[index show]", "after_action :rocket_keys, :only => %i[index show]"],

      ["around_action :percent_key, %s(only) => :update", "around_action :percent_key"],
      ["around_action :percent_key, %s(only) => :update", "around_action :percent_key, %s(except) => :update"],

      ["before_action :both_present, only: [:index, :show], except: :show", "before_action :both_present, except: :show"],
      ["before_action :both_present, only: [:index, :show], except: :show", "before_action :both_present, only: [:index, :show]"],

      ["before_action :splat_and_only, **EXTRA_ACTION_OPTS, only: :show", "before_action :splat_and_only, **EXTRA_ACTION_OPTS"],
      ["before_action :splat_and_only, **EXTRA_ACTION_OPTS, only: :show", "before_action :splat_and_only, **EXTRA_ACTION_OPTS, except: :show"],

      ["before_action :braced_opts, { only: :index, if: :braced? }", "before_action :braced_opts, { if: :braced? }"],
      ["before_action :braced_opts, { only: :index, if: :braced? }", "before_action :braced_opts, { except: :index, if: :braced? }"],
      ["before_action :braced_opts, { only: :index, if: :braced? }", "before_action :braced_opts, { only: :index }"],

      ["before_action({ except: :destroy }) { check_braced! }", "before_action({}) { check_braced! }"],
      ["before_action({ except: :destroy }) { check_braced! }", "before_action({ only: :destroy }) { check_braced! }"],

      ["before_action(:punned_action, only:)", "before_action(:punned_action)"],
      ["before_action(:punned_action, only:)", "before_action(:punned_action, except: only)"],

      ["before_action :tight_punned, except:do", "before_action :tight_punned do"],
      ["before_action :tight_punned, except:do", "before_action :tight_punned, only: except do"],

      ["    only: [:show, :update],\n    if: :multiline_guard? # keep comment\n", "    \n    if: :multiline_guard? # keep comment\n"],
      ["    only: [:show, :update],\n", "    except: [:show, :update],\n"],
      ["    only: [:show, :update],\n    if: :multiline_guard? # keep comment\n", "    only: [:show, :update]\n     # keep comment\n"],

      ["    :paren_trailing_comma,\n    only: [:create, :destroy], # keep trailing\n", "    :paren_trailing_comma,\n     # keep trailing\n"],
      ["    only: [:create, :destroy], # keep trailing\n", "    except: [:create, :destroy], # keep trailing\n"],

      ["before_action :require_login, only: :show", "before_action :require_login"],
      ["before_action :require_login, only: :show", "before_action :require_login, except: :show"],

      ["after_action :record_metric, except: :index", "after_action :record_metric"],
      ["after_action :record_metric, except: :index", "after_action :record_metric, only: :index"],

      ["before_action :check_token, unless: :public_endpoint?", "before_action :check_token"]
    ]
    assert_equal expected_ctrl.map { |from, to| replace_once(controller_source, from, to) }, ctrl_mutations.map { |m| m.apply(controller_source) }
    ctrl_mutations.each do |mutation|
      assert_equal "rails_callback_option", mutation.mutator
      assert_nil mutation.method_scope
      mutated = mutation.apply(controller_source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutated
      assert RubyVM::InstructionSequence.compile(mutated)
    end

    custom_pack_source = <<~RUBY
      class Billing::InvoicesController < CustomWeb::Base
        before_action :authenticate_merchant!, only: [:create, :update]
        skip_before_action :verify_ip, except: :webhook
      end
    RUBY
    assert_empty generator.generate("packs/billing/controllers/invoices_controller.rb", custom_pack_source)
    configured = Rbymtnts::Generator.for_mutators(
      %w[rails_callback_option],
      rails_controller_superclasses: ["CustomWeb::Base"]
    )
    assert_equal(
      [
        ["only: [:create, :update]", ""],
        ["only:", "except:"],
        ["except: :webhook", ""],
        ["except:", "only:"]
      ],
      configured.generate("packs/billing/controllers/invoices_controller.rb", custom_pack_source)
        .map { |m| [m.original.lstrip.delete_prefix(", "), m.replacement] }
    )

    model_and_concern_source = <<~RUBY
      class Webhook < ApplicationRecord
        before_validation :normalize_url, on: :create, if: :url?
        after_validation :record_digest, on: :update
        before_save :encrypt_secret, if: :secret_changed?
        around_save :trace_save, unless: :silent?
        after_save :clear_cache, if: :persisted?
        before_create :assign_uid, unless: :uid?
        around_create :measure_create, if: :metrics?
        after_create :enqueue_welcome, if: :deliverable?
        before_update :snapshot_prev, if: :audited?
        around_update :measure_update, unless: :skip_metrics?
        after_update :notify_subscribers, if: :active?
        before_destroy :check_locks, unless: :force_destroy?
        around_destroy :measure_destroy, if: :metrics?
        after_destroy :purge_files, if: :attached?
        after_commit :publish_event, on: :create, unless: :draft?
        after_commit :cleanup_remote, on: :destroy
        after_commit :sync_index, on: [:create, :update]
        after_rollback :log_failure, on: :update
        after_create_commit :broadcast_created, if: :public?
        after_update_commit :broadcast_updated, unless: :quiet?
        after_destroy_commit :broadcast_deleted, if: :public?
        after_save_commit :refresh_materialized, if: :dirty?
        after_initialize :apply_defaults, if: :new_record?
        after_find :hydrate_virtual, unless: :lightweight?
        after_touch :expire_fragments, if: :cached?
      end

      class LegacyWebhook < ::ActiveRecord::Base
        after_commit :legacy_notify, on: %s(update)
      rescue NameError
        before_save :rescued_hook, if: :fallback?
      end

      module Auditable
        extend ActiveSupport::Concern

        included do
          before_action :set_request_actor, only: [:create, :update, :destroy], if: :authenticated?
          after_commit :write_audit_entry, on: :create, unless: :system_actor?
        end
      end

      module BracedAuditable
        extend ::ActiveSupport::Concern
        included { skip_before_action :check_csrf, only: :callback }
      end
    RUBY

    mc_mutations = generator.generate("app/models/webhook.rb", model_and_concern_source)
    assert_equal 42, mc_mutations.size
    mc_mutations.each do |mutation|
      assert_equal "rails_callback_option", mutation.mutator
      assert_nil mutation.method_scope
      mutated = mutation.apply(model_and_concern_source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutated
      assert RubyVM::InstructionSequence.compile(mutated)
    end
    by_line = mc_mutations.group_by(&:start_line).transform_values { |ms| ms.map { |m| [m.original, m.replacement] } }
    assert_equal [["on: :create, ", ""], [":create", ":update"], [", if: :url?", ""]], by_line[2]
    assert_equal [[", on: :update", ""], [":update", ":create"]], by_line[3]
    assert_equal [["on: :create, ", ""], [":create", ":update"], [", unless: :draft?", ""]], by_line[16]
    assert_equal [[", on: :destroy", ""]], by_line[17]
    assert_equal [[", on: [:create, :update]", ""]], by_line[18]
    assert_equal [[", on: :update", ""], [":update", ":create"]], by_line[19]
    assert_equal [[", on: %s(update)", ""], ["%s(update)", "%s(create)"]], by_line[30]
    assert_equal [["only: [:create, :update, :destroy], ", ""], ["only:", "except:"], [", if: :authenticated?", ""]], by_line[39]
    assert_equal [["on: :create, ", ""], [":create", ":update"], [", unless: :system_actor?", ""]], by_line[40]
    assert_equal [[", only: :callback", ""], ["only:", "except:"]], by_line[46]
  end

  def test_rails_callback_option_skips_non_rails_classes_mismatched_options_locals_defs_and_heredocs
    custom_controller_source = <<~RUBY
      class FlowController < BaseController
        before_action :prepare_step, only: :index, if: :ready?
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_callback_option])
    assert_equal 3, generator.generate("app/controllers/flow_controller.rb", custom_controller_source).size
    assert_empty generator.generate("lib/flow_controller.rb", custom_controller_source)
    assert_empty generator.generate("app/services/flow_controller.rb", custom_controller_source)
    assert_empty generator.generate("app/controllers_helper/flow_controller.rb", custom_controller_source)

    metal_source = <<~RUBY
      class RawEndpointsController < ActionController::Metal
        before_action :check_header, only: :index
      end
    RUBY
    assert_empty generator.generate("app/controllers/raw_endpoints_controller.rb", metal_source)

    source = <<~RUBY
      class PostsController < ApplicationController
        before_action :ctrl_control, only: :show

        before_action :on_in_controller, on: :create
        before_save :model_cb_in_controller, if: :dirty?, on: :create
        before_action :nil_opts, only: nil, except: (nil), if: nil, unless: nil
        before_action :string_keys, "only" => :show, "if" => :html?
        before_action :interp_key, :"on\#{SUFFIX}" => :show
        before_action :if_create_sym, if: :create, unless: :update
        before_action :raise_only, raise: false, prepend: true
        before_action :splat_only, **ACTION_OPTS

        before_action
        before_action()
        before_action only: :show
        before_action({ only: :show })
        skip_before_action(only: :show) { :ignored_block }
        skip_before_action(only: :show, &:ignored_block_arg)
        skip_after_action except: :index
        self.before_action :with_self, only: :show
        PostsController.before_action :with_const, only: :show
        assigned = before_action :assigned_cb, only: :show
        before_action :conditional_cb, only: :show if Rails.env.production?

        before_action :local_only, only: (target_actions = %i[show edit])
        after_action :reuses_only, only: target_actions
        before_action :def_if, if: def action_guard? = true
        before_action :heredoc_if, if: -> { <<~BODY.present? }
          ok
        BODY
        note(<<~DOC); before_action :across_gap,
          gap
        DOC
          only: :show do
          end

        with_options only: :show do
          before_action :in_with_options, if: :html?
        end

        def action_method
          before_action :in_method, only: :show
        end

        class << self
          before_action :in_singleton, only: :show
        end
      end

      class User < ApplicationRecord
        after_commit :model_control, on: :create

        before_action :ctrl_cb_in_model, only: :show, if: :html?
        before_save :only_in_model, only: :create, except: :destroy, prepend: true
        after_commit :nil_model_opts, if: nil, unless: nil, on: nil
        after_save :if_create_in_model, if: :create
        before_save
        before_save if: :no_target?
        before_save({ on: :create })
      end

      class PlainJob
        def self.before_action(*) = nil
        def self.after_save(*) = nil
        before_action :job_hook, only: :perform
        after_save :job_save, if: :done?
      end

      class SignupForm
        include ActiveModel::Model
        before_validation :clean_fields, on: :create, if: :submitted?
      end

      class SubUser < User
        after_save :in_subclass, if: :active?
      end

      class CustomModel < BaseRecord
        after_save :in_custom_base, if: :active?
      end

      module Callbackable
        extend ActiveSupport::Concern
        before_action :in_module_body, only: :show

        class_methods do
          before_action :in_class_methods, only: :show
        end

        included(base) do
          before_action :in_included_with_arg, only: :show
        end

        included do
          before_action :unshared_param, if: _1.nil?
          before_action :shared_param, _1, if: _1.nil?
        end
      end

      module NotAConcern
        included do
          before_action :in_plain_module, only: :show
        end
      end

      before_action :at_top_level, only: :show
    RUBY

    mutations = generator.generate("app/controllers/posts_controller.rb", source)
    assert_equal(
      [
        [2, ", only: :show", ""],
        [2, "only:", "except:"],
        [9, "if: :create, ", ""],
        [9, ", unless: :update", ""],
        [25, "only:", "except:"],
        [26, ", only: target_actions", ""],
        [26, "only:", "except:"],
        [34, "only:", "except:"],
        [51, ", on: :create", ""],
        [51, ":create", ":update"],
        [56, ", if: :create", ""],
        [95, ", if: _1.nil?", ""],
        [96, ", if: _1.nil?", ""]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement] }
    )

    crlf_source = [
      "\xEF\xBB\xBFclass Posts投稿Controller < ApplicationController",
      "  before_action :認証!, only: [:一覧, :詳細] # 認可",
      "end"
    ].map { |line| "#{line}\r\n" }.join.b
    crlf_mutations = generator.generate("app/controllers/crlf_controller.rb", crlf_source)
    assert_equal(
      [
        replace_once(crlf_source, ", only: [:一覧, :詳細] #".b, " #".b),
        replace_once(crlf_source, "only: [:一覧, :詳細] #".b, "except: [:一覧, :詳細] #".b)
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      class Posts投稿Controller < Api::BaseController
        before_action :権限確認, except: :公開一覧 # 制限
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("app/controllers/api/euc_controller.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, ", except: :公開一覧 #".encode("EUC-JP").b, " #".encode("EUC-JP").b),
        replace_once(euc_source.b, "except: :公開一覧 #".encode("EUC-JP").b, "only: :公開一覧 #".encode("EUC-JP").b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_time_direction_and_rails_http_status_are_default_and_selectable
    default_names = Rbymtnts::Generator.default_mutators.map(&:name)
    assert_includes default_names, "time_direction"
    assert_includes default_names, "rails_http_status"
    assert_equal(
      %w[time_direction rails_http_status],
      Rbymtnts::Mutators.build(%w[time_direction rails_http_status]).map(&:name)
    )
    direct_call = Prism.parse("head :no_content", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_empty Rbymtnts::Mutators::RailsHttpStatus.new.mutate(direct_call)

    source = <<~RUBY
      class Api::TokensController < Api::BaseController
        def create
          expires_at = 3.days.from_now
          render json: { expires_at: expires_at }, status: :created
        end
      end
    RUBY

    default_hit = Rbymtnts::Generator.new.generate("app/controllers/api/tokens_controller.rb", source).map(&:mutator)
    assert_includes default_hit, "time_direction"
    assert_includes default_hit, "rails_http_status"

    selected = Rbymtnts::Generator.for_mutators(%w[time_direction rails_http_status])
      .generate("app/controllers/api/tokens_controller.rb", source)
    assert_equal(
      [
        ["time_direction", "from_now", "ago", "Api::TokensController#create"],
        ["rails_http_status", ":created", ":ok", "Api::TokensController#create"]
      ],
      selected.map { |m| [m.mutator, m.original, m.replacement, m.method_scope] }
    )
  end

  def test_time_direction_swaps_all_target_pairs_on_receiver_present_argumentless_calls
    source = <<~RUBY
      class ScheduleWindow
        def ranges(anchor, maybe_time)
          past = 3.days.ago
          future = 3.days.from_now
          day_start = anchor.beginning_of_day
          day_end = anchor.end_of_day
          week_start = anchor.beginning_of_week
          week_end = anchor.end_of_week
          month_start = anchor.beginning_of_month
          month_end = anchor.end_of_month
          year_start = anchor.beginning_of_year
          year_end = anchor.end_of_year
          safe_ago = maybe_time&.ago
          safe_day = maybe_time&.beginning_of_day
          explicit_parens = 5.hours.ago()
          self_call = self.end_of_month
          chained = 7.days.ago.beginning_of_day
          multiline = 2.weeks
            .from_now
            &.end_of_year
          [
            past, future, day_start, day_end, week_start, week_end,
            month_start, month_end, year_start, year_end,
            safe_ago, safe_day, explicit_parens, self_call, chained, multiline
          ]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[time_direction])
    mutations = generator.generate("app/models/schedule_window.rb", source)

    expected = [
      [3, "ago", "from_now", "past = 3.days.from_now"],
      [4, "from_now", "ago", "future = 3.days.ago"],
      [5, "beginning_of_day", "end_of_day", "day_start = anchor.end_of_day"],
      [6, "end_of_day", "beginning_of_day", "day_end = anchor.beginning_of_day"],
      [7, "beginning_of_week", "end_of_week", "week_start = anchor.end_of_week"],
      [8, "end_of_week", "beginning_of_week", "week_end = anchor.beginning_of_week"],
      [9, "beginning_of_month", "end_of_month", "month_start = anchor.end_of_month"],
      [10, "end_of_month", "beginning_of_month", "month_end = anchor.beginning_of_month"],
      [11, "beginning_of_year", "end_of_year", "year_start = anchor.end_of_year"],
      [12, "end_of_year", "beginning_of_year", "year_end = anchor.beginning_of_year"],
      [13, "ago", "from_now", "safe_ago = maybe_time&.from_now"],
      [14, "beginning_of_day", "end_of_day", "safe_day = maybe_time&.end_of_day"],
      [15, "ago", "from_now", "explicit_parens = 5.hours.from_now()"],
      [16, "end_of_month", "beginning_of_month", "self_call = self.beginning_of_month"],
      [17, "beginning_of_day", "end_of_day", "chained = 7.days.ago.end_of_day"],
      [17, "ago", "from_now", "chained = 7.days.from_now.beginning_of_day"],
      [20, "end_of_year", "beginning_of_year", "&.beginning_of_year"],
      [19, "from_now", "ago", ".ago"]
    ]
    assert_equal(
      expected,
      mutations.map { |m| [m.start_line, m.original, m.replacement, m.after_lines.first.strip] }
    )
    mutations.each do |m|
      assert_equal "ScheduleWindow#ranges", m.method_scope
      assert_predicate Prism.parse(m.apply(source), version: Rbymtnts::Generator::PRISM_VERSION), :success?
    end

    sjis_source = <<~RUBY.encode("Shift_JIS")
      # encoding: shift_jis
      class Expiry期限計算
        def 基準時刻
          3.days.ago # 過去日時
        end
      end
    RUBY
    sjis_mutations = []
    assert_silent { sjis_mutations = generator.generate("lib/expiry.rb", sjis_source) }
    assert_equal 1, sjis_mutations.size
    assert_equal(
      replace_once(sjis_source.b, "3.days.ago".encode("Shift_JIS").b, "3.days.from_now".encode("Shift_JIS").b),
      sjis_mutations.first.apply(sjis_source.b)
    )
  end

  def test_time_direction_skips_receiverless_calls_calls_with_arguments_or_blocks_setters_and_time_units
    source = <<~RUBY
      class ScheduleHelper
        def build(anchor, *rest, &blk)
          ago
          ago()
          from_now
          beginning_of_day
          end_of_week
          beginning_of_month()
          end_of_year()
          shorthand = { ago:, from_now: }

          3.days.ago(anchor)
          3.days.from_now(anchor)
          anchor.beginning_of_week(:sunday)
          anchor.end_of_week(:monday)
          anchor.beginning_of_day(zone: "UTC")
          anchor.end_of_month(*rest)
          anchor.beginning_of_year(&blk)
          anchor.ago { :fallback }
          anchor.from_now do
            :fallback
          end

          anchor.ago = 1
          anchor.beginning_of_day = anchor
          unit_only = [3.days, 2.hours, 15.minutes, 30.seconds, 1.week, 2.months, 1.year]
          sub_day = [anchor.beginning_of_hour, anchor.end_of_hour, anchor.beginning_of_minute]
          [shorthand, unit_only, sub_day]
        end

        def forward_all(...)
          target.ago(...)
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[time_direction]).generate("app/helpers/schedule_helper.rb", source)
    assert_empty mutations
  end

  def test_rails_http_status_mutates_controller_and_controller_concern_response_status_symbols
    controller_source = <<~RUBY
      module Api
        module V1
          class OrdersController < Api::BaseController
            def create
              render json: @order, status: :created
            end

            def update
              render :edit, layout: false, status: :unprocessable_content
              render(:edit, { status: :unprocessable_entity })
              render({ json: @order, **extra_render_opts, :status => :"accepted" })
              render "orders/error", "status": :'forbidden'
              self.render plain: "ok", status: ((%s(ok)))
            end

            def destroy
              head :no_content
              head(:created, location: order_url(@order))
              head(:accepted, { "X-Request-Id" => request_id })
              head status: :not_found
              head({ status: :unauthorized })
              head nil, status: :bad_request
              head((:ok))
              self.head :gone
            end

            def redirects
              redirect_to orders_url, status: :see_other
              redirect_to({ action: :index }, { status: :moved_permanently })
              redirect_to action: :index, status: :found
              self.redirect_to orders_url, status: :temporary_redirect
              redirect_back fallback_location: root_url, status: :see_other
              redirect_back_or_to root_url, status: :permanent_redirect
              send_data csv_bytes, filename: "orders.csv", status: :ok
              send_file export_path, disposition: "attachment", status: :accepted
            end

            def formatted
              respond_to do |format|
                format.json { render json: @order, status: :"\\x63reated" }
                format.any { head :not_acceptable }
              end
            end

            private

            def reject_conflict
              render json: { error: "conflict" }, status: :conflict
            end

            private def inline_forbidden
              head :forbidden
            end
          end
        end
      end

      class StandardOrdersController < ApplicationController
        def show
          render json: @order, status: :ok
        end
      end

      class BaseOrdersController < ActionController::Base
        def show
          head :not_modified
        end
      end

      class ApiOrdersController < ActionController::API
        def show
          head :service_unavailable
        end
      end

      class ParenthesizedHashOrdersController < ApplicationController
        def create
          render ({ status: :created })
          head nil, ({ status: :created })
        end
      end

      class TrailingEmptyController < ApplicationController
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(%w[rails_http_status])
    mutations = generator.generate("app/controllers/api/v1/orders_controller.rb", controller_source)
    assert_equal(
      [
        [5, ":created", ":ok", "Api::V1::OrdersController#create"],
        [9, ":unprocessable_content", ":ok", "Api::V1::OrdersController#update"],
        [10, ":unprocessable_entity", ":ok", "Api::V1::OrdersController#update"],
        [11, ":\"accepted\"", ":\"ok\"", "Api::V1::OrdersController#update"],
        [12, ":'forbidden'", ":'ok'", "Api::V1::OrdersController#update"],
        [13, "%s(ok)", "%s(no_content)", "Api::V1::OrdersController#update"],
        [17, ":no_content", ":ok", "Api::V1::OrdersController#destroy"],
        [18, ":created", ":ok", "Api::V1::OrdersController#destroy"],
        [19, ":accepted", ":ok", "Api::V1::OrdersController#destroy"],
        [20, ":not_found", ":ok", "Api::V1::OrdersController#destroy"],
        [21, ":unauthorized", ":ok", "Api::V1::OrdersController#destroy"],
        [22, ":bad_request", ":ok", "Api::V1::OrdersController#destroy"],
        [23, ":ok", ":no_content", "Api::V1::OrdersController#destroy"],
        [24, ":gone", ":ok", "Api::V1::OrdersController#destroy"],
        [28, ":see_other", ":found", "Api::V1::OrdersController#redirects"],
        [29, ":moved_permanently", ":found", "Api::V1::OrdersController#redirects"],
        [30, ":found", ":see_other", "Api::V1::OrdersController#redirects"],
        [31, ":temporary_redirect", ":found", "Api::V1::OrdersController#redirects"],
        [32, ":see_other", ":found", "Api::V1::OrdersController#redirects"],
        [33, ":permanent_redirect", ":found", "Api::V1::OrdersController#redirects"],
        [34, ":ok", ":no_content", "Api::V1::OrdersController#redirects"],
        [35, ":accepted", ":ok", "Api::V1::OrdersController#redirects"],
        [40, ":\"\\x63reated\"", ":\"ok\"", "Api::V1::OrdersController#formatted"],
        [41, ":not_acceptable", ":ok", "Api::V1::OrdersController#formatted"],
        [48, ":conflict", ":ok", "Api::V1::OrdersController#reject_conflict"],
        [52, ":forbidden", ":ok", "Api::V1::OrdersController#inline_forbidden"],
        [60, ":ok", ":no_content", "StandardOrdersController#show"],
        [66, ":not_modified", ":ok", "BaseOrdersController#show"],
        [72, ":service_unavailable", ":ok", "ApiOrdersController#show"],
        [78, ":created", ":ok", "ParenthesizedHashOrdersController#create"],
        [79, ":created", ":ok", "ParenthesizedHashOrdersController#create"]
      ],
      mutations.map { |m| [m.start_line, m.original, m.replacement, m.method_scope] }
    )
    mutations.each do |m|
      assert_predicate Prism.parse(m.apply(controller_source), version: Rbymtnts::Generator::PRISM_VERSION), :success?
    end

    concern_source = <<~RUBY
      module ApiErrorHandling
        class_methods do
          def before_concern_class_method
            render status: :created
          end
        end

        included do
          def before_concern_included_method
            head :forbidden
          end
        end

        extend ActiveSupport::Concern

        ConcernRow = Struct.new(:payload) do
          def render_row
            render json: payload, status: :created
          end
        end

        included do
          before_action :verify_header

          IncludedAnon = Class.new do
            def render_anon
              render json: {}, status: :accepted
            end
          end

          def halt_unauthorized
            head :unauthorized
          end
        end

        class_methods do
          def inherited_endpoint
            render status: :created
            head :forbidden
          end
        end

        def render_rate_limited
          render json: { error: "rate_limited" }, status: :too_many_requests
        end
      end
    RUBY

    concern_mutations = generator.generate("app/controllers/concerns/api_error_handling.rb", concern_source)
    assert_equal(
      [
        [32, ":unauthorized", ":ok", "ApiErrorHandling#halt_unauthorized"],
        [44, ":too_many_requests", ":ok", "ApiErrorHandling#render_rate_limited"]
      ],
      concern_mutations.map { |m| [m.start_line, m.original, m.replacement, m.method_scope] }
    )

    configured_source = <<~RUBY
      class CustomEndpoint < WebCore::BaseEndpoint
        def call
          render json: {}, status: :created
        end
      end
    RUBY
    assert_empty generator.generate("app/endpoints/custom_endpoint.rb", configured_source)

    configured_generator = Rbymtnts::Generator.for_mutators(
      %w[rails_http_status],
      rails_controller_superclasses: %w[WebCore::BaseEndpoint]
    )
    configured_mutations = configured_generator.generate("app/endpoints/custom_endpoint.rb", configured_source)
    assert_equal [[":created", ":ok", "CustomEndpoint#call"]],
      configured_mutations.map { |m| [m.original, m.replacement, m.method_scope] }

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      class Posts投稿Controller < Api::BaseController
        def 作成
          render json: { 結果: "成功" }, status: :created # 作成済み
        end
      end
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("app/controllers/api/euc_controller.rb", euc_source) }
    assert_equal 1, euc_mutations.size
    assert_equal(
      replace_once(euc_source.b, "status: :created".encode("EUC-JP").b, "status: :ok".encode("EUC-JP").b),
      euc_mutations.first.apply(euc_source.b)
    )
  end

  def test_rails_http_status_replaces_every_valid_rack_and_rails_status_symbol_with_a_valid_symbol
    expected_replacements = {
      "continue" => "ok",
      "switching_protocols" => "ok",
      "processing" => "ok",
      "early_hints" => "ok",
      "ok" => "no_content",
      "created" => "ok",
      "accepted" => "ok",
      "non_authoritative_information" => "ok",
      "no_content" => "ok",
      "reset_content" => "ok",
      "partial_content" => "ok",
      "multi_status" => "ok",
      "already_reported" => "ok",
      "im_used" => "ok",
      "multiple_choices" => "found",
      "moved_permanently" => "found",
      "found" => "see_other",
      "see_other" => "found",
      "not_modified" => "ok",
      "use_proxy" => "found",
      "temporary_redirect" => "found",
      "permanent_redirect" => "found",
      "bad_request" => "ok",
      "unauthorized" => "ok",
      "payment_required" => "ok",
      "forbidden" => "ok",
      "not_found" => "ok",
      "method_not_allowed" => "ok",
      "not_acceptable" => "ok",
      "proxy_authentication_required" => "ok",
      "request_timeout" => "ok",
      "conflict" => "ok",
      "gone" => "ok",
      "length_required" => "ok",
      "precondition_failed" => "ok",
      "content_too_large" => "ok",
      "payload_too_large" => "ok",
      "request_entity_too_large" => "ok",
      "uri_too_long" => "ok",
      "request_uri_too_long" => "ok",
      "unsupported_media_type" => "ok",
      "range_not_satisfiable" => "ok",
      "requested_range_not_satisfiable" => "ok",
      "expectation_failed" => "ok",
      "misdirected_request" => "ok",
      "unprocessable_content" => "ok",
      "unprocessable_entity" => "ok",
      "locked" => "ok",
      "failed_dependency" => "ok",
      "too_early" => "ok",
      "upgrade_required" => "ok",
      "precondition_required" => "ok",
      "too_many_requests" => "ok",
      "request_header_fields_too_large" => "ok",
      "unavailable_for_legal_reasons" => "ok",
      "internal_server_error" => "ok",
      "not_implemented" => "ok",
      "bad_gateway" => "ok",
      "service_unavailable" => "ok",
      "gateway_timeout" => "ok",
      "http_version_not_supported" => "ok",
      "variant_also_negotiates" => "ok",
      "insufficient_storage" => "ok",
      "loop_detected" => "ok",
      "bandwidth_limit_exceeded" => "ok",
      "not_extended" => "ok",
      "network_authentication_required" => "ok"
    }

    lines = expected_replacements.keys.map { |sym| "    head :#{sym}" }.join("\n")
    source = <<~RUBY
      class StatusMatrixController < ApplicationController
        def check_all
      #{lines}
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(%w[rails_http_status])
      .generate("app/controllers/status_matrix_controller.rb", source)
    assert_equal(
      expected_replacements.map { |orig, rep| [":#{orig}", ":#{rep}"] },
      mutations.map { |m| [m.original, m.replacement] }
    )
  end

  def test_rails_http_status_skips_non_controllers_model_concerns_non_method_scopes_integers_and_invalid_symbols
    generator = Rbymtnts::Generator.for_mutators(%w[rails_http_status])

    non_controller_source = <<~RUBY
      def top_level_action
        head :no_content
        render json: {}, status: :created
      end

      class Order < ApplicationRecord
        def publish
          render json: {}, status: :created
          head :no_content
        end
      end

      class OrderPresenter
        def render_view
          render json: {}, status: :created
          redirect_to "/orders", status: :see_other
        end
      end

      class FlowController < BaseController
        def call
          render json: {}, status: :created
          head :accepted
        end
      end

      class MetalController < ActionController::Metal
        def index
          head :ok
        end
      end
    RUBY
    assert_empty generator.generate("lib/flow_controller.rb", non_controller_source)
    assert_empty generator.generate("app/services/flow_controller.rb", non_controller_source)
    assert_empty generator.generate("app/controllers/metal_controller.rb", <<~RUBY)
      class MetalController < ActionController::Metal
        def index
          head :ok
        end
      end
    RUBY

    concern_source = <<~RUBY
      module Publishable
        extend ActiveSupport::Concern

        def respond_published
          render json: {}, status: :created
          head :no_content
        end
      end
    RUBY
    assert_empty generator.generate("app/models/concerns/publishable.rb", concern_source)
    assert_empty generator.generate("lib/concerns/publishable.rb", concern_source)

    plain_controller_module = <<~RUBY
      module PlainControllerHelpers
        def respond_created
          render json: {}, status: :created
          head :no_content
        end
      end
    RUBY
    assert_empty generator.generate("app/controllers/concerns/plain_controller_helpers.rb", plain_controller_module)

    inside_controller_exclusions = <<~RUBY
      class EmptyOrdersController < ApplicationController
      end

      class Api::OrdersController < Api::BaseController
        def empty_action
        end

        render status: :created
        head :no_content

        def self.class_level_helper
          render json: {}, status: :created
          head :no_content
        end

        class << self
          def singleton_helper
            render json: {}, status: :created
            head :forbidden
          end
        end

        class NestedPresenter
          def to_response
            render json: {}, status: :created
            head :accepted
          end
        end

        module NestedPlainModule
          def helper_response
            render json: {}, status: :created
            head :accepted
          end
        end

        RowPresenter = Struct.new(:order) do
          def to_response
            render json: order, status: :created
          end
        end

        PayloadValue = Data.define(:body) do
          def to_response
            render json: body, status: :accepted
          end
        end

        InlineClass = Class.new do
          def to_response
            head :forbidden
          end
        end

        InlineModule = Module.new do
          def to_response
            head :no_content
          end
        end

        DEFINER_LAMBDA = -> do
          def lambda_defined_helper
            render json: {}, status: :created
            head :accepted
          end
        end

        def create(status_var)
          status = :created
          render
          render :show
          render json: @order, status: 201
          render json: @order, status: "created"
          render json: @order, status: status_var
          render(json: @order, status:)
          render json: @order, "status" => :created
          render json: @order, layout: :created
          render json: @order, status: :custom_non_http_symbol
          render json: @order, status: :"custom_non_http_symbol"
          render json: @order, status: (:created; :custom_non_http_symbol)
          render json: @order, status: (:custom_non_http_symbol; :created)

          head
          head()
          head ()
          head 204
          head 204, location: orders_url
          head 204, status: :created
          head :custom_non_http_symbol
          head :"custom_non_http_symbol"
          head (:created; :custom_non_http_symbol)
          head (:custom_non_http_symbol; :created)
          head(:ok, :extra_arg)
          head(:ok, :extra_arg, status: :created)
          head(:ok, { a: 1 }, { b: 2 })

          redirect_to orders_url, status: 303
          redirect_to orders_url, status: :unknown_redirect_code
          view_context.render partial: "order", status: :created
          CustomRenderer.render(:order, status: :ok)
          @order.head(:no_content)
          Order.create!(status: :created)
          @order.update!(status: :accepted)
          render_to_string :show, status: :created

          anon = Class.new do
            def inner_render
              render json: {}, status: :created
            end
          end
          class << Object.new
            render json: {}, status: :created
          end
          [status, anon]
        end

        def head_positional_wins_over_keyword
          head :ok, status: :created
        end
      end
    RUBY

    mutations = generator.generate("app/controllers/api/orders_controller.rb", inside_controller_exclusions)
    assert_equal(
      [["Api::OrdersController#head_positional_wins_over_keyword", ":ok", ":no_content"]],
      mutations.map { |m| [m.method_scope, m.original, m.replacement] }
    )

    reuse_source = <<~RUBY
      class ReuseController < BaseController
        def index
          head :no_content
        end
      end
    RUBY
    assert_equal 1, generator.generate("app/controllers/reuse_controller.rb", reuse_source).size
    assert_empty generator.generate("lib/reuse_controller.rb", reuse_source)
  end

  def test_characterize_scope_and_guard_invariants_for_lexical_unification
    assert_empty Rbymtnts::Generator.for_mutators(%w[argument_swap]).generate("lib/splats.rb", "foo(**h1, **h2)\n")

    comment_heredoc_query = <<~RUBY
      def run(relation)
        relation.limit(<<~"#".to_i)
      # heredoc body
      #
      end
    RUBY
    assert_empty Rbymtnts::Generator.for_mutators(%w[rails_ar_query]).generate("lib/comment_heredoc_query.rb", comment_heredoc_query)

    nil_fallback_prog = Prism.parse("x rescue nil\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    assert_equal [], Rbymtnts::Mutators::RescueBody.new.mutate(nil_fallback_prog)

    outer_rescue_source = <<~RUBY
      def run(items)
        outer = 0
        items.each do
          work rescue outer = 1
          outer
        end
      end
    RUBY
    assert_equal(
      ["outer = 1"],
      Rbymtnts::Generator.for_mutators(%w[rescue_body]).generate("lib/outer_rescue.rb", outer_rescue_source).map(&:original)
    )

    const_path_source = "items.map { foo(class (_1)::Sub; end, a) }\n"
    assert_equal(
      [", a"],
      Rbymtnts::Generator.for_mutators(%w[argument_removal]).generate("lib/const_path.rb", const_path_source).map(&:original)
    )

    stmt_scope_source = <<~RUBY
      def run(log, obj)
        log.push(x = 1, def helper; tmp = 1; tmp; end)
        log.push(def helper2; tmp = 1; tmp; end)
        log.push(class << obj; inner = 1; inner; end)
        x
      end
    RUBY
    assert_equal(
      [
        "log.push(def helper2; tmp = 1; tmp; end)",
        "log.push(class << obj; inner = 1; inner; end)"
      ],
      Rbymtnts::Generator.for_mutators(%w[statement_removal]).generate("lib/stmt_scope.rb", stmt_scope_source).map(&:original)
    )
  end

  def test_lexical_scope_relaxes_predefined_and_unread_locals_across_all_ten_mutators
    case_source = <<~RUBY
      def classify(x, param, items)
        result = nil
        case x
        when 1 then result = :a
        when 2 then param = :b
        when 3 then unread = :c
        when 4 then redef = :d
        end
        redef = :after
        items.each do
          case x
          when 1 then result = :outer
          end
        end
        [result, param, redef]
      end
    RUBY
    case_muts = Rbymtnts::Generator.for_mutators(%w[case_branch]).generate("lib/case_relax.rb", case_source)
    assert_equal(
      [
        "when 1 then result = :a",
        "when 2 then param = :b",
        "when 3 then unread = :c",
        "when 4 then redef = :d",
        "result = :outer"
      ],
      case_muts.map(&:original)
    )
    assert_lexical_invariants(case_source, case_muts)

    stmt_source = <<~RUBY
      def run(log, param, items)
        pre = 0
        log.push(pre = 1)
        log.push(param = 2)
        log.push(unread = 3)
        log.push(redef = 4)
        redef = 5
        items.each do
          log.push(pre = 6)
          :ok
        end
        [pre, param, redef]
      end
    RUBY
    stmt_muts = Rbymtnts::Generator.for_mutators(%w[statement_removal]).generate("lib/stmt_relax.rb", stmt_source)
    assert_equal(
      [
        "log.push(pre = 1)",
        "log.push(param = 2)",
        "log.push(unread = 3)",
        "log.push(redef = 4)",
        "items.each do\n    log.push(pre = 6)\n    :ok\n  end",
        "log.push(pre = 6)"
      ],
      stmt_muts.map(&:original)
    )
    assert_lexical_invariants(stmt_source, stmt_muts)

    arg_source = <<~RUBY
      def run(a, param, items)
        pre = 0
        foo(pre = 1, param = 2)
        bar(unread = 3, a)
        baz(a, (closed = 1; closed + 2))
        items.each { qux(pre = 4, a) }
        [pre, param]
      end
    RUBY
    arg_rem_muts = Rbymtnts::Generator.for_mutators(%w[argument_removal]).generate("lib/arg_relax.rb", arg_source)
    assert_equal(
      [
        "pre = 1, ",
        ", param = 2",
        "unread = 3, ",
        ", a",
        "a, ",
        ", (closed = 1; closed + 2)",
        "pre = 4, ",
        ", a"
      ],
      arg_rem_muts.map(&:original)
    )
    assert_lexical_invariants(arg_source, arg_rem_muts)

    arg_swap_muts = Rbymtnts::Generator.for_mutators(%w[argument_swap]).generate("lib/arg_relax.rb", arg_source)
    assert_equal(
      [
        "param = 2, pre = 1",
        "a, unread = 3",
        "(closed = 1; closed + 2), a",
        "a, pre = 4"
      ],
      arg_swap_muts.map(&:replacement)
    )
    assert_lexical_invariants(arg_source, arg_swap_muts)

    collection_source = <<~RUBY
      def run(param, items)
        pre = 0
        a = [pre = 1, param = 2, unread = 3]
        h = {p: (pre = 4), q: (param = 5), r: (unread2 = 6)}
        e = [pre = 7]
        e2 = {u: (unread3 = 8)}
        items.each do
          [pre = 9, param = 10]
          {k: (pre = 11), m: (param = 12)}
        end
        [a, h, e, e2, pre, param]
      end
    RUBY
    arr_muts = Rbymtnts::Generator.for_mutators(%w[array_element_removal]).generate("lib/col_relax.rb", collection_source)
    assert_includes arr_muts.map(&:original), "pre = 1, "
    assert_includes arr_muts.map(&:original), "param = 2, "
    assert_includes arr_muts.map(&:original), ", unread = 3"
    assert_includes arr_muts.map(&:original), "pre = 9, "
    assert_lexical_invariants(collection_source, arr_muts)

    hash_muts = Rbymtnts::Generator.for_mutators(%w[hash_element_removal]).generate("lib/col_relax.rb", collection_source)
    assert_includes hash_muts.map(&:original), "p: (pre = 4), "
    assert_includes hash_muts.map(&:original), "q: (param = 5), "
    assert_includes hash_muts.map(&:original), ", r: (unread2 = 6)"
    assert_includes hash_muts.map(&:original), "k: (pre = 11), "
    assert_lexical_invariants(collection_source, hash_muts)

    empty_muts = Rbymtnts::Generator.for_mutators(%w[collection_empty]).generate("lib/col_relax.rb", collection_source)
    assert_includes empty_muts.map(&:original), "[pre = 7]"
    assert_includes empty_muts.map(&:original), "{u: (unread3 = 8)}"
    assert_includes empty_muts.map(&:original), "[pre = 9, param = 10]"
    assert_includes empty_muts.map(&:original), "{k: (pre = 11), m: (param = 12)}"
    assert_lexical_invariants(collection_source, empty_muts)

    query_source = <<~RUBY
      def fetch(relation, lim, items)
        pre = 5
        relation.limit(pre = 10).offset(lim = 2).limit(unread = 3)
        items.each { relation.limit(pre = 20) }
        [pre, lim]
      end
    RUBY
    query_muts = Rbymtnts::Generator.for_mutators(%w[rails_ar_query]).generate("lib/query_relax.rb", query_source)
    assert_equal(
      [".limit(unread = 3)", ".offset(lim = 2)", ".limit(pre = 10)", ".limit(pre = 20)"],
      query_muts.map(&:original)
    )
    assert_lexical_invariants(query_source, query_muts)

    rails_val_source = <<~RUBY
      class User < ApplicationRecord
        pred = nil
        validates :a, presence: true, if: (pred = :ok?)
        validates :b, presence: true, if: (unread_pred = :yes?)
        validates :c, uniqueness: { scope: (pred = :org_id) }
        validates :d, uniqueness: { scope: (unread_scope = :team_id), case_sensitive: false }
        pred
      end
    RUBY
    val_muts = Rbymtnts::Generator.for_mutators(%w[rails_validation_option]).generate("app/models/user.rb", rails_val_source)
    assert_equal(
      [
        ", if: (pred = :ok?)",
        ", if: (unread_pred = :yes?)",
        "{ scope: (pred = :org_id) }",
        "scope: (unread_scope = :team_id), "
      ],
      val_muts.map(&:original)
    )
    assert_lexical_invariants(rails_val_source, val_muts)

    rails_cb_source = <<~RUBY
      class OrdersController < ApplicationController
        actions = nil
        before_action :load_order, only: (actions = %i[show])
        before_action :check_flag, if: (unread_flag = :enabled?)
        actions
      end
    RUBY
    cb_muts = Rbymtnts::Generator.for_mutators(%w[rails_callback_option]).generate("app/controllers/orders_controller.rb", rails_cb_source)
    assert_includes cb_muts.map(&:original), ", only: (actions = %i[show])"
    assert_includes cb_muts.map(&:original), ", if: (unread_flag = :enabled?)"
    assert_lexical_invariants(rails_cb_source, cb_muts)
  end

  def test_lexical_scope_direct_subtree_mutate_fallback_and_range_api
    # Direct mutate on subtrees without visiting ProgramNode works across all 10 relaxed mutators and rescue_body
    case_node = Prism.parse("case x\nwhen 1 then u = 1\nwhen 2 then :b\nend\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal ["when 1 then u = 1", "when 2 then :b"], Rbymtnts::Mutators::CaseBranch.new.mutate(case_node).map { |loc, _| loc.slice }

    def_node = Prism.parse("def f(p); log.push(p = 1); log.push(u = 2); p; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal ["log.push(p = 1)", "log.push(u = 2)"], Rbymtnts::Mutators::StatementRemoval.new.mutate(def_node).map { |loc, _| loc.slice }

    call_node = Prism.parse("foo(a, (x = 1; x + 2))\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal ["a, ", ", (x = 1; x + 2)"], Rbymtnts::Mutators::ArgumentRemoval.new.mutate(call_node).map { |loc, _| loc.slice }
    assert_equal ["(x = 1; x + 2), a"], Rbymtnts::Mutators::ArgumentSwap.new.mutate(call_node).map(&:last)

    unsafe_call = Prism.parse("foo(x = 1, x)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [", x"], Rbymtnts::Mutators::ArgumentRemoval.new.mutate(unsafe_call).map { |loc, _| loc.slice }
    assert_equal [], Rbymtnts::Mutators::ArgumentSwap.new.mutate(unsafe_call)

    arr_node = Prism.parse("[u = 1, (x = 2; x)]\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal ["u = 1, ", ", (x = 2; x)"], Rbymtnts::Mutators::ArrayElementRemoval.new.mutate(arr_node).map { |loc, _| loc.slice }
    assert_equal ["[u = 1, (x = 2; x)]"], Rbymtnts::Mutators::CollectionEmpty.new.mutate(arr_node).map { |loc, _| loc.slice }
    empty_arr = Prism.parse("[]\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::CollectionEmpty.new.mutate(empty_arr)

    hash_node = Prism.parse("{a: (u = 1), b: 2}\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal ["a: (u = 1), ", ", b: 2"], Rbymtnts::Mutators::HashElementRemoval.new.mutate(hash_node).map { |loc, _| loc.slice }

    query_prog = Prism.parse("def f; User.limit(u = 10); end\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    query_call = query_prog.statements.body.first.body.body.first
    assert_equal [[".limit(u = 10)", ""]], Rbymtnts::Mutators::RailsArQuery.new.mutate(query_call).map { |loc, rep| [loc.slice, rep] }

    where_not_prog = Prism.parse("def f; User.where.not(a: 1); end\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    where_not_call = where_not_prog.statements.body.first.body.body.first
    assert_equal [[".not", ""]], Rbymtnts::Mutators::RailsArQuery.new.mutate(where_not_call).map { |loc, rep| [loc.slice, rep] }

    multiline_where_not = Prism.parse("User.where\n  .not(a: 1)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [["where\n  .not", "where"]], Rbymtnts::Mutators::RailsArQuery.new.mutate(multiline_where_not).map { |loc, rep| [loc.slice, rep] }

    hd_query_prog = Prism.parse("def f\n  query(<<~SQL).where\n    SELECT 1\n  SQL\n    .not(a: 1)\nend\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    hd_query_call = hd_query_prog.statements.body.first.body.body.first
    assert_equal [], Rbymtnts::Mutators::RailsArQuery.new.mutate(hd_query_call)

    comment_hd_chain = Prism.parse("User.where(<<~\"#\").\n  SELECT 1\n#\n  limit(10)\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::RailsArQuery.new.mutate(comment_hd_chain)

    comment_hd_where_not = Prism.parse("User\n  .where(<<~\"#\").where\n# body\n#\n  .not(\n    #\n    a: 1\n  )\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::RailsArQuery.new.mutate(comment_hd_where_not)

    preceding_hd_where = Prism.parse("foo(<<~EOS, User.where\n  hello\nEOS\n  .not(id: 1))\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    preceding_where_call = preceding_hd_where.statements.body.first.arguments.arguments[1]
    assert_equal [], Rbymtnts::Mutators::RailsArQuery.new.mutate(preceding_where_call)

    preceding_hd_limit = Prism.parse("foo(<<~EOS, User\n  hello\nEOS\n  .limit(10))\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    preceding_limit_call = preceding_hd_limit.statements.body.first.arguments.arguments[1]
    assert_equal [], Rbymtnts::Mutators::RailsArQuery.new.mutate(preceding_limit_call)

    implicit_query_prog = Prism.parse("items.map { User.limit(_1) }\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    implicit_query_call = implicit_query_prog.statements.body.first.block.body.body.first
    assert_equal [], Rbymtnts::Mutators::RailsArQuery.new.mutate(implicit_query_call)

    val_class = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
      class Account < ApplicationRecord
        validates :a, presence: true, if: (u = :ok?)
        validates :b, presence: true, if: (used_if = :ok?)
        validates :c, uniqueness: { scope: (used_sub = :org_id) }
        validates_uniqueness_of :d, scope: (used_uniq = :team_id)
        validates :e, { presence: true, if: (used_hash = :ok?) }
        [used_if, used_sub, used_uniq, used_hash]
      end
    RUBY
    assert_equal [", if: (u = :ok?)"], Rbymtnts::Mutators::RailsValidationOption.new.mutate(val_class).map { |loc, _| loc.slice }

    cb_class = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
      class PostsController < ApplicationController
        before_action :auth, if: (u = :ok?)
        before_action :guard, if: (used_ctrl = :ok?)
        used_ctrl
      end
    RUBY
    assert_equal [", if: (u = :ok?)"], Rbymtnts::Mutators::RailsCallbackOption.new.mutate(cb_class).map { |loc, _| loc.slice }

    model_cb_class = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
      class User < ApplicationRecord
        before_save :norm, if: (u = :ok?)
        before_save :sync, if: (used_model = :ok?)
        used_model
      end
    RUBY
    assert_equal [", if: (u = :ok?)"], Rbymtnts::Mutators::RailsCallbackOption.new.mutate(model_cb_class).map { |loc, _| loc.slice }

    rescue_def = Prism.parse("def f(p); work; rescue; p = 1; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [["p = 1", "nil"]], Rbymtnts::Mutators::RescueBody.new.mutate(rescue_def).map { |loc, rep| [loc.slice, rep] }

    # Direct mutate on subtrees containing outer-scope locals (depth 1 and depth 2) does not raise IndexError
    outer_prog = Prism.parse("def f; outer = 0; [1].each { [2].each { foo(outer += 1, outer) } }; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    block_call = outer_prog.statements.body.first.body.body[1].block.body.body.first.block.body.body.first
    assert_equal ["outer += 1, ", ", outer"], Rbymtnts::Mutators::ArgumentRemoval.new.mutate(block_call).map { |loc, _| loc.slice }
    assert_equal ["outer, outer += 1"], Rbymtnts::Mutators::ArgumentSwap.new.mutate(block_call).map(&:last)
    sub_index = Rbymtnts::Mutators::LexicalScope::Index.build(block_call)
    assert sub_index.safe_to_remove?(block_call, protect_all_writes: true)

    depth1_prog = Prism.parse("def f; outer = 0; [1].each { (outer = 1) && outer; outer += 1 }; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    depth1_block = depth1_prog.statements.body.first.body.body[1].block
    depth1_and = depth1_block.body.body.first
    depth1_full_index = Rbymtnts::Mutators::LexicalScope::Index.build(depth1_prog)
    refute depth1_full_index.scope_stack(depth1_and).fetch(-1).defs.key?(:outer)
    depth1_sub_index = Rbymtnts::Mutators::LexicalScope::Index.build(depth1_and)
    assert_empty depth1_sub_index.scope_stack(depth1_and).fetch(-1).reads
    assert depth1_sub_index.safe_to_remove?(depth1_and.left, protect_all_writes: true)

    # LogicalSideRemoval preserves its ProgramNode-visit gate for direct subtree mutate
    and_node = Prism.parse("a && b\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::LogicalSideRemoval.new.mutate(and_node)

    # Half-open range API safe_to_remove_range? supports RescueNode without its subsequent clause
    rescue_prog = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value
      def f
        begin
          work
        rescue A => e
          msg = e.message
        rescue B
          msg = :fallback
          only_r2 = :b
        end
        [msg, only_r2]
      end
    RUBY
    index = Rbymtnts::Mutators::LexicalScope::Index.build(rescue_prog)
    begin_node = rescue_prog.statements.body.first.body.body.first
    r1 = begin_node.rescue_clause
    r2 = r1.subsequent
    assert index.safe_to_remove_range?(r1, index.lex_enter(r1), index.lex_enter(r2))
    refute index.safe_to_remove_range?(r2, index.lex_enter(r2), index.lex_exit(r2))
    assert index.safe_to_remove_range?([], 0, 0)

    rescue_protect_prog = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value
      def f
        begin
          work
        rescue A
          tmp = :unused
        rescue B
          keep = :used
        end
        keep
      end
    RUBY
    p_index = Rbymtnts::Mutators::LexicalScope::Index.build(rescue_protect_prog)
    pr1 = rescue_protect_prog.statements.body.first.body.body.first.rescue_clause
    pr2 = pr1.subsequent
    assert p_index.safe_to_remove_range?(pr1, p_index.lex_enter(pr1), p_index.lex_enter(pr2), protect_all_writes: true)
    refute p_index.safe_to_remove_range?(pr2, p_index.lex_enter(pr2), p_index.lex_exit(pr2), protect_all_writes: true)

    pair_prog = Prism.parse("def f; a = 1; b = 2; b; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    w_a, w_b = pair_prog.statements.body.first.body.body
    pair_index = Rbymtnts::Mutators::LexicalScope::Index.build(pair_prog)
    assert pair_index.safe_to_remove_range?([w_a, w_b], pair_index.lex_enter(w_a), pair_index.lex_enter(w_b), protect_all_writes: true)

    # Half-open range API with read between r1 and r2 rejects removing r1
    rescue_read_prog = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value
      def f
        begin
          work
        rescue A
          msg = :a
        rescue B
          log(msg)
        end
      end
    RUBY
    index2 = Rbymtnts::Mutators::LexicalScope::Index.build(rescue_read_prog)
    r1_read = rescue_read_prog.statements.body.first.body.body.first.rescue_clause
    r2_read = r1_read.subsequent
    refute index2.safe_to_remove_range?(r1_read, index2.lex_enter(r1_read), index2.lex_enter(r2_read))
    refute index2.safe_to_remove_range?(r1_read, index2.lex_enter(r1_read), index2.lex_enter(r2_read), protect_all_writes: true)
  end

  def test_lexical_scope_protects_first_definitions_and_depth_boundaries
    # Depth > 0 write in an inner block must not count as a later depth == 0 redefinition
    depth_source = <<~RUBY
      def run(items, x)
        case x
        when 1 then msg = :a
        when 2 then :b
        end
        items.each { msg = :seen }
        msg
      end

      def run_args(items)
        foo(msg = :a, :b)
        items.each { msg = :seen }
        msg
      end

      def run_stmt(log, items)
        log.push(msg = :a)
        items.each { msg = :seen }
        msg
      end

      def run_query(relation, items)
        relation.limit(lim = 10)
        items.each { lim = 20 }
        lim
      end

      def run_collections(a)
        arr = [arr_ext = 1, a]
        hsh = {k: (hash_ext = 1), m: 2}
        [arr, hsh, arr_ext, hash_ext]
      end
    RUBY
    assert_equal ["when 2 then :b"], Rbymtnts::Generator.for_mutators(%w[case_branch]).generate("lib/depth.rb", depth_source).map(&:original)
    assert_equal [", :b"], Rbymtnts::Generator.for_mutators(%w[argument_removal]).generate("lib/depth.rb", depth_source).select { |m| m.method_scope == "#run_args" }.map(&:original)
    refute_includes Rbymtnts::Generator.for_mutators(%w[statement_removal]).generate("lib/depth.rb", depth_source).map(&:original), "log.push(msg = :a)"
    assert_empty Rbymtnts::Generator.for_mutators(%w[rails_ar_query]).generate("lib/depth.rb", depth_source)
    col_muts = Rbymtnts::Generator.for_mutators(COLLECTION_MUTATORS).generate("lib/depth.rb", depth_source)
    refute col_muts.any? { |m| m.original.include?("arr_ext =") || m.original.include?("hash_ext =") }

    # All definition forms, postfix modifiers, MatchWriteNode order, class constant_path, block compound write, and forwarding super
    forms_source = <<~RUBY
      def all_forms(val, str, cond, items)
        foo(plain = 1, :ok)
        foo(op += 1, :ok)
        foo(orv ||= 1, :ok)
        foo(andv &&= 1, :ok)
        foo((m1, m2 = 1, 2), :ok)
        foo((val in [pat]), :ok)
        foo(/(?<cap>a)/ =~ str, :ok)
        foo(post_if = 1, :ok) if use(post_if)
        foo(post_unless = 1, :ok) unless use(post_unless)
        foo(post_until = 1, :ok) until use(post_until)
        use(post_pre = 1) if foo(post_pre = 2, :ok)
        use(post_pre2 = 1) unless foo(post_pre2 = 2, :ok)
        use(post_until_pre = 1) until foo(post_until_pre = 2, :ok)
        foo(redef_op = 1, :ok)
        redef_op += 1
        items.each { foo(blk_op += 1, :ok); blk_op }
        [plain, op, orv, andv, m1, m2, pat, cap, post_pre, post_pre2, post_until_pre, redef_op]
      end

      foo(class (cls_ns = Object)::Sub; end, :ok)
      cls_ns

      def forwarded(param)
        foo(param = 1, :ok)
        (param = 2) && check
        super
      end
    RUBY
    arg_rem = Rbymtnts::Generator.for_mutators(%w[argument_removal]).generate("lib/forms.rb", forms_source)
    removed_originals = arg_rem.select { |m| m.method_scope == "#all_forms" }.map(&:original)
    %w[plain op orv andv m1 pat cap post_if= post_unless= post_until= blk_op].each do |marker|
      pattern = marker.end_with?("=") ? /\b#{Regexp.escape(marker.delete_suffix("="))} =/ : /\b#{Regexp.escape(marker)}\b/
      refute removed_originals.any? { |orig| pattern.match?(orig) }, "Expected first definition of #{marker} to be protected"
    end
    assert_includes removed_originals, "post_pre = 2, "
    assert_includes removed_originals, "post_pre2 = 2, "
    assert_includes removed_originals, "post_until_pre = 2, "
    assert_includes removed_originals, "redef_op = 1, "
    top_removed = arg_rem.select { |m| m.method_scope.nil? }.map(&:original)
    assert_equal [", :ok"], top_removed
    assert_includes arg_rem.select { |m| m.method_scope == "#forwarded" }.map(&:original), "param = 1, "
    assert_equal ["(param = 2)"], Rbymtnts::Generator.for_mutators(%w[logical_side_removal]).generate("lib/forms.rb", forms_source).map(&:replacement)
    assert_lexical_invariants(forms_source, arg_rem)
  end

  def test_argument_swap_lexical_scope_guards_and_relaxations
    source = <<~RUBY
      def swap_cases(a, b, param, items)
        # Blocked: read (or compound write) lacks a preceding definition after swapping
        c1 = foo(x1 = 1, x1)
        c2 = foo(x2 = 1, x2 += 2)
        c3 = foo(x3 = 1, (x3 += 2; x3 + 1))
        c4 = foo(x4 = 1, items.map { x4 })
        c5 = foo(a, *(x5 = [1]), x5)
        c13 = foo(x13 = 1, x13, b)
        c14 = foo((x14_safe = 1; x14_bad = 1), x14_bad)
        c15 = foo(x16 = 1, a, x16, b)
        c17 = foo(a, x17 ||= 1)

        # Blocked: bare method call or implicit `it` moves after first definition (hijacking)
        c6 = foo(x6, x6 = 1)
        c7 = foo(items.map { x7 }, x7 = 1)
        c8 = foo({ x8: }, x8 = 1)
        c9 = foo(a, x9, x9 = 1)
        c10 = foo(x10, *(x10 = [1]), b)
        c11 = foo((x11; x11 = 1), x11 = 2)
        c12 = foo(/(?<x12>a)/ =~ x12, x12 = 2)
        c18 = items.each { foo(blk_x = 1, blk_x); foo(blk_y, blk_y = 1) }

        # Allowed: self-contained slot, non-bare calls, both slots define, or predefined local
        ok1 = foo(a, (ok_x = 1; ok_x + 2))
        ok2 = foo(a, (ok_c = 1; ok_c += 2))
        ok3 = foo(ok_m1(), ok_m1 = 1)
        ok4 = foo(obj.ok_m2, ok_m2 = 1)
        ok5 = foo(ok_m3(1), ok_m3 = 1)
        ok5b = foo((ok_m3_bare 1), ok_m3_bare = 1)
        ok6 = foo(ok_m4 { 1 }, ok_m4 = 1)
        ok7 = foo(ok_both = 1, (ok_both = 2; ok_both + 3))
        ok8 = foo(a, (ok_self; ok_self = 1))
        ok9 = foo(a, /(?<ok_rx>a)/ =~ ok_rx)
        ok9b = foo(y15 = 1, x15 = 1, x15, z15 = 2)
        pre = 0
        ok10 = foo(pre = 1, pre)
        ok11 = foo(pre, pre = 2)
        ok12 = foo(param = 1, param)
        [c1, c2, c3, c4, c5, c6, c7, c8, c9, c10, c11, c12, c13, c14, c15, c17, c18, ok1, ok2, ok3, ok4, ok5, ok5b, ok6, ok7, ok8, ok9, ok9b, ok10, ok11, ok12]
      end

      def swap_implicit_it_hijack(items)
        foo(items.map { it }, it = 1)
      end

      def swap_implicit_it_lambda
        foo(-> { it }, it = 1)
      end

      def swap_implicit_it_same_block
        tap { foo(it, it = 1) }
      end

      def swap_implicit_it_shorthand(items)
        foo(items.map { {it:} }, it = 1)
      end

      def swap_predefined_it(items)
        it = 0
        foo(items.map { it }, it = 1)
      end
    RUBY

    swaps = Rbymtnts::Generator.for_mutators(%w[argument_swap]).generate("lib/swaps.rb", source)
    by_line = swaps.group_by(&:start_line).transform_values { |ms| ms.map(&:replacement) }

    assert_nil by_line[3]
    assert_nil by_line[4]
    assert_nil by_line[5]
    assert_nil by_line[6]
    assert_nil by_line[7]
    assert_equal ["b, x13"], by_line[8]
    assert_nil by_line[9]
    assert_equal ["a, x16 = 1", "x16, a", "b, x16, a", "b, x16"], by_line[10]
    assert_nil by_line[11]
    assert_nil by_line[14]
    assert_nil by_line[15]
    assert_nil by_line[16]
    assert_equal ["x9, a"], by_line[17]
    assert_nil by_line[18]
    assert_nil by_line[19]
    assert_nil by_line[20]
    assert_nil by_line[21]

    assert_equal ["(ok_x = 1; ok_x + 2), a"], by_line[24]
    assert_equal ["(ok_c = 1; ok_c += 2), a"], by_line[25]
    assert_equal ["ok_m1 = 1, ok_m1()"], by_line[26]
    assert_equal ["ok_m2 = 1, obj.ok_m2"], by_line[27]
    assert_equal ["ok_m3 = 1, ok_m3(1)"], by_line[28]
    assert_equal ["ok_m3_bare = 1, (ok_m3_bare 1)"], by_line[29]
    assert_equal ["ok_m4 = 1, ok_m4 { 1 }"], by_line[30]
    assert_equal ["(ok_both = 2; ok_both + 3), ok_both = 1"], by_line[31]
    assert_equal ["(ok_self; ok_self = 1), a"], by_line[32]
    assert_equal ["/(?<ok_rx>a)/ =~ ok_rx, a"], by_line[33]
    assert_includes by_line[34], "z15 = 2, x15 = 1, x15, y15 = 1"
    assert_equal ["pre, pre = 1"], by_line[36]
    assert_equal ["pre = 2, pre"], by_line[37]
    assert_equal ["param, param = 1"], by_line[38]

    assert_nil by_line[43]
    assert_nil by_line[47]
    assert_nil by_line[51]
    assert_nil by_line[55]
    assert_equal ["it = 1, items.map { it }"], by_line[60]

    assert_lexical_invariants(source, swaps)
  end

  def test_enclosing_block_implicit_parameter_rules_across_all_eleven_mutators
    before_it_param = RUBY_VERSION < "3.4"

    # 1. Shared implicit parameter reads elsewhere in the enclosing BlockNode or LambdaNode
    shared_source = <<~RUBY
      def shared_cases(items, pairs, scope, log)
        items.map { log(_1); [_1, :a] }
        items.map { log(it); [it, :a] }
        -> { log(_1); [_1, :a] }
        -> { log(it); [it, :a] }

        pairs.map { log(_1); { a: _1, b: _2 } }
        items.map { log(it); { id: it.id, ok: true } }
        -> { log(_1); { a: _1, b: _2 } }
        -> { log(it); { id: it.id } }
        items.map { log(it); { id: it.id } }

        items.map { log(_1); work(_1) }
        items.map { log(it); work(it) }
        -> { log(_1); work(_1) }
        -> { log(it); work(it) }

        items.map { log(_1); case :k when 1 then _1 when 2 then :b end }
        items.map { log(it); case :k when 1 then it end }
        -> { log(_1); case :k when 1, _1 then :a end }
        -> { log(it); case :k when 1 then it when 2 then :b end }

        items.map { log(_1); :a; use(_1) }
        items.map { log(it); :a; use(it) }
        -> { log(_1); :a; use(_1) }
        -> { log(it); :a; use(it) }

        items.map { log(_1); work rescue _1 }
        items.map { log(it); begin; work; rescue; it; end }
        -> { log(_1); work rescue _1 }
        -> { log(it); work rescue it }

        items.map { log(_1); scope.limit(_1) }
        items.map { log(it); scope.limit(it) }
        -> { log(_1); scope.limit(_1) }
        -> { log(it); scope.limit(it) }

        items.map { log(_1); _1 && :ok }
        items.map { log(it); it && :ok }
        -> { log(_1); _1 && :ok }
        -> { log(it); it && :ok }
      end
    RUBY

    muts_by_line = lambda do |mutator_name, src, path: "lib/shared.rb"|
      grouped = Hash.new { [] }
      Rbymtnts::Generator.for_mutators([mutator_name]).generate(path, src)
        .group_by(&:start_line)
        .each { |line, ms| grouped[line] = ms.map { |m| [m.original, m.replacement] } }
      grouped
    end

    arr = muts_by_line.call("array_element_removal", shared_source)
    assert_equal [["_1, ", ""], [", :a", ""]], arr[2]
    assert_equal [["it, ", ""], [", :a", ""]], arr[3]
    assert_equal [["_1, ", ""], [", :a", ""]], arr[4]
    assert_equal [["it, ", ""], [", :a", ""]], arr[5]

    hash = muts_by_line.call("hash_element_removal", shared_source)
    # `_1` is shared with `log(_1)` so `a: _1` is removed; `_2` is sole in the block so `b: _2` stays
    assert_equal [["a: _1, ", ""]], hash[7]
    assert_equal [["id: it.id, ", ""], [", ok: true", ""]], hash[8]
    assert_equal [["a: _1, ", ""]], hash[9]

    empty = muts_by_line.call("collection_empty", shared_source)
    assert_equal [["[_1, :a]", "[]"]], empty[2]
    assert_equal [["[it, :a]", "[]"]], empty[3]
    assert_equal [["[_1, :a]", "[]"]], empty[4]
    assert_equal [["[it, :a]", "[]"]], empty[5]
    assert_empty empty[7] # `{ a: _1, b: _2 }` still holds sole `_2`
    assert_equal [["{ id: it.id, ok: true }", "{}"]], empty[8]
    assert_empty empty[9] # lambda `{ a: _1, b: _2 }` holds sole `_2`
    assert_equal [["{ id: it.id }", "{}"]], empty[10]
    assert_equal [["{ id: it.id }", "{}"]], empty[11]

    arg = muts_by_line.call("argument_removal", shared_source)
    assert_equal [["_1", ""], ["_1", ""]], arg[13]
    assert_equal [["it", ""], ["it", ""]], arg[14]
    assert_equal [["_1", ""], ["_1", ""]], arg[15]
    assert_equal [["it", ""], ["it", ""]], arg[16]

    cbr = muts_by_line.call("case_branch", shared_source)
    assert_equal [["when 1 then _1", ""], ["when 2 then :b", ""]], cbr[18]
    assert_equal [["it", "nil"]], cbr[19]
    assert_equal [["1, ", ""], [", _1", ""], [":a", "nil"]], cbr[20]
    assert_equal [["when 1 then it", ""], ["when 2 then :b", ""]], cbr[21]

    stmt = muts_by_line.call("statement_removal", shared_source)
    assert_equal [["items.map { log(_1); :a; use(_1) }", ""], ["log(_1)", ""]], stmt[23]
    assert_equal [["items.map { log(it); :a; use(it) }", ""], ["log(it)", ""]], stmt[24]
    assert_equal [["log(_1)", ""]], stmt[25]
    assert_equal [["log(it)", ""]], stmt[26]

    rsc = muts_by_line.call("rescue_body", shared_source)
    assert_equal [["_1", "nil"]], rsc[28]
    assert_equal [["it", "nil"]], rsc[29]
    assert_equal [["_1", "nil"]], rsc[30]
    assert_equal [["it", "nil"]], rsc[31]

    arq = muts_by_line.call("rails_ar_query", shared_source)
    assert_equal [[".limit(_1)", ""]], arq[33]
    assert_equal [[".limit(it)", ""]], arq[34]
    assert_equal [[".limit(_1)", ""]], arq[35]
    assert_equal [[".limit(it)", ""]], arq[36]

    lsr = muts_by_line.call("logical_side_removal", shared_source)
    assert_equal [["_1 && :ok", "_1"], ["_1 && :ok", ":ok"]], lsr[38]
    assert_equal [["it && :ok", "it"], ["it && :ok", ":ok"]], lsr[39]
    assert_equal [["_1 && :ok", "_1"], ["_1 && :ok", ":ok"]], lsr[40]
    assert_equal [["it && :ok", "it"], ["it && :ok", ":ok"]], lsr[41]

    # 2. Sole implicit parameter reads & nested/sibling block isolation across 9 non-Rails-option mutators
    sole_and_nested_source = <<~RUBY
      def sole_and_nested(items, inner, scope, log)
        items.map { [_1, :a] }
        items.map { [it, :a]; inner.each { it } }
        -> { [it, :a]; inner.each { it } }

        items.map { { a: _1, b: _2 } }
        items.map { { id: it.id }; inner.each { it } }
        -> { { id: it.id }; inner.each { it } }

        items.map { work(_1) }
        items.map { work(it); inner.each { it } }
        -> { work(it); inner.each { it } }

        items.map { case :k when 1 then _1 when 2 then :b end }
        items.map { case :k when 1 then it end; inner.each { it } }
        -> { case :k when 1, _1 then :a end }

        items.map { log(_1); :a }
        items.map { log(it); inner.each { use(it) }; :a }
        -> { log(it); inner.each { use(it) }; :a }
        items.map { log(it); :s1 }
        items.map { log(it); :s2 }

        items.map { work rescue _1 }
        items.map { (work rescue it); inner.each { it } }

        items.map { scope.limit(_1) }
        items.map { scope.limit(it); inner.each { it } }

        items.map { _1 && :ok }
        items.map { (it && :ok); inner.each { it } }
        -> { (it && :ok); inner.each { it } }
        items.map { work(_1); def helper; [1].each { _1 }; end }
        items.map { { id: it.id, ok: true }; inner.each { it } }
        -> { { id: it.id, ok: true }; inner.each { it } }
      end
    RUBY

    sole_arr = muts_by_line.call("array_element_removal", sole_and_nested_source)
    assert_equal [[", :a", ""]], sole_arr[2]
    assert_equal(before_it_param ? [["it, ", ""], [", :a", ""]] : [[", :a", ""]], sole_arr[3])
    assert_equal(before_it_param ? [["it, ", ""], [", :a", ""]] : [[", :a", ""]], sole_arr[4])

    sole_hash = muts_by_line.call("hash_element_removal", sole_and_nested_source)
    assert_empty sole_hash[6]
    assert_equal(before_it_param ? [["id: it.id, ", ""], [", ok: true", ""]] : [[", ok: true", ""]], sole_hash[34])
    assert_equal(before_it_param ? [["id: it.id, ", ""], [", ok: true", ""]] : [[", ok: true", ""]], sole_hash[35])

    sole_empty = muts_by_line.call("collection_empty", sole_and_nested_source)
    assert_empty sole_empty[2]
    assert_equal(before_it_param ? [["[it, :a]", "[]"]] : [], sole_empty[3])
    assert_equal(before_it_param ? [["[it, :a]", "[]"]] : [], sole_empty[4])
    assert_empty sole_empty[6]
    assert_equal(before_it_param ? [["{ id: it.id }", "{}"]] : [], sole_empty[7])
    assert_equal(before_it_param ? [["{ id: it.id }", "{}"]] : [], sole_empty[8])

    sole_arg = muts_by_line.call("argument_removal", sole_and_nested_source)
    assert_empty sole_arg[10]
    assert_equal(before_it_param ? [["it", ""]] : [], sole_arg[11])
    assert_equal(before_it_param ? [["it", ""]] : [], sole_arg[12])
    assert_empty sole_arg[33] # inner `def`'s `_1` does not inflate outer block's `_1` count

    sole_cbr = muts_by_line.call("case_branch", sole_and_nested_source)
    assert_equal [["when 2 then :b", ""]], sole_cbr[14]
    assert_equal(before_it_param ? [["it", "nil"]] : [], sole_cbr[15])
    assert_equal [["1, ", ""], [":a", "nil"]], sole_cbr[16]

    sole_stmt = muts_by_line.call("statement_removal", sole_and_nested_source)
    assert_equal [["items.map { log(_1); :a }", ""]], sole_stmt[18]
    assert_equal(
      before_it_param ? [["items.map { log(it); inner.each { use(it) }; :a }", ""], ["log(it)", ""], ["inner.each { use(it) }", ""]] : [["items.map { log(it); inner.each { use(it) }; :a }", ""], ["inner.each { use(it) }", ""]],
      sole_stmt[19]
    )
    assert_equal(
      before_it_param ? [["log(it)", ""], ["inner.each { use(it) }", ""]] : [["inner.each { use(it) }", ""]],
      sole_stmt[20]
    )
    # Sibling blocks do not share `it` counts
    assert_equal(
      before_it_param ? [["items.map { log(it); :s1 }", ""], ["log(it)", ""]] : [["items.map { log(it); :s1 }", ""]],
      sole_stmt[21]
    )
    assert_equal(
      before_it_param ? [["items.map { log(it); :s2 }", ""], ["log(it)", ""]] : [["items.map { log(it); :s2 }", ""]],
      sole_stmt[22]
    )

    sole_rsc = muts_by_line.call("rescue_body", sole_and_nested_source)
    assert_empty sole_rsc[24]
    assert_equal(before_it_param ? [["it", "nil"]] : [], sole_rsc[25])

    sole_arq = muts_by_line.call("rails_ar_query", sole_and_nested_source)
    assert_empty sole_arq[27]
    assert_equal(before_it_param ? [[".limit(it)", ""]] : [], sole_arq[28])

    sole_lsr = muts_by_line.call("logical_side_removal", sole_and_nested_source)
    assert_equal [["_1 && :ok", "_1"]], sole_lsr[30]
    assert_equal(
      before_it_param ? [["it && :ok", "it"], ["it && :ok", ":ok"]] : [["it && :ok", "it"]],
      sole_lsr[31]
    )
    assert_equal(
      before_it_param ? [["it && :ok", "it"], ["it && :ok", ":ok"]] : [["it && :ok", "it"]],
      sole_lsr[32]
    )

    # 3. RailsValidationOption and RailsCallbackOption inside concern `included` blocks
    rails_concern_source = <<~RUBY
      module SharedAndSoleConcern
        extend ActiveSupport::Concern

        included do
          log(_1)
          validates :email, uniqueness: { scope: _1 }, if: _1
          validates :code, uniqueness: { scope: _1, if: _2 }
          before_action :guard_num, if: _1
          before_save :sync_num, if: _2
        end

        included do
          log(it)
          validates :name, uniqueness: { scope: it }, if: it
          before_action :guard_it, if: it
          before_save :sync_it, if: it
        end

        included do
          validates :sole_num_opt, presence: true, if: _1
          before_action :sole_num_cb, if: _2
        end

        included do
          validates :sole_num_sub, uniqueness: { scope: _1 }
        end

        included do
          validates :sole_it_opt, uniqueness: { scope: it }
          inner.each { use(it) }
        end

        included do
          before_action :sole_it_cb, if: it
          inner.each { use(it) }
        end

        included do
          before_save :sole_it_model_cb, if: it
          inner.each { use(it) }
        end
      end
    RUBY

    val_muts = muts_by_line.call("rails_validation_option", rails_concern_source, path: "app/models/concerns/shared.rb")
    assert_equal [[", if: _1", ""], ["{ scope: _1 }", "{}"]], val_muts[6]
    # `_1` is shared with `log(_1)` / line 6; `_2` is shared with `before_save :sync_num, if: _2` on line 9
    assert_equal [["scope: _1, ", ""], [", if: _2", ""]], val_muts[7]
    assert_equal [[", if: it", ""], ["{ scope: it }", "{}"]], val_muts[14]
    assert_empty val_muts[20] # sole `_1` in its `included` block
    assert_empty val_muts[25] # sole `_1` single-entry sub-hash in its `included` block
    assert_equal(before_it_param ? [["{ scope: it }", "{}"]] : [], val_muts[29])

    cb_muts = muts_by_line.call("rails_callback_option", rails_concern_source, path: "app/controllers/concerns/shared.rb")
    assert_equal [[", if: _1", ""]], cb_muts[8]
    assert_equal [[", if: _2", ""]], cb_muts[9]
    assert_equal [[", if: it", ""]], cb_muts[15]
    assert_equal [[", if: it", ""]], cb_muts[16]
    assert_empty cb_muts[21] # sole `_2` in its `included` block
    assert_equal(before_it_param ? [[", if: it", ""]] : [], cb_muts[34])
    assert_equal(before_it_param ? [[", if: it", ""]] : [], cb_muts[39])
  end

  def test_lexical_scope_implicit_parameter_half_open_range_and_subtree_fallback
    before_it_param = RUBY_VERSION < "3.4"

    # Half-open range API (e.g. RescueNode without its subsequent clause) enforces enclosing-block implicit read counts
    range_prog = Prism.parse(<<~RUBY, version: Rbymtnts::Generator::PRISM_VERSION).value
      def f(items)
        items.map do
          begin
            work
          rescue A
            handle_a(_1)
          rescue B
            handle_b(_1)
          end
        end

        items.map do
          begin
            work
          rescue A
            handle_a(_1, _2)
          rescue B
            handle_b(_1)
          end
        end

        -> do
          begin
            work
          rescue A
            handle_a(it)
          rescue B
            handle_b(it)
          end
        end

        -> do
          begin
            work
          rescue A
            handle_a(it)
          rescue B
            inner.each { use(it) }
          end
        end
      end
    RUBY

    idx = Rbymtnts::Mutators::LexicalScope::Index.build(range_prog)
    stmts = range_prog.statements.body.first.body.body

    b1_r1 = stmts[0].block.body.body.first.rescue_clause
    b1_r2 = b1_r1.subsequent
    assert idx.safe_to_remove_range?(b1_r1, idx.lex_enter(b1_r1), idx.lex_enter(b1_r2))
    assert idx.safe_to_remove_range?(b1_r2, idx.lex_enter(b1_r2), idx.lex_exit(b1_r2))

    b2_r1 = stmts[1].block.body.body.first.rescue_clause
    b2_r2 = b2_r1.subsequent
    refute idx.safe_to_remove_range?(b2_r1, idx.lex_enter(b2_r1), idx.lex_enter(b2_r2))
    assert idx.safe_to_remove_range?(b2_r2, idx.lex_enter(b2_r2), idx.lex_exit(b2_r2))

    l1_r1 = stmts[2].body.body.first.rescue_clause
    l1_r2 = l1_r1.subsequent
    assert idx.safe_to_remove_range?(l1_r1, idx.lex_enter(l1_r1), idx.lex_enter(l1_r2))

    l2_r1 = stmts[3].body.body.first.rescue_clause
    l2_r2 = l2_r1.subsequent
    if before_it_param
      assert idx.safe_to_remove_range?(l2_r1, idx.lex_enter(l2_r1), idx.lex_enter(l2_r2))
    else
      refute idx.safe_to_remove_range?(l2_r1, idx.lex_enter(l2_r1), idx.lex_enter(l2_r2))
    end

    # Non-numbered locals whose names contain `_1`..`_9` or `_0` are not treated as implicit block parameters
    non_num_prog = Prism.parse("def f; prefix_1 = 1; _10_suffix = 2; _0 = 3; [prefix_1, _10_suffix, _0]; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    non_num_arr = non_num_prog.statements.body.first.body.body.last
    non_num_idx = Rbymtnts::Mutators::LexicalScope::Index.build(non_num_prog)
    assert_empty non_num_idx.scope_stack(non_num_arr).fetch(-1).implicit_reads
    assert non_num_idx.safe_to_remove?(non_num_arr)

    # Direct subtree mutate fallback: uses enclosing block inside subtree or subtree itself as scope
    sole_arr_node = Prism.parse("items.map { [_1, 2] }\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.block.body.body.first
    assert_equal [", 2"], Rbymtnts::Mutators::ArrayElementRemoval.new.mutate(sole_arr_node).map { |loc, _| loc.slice }
    assert_equal [], Rbymtnts::Mutators::CollectionEmpty.new.mutate(sole_arr_node)

    shared_arr_node = Prism.parse("items.map { [_1, _1] }\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.block.body.body.first
    assert_equal ["_1, ", ", _1"], Rbymtnts::Mutators::ArrayElementRemoval.new.mutate(shared_arr_node).map { |loc, _| loc.slice }
    assert_equal [], Rbymtnts::Mutators::CollectionEmpty.new.mutate(shared_arr_node)

    shared_query_node = Prism.parse("items.map { User.where(a: _1).limit(_1) }\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.block.body.body.first
    assert_equal [[".limit(_1)", ""]], Rbymtnts::Mutators::RailsArQuery.new.mutate(shared_query_node).map { |loc, rep| [loc.slice, rep] }

    sole_stmt_def = Prism.parse("def f(items); items.map { log(_1); :ok }; items.map { log(_1); use(_1) }; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal ["items.map { log(_1); :ok }", "log(_1)"], Rbymtnts::Mutators::StatementRemoval.new.mutate(sole_stmt_def).map { |loc, _| loc.slice }

    rescue_block = Prism.parse("items.map { log(_1); work rescue _1 }\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.block
    assert_equal [["_1", "nil"]], Rbymtnts::Mutators::RescueBody.new.mutate(rescue_block).map { |loc, rep| [loc.slice, rep] }

    sole_rescue_block = Prism.parse("items.map { work rescue _1 }\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first.block
    assert_equal [], Rbymtnts::Mutators::RescueBody.new.mutate(sole_rescue_block)
  end

  def test_block_body_is_default_and_selectable
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "block_body"
    refute_includes Rbymtnts::Mutators::OPTIONAL_NAMES, "block_body"
    assert_equal %w[block_body], Rbymtnts::Mutators.build(%w[block_body]).map(&:name)

    source = "class Worker\n  def run(items)\n    items.each { |x| log(x) }\n  end\nend\n"
    default_hits = Rbymtnts::Generator.new.generate("lib/worker.rb", source).select { |m| m.mutator == "block_body" }
    mutations = Rbymtnts::Generator.for_mutators(["block_body"]).generate("lib/worker.rb", source)
    assert_equal ["block_body"], default_hits.map(&:mutator)
    assert_equal ["block_body"], mutations.map(&:mutator)
    assert_equal ["Worker#run"], mutations.map(&:method_scope)
    assert_equal source.sub("log(x)", "nil"), mutations.first.apply(source)
  end

  def test_block_body_mutates_def_body_and_param_default_blocks_and_lambdas
    source = <<~RUBY
      class Sample
        def work(xs = items.map { |i| i + 1 }, cb: -> { default_val })
          xs.each { |x| log(x) }
          xs.tap do |x|
            record(x)
            flush(x)
          end
          -> { compute }
          -> do
            step_one
            step_two
          end
          ->(a, b) { a + b }
          -> a { a * 2 }
          xs.each do |x|
            ys.each { |y| pair(x, y) }
          end
          f do |x = -> { fallback }|
            use(x)
          end
          xs.each { |x| return if x }
          xs.each { |x| return nil }
          xs.each { |x| return (nil) }
          xs.each { |x| next 1 }
          xs.each { |x| next nil, nil }
          xs.each { |x| next *[] }
          xs.each { |x| break }
          -> { return 1 }
          -> { return nil, nil }
          -> { return *[] }
          -> { next 1 }
          xs.each { |x| 1; next nil }
          -> { 1; return nil }
          xs.each { |x| begin; 1; end }
          def (xs.find { |x| x }).nested_singleton
            ys.each { |y| inner_work(y) }
          end
          class << (xs.find { |x| x < 0 })
            define_method(:dyn) { dynamic_body }
            class Sub < (xs.find { |x| x > 0 })
              has_many :items, -> { active }
              def sub_method
                zs.each { |z| sub_work(z) }
              end
            end
            module NestedMod
              included { dsl_call }
              def mod_method
                zs.each { |z| mod_work(z) }
              end
            end
            def sing_method
              zs.each { |z| sing_work(z) }
            end
          end
        end

        def empty_with_default(xs = items.map { |i| i + 2 }, cb: -> { empty_default })
        end

        def empty_without_default
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["block_body"])
    mutations = generator.generate("lib/sample.rb", source)
    assert mutations.all? { |m| m.mutator == "block_body" }

    applied = mutations.map { |m| [m.method_scope, m.apply(source)] }
    expected_replacements = [
      ["Sample#work", replace_once(source, "{ |i| i + 1 }", "{ |i| nil }")],
      ["Sample#work", replace_once(source, "-> { default_val }", "-> { nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| log(x) }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "      record(x)\n      flush(x)", "      nil")],
      ["Sample#work", replace_once(source, "-> { compute }", "-> { nil }")],
      ["Sample#work", replace_once(source, "      step_one\n      step_two", "      nil")],
      ["Sample#work", replace_once(source, "->(a, b) { a + b }", "->(a, b) { nil }")],
      ["Sample#work", replace_once(source, "-> a { a * 2 }", "-> a { nil }")],
      ["Sample#work", replace_once(source, "      ys.each { |y| pair(x, y) }", "      nil")],
      ["Sample#work", replace_once(source, "ys.each { |y| pair(x, y) }", "ys.each { |y| nil }")],
      ["Sample#work", replace_once(source, "      use(x)", "      nil")],
      ["Sample#work", replace_once(source, "-> { fallback }", "-> { nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| return if x }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| return nil }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| return (nil) }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| next 1 }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| next nil, nil }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| next *[] }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| break }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "-> { return 1 }", "-> { nil }")],
      ["Sample#work", replace_once(source, "-> { return nil, nil }", "-> { nil }")],
      ["Sample#work", replace_once(source, "-> { return *[] }", "-> { nil }")],
      ["Sample#work", replace_once(source, "-> { next 1 }", "-> { nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| 1; next nil }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "-> { 1; return nil }", "-> { nil }")],
      ["Sample#work", replace_once(source, "xs.each { |x| begin; 1; end }", "xs.each { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.find { |x| x }", "xs.find { |x| nil }")],
      ["Sample#work", replace_once(source, "xs.find { |x| x < 0 }", "xs.find { |x| nil }")],
      [nil, replace_once(source, "ys.each { |y| inner_work(y) }", "ys.each { |y| nil }")],
      [nil, replace_once(source, "zs.each { |z| sub_work(z) }", "zs.each { |z| nil }")],
      [nil, replace_once(source, "zs.each { |z| mod_work(z) }", "zs.each { |z| nil }")],
      [nil, replace_once(source, "zs.each { |z| sing_work(z) }", "zs.each { |z| nil }")],
      ["Sample#empty_with_default", replace_once(source, "{ |i| i + 2 }", "{ |i| nil }")],
      ["Sample#empty_with_default", replace_once(source, "-> { empty_default }", "-> { nil }")]
    ]

    assert_equal expected_replacements.size, applied.size
    assert_equal expected_replacements, applied
    applied.each do |_, code|
      assert Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby:\n#{code}"
    end
  end

  def test_block_body_excludes_outside_def_equivalent_bodies_and_implicit_params
    source = <<~RUBY
      top_level { |x| work(x) }
      TOP_LAMBDA = -> { work }
      def (top_items.find { |x| x }).top_singleton
        1
      end

      class Model
        has_many :items, -> { active }
        scope :recent, ->(n) { limit(n) }
        before_action { authenticate }

        class << self
          define_method(:dyn) { compute }
        end

        def only_exclusions(xs)
          xs.each {}
          xs.each do
          end
          xs.each do |x|
            # comment only
          end
          -> {}
          -> do
          end
          xs.each { nil }
          xs.each { (nil) }
          xs.each { ((nil)) }
          xs.each { () }
          xs.each { (()) }
          xs.each { nil; nil; () }
          xs.each { |x| next }
          xs.each { |x| next nil }
          xs.each { |x| next (nil) }
          xs.each { |x| next () }
          xs.each { |x| nil; next nil }
          -> { nil }
          -> { () }
          -> { next }
          -> { next nil }
          -> { return }
          -> { return nil }
          -> { return (nil) }
          -> { return () }
          -> { nil; return nil }
          xs.each do |x|
            rescue
            2
          end
          xs.each do |x|
            nil
          rescue
            2
          end
          xs.each do |x|
            nil
          ensure
            nil
          end
          xs.each do |x|
            next
          rescue
            2
          end
          -> do
            return nil
          ensure
            nil
          end
          xs.each { puts _1 }
          xs.each { _1 + _2 }
          xs.each { puts it }
          -> { _1 * 2 }
          -> { it * 2 }
        end
      end

      module Mixin
        included { setup_hooks }
      end
    RUBY

    # Before Ruby 3.4, `it` is a method call rather than a block parameter
    before_it_param = RUBY_VERSION < "3.4"
    generator = Rbymtnts::Generator.for_mutators(["block_body"])
    assert_equal(
      if before_it_param
        [
          replace_once(source, "xs.each { puts it }", "xs.each { nil }"),
          replace_once(source, "-> { it * 2 }", "-> { nil }")
        ]
      else
        []
      end,
      generator.generate("lib/exclusions.rb", source).map { |m| m.apply(source) }
    )

    # Implicit-param outer block is skipped, while nested explicit-param block is mutated (and vice versa)
    nested_implicit = <<~RUBY
      def mixed(xs)
        xs.each { _1; bar { |y| inner_a(y) } }
        xs.each { it; bar { |y| inner_b(y) } }
        xs.each { |x| bar { puts _1 } }
        xs.each { |x| bar { puts it } }
      end
    RUBY
    nested_mutations = generator.generate("lib/nested_implicit.rb", nested_implicit)
    assert_equal(
      [
        replace_once(nested_implicit, "{ |y| inner_a(y) }", "{ |y| nil }"),
        *([replace_once(nested_implicit, "{ it; bar { |y| inner_b(y) } }", "{ nil }")] if before_it_param),
        replace_once(nested_implicit, "{ |y| inner_b(y) }", "{ |y| nil }"),
        replace_once(nested_implicit, "{ |x| bar { puts _1 } }", "{ |x| nil }"),
        replace_once(nested_implicit, "{ |x| bar { puts it } }", "{ |x| nil }"),
        *([replace_once(nested_implicit, "{ puts it }", "{ nil }")] if before_it_param)
      ],
      nested_mutations.map { |m| m.apply(nested_implicit) }
    )
  end

  def test_block_body_handles_implicit_begin_and_adjacent_token_fusion
    cases = {
      "def f; a do(1)end; end\n" => "def f; a do nil; end; end\n",
      "def f; a do(1) end; end\n" => "def f; a do nil end; end\n",
      "def f; a do (1)end; end\n" => "def f; a do nil; end; end\n",
      "def f; a do|x|(1)end; end\n" => "def f; a do|x|nil; end; end\n",
      "def f; a do\n(1)end; end\n" => "def f; a do\nnil; end; end\n",
      "def f; a {(1)}; end\n" => "def f; a {nil}; end\n",
      "def f; ->do(1)end; end\n" => "def f; ->do nil; end; end\n",
      "def f; -> do(1)end; end\n" => "def f; -> do nil; end; end\n",
      "def f; ->() do(1)end; end\n" => "def f; ->() do nil; end; end\n",
      "def f; -> x do(1)end; end\n" => "def f; -> x do nil; end; end\n",
      "def f; a do |x| 1; rescue; 2; end; end\n" => "def f; a do |x| nil; end; end\n",
      "def f; a do |x| 1; rescue; 2;end; end\n" => "def f; a do |x| nil;end; end\n",
      "def f; a do |x| 1; rescue; 2 end; end\n" => "def f; a do |x| nil end; end\n",
      "def f; a do(1); rescue; (2)end; end\n" => "def f; a do nil; end; end\n",
      "def f; a do(1); rescue; (2) end; end\n" => "def f; a do nil end; end\n",
      "def f; a do (1); rescue; (2)end; end\n" => "def f; a do nil; end; end\n",
      "def f; a do |x| ensure; cleanup; end; end\n" => "def f; a do |x| nil; end; end\n",
      "def f; a do |x| 1; rescue; 2; else; 3; ensure; 4; end; end\n" => "def f; a do |x| nil; end; end\n",
      "def f; ->(x) do x; rescue; 2; end; end\n" => "def f; ->(x) do nil; end; end\n",
      "def f\n  a do |x|\n    1\n  rescue => e\n    e\n  else\n    3\n  ensure\n    4\n  end\nend\n" =>
        "def f\n  a do |x|\n    nil\n  end\nend\n",
      "def f\r\n  a do |x|\r\n    1\r\n  rescue\r\n    2\r\n  end\r\nend\r\n" =>
        "def f\r\n  a do |x|\r\n    nil\r\n  end\r\nend\r\n"
    }

    generator = Rbymtnts::Generator.for_mutators(["block_body"])
    cases.each do |src, expected|
      mutations = generator.generate("lib/layout.rb", src)
      assert_equal 1, mutations.size, "Expected 1 mutation for #{src.inspect}"
      mutated = mutations.first.apply(src)
      assert_equal expected, mutated, "Mismatch for #{src.inspect}"
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby for #{mutated.inspect}"
    end
  end

  def test_block_body_handles_heredoc_boundaries_safely
    generator = Rbymtnts::Generator.for_mutators(["block_body"])

    safe_cases = {
      "def f\n  a do |x|\n    <<~TXT\n      hello\n    TXT\n  end\nend\n" =>
        "def f\n  a do |x|\n    nil\n  end\nend\n",
      "def f\r\n  a do |x|\r\n    <<~TXT\r\n      hello\r\n    TXT\r\n  end\r\nend\r\n" =>
        "def f\r\n  a do |x|\r\n    nil\r\n  end\r\nend\r\n",
      "def f\n  a { <<~TXT\n    hello\n  TXT\n  }\nend\n" =>
        "def f\n  a { nil\n  }\nend\n",
      "def f(x)\n  a do\n    <<~TXT\n      hello \#{x}\n    TXT\n  end\nend\n" =>
        "def f(x)\n  a do\n    nil\n  end\nend\n",
      "def f\n  a do\n    <<~`CMD`\n      echo hi\n    CMD\n  end\nend\n" =>
        "def f\n  a do\n    nil\n  end\nend\n",
      "def f(x)\n  a do\n    <<~`CMD`\n      echo \#{x}\n    CMD\n  end\nend\n" =>
        "def f(x)\n  a do\n    nil\n  end\nend\n",
      "def f\n  a do\n    <<~FIRST if <<~SECOND\n      first\n    FIRST\n      second\n    SECOND\n  end\nend\n" =>
        "def f\n  a do\n    nil\n  end\nend\n",
      "def f\n  a do |x|\n    1\n  rescue\n    <<~TXT\n      hello\n    TXT\n  end\nend\n" =>
        "def f\n  a do |x|\n    nil\n  end\nend\n",
      "def f(items)\n  <<~TXT\n    \#{items.map do |x|\n      x + 1\n    end}\n  TXT\nend\n" =>
        "def f(items)\n  <<~TXT\n    \#{items.map do |x|\n      nil\n    end}\n  TXT\nend\n",
      "def f(items)\n  bar(<<~TXT, items.map { |x| x + 1 })\n    heredoc body\n  TXT\nend\n" =>
        "def f(items)\n  bar(<<~TXT, items.map { |x| nil })\n    heredoc body\n  TXT\nend\n",
      "def f(items)\n  bar(<<~TXT, items.map do |x|\n    heredoc body\n  TXT\nx + 1\n  end)\nend\n" =>
        "def f(items)\n  bar(<<~TXT, items.map do |x|\n    heredoc body\n  TXT\nnil\n  end)\nend\n",
      "def f(items)\n  bar(<<~A, items.map do |x|\n    body A\n  A\n    <<~B\n      body B\n    B\n  end)\nend\n" =>
        "def f(items)\n  bar(<<~A, items.map do |x|\n    body A\n  A\n    nil\n  end)\nend\n"
    }

    safe_cases.each do |src, expected|
      mutations = generator.generate("lib/safe_hd.rb", src)
      assert_equal 1, mutations.size, "Expected 1 mutation for #{src.inspect}"
      mutated = mutations.first.apply(src)
      assert_equal expected, mutated, "Mismatch for #{src.inspect}"
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, "Expected valid Ruby for #{mutated.inspect}"
    end

    skipped = [
      # Inner heredoc protruding past closing `}` / `end`
      "def f; a { <<~TXT }; end\nhello\nTXT\n",
      "def f; a do <<~TXT end; end\nhello\nTXT\n",
      "def f; a do 1; rescue; <<~TXT; end; end\nhello\nTXT\n",
      "def f; a { <<~TXT }; b {\nhello\nTXT\n\n}; end\n",
      # Outer heredoc spanned by multiline block body (StatementsNode and BeginNode)
      "def f(items)\n  bar(<<~TXT, items.map { |x| a;\n    heredoc body\n  TXT\n    b\n  })\nend\n",
      "def f(items)\n  bar(<<~TXT, items.map do |x| a;\n    heredoc body\n  TXT\n  rescue\n    b\n  end)\nend\n",
      # Inner heredoc extending span across an outer heredoc opened on the same line
      "def f(items)\n  bar(<<~A, items.map { |x| <<~B\n    body A\n  A\n    body B\n  B\n  })\nend\n",
      # Outer heredoc opened before DefNode itself (with a following matching delimiter so unguarded removal still parses)
      "bar(<<~TXT, def f(items); items.map { |x| a;\n  heredoc body\nTXT\n  b }; end)\nbar(<<~TXT)\n  second\nTXT\n",
      # Heredoc opened in the block's own parameter default
      "def f(items)\n  items.map { |x = <<~A| a;\n    body A\n  A\n    b\n  }\nend\n",
      # Empty-delimiter outer heredoc with implicit BeginNode where location.end_offset == close_start
      "def f(items)\n  bar(<<~\"\", items.map do |x| 1; rescue;\n    heredoc body\n\n  end)\n  <<~END_STR\n\n  end)\nEND_STR\nend\n"
    ]

    skipped.each do |src|
      assert_equal [], generator.generate("lib/skip_hd.rb", src), "Expected skip for #{src.inspect}"
    end

    # Calling mutate directly on a DefNode without ProgramNode, or reusing an instance across ASTs,
    # still guards against outer heredocs inside the def without applying stale offsets from another AST
    direct_src = "def f(items)\n  bar(<<~TXT, items.map { |x| a;\n    heredoc body\n  TXT\n    b\n  })\nend\n"
    def_node = Prism.parse(direct_src, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::BlockBody.new.mutate(def_node)

    reused = Rbymtnts::Mutators::BlockBody.new
    reused.mutate(Prism.parse("def other; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value)
    assert_equal [], reused.mutate(def_node)

    heredoc_program = Prism.parse("foo(<<~TXT)\n#{"x" * 120}\nTXT\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    reused.mutate(heredoc_program)
    clean_def_src = "def clean(items)\n  items.each do |x|\n    step_one(x)\n    step_two(x)\n  end\nend\n"
    clean_def = Prism.parse(clean_def_src, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal 1, reused.mutate(clean_def).size
  end

  def test_default_argument_is_default_and_selectable
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "default_argument"
    refute_includes Rbymtnts::Mutators::OPTIONAL_NAMES, "default_argument"
    assert_equal %w[default_argument], Rbymtnts::Mutators.build(%w[default_argument]).map(&:name)

    source = "def greet(name = 'world', loud: false); [name, loud]; end\n"
    default_hits = Rbymtnts::Generator.new.generate("lib/greeter.rb", source).select { |m| m.mutator == "default_argument" }
    mutations = Rbymtnts::Generator.for_mutators(["default_argument"]).generate("lib/greeter.rb", source)
    assert_equal %w[default_argument default_argument], default_hits.map(&:mutator)
    assert_equal %w[default_argument default_argument], mutations.map(&:mutator)
  end

  def test_default_argument_mutates_targets_compiles_with_iseq_and_raises_argument_error
    generator = Rbymtnts::Generator.for_mutators(["default_argument"])

    cases = [
      {
        src: "def f(a = nil); a; end\n",
        expected: ["def f(a); a; end\n"],
        call_args: [[]]
      },
      {
        src: "def f(a = 1, b = 2); [a, b]; end\n",
        expected: [
          "def f(a, b = 2); [a, b]; end\n",
          "def f(a = 1, b); [a, b]; end\n"
        ],
        call_args: [[], []]
      },
      {
        src: "def f(a = 1, b = 2, c = 3); [a, b, c]; end\n",
        expected: [
          "def f(a, b = 2, c = 3); [a, b, c]; end\n",
          "def f(a = 1, b = 2, c); [a, b, c]; end\n"
        ],
        call_args: [[], []]
      },
      {
        src: "def f(a = 1, b = 2, p); [a, b, p]; end\n",
        expected: [
          "def f(a, b = 2, p); [a, b, p]; end\n",
          "def f(a = 1, b, p); [a, b, p]; end\n"
        ],
        call_args: [[:p_only], [:p_only]]
      },
      {
        src: "def f(a = 1, b = 2, c = 3, p); [a, b, c, p]; end\n",
        expected: [
          "def f(a, b = 2, c = 3, p); [a, b, c, p]; end\n",
          "def f(a = 1, b = 2, c, p); [a, b, c, p]; end\n"
        ],
        call_args: [[:p_only], [:p_only]]
      },
      {
        src: "def f(a = 1, *rest); [a, rest]; end\n",
        expected: ["def f(a, *rest); [a, rest]; end\n"],
        call_args: [[]]
      },
      {
        src: "def f(a = 1, b = 2, *rest); [a, b, rest]; end\n",
        expected: ["def f(a, b = 2, *rest); [a, b, rest]; end\n"],
        call_args: [[]]
      },
      {
        src: "def f(a = 1, b = 2, *); [a, b]; end\n",
        expected: ["def f(a, b = 2, *); [a, b]; end\n"],
        call_args: [[]]
      },
      {
        src: "def f(a = 1, ...); a; end\n",
        expected: ["def f(a, ...); a; end\n"],
        call_args: [[]]
      },
      {
        src: "def f(a = 1, b = 2, ...); [a, b]; end\n",
        expected: ["def f(a, b = 2, ...); [a, b]; end\n"],
        call_args: [[]]
      },
      {
        src: "def f(a = 1, b = 2, **kw); [a, b, kw]; end\n",
        expected: [
          "def f(a, b = 2, **kw); [a, b, kw]; end\n",
          "def f(a = 1, b, **kw); [a, b, kw]; end\n"
        ],
        call_args: [[], []]
      },
      {
        src: "def f(a = 1, b = 2, **nil); [a, b]; end\n",
        expected: [
          "def f(a, b = 2, **nil); [a, b]; end\n",
          "def f(a = 1, b, **nil); [a, b]; end\n"
        ],
        call_args: [[], []]
      },
      {
        src: "def f(a = 1, b = 2, &blk); [a, b, blk]; end\n",
        expected: [
          "def f(a, b = 2, &blk); [a, b, blk]; end\n",
          "def f(a = 1, b, &blk); [a, b, blk]; end\n"
        ],
        call_args: [[], []]
      },
      {
        src: "CONST = 10\ndef f(req:, a: nil, b: 1, c: CONST, d: 1 + 2); [req, a, b, c, d]; end\n",
        expected: [
          "CONST = 10\ndef f(req:, a:, b: 1, c: CONST, d: 1 + 2); [req, a, b, c, d]; end\n",
          "CONST = 10\ndef f(req:, a: nil, b:, c: CONST, d: 1 + 2); [req, a, b, c, d]; end\n",
          "CONST = 10\ndef f(req:, a: nil, b: 1, c:, d: 1 + 2); [req, a, b, c, d]; end\n",
          "CONST = 10\ndef f(req:, a: nil, b: 1, c: CONST, d:); [req, a, b, c, d]; end\n"
        ],
        call_kwargs: [{req: 0}, {req: 0}, {req: 0}, {req: 0}]
      },
      {
        src: "def f a = 1, b = 2, k: 3; [a, b, k]; end\n",
        expected: [
          "def f a, b = 2, k: 3; [a, b, k]; end\n",
          "def f a = 1, b, k: 3; [a, b, k]; end\n",
          "def f a = 1, b = 2, k:; [a, b, k]; end\n"
        ],
        call_args: [[], [], []]
      },
      {
        src: "def f(a = 1, k: 2) = [a, k]\n",
        expected: [
          "def f(a, k: 2) = [a, k]\n",
          "def f(a = 1, k:) = [a, k]\n"
        ],
        call_args: [[], []]
      },
      {
        src: "def self.f(a = 1, k: 2); [a, k]; end\n",
        expected: [
          "def self.f(a, k: 2); [a, k]; end\n",
          "def self.f(a = 1, k:); [a, k]; end\n"
        ],
        singleton: true,
        call_args: [[], []]
      }
    ]

    cases.each do |entry|
      src = entry.fetch(:src)
      mutations = generator.generate("lib/defaults.rb", src)
      actual = mutations.map { |m| m.apply(src) }
      assert_equal entry.fetch(:expected), actual, "Mismatch for #{src.inspect}"

      orig_mod = Module.new
      orig_mod.module_eval(src)
      orig_target = entry[:singleton] ? orig_mod : Object.new.extend(orig_mod)

      actual.each_with_index do |mutated, idx|
        assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?,
          "Expected valid Prism parse for #{mutated.inspect}"
        assert RubyVM::InstructionSequence.compile(mutated),
          "Expected valid CRuby compilation for #{mutated.inspect}"

        args = entry.fetch(:call_args, [])[idx] || []
        kwargs = entry.fetch(:call_kwargs, [])[idx] || {}
        orig_target.f(*args, **kwargs)

        mut_mod = Module.new
        mut_mod.module_eval(mutated)
        mut_target = entry[:singleton] ? mut_mod : Object.new.extend(mut_mod)
        assert_raises(ArgumentError, "Expected ArgumentError for #{mutated.inspect}") do
          mut_target.f(*args, **kwargs)
        end
      end
    end
  end

  def test_default_argument_handles_multiline_layout_and_comma_shifting
    generator = Rbymtnts::Generator.for_mutators(["default_argument"])

    cases = {
      # Parenthesized multiline keyword keeps line breaks before comma or rparen
      "def f(\n  k: (\n    1 +\n    2\n  ),\n  m: 3\n)\n  [k, m]\nend\n" => [
        "def f(\n  k:\n\n\n,\n  m: 3\n)\n  [k, m]\nend\n",
        "def f(\n  k: (\n    1 +\n    2\n  ),\n  m:\n)\n  [k, m]\nend\n"
      ],
      # Parenthesized multiline keyword with CRLF preserves CRLF line breaks
      "def f(\r\n  k: (\r\n    1 +\r\n    2\r\n  )\r\n)\r\n  k\r\nend\r\n" => [
        "def f(\r\n  k:\r\n\r\n\r\n\r\n)\r\n  k\r\nend\r\n"
      ],
      # Parenthesized multiline positional with trailing comma shifts line breaks after comma
      "def f(\n  a = (\n    1 +\n    2\n  ),\n  b = 3\n)\n  [a, b]\nend\n" => [
        "def f(\n  a,\n\n\n\n  b = 3\n)\n  [a, b]\nend\n",
        "def f(\n  a = (\n    1 +\n    2\n  ),\n  b\n)\n  [a, b]\nend\n"
      ],
      # Spaces, backslash line continuation before comma, and inline comment after comma
      "def f(\n  a = (\n    1 +\n    2\n  ) \\\n  , # comment\n  b = 3\n)\n  [a, b]\nend\n" => [
        "def f(\n  a,\n\n\n\n # comment\n  b = 3\n)\n  [a, b]\nend\n",
        "def f(\n  a = (\n    1 +\n    2\n  ) \\\n  , # comment\n  b\n)\n  [a, b]\nend\n"
      ],
      # Parenthesized multiline positional as last parameter (no following comma) keeps line breaks
      # even when a trailing comment contains a comma
      "def f(\n  a = (\n    1 +\n    2\n  ) # trailing, comment\n)\n  a\nend\n" => [
        "def f(\n  a\n\n\n # trailing, comment\n)\n  a\nend\n"
      ],
      # Parenthesized multiline positional in endless def with following parameter
      "def f(\n  a = (\n    1 +\n    2\n  ), b = 3\n) = [a, b]\n" => [
        "def f(\n  a,\n\n\n b = 3\n) = [a, b]\n",
        "def f(\n  a = (\n    1 +\n    2\n  ), b\n) = [a, b]\n"
      ],
      # Parenless multiline positional and keyword replace default with empty string
      "def f a = {\n  x: 1\n}, k: {\n  y: 2\n}\n  [a, k]\nend\n" => [
        "def f a, k: {\n  y: 2\n}\n  [a, k]\nend\n",
        "def f a = {\n  x: 1\n}, k:\n  [a, k]\nend\n"
      ]
    }

    cases.each do |src, expected|
      mutations = generator.generate("lib/layout.rb", src)
      actual = mutations.map { |m| m.apply(src) }
      assert_equal expected, actual, "Mismatch for #{src.inspect}"
      mutations.each do |m|
        assert_equal Encoding::UTF_8, m.replacement.encoding
      end
      actual.each do |mutated|
        assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?,
          "Expected valid Prism parse for #{mutated.inspect}"
        assert RubyVM::InstructionSequence.compile(mutated),
          "Expected valid CRuby compilation for #{mutated.inspect}"
      end
    end

    # Single-line positional parameter before a comma replaces only the default part without consuming the comma
    single_line = "def f(a = 1, b = 2); [a, b]; end\n"
    single_mutations = generator.generate("lib/single_line.rb", single_line)
    assert_equal [[" = 1", ""], [" = 2", ""]], single_mutations.map { |m| [m.original, m.replacement] }
  end

  def test_default_argument_excludes_blocks_lambdas_invalid_positions_lexical_defs_and_heredocs
    generator = Rbymtnts::Generator.for_mutators(["default_argument"])

    # 1. Blocks and lambdas (top-level and inside defs) are excluded; enclosing def param is still mutated
    blocks_src = <<~RUBY
      items.each { |a = 1, k: 2| [a, k] }
      fn = ->(a = 1, k: 2) { [a, k] }
      def outer(x = ->(y = 1) { y })
        items.map { |z = 2, w: 3| [z, w] }
        x
      end
    RUBY
    block_mutations = generator.generate("lib/blocks.rb", blocks_src)
    assert_equal [replace_once(blocks_src, "def outer(x = ->(y = 1) { y })", "def outer(x)")],
      block_mutations.map { |m| m.apply(blocks_src) }

    # 2. Invalid positional positions (middle optional, non-first with *rest / * / ...) are excluded
    #    directly by the mutator (not merely filtered later by Prism.parse_success?)
    assert_equal [], generator.generate("lib/no_defaults.rb", "def f(a, *r, b, k:, **kw, &blk); end\ndef g; end\n")
    direct_mutator = Rbymtnts::Mutators::DefaultArgument.new
    middle_def = Prism.parse("def f(a = 1, b = 2, c = 3); [a, b, c]; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [" = 1", " = 3"], direct_mutator.mutate(middle_def).map { |loc, _| loc.slice }
    rest_def = Prism.parse("def f(a = 1, b = 2, *rest); [a, b, rest]; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [" = 1"], direct_mutator.mutate(rest_def).map { |loc, _| loc.slice }
    fwd_def = Prism.parse("def f(a = 1, b = 2, ...); [a, b]; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [" = 1"], direct_mutator.mutate(fwd_def).map { |loc, _| loc.slice }

    # 3. LexicalScope: exclude first-time local definition referenced by later param or body/closure;
    #    allow previously defined, self-assigned, reassigned before read, or unread/internal locals
    lexical_excluded = <<~RUBY
      def ref_in_body(a = (x = 1))
        x
      end
      def ref_in_next_param(a = (x = 1), b = x)
        b
      end
      def ref_in_next_kw(k1: (x = 1), k2: x)
        k2
      end
      def ref_in_closure(a = (x = 1))
        tap { x }
      end
    RUBY
    lexical_excluded_mutations = generator.generate("lib/lex_skip.rb", lexical_excluded)
    # Only `b = x` and `k2: x` are mutable (their defaults define no new local)
    assert_equal(
      [
        replace_once(lexical_excluded, "b = x", "b"),
        replace_once(lexical_excluded, "k2: x", "k2:")
      ],
      lexical_excluded_mutations.map { |m| m.apply(lexical_excluded) }
    )
    assert_lexical_invariants(lexical_excluded, lexical_excluded_mutations)

    lexical_allowed = <<~RUBY
      def prior_param(x, a = (x = 1))
        x
      end
      def reassigned(a = (x = 1))
        x = 2
        x
      end
      def unread(a = (x = 1))
        a
      end
      def internal_only(a = (x = 1; x + 1))
        a
      end
    RUBY
    lexical_allowed_mutations = generator.generate("lib/lex_allow.rb", lexical_allowed)
    assert_equal 4, lexical_allowed_mutations.size
    assert_lexical_invariants(lexical_allowed, lexical_allowed_mutations)

    # Prism with version: "3.3" rejects `def self_assign(a = (a = 1))` as a circular argument reference
    if RUBY_VERSION >= "3.4"
      self_assign = <<~RUBY
        def self_assign(a = (a = 1))
          a
        end
      RUBY
      self_assign_mutations = generator.generate("lib/lex_self_assign.rb", self_assign)
      assert_equal 1, self_assign_mutations.size
      assert_lexical_invariants(self_assign, self_assign_mutations)
    end

    # 4. Heredocs: defaults containing heredoc or spanning a same-line preceding heredoc are excluded
    heredoc_skipped = [
      "def f(a = <<~TXT)\n  hi\nTXT\n  a\nend\n",
      "def f(k: <<~TXT.strip)\n  hi\nTXT\n  k\nend\n",
      "def f(a = <<~\"TXT\")\n  hi \#{1}\nTXT\n  a\nend\n",
      "def f(a = <<~`CMD`)\n  echo hi\nCMD\n  a\nend\n",
      "def f(a = <<~`CMD`)\n  echo \#{1}\nCMD\n  a\nend\n",
      "def f(a = <<~TXT, b = (\nhello\nTXT\n  1 +\n  2\n))\n  [a, b]\nend\n",
      "def f(a = <<~TXT, b =\nhello\nTXT\n  1)\n  [a, b]\nend\n",
      "foo(<<~TXT, def f(a =\nhello\nTXT\n  1)\n  a\nend)\n",
      "foo(<<~TXT, def f(a = (\nhello\nTXT\n  1 +\n  2\n))\n  a\nend)\n",
      # Outer heredocs before parenless DefNode with a second matching delimiter
      # (unguarded removal would still parse while swallowing the following call into the heredoc)
      "foo(<<~TXT, def f a =\nhello\nTXT\n  1; a; end)\nbar(<<~TXT)\n  second\nTXT\n",
      "foo(<<~\"TXT\", def f a =\nhello \#{1}\nTXT\n  1; a; end)\nbar(<<~\"TXT\")\n  second\nTXT\n",
      "foo(<<~`CMD`, def f a =\necho hi\nCMD\n  1; a; end)\nbar(<<~`CMD`)\n  echo two\nCMD\n",
      "foo(<<~`CMD`, def f a =\necho \#{1}\nCMD\n  1; a; end)\nbar(<<~`CMD`)\n  echo two\nCMD\n"
    ]
    heredoc_skipped.each do |src|
      assert_equal [], generator.generate("lib/hd_skip.rb", src), "Expected skip for #{src.inspect}"
    end

    # Safe heredoc boundaries: single-line default after same-line heredoc, completed preceding heredoc,
    # non-heredoc multiline string/xstring literals, def inside heredoc interpolation,
    # and multiline default followed by a later parameter's heredoc
    heredoc_safe = {
      "def f(a = <<~TXT, b = 1)\nhello\nTXT\n  [a, b]\nend\n" =>
        "def f(a = <<~TXT, b)\nhello\nTXT\n  [a, b]\nend\n",
      "foo(<<~TXT)\n  earlier\nTXT\ndef f(a = 1)\n  a\nend\n" =>
        "foo(<<~TXT)\n  earlier\nTXT\ndef f(a)\n  a\nend\n",
      "foo(\"line1\\nline2\", def f(a = 1)\n  a\nend)\n" =>
        "foo(\"line1\\nline2\", def f(a)\n  a\nend)\n",
      "def f(a = \"m1\nm2\", b = (\n  1 +\n  2\n))\n  [a, b]\nend\n" => [
        "def f(a,\n b = (\n  1 +\n  2\n))\n  [a, b]\nend\n",
        "def f(a = \"m1\nm2\", b\n\n\n)\n  [a, b]\nend\n"
      ],
      "def f(a = \"m1 \#{1}\nm2\", b = (\n  1 +\n  2\n))\n  [a, b]\nend\n" => [
        "def f(a,\n b = (\n  1 +\n  2\n))\n  [a, b]\nend\n",
        "def f(a = \"m1 \#{1}\nm2\", b\n\n\n)\n  [a, b]\nend\n"
      ],
      "def f(a = `cmd1\ncmd2`, b = (\n  1 +\n  2\n))\n  [a, b]\nend\n" => [
        "def f(a,\n b = (\n  1 +\n  2\n))\n  [a, b]\nend\n",
        "def f(a = `cmd1\ncmd2`, b\n\n\n)\n  [a, b]\nend\n"
      ],
      "def f(a = `cmd1 \#{1}\ncmd2`, b = (\n  1 +\n  2\n))\n  [a, b]\nend\n" => [
        "def f(a,\n b = (\n  1 +\n  2\n))\n  [a, b]\nend\n",
        "def f(a = `cmd1 \#{1}\ncmd2`, b\n\n\n)\n  [a, b]\nend\n"
      ],
      "<<~TXT\n  \#{def f(a = 1); a; end}\nTXT\n" =>
        "<<~TXT\n  \#{def f(a); a; end}\nTXT\n",
      "def f(\n  a = (\n    1 +\n    2\n  ), b = <<~TXT\nhello\nTXT\n)\n  [a, b]\nend\n" =>
        "def f(\n  a,\n\n\n b = <<~TXT\nhello\nTXT\n)\n  [a, b]\nend\n"
    }
    heredoc_safe.each do |src, expected|
      expected_list = Array(expected)
      mutations = generator.generate("lib/hd_safe.rb", src)
      assert_equal expected_list, mutations.map { |m| m.apply(src) }, "Mismatch for #{src.inspect}"
      expected_list.each { |code| assert RubyVM::InstructionSequence.compile(code) }
    end

    # Direct DefNode mutation without ProgramNode and instance reuse across ASTs
    direct_src = "def f(a = <<~TXT, b =\nhello\nTXT\n  1)\n  [a, b]\nend\n"
    def_node = Prism.parse(direct_src, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::DefaultArgument.new.mutate(def_node)

    reused = Rbymtnts::Mutators::DefaultArgument.new
    reused.mutate(Prism.parse("foo(<<~TXT)\n#{"x" * 120}\nTXT\n", version: Rbymtnts::Generator::PRISM_VERSION).value)
    clean_def_src = "def clean(a = 1); a; end\n"
    clean_def = Prism.parse(clean_def_src, version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal 1, reused.mutate(clean_def).size
  end

  def test_method_chain_removal_removes_all_17_whitelisted_methods_for_single_and_safe_navigation_calls
    refute_includes Rbymtnts::Mutators::DEFAULT_NAMES, "method_chain_removal"
    assert_includes Rbymtnts::Mutators::OPTIONAL_NAMES, "method_chain_removal"
    assert_equal ["method_chain_removal"], Rbymtnts::Mutators.build(["method_chain_removal"]).map(&:name)

    direct = Rbymtnts::Mutators::MethodChainRemoval.new
    assert_equal "method_chain_removal", direct.name
    assert_equal [], direct.mutate(Prism.parse("42\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first)
    non_target = Prism.parse("x.to_s\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [], direct.mutate(non_target)
    standalone_call = Prism.parse("x.strip\n", version: Rbymtnts::Generator::PRISM_VERSION).value.statements.body.first
    assert_equal [[".strip", ""]], direct.mutate(standalone_call).map { |loc, rep| [loc.slice, rep] }
    prog = Prism.parse("x.downcase\n", version: Rbymtnts::Generator::PRISM_VERSION).value
    assert_equal [], direct.mutate(prog)
    assert_equal [[".downcase", ""]], direct.mutate(prog.statements.body.first).map { |loc, rep| [loc.slice, rep] }
    assert_equal [[".strip", ""]], direct.mutate(standalone_call).map { |loc, rep| [loc.slice, rep] }

    methods = %w[
      compact uniq flatten reverse sort
      strip lstrip rstrip chomp chop downcase upcase capitalize swapcase
      compact_blank squish presence
    ]
    assert_equal 17, methods.size

    source_lines = ["class Normalizer", "  def self.apply(x)", "    ["]
    methods.each { |m| source_lines << "      x.#{m}," }
    methods.each { |m| source_lines << "      x&.#{m}," }
    source_lines << "      x.strip(),"
    source_lines << "      x&.presence()"
    source_lines << "    ]"
    source_lines << "  end"
    source_lines << "end"
    source = "#{source_lines.join("\n")}\n"

    generator = Rbymtnts::Generator.for_mutators(["method_chain_removal"])
    mutations = generator.generate("lib/normalizer.rb", source)
    expected = methods.each_with_index.map { |m, idx| [idx + 4, "Normalizer.apply", ".#{m}", ""] } +
      methods.each_with_index.map { |m, idx| [idx + 4 + methods.size, "Normalizer.apply", "&.#{m}", ""] } +
      [
        [4 + methods.size * 2, "Normalizer.apply", ".strip()", ""],
        [5 + methods.size * 2, "Normalizer.apply", "&.presence()", ""]
      ]

    assert_equal expected, mutations.map { |m| [m.start_line, m.method_scope, m.original, m.replacement] }
    mutations.each do |mutation|
      assert_equal "method_chain_removal", mutation.mutator
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?, mutation.inspect
      assert RubyVM::InstructionSequence.compile(mutated)
    end

    eval_source = <<~RUBY
      class SampleValue
        def initialize(val) = @val = val
        def compact_blank = @val.reject { |v| v.nil? || v == "" }
        def squish = @val.strip.gsub(/\\s+/, " ")
        def presence = (@val.nil? || @val == "") ? nil : @val
      end

      module SampleChain
        def self.run(arr, str, blank_arr, messy_str, empty_str)
          [
            arr.compact,
            arr.uniq,
            arr.flatten,
            arr.reverse,
            [3, 1, 2].sort,
            str.strip,
            str.lstrip,
            str.rstrip,
            "hi\\n".chomp,
            "hi!".chop,
            "Ab".downcase,
            "Ab".upcase,
            "ab".capitalize,
            "Ab".swapcase,
            SampleValue.new(blank_arr).compact_blank,
            SampleValue.new(messy_str).squish,
            SampleValue.new(empty_str).presence
          ]
        end
      end
    RUBY

    eval_muts = generator.generate("lib/sample_chain.rb", eval_source)
    assert_equal 18, eval_muts.size # 17 in SampleChain.run + 1 .strip in SampleValue#squish
    run_muts = eval_muts.select { |m| m.method_scope == "SampleChain.run" }
    assert_equal 17, run_muts.size

    inputs = [[1, nil, [2], 1], "  hi  ", [nil, "", "ok"], "  a   b  ", ""]
    mod_orig = Module.new
    mod_orig.module_eval(eval_source, __FILE__, __LINE__) # standard:disable Security/Eval
    orig_result = mod_orig::SampleChain.run(*inputs)

    run_muts.each do |mutation|
      mod_mut = Module.new
      mod_mut.module_eval(mutation.apply(eval_source), __FILE__, __LINE__) # standard:disable Security/Eval
      mut_result = mod_mut::SampleChain.run(*inputs)
      refute_equal orig_result, mut_result, "Expected behavioral change for #{mutation.original.inspect}"
    end
  end

  def test_method_chain_removal_preserves_syntax_across_multiline_chains_comments_tokens_and_encodings
    source = <<~RUBY
      class ChainLayouts
        def leading_dot(items, cond, other)
          a = items
            .compact # keep comment
            # keep standalone comment
            .uniq
            .sort
            .reverse
          b = items
            .compact
            .uniq if cond
          c = items
            .compact # dropped when joining modifier
            .uniq()if cond
          d = wrap(
            items
              .compact
              .uniq,
            other: other
          )
          e = [
            items
              .compact,
            other
          ]
          [a, b, c, d, e]
        end

        def trailing_dot(items)
          x = items.
            compact.
            uniq.
            sort
          y = items.
            compact
            .uniq
          z = items&.
            compact.
            uniq
          [x, y, z]
        end

        def non_heredoc_squish_and_heredoc_non_squish(sql)
          a = "  a   b  ".squish
          b = sql.squish
          c = <<~SQL.strip.squish
            SELECT 1
          SQL
          d = (<<~SQL).chomp
            SELECT 2
          SQL
          e = ().squish
          f = (sql; <<~SQL).squish
            SELECT 3
          SQL
          g = (<<~SQL; sql).squish
            SELECT 4
          SQL
          [a, b, c, d, e, f, g]
        end

        def token_boundaries(text, other, cond)
          x = text.strip()if cond
          y = text!.strip== other
          z = begin; text.strip()end
          [x, y, z]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["method_chain_removal"])
    mutations = generator.generate("lib/chain_layouts.rb", source)
    assert_equal 29, mutations.size

    mutations.each do |mutation|
      assert_equal "method_chain_removal", mutation.mutator
      refute_includes ["\n".b, "\r".b], source.b.byteslice(mutation.start_offset, 1),
        "start_offset must not point at newline byte: #{mutation.inspect}"
      mutated = mutation.apply(source)
      assert Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION).success?,
        "Syntax error in Prism for #{mutation.inspect}:\n#{mutated}"
      prev_verbose = $VERBOSE
      begin
        $VERBOSE = nil
        assert RubyVM::InstructionSequence.compile(mutated)
      ensure
        $VERBOSE = prev_verbose
      end
    end

    compact_comment = mutations.find { |m| m.start_line == 4 && m.end_line == 4 }
    assert_equal [".compact", ""], [compact_comment.original, compact_comment.replacement]
    assert_includes compact_comment.apply(source), "    a = items\n       # keep comment\n      # keep standalone comment\n      .uniq"

    uniq_mid = mutations.find { |m| m.start_line == 6 && m.end_line == 6 }
    assert_equal [".uniq", "#"], [uniq_mid.original, uniq_mid.replacement]
    assert_includes uniq_mid.apply(source), "# keep standalone comment\n      #\n      .sort"

    reverse_end = mutations.find { |m| m.start_line == 8 && m.end_line == 8 }
    assert_equal [".reverse", ""], [reverse_end.original, reverse_end.replacement]

    join_space = mutations.find { |m| m.start_line == 13 && m.end_line == 14 }
    assert_equal ["t # dropped when joining modifier\n      .uniq()", "t "], [join_space.original, join_space.replacement]

    trailing_muts = mutations.select { |m| m.method_scope == "ChainLayouts#trailing_dot" }
    assert_equal(
      [
        [32, 33, ".\n      sort", ""],
        [32, 32, "uniq.", ""],
        [31, 31, "compact.", ""],
        [36, 36, ".uniq", ""],
        [34, 35, ".\n      compact", ""],
        [38, 39, ".\n      uniq", ""],
        [37, 38, "&.\n      compact", ""]
      ],
      trailing_muts.map { |m| [m.start_line, m.end_line, m.original, m.replacement] }
    )

    squish_muts = mutations.select { |m| m.method_scope == "ChainLayouts#non_heredoc_squish_and_heredoc_non_squish" }
    assert_equal(
      [
        [44, ".squish", ""],
        [45, ".squish", ""],
        [46, ".squish", ""],
        [46, ".strip", ""],
        [49, ".chomp", ""],
        [52, ".squish", ""],
        [53, ".squish", ""],
        [56, ".squish", ""]
      ],
      squish_muts.map { |m| [m.start_line, m.original, m.replacement] }
    )

    boundary_muts = mutations.select { |m| m.method_scope == "ChainLayouts#token_boundaries" }
    assert_equal [[".strip()", " "], [".strip", " "], [".strip()", " "]],
      boundary_muts.map { |m| [m.original, m.replacement] }
    assert_includes boundary_muts.fetch(0).apply(source), "x = text if cond"
    assert_includes boundary_muts.fetch(1).apply(source), "y = text! == other"
    assert_includes boundary_muts.fetch(2).apply(source), "z = begin; text end"

    directive_source = <<~RUBY
      def clean(text)
        text
          .strip # rbymtnts:disable method_chain_removal -- keep strip
          # rbymtnts:disable-next-line method_chain_removal
          .downcase
          .presence
      end
    RUBY
    directives = Rbymtnts::CommentDirectives.parse(directive_source, file_path: "lib/clean.rb")
    active, ignored = generator.generate_with_ignored("lib/clean.rb", directive_source) { |m| directives.ignore_match(m) }
    assert_equal [[6, ".presence", ""]], active.map { |m| [m.start_line, m.original, m.replacement] }
    assert_equal [[5, 4, ".downcase"], [3, 3, ".strip"]],
      ignored.map { |ig| [ig.mutation.start_line, ig.directive_line, ig.mutation.original] }

    crlf_source = "\xEF\xBB\xBFtext\r\n  .strip\r\n  .downcase\r\n".b
    crlf_mutations = generator.generate("lib/crlf_chain.rb", crlf_source)
    assert_equal(
      [
        "#{+"\xEF\xBB\xBF".b}text\r\n  .strip\r\n  \r\n".b,
        "#{+"\xEF\xBB\xBF".b}text\r\n  #\r\n  .downcase\r\n".b
      ],
      crlf_mutations.map { |m| m.apply(crlf_source) }
    )

    euc_source = <<~RUBY.encode("EUC-JP")
      # encoding: euc-jp
      文字列.strip.downcase
    RUBY
    euc_mutations = []
    assert_silent { euc_mutations = generator.generate("lib/euc_chain.rb", euc_source) }
    assert_equal(
      [
        replace_once(euc_source.b, ".downcase".encode("EUC-JP").b, "".b),
        replace_once(euc_source.b, ".strip".encode("EUC-JP").b, "".b)
      ],
      euc_mutations.map { |m| m.apply(euc_source.b) }
    )
  end

  def test_method_chain_removal_excludes_non_whitelisted_calls_heredoc_squish_heredoc_spans_and_precedence_changes
    source = <<~RUBY
      class ExcludedChains
        def non_whitelisted_and_arity(x, args, blk, cmp)
          [
            x.freeze,
            x.dup,
            x.clone,
            x.deep_dup,
            x.to_s,
            x.to_i,
            x.to_sym,
            x.to_a,
            x.to_h,
            x.html_safe,
            x.symbolize_keys,
            x.stringify_keys,
            x.camelize,
            x.underscore,
            x.pluralize,
            x.singularize,
            x.unscoped,
            x.distinct,
            x.limit(10),
            x.offset(5),
            x.where.not(a: 1),
            strip,
            compact,
            presence,
            squish,
            strip(),
            Foo::strip,
            x.flatten(1),
            x.chomp("\\n"),
            x.strip("a"),
            x.compact(*args),
            x.presence(1),
            x.uniq { |v| v },
            x.sort { |a, b| a <=> b },
            x.uniq(&:id),
            x.sort(&cmp),
            x.strip(&blk)
          ]
        end

        def heredoc_direct_squish(col)
          [
            <<~SQL.squish,
              SELECT 1
            SQL
            <<-SQL.squish,
              SELECT 2
            SQL
            <<SQL.squish,
              SELECT 3
      SQL
            <<~'SQL'.squish,
              SELECT 4
            SQL
            <<~"SQL".squish,
              SELECT \#{col}
            SQL
            <<~`CMD`.squish,
              echo hi
            CMD
            <<~`CMD`.squish,
              echo \#{col}
            CMD
            (<<~SQL).squish,
              SELECT 5
            SQL
            (<<-SQL).squish,
              SELECT 6
            SQL
            ((<<~SQL)).squish,
              SELECT 7
            SQL
            <<~SQL&.squish,
              SELECT 8
            SQL
            (<<~SQL)&.squish
              SELECT 9
            SQL
          ]
        end

        def heredoc_spans_and_precedence(x)
          crossed = [<<~TXT, x.
            body
          TXT
            strip]
          crossed_empty = [<<"", x.
          keep

            strip]
          crossed_self = <<~TXT.
            body
          TXT
            strip
          bare_sub = rel_method.strip -1
          chained_sub = obj.bar.strip -1
          [crossed, crossed_empty, crossed_self, bare_sub, chained_sub]
        end
      end
    RUBY

    generator = Rbymtnts::Generator.for_mutators(["method_chain_removal"])
    assert_equal [], generator.generate("lib/excluded_chains.rb", source)

    standalone_crossed = Prism.parse("[<<~TXT, x.\n  body\nTXT\n  strip]\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first.elements.last
    assert_equal [], Rbymtnts::Mutators::MethodChainRemoval.new.mutate(standalone_crossed)
  end

  def test_rescue_exception_removal_is_default_and_removes_each_exception_including_splat_and_then
    assert_includes Rbymtnts::Mutators::DEFAULT_NAMES, "rescue_exception_removal"
    refute_includes Rbymtnts::Mutators::OPTIONAL_NAMES, "rescue_exception_removal"
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "rescue_exception_removal"
    assert_equal "rescue_exception_removal", Rbymtnts::Mutators::RescueExceptionRemoval.new.name

    source = <<~RUBY
      module Loader
        class Runner
          def run(input)
            case input
            when :key then raise KeyError
            when :idx then raise IndexError
            when :arg then raise ArgumentError
            when :io then raise IOError
            when :type then raise TypeError
            end
          rescue KeyError, IndexError, ArgumentError => e
            [:first, e.class]
          rescue *EXTRA_ERRORS, TypeError then :second
          end

          boot
        rescue LoadError, NameError
          :boot_failed
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/loader.rb", source)
    assert_equal(
      [
        ["Loader::Runner#run", "KeyError, ", ""],
        ["Loader::Runner#run", "IndexError, ", ""],
        ["Loader::Runner#run", ", ArgumentError", ""],
        ["Loader::Runner#run", "*EXTRA_ERRORS, ", ""],
        ["Loader::Runner#run", ", TypeError", ""],
        [nil, "LoadError, ", ""],
        [nil, ", NameError", ""]
      ],
      mutations.map { |m| [m.method_scope, m.original, m.replacement] }
    )

    # Verify runtime behavior: removing an exception lets only that exception escape
    eval_source = <<~RUBY
      extra = [IOError]
      ->(kind) {
        begin
          case kind
          when :key then raise KeyError
          when :zero then raise ZeroDivisionError
          when :arg then raise ArgumentError
          when :io then raise IOError
          when :type then raise TypeError
          end
        rescue KeyError, ZeroDivisionError, ArgumentError => e
          [:first, e.class]
        rescue *extra, TypeError then :second
        end
      }
    RUBY
    eval_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/eval.rb", eval_source)
    assert_equal 5, eval_muts.size

    run_all = lambda do |code|
      fn = eval(code, binding, __FILE__, __LINE__) # standard:disable Security/Eval
      %i[key zero arg io type].map do |k|
        fn.call(k)
      rescue => e
        [:escaped, e.class]
      end
    end

    baseline = [[:first, KeyError], [:first, ZeroDivisionError], [:first, ArgumentError], :second, :second]
    assert_equal baseline, run_all.call(eval_source)
    expected_escaped = [KeyError, ZeroDivisionError, ArgumentError, IOError, TypeError]
    eval_muts.zip(expected_escaped).each_with_index do |(mutation, escaped_klass), idx|
      expected = baseline.dup
      expected[idx] = [:escaped, escaped_klass]
      assert_equal expected, run_all.call(mutation.apply(eval_source)), mutation.original
    end
  end

  def test_rescue_exception_removal_preserves_ast_across_multiline_parens_and_comments
    multiline_head = <<~RUBY
      def f
        work
      rescue KeyError,
        IndexError => e
        handle(e)
      end
    RUBY
    muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/m1.rb", multiline_head)
    assert_equal(
      [
        replace_once(multiline_head, "rescue KeyError,", "rescue \\"),
        replace_once(multiline_head, "rescue KeyError,\n  IndexError => e", "rescue KeyError => e")
      ],
      muts.map { |m| m.apply(multiline_head) }
    )
    muts.each do |mutation|
      mutated = mutation.apply(multiline_head)
      parsed = Prism.parse(mutated, version: Rbymtnts::Generator::PRISM_VERSION)
      assert_predicate parsed, :success?, mutated
      clause = parsed.value.statements.body.first.body.rescue_clause
      assert_equal 1, clause.exceptions.size, mutated
      assert_instance_of Prism::LocalVariableTargetNode, clause.reference, mutated
      assert_equal :e, clause.reference.name
      assert_equal 1, clause.statements.body.size, mutated
      refute_instance_of Prism::MatchRequiredNode, clause.statements.body.first
    end

    # Comments, blank lines, multiline first expression, and already-continued rescue fall back to single-line join
    fallback_cases = [
      [
        "begin\n  work\nrescue KeyError, # c1\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue IndexError => e\n  handle(e)\nend\n"
      ],
      [
        "begin\n  work\nrescue KeyError,\n  # c2\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue IndexError => e\n  handle(e)\nend\n"
      ],
      [
        "begin\n  work\nrescue KeyError,\n  # c2\n  IndexError\n  handle\nend\n",
        "begin\n  work\nrescue IndexError\n  handle\nend\n"
      ],
      [
        "begin\n  work\nrescue KeyError,\n\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue IndexError => e\n  handle(e)\nend\n"
      ],
      [
        "begin\n  work\nrescue (\n  KeyError\n),\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue IndexError => e\n  handle(e)\nend\n"
      ],
      [
        "begin\n  work\nrescue \\\n  KeyError,\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue \\\n  IndexError => e\n  handle(e)\nend\n"
      ],
      [
        "begin\n  work\nrescue KeyError, \\\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue IndexError => e\n  handle(e)\nend\n"
      ],
      [
        "begin\n  work\nrescue KeyError,\\\n  IndexError => e\n  handle(e)\nend\n",
        "begin\n  work\nrescue IndexError => e\n  handle(e)\nend\n"
      ]
    ]
    fallback_cases.each do |src, expected_first|
      res = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/fb.rb", src)
      assert_equal 2, res.size, src
      assert_equal expected_first, res.first.apply(src), src
      parsed = Prism.parse(expected_first, version: Rbymtnts::Generator::PRISM_VERSION)
      clause = parsed.value.statements.body.first.rescue_clause
      assert_equal ["IndexError"], clause.exceptions.map(&:slice)
      if src.include?("=> e")
        assert_equal "e", clause.reference&.slice
      else
        assert_nil clause.reference
      end
    end

    # Empty rescue body works without error when comparing nil statements
    empty_body_src = "begin; work; rescue KeyError, IndexError; end\n"
    assert_equal(
      ["begin; work; rescue IndexError; end\n", "begin; work; rescue KeyError; end\n"],
      Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/empty.rb", empty_body_src).map { |m| m.apply(empty_body_src) }
    )

    # Parenthesized adjacent exceptions and word-adjacent `then` do not fuse tokens
    paren_cases = [
      [
        "begin; work; rescue(KeyError), IndexError; handle; end\n",
        [
          "begin; work; rescue IndexError; handle; end\n",
          "begin; work; rescue(KeyError); handle; end\n"
        ]
      ],
      [
        "begin; work; rescue(KeyError),(IndexError); handle; end\n",
        [
          "begin; work; rescue (IndexError); handle; end\n",
          "begin; work; rescue(KeyError); handle; end\n"
        ]
      ],
      [
        "begin; work; rescue(KeyError),\n  IndexError => e\n  handle(e)\nend\n",
        [
          "begin; work; rescue \\\n  IndexError => e\n  handle(e)\nend\n",
          "begin; work; rescue(KeyError) => e\n  handle(e)\nend\n"
        ]
      ],
      [
        "begin; work; rescue(KeyError), # c\n  IndexError => e\n  handle(e)\nend\n",
        [
          "begin; work; rescue IndexError => e\n  handle(e)\nend\n",
          "begin; work; rescue(KeyError) => e\n  handle(e)\nend\n"
        ]
      ],
      [
        "begin; work; rescue KeyError, (IndexError)then handle; end\n",
        [
          "begin; work; rescue (IndexError)then handle; end\n",
          "begin; work; rescue KeyError then handle; end\n"
        ]
      ],
      [
        "begin\n  work\nrescue KeyError, (IndexError)then\n  handle\nend\n",
        [
          "begin\n  work\nrescue (IndexError)then\n  handle\nend\n",
          "begin\n  work\nrescue KeyError then\n  handle\nend\n"
        ]
      ],
      [
        "begin; work; rescue error_class!, IndexError=>e; handle(e); end\n",
        [
          "begin; work; rescue IndexError=>e; handle(e); end\n",
          "begin; work; rescue error_class! =>e; handle(e); end\n"
        ]
      ],
      [
        "begin; work; rescue error_class?, IndexError=>e; handle(e); end\n",
        [
          "begin; work; rescue IndexError=>e; handle(e); end\n",
          "begin; work; rescue error_class? =>e; handle(e); end\n"
        ]
      ]
    ]
    paren_cases.each do |src, expected|
      res = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/paren.rb", src)
      assert_equal expected, res.map { |m| m.apply(src) }, src
    end

    # Multiline 3-element middle removal and trailing removal without same-line trailing code keep lines and comments
    multiline_three = <<~RUBY
      begin
        work
      rescue KeyError, # c1
        IndexError, # c2
        ArgumentError # c3
        handle
      end
    RUBY
    three_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/m3.rb", multiline_three)
    assert_equal(
      [
        "begin\n  work\nrescue IndexError, # c2\n  ArgumentError # c3\n  handle\nend\n",
        "begin\n  work\nrescue KeyError, # c1\n  # c2\n  ArgumentError # c3\n  handle\nend\n",
        "begin\n  work\nrescue KeyError, # c1\n  IndexError # c2\n   # c3\n  handle\nend\n"
      ],
      three_muts.map { |m| m.apply(multiline_three) }
    )
    assert_equal multiline_three.count("\n"), three_muts[1].apply(multiline_three).count("\n")
    assert_equal multiline_three.count("\n"), three_muts[2].apply(multiline_three).count("\n")

    # Multiline last element preserves internal line breaks when keeping layout
    multiline_last_expr = <<~RUBY
      begin
        work
      rescue KeyError, (
          IndexError
        )
        handle
      end
    RUBY
    last_expr_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/ml.rb", multiline_last_expr)
    assert_equal 2, last_expr_muts.size
    assert_equal multiline_last_expr.count("\n"), last_expr_muts.last.apply(multiline_last_expr).count("\n")
  end

  def test_rescue_exception_removal_exclusions_lexical_implicit_heredoc_and_standalone
    excluded_only = [
      "begin; work; rescue; handle; end\n",
      "begin; work; rescue => e; handle(e); end\n",
      "begin; work; rescue KeyError; handle; end\n",
      "begin; work; rescue *ERRORS; handle; end\n",
      "work rescue fallback\n",
      "begin\n  work\nrescue KeyError,\n=begin\ndoc\n=end\n  IndexError\n  handle\nend\n",
      "begin\n  work\nrescue KeyError,\n=begin\ndoc\n=end\n  IndexError => e\n  handle(e)\nend\n",
      "begin\n  x = <<\"\"; rescue KeyError \\\n\n, IndexError\n  handle(x)\nend\n"
    ]
    excluded_only.each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/ex.rb", code), code
    end

    # Heredoc crossed before comma in middle element excludes middle and trailing removals
    hd_mid = "begin\n  x = <<\"\"; rescue KeyError, IndexError \\\n\n, ArgumentError\n  handle(x)\nend\n"
    assert_equal ["KeyError, "], Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/em.rb", hd_mid).map(&:original)

    # Lexical scope: first-time local definition referenced later is excluded; pre-defined or unused is allowed
    lexical_source = <<~RUBY
      def check(flag)
        begin
          work
        rescue (err = KeyError), IndexError
          use(err)
        end

        begin
          work
        rescue (unused = KeyError), IndexError
          ok
        end

        pre = nil
        begin
          work
        rescue (pre = KeyError), IndexError
          use(pre)
        end

        begin
          work
        rescue (redef = KeyError), IndexError
          redef = 1
          use(redef)
        end
      end
    RUBY
    lex_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/lex.rb", lexical_source)
    assert_lexical_invariants(lexical_source, lex_muts)
    assert_equal(
      [
        [4, ", IndexError"],
        [10, "(unused = KeyError), "],
        [10, ", IndexError"],
        [17, "(pre = KeyError), "],
        [17, ", IndexError"],
        [23, "(redef = KeyError), "],
        [23, ", IndexError"]
      ],
      lex_muts.map { |m| [m.start_line, m.original] }
    )

    # Implicit block parameters (_1, it): sole read excluded, shared read allowed
    implicit_source = <<~RUBY
      def blocks(items)
        items.each do
          work
        rescue _1, IndexError
          handle
        end
        items.each do
          use(_1)
          work
        rescue _1, IndexError
          handle
        end
        items.each do
          work
        rescue it, IndexError
          handle
        end
        items.each do
          use(it)
          work
        rescue it, IndexError
          handle
        end
      end
    RUBY
    imp_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/imp.rb", implicit_source)
    before_it_param = RUBY_VERSION < "3.4"
    assert_equal(
      [
        [4, ", IndexError"],
        [10, "_1, "],
        [10, ", IndexError"],
        *([[15, "it, "]] if before_it_param),
        [15, ", IndexError"],
        [21, "it, "],
        [21, ", IndexError"]
      ],
      imp_muts.map { |m| [m.start_line, m.original] }
    )

    # Heredoc inside removed element (including empty heredoc) or crossed by deletion span (all 4 heredoc node types) is excluded;
    # prior closed heredoc or non-heredoc string literal containing `<<` is allowed
    heredoc_source = <<~RUBY
      def hd(x)
        begin
          work
        rescue lookup(<<~""), IndexError

          handle
        end

        begin
          msg = <<''; rescue KeyError, # c
      # plain

            IndexError => e

          handle(msg, e)
        end

        begin
          msg = <<""; rescue KeyError, # c
      \#{x}

            IndexError => e

          handle(msg, e)
        end

        begin
          msg = <<``; rescue KeyError, # c
      # cmd

            IndexError => e

          handle(msg, e)
        end

        begin
          msg = <<``; rescue KeyError, # c
      \#{x}

            IndexError => e

          handle(msg, e)
        end

        begin
          msg = <<~TXT
            body
          TXT
        rescue KeyError, IndexError
          handle(msg)
        end

        begin
          s = "<<FAKE"; rescue KeyError,
            IndexError => e
          handle(s, e)
        end

        begin
          work
        rescue lookup("a"), IndexError
          handle
        end
      end
    RUBY
    hd_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/hd.rb", heredoc_source)
    assert_equal(
      [
        [4, ", IndexError"],
        [49, "KeyError, "],
        [49, ", IndexError"],
        [54, "KeyError,"],
        [54, ",\n      IndexError"],
        [61, "lookup(\"a\"), "],
        [61, ", IndexError"]
      ],
      hd_muts.map { |m| [m.start_line, m.original] }
    )

    # BOM + CRLF and EUC-JP encoding preservation
    crlf = "\xEF\xBB\xBFbegin\r\n  work\r\nrescue KeyError,\r\n  IndexError\r\n  handle\r\nend\r\n".b
    crlf_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/crlf.rb", crlf)
    assert_equal 2, crlf_muts.size
    assert crlf_muts.first.apply(crlf).start_with?("\xEF\xBB\xBFbegin\r\n".b)
    assert_includes crlf_muts.last.apply(crlf), "rescue KeyError\r\n".b

    euc = "# encoding: euc-jp\nbegin\n  work\nrescue KeyError, # 少\n  IndexError # 多\n  handle\nend\n".encode(Encoding::EUC_JP)
    euc_muts = nil
    assert_silent { euc_muts = Rbymtnts::Generator.for_mutators(["rescue_exception_removal"]).generate("lib/euc.rb", euc) }
    assert_equal 2, euc_muts.size
    assert_equal " # 少\n  ", euc_muts.last.replacement
    assert_equal replace_once(euc.b, "rescue KeyError, # 少\n  IndexError".encode(Encoding::EUC_JP).b, "rescue KeyError # 少\n  ".encode(Encoding::EUC_JP).b), euc_muts.last.apply(euc.b)

    # Standalone mutate(rescue_node) without visiting ProgramNode works on non-first/multiline rescues and guards outer heredoc
    standalone_second = Prism.parse("begin; work; rescue StandardError; a; rescue KeyError,\n  IndexError; b; end\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first.rescue_clause.subsequent
    assert_equal(
      [["KeyError,", "\\"], [",\n  IndexError", ""]],
      Rbymtnts::Mutators::RescueExceptionRemoval.new.mutate(standalone_second).map { |loc, rep| [loc.slice, rep] }
    )
    standalone_same_line_hd = Prism.parse("begin; x = <<~T; rescue KeyError, IndexError; handle(x); end\nbody\nT\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first.rescue_clause
    assert_equal(
      [["KeyError, ", ""], [", IndexError", ""]],
      Rbymtnts::Mutators::RescueExceptionRemoval.new.mutate(standalone_same_line_hd).map { |loc, rep| [loc.slice, rep] }
    )
    standalone_crossed = Prism.parse("begin; x = <<''; rescue KeyError, # c\n# body\n\n  IndexError => e\n\n  handle\nend\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first.rescue_clause
    # Reusing a mutator that previously visited another ProgramNode still falls back to standalone heredoc guard
    reused_exc_mutator = Rbymtnts::Mutators::RescueExceptionRemoval.new
    reused_exc_mutator.mutate(Prism.parse("begin; work; rescue KeyError, IndexError; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value)
    assert_equal [], reused_exc_mutator.mutate(standalone_crossed)
  end

  def test_rescue_clause_removal_is_default_and_complements_rescue_body_non_target_clauses
    assert_includes Rbymtnts::Mutators::DEFAULT_NAMES, "rescue_clause_removal"
    refute_includes Rbymtnts::Mutators::OPTIONAL_NAMES, "rescue_clause_removal"
    assert_includes Rbymtnts::Generator.default_mutators.map(&:name), "rescue_clause_removal"
    assert_equal "rescue_clause_removal", Rbymtnts::Mutators::RescueClauseRemoval.new.name

    source = <<~RUBY
      module Feed
        class << self
          setup
        rescue NameError
          nil
        end

        class Reader
          def fetch(key)
            begin
              @data.fetch(key)
            rescue KeyError => e
              nil
            rescue IndexError then ()
            rescue ArgumentError
              log(key)
              :substantive
            else
              :ok
            ensure
              cleanup
            end
          rescue StandardError
          end

          def each(items)
            items.each do |item|
              parse(item)
            rescue ParseError
              next nil
            rescue ArgumentError
              return nil
            end
            handler = -> do
              run
            rescue RuntimeError
              return nil
            rescue KeyError
              next ()
            end
            handler.call
          end

          def parenthesized_return
            (begin
              work
            rescue IOError
              nil
              return ()
            end)
          end

          def non_return_exit
            begin
              work
            rescue IOError
              return nil
            end
            :after
          end

          def nested_sclass(obj)
            class << obj
              init
            rescue LoadError
              (nil; ())
            end
          end

          read_config
        rescue Errno::ENOENT => e
        end

        load_plugins
      rescue LoadError => @last_error
        nil
      end
    RUBY

    clause_mutations = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/feed.rb", source)
    body_mutations = Rbymtnts::Generator.for_mutators(["rescue_body"]).generate("lib/feed.rb", source)

    # Zero overlap: no rescue_body mutation lies inside any rescue_clause_removal span
    clause_mutations.each do |cm|
      overlapping = body_mutations.select { |bm| bm.start_offset >= cm.start_offset && bm.end_offset <= cm.end_offset }
      assert_empty overlapping, "Unexpected overlap with rescue_body at line #{cm.start_line}"
    end

    assert_equal(
      [
        [75, nil],
        [4, nil],
        [71, nil],
        [23, "Feed::Reader#fetch"],
        [12, "Feed::Reader#fetch"],
        [14, "Feed::Reader#fetch"],
        [29, "Feed::Reader#each"],
        [36, "Feed::Reader#each"],
        [38, "Feed::Reader#each"],
        [47, "Feed::Reader#parenthesized_return"],
        [65, "Feed::Reader#nested_sclass"]
      ],
      clause_mutations.map { |m| [m.start_line, m.method_scope] }
    )
    # Substantive clauses (15, 31 [return in block], 56 [non-return return nil]) are handled by rescue_body instead
    assert_equal [16, 32, 57], body_mutations.map(&:start_line)

    clause_mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert Prism.parse_success?(mutated, version: Rbymtnts::Generator::PRISM_VERSION), mutated
      assert_equal source.count("\n"), mutated.count("\n"), "Line count changed at line #{mutation.start_line}"
    end

    # Removing first of three rescue clauses preserves subsequent rescue, else, and ensure
    first_inner = clause_mutations.find { |m| m.start_line == 12 }
    assert_includes first_inner.apply(source), "        @data.fetch(key)\n      \n        \n      rescue IndexError then ()\n"

    # Removing an empty rescue clause is included
    empty_clause = clause_mutations.find { |m| m.start_line == 23 }
    assert_equal "rescue StandardError", empty_clause.original
    assert_equal "", empty_clause.replacement
  end

  def test_rescue_clause_removal_runtime_behavior_and_substantive_clause_exclusion
    source = <<~RUBY
      ->(kind) {
        begin
          case kind
          when :sub then raise KeyError
          when :sup then raise IndexError
          end
          :ok
        rescue KeyError
          nil
        rescue IndexError
          return nil
        end
      }
    RUBY
    muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/swallow.rb", source)
    assert_equal [8, 10], muts.map(&:start_line)

    run_fn = lambda do |code|
      fn = eval(code, binding, __FILE__, __LINE__) # standard:disable Security/Eval
      %i[none sub sup].map do |k|
        fn.call(k)
      rescue => e
        [:raised, e.class]
      end
    end

    assert_equal [:ok, nil, nil], run_fn.call(source)
    # Removing `rescue KeyError; nil` lets KeyError fall through to `rescue IndexError; return nil`, still nil;
    # removing `rescue IndexError; return nil` lets IndexError escape while KeyError stays nil
    assert_equal [:ok, nil, nil], run_fn.call(muts[0].apply(source))
    assert_equal [:ok, nil, [:raised, IndexError]], run_fn.call(muts[1].apply(source))

    # Removing a single empty/nil rescue clause causes the rescued exception to escape
    single_source = "->(fail_now) { raise KeyError if fail_now; :ok rescue nil }\n"
    assert_equal [], Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/mod.rb", single_source)

    single_clause = "->(fail_now) { begin; raise KeyError if fail_now; :ok; rescue KeyError; nil; end }\n"
    single_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/single.rb", single_clause)
    assert_equal 1, single_muts.size
    fn_orig = eval(single_clause, binding, __FILE__, __LINE__) # standard:disable Security/Eval
    fn_mut = eval(single_muts.first.apply(single_clause), binding, __FILE__, __LINE__) # standard:disable Security/Eval
    assert_nil fn_orig.call(true)
    assert_raises(KeyError) { fn_mut.call(true) }

    # Substantive bodies (including bare raise/fail, return with value, return nil in non-return or block or top-level) are excluded
    substantive_cases = [
      "begin\n  work\nrescue KeyError\n  fallback\nend\n",
      "begin\n  work\nrescue KeyError\n  raise\nrescue IndexError\n  :fallback\nend\n",
      "begin\n  work\nrescue KeyError\n  fail\nend\n",
      "def f\n  work\nrescue KeyError\n  return :val\nend\n",
      "def f\n  work\nrescue KeyError\n  return nil, nil\nend\n",
      "def f\n  work\nrescue KeyError\n  log\n  return nil\nend\n",
      "def f(xs)\n  xs.each do\n    work\n  rescue KeyError\n    return nil\n  end\nend\n",
      "def f\n  begin\n    work\n  rescue KeyError\n    return nil\n  end\n  :after\nend\n",
      "begin\n  work\nrescue KeyError\n  return nil\nend\n"
    ]
    substantive_cases.each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/sub.rb", code), code
    end
  end

  def test_rescue_clause_removal_excludes_all_exclusion_rules
    # Rule 1 (RescueModifierNode), Rule 2 (empty begin body, single rescue + else), Rule 3 (substantive body)
    excluded_cases = [
      "work rescue fallback\n",
      "work rescue nil\n",
      "def f = work rescue nil\n",
      "begin\nrescue KeyError\n  nil\nend\n",
      "begin; ; rescue KeyError; end\n",
      "def f\nrescue KeyError\nend\n",
      "begin\n  work\nrescue KeyError\n  nil\nelse\n  :ok\nend\n",
      "begin\n  work\nrescue KeyError\nelse\n  :ok\nensure\n  cleanup\nend\n",
      "begin\n  work\nrescue KeyError\n  raise\nend\n",
      "begin\n  work\nrescue KeyError => e\n  fail\nend\n"
    ]
    excluded_cases.each do |code|
      assert_equal [], Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/ex.rb", code), code
    end

    # Direct mutator checks ensure single-rescue+else and rescue-less begin are excluded without relying on Generator syntax filtering
    single_rescue_else = Prism.parse("begin; work; rescue KeyError; nil; else; :ok; end\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::RescueClauseRemoval.new.mutate(single_rescue_else)
    ensure_only_begin = Prism.parse("begin; work; ensure; cleanup; end\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::RescueClauseRemoval.new.mutate(ensure_only_begin)

    # Multiple clauses with else: non-target clause is removable while substantive clause is skipped
    multi_with_else = <<~RUBY
      begin
        work
      rescue KeyError
        nil
      rescue IndexError
        :a
      else
        :ok
      end
    RUBY
    assert_equal [3], Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/tr.rb", multi_with_else).map(&:start_line)

    # Rule 4: LexicalScope half-open interval for subsequent rescue, else, ensure, following statements, and implicit params
    lexical_source = <<~RUBY
      def scopes
        begin
          work
        rescue KeyError => e1
          nil
        ensure
          report(e1)
        end

        begin
          work
        rescue (exc = KeyError)
          nil
        rescue IndexError
          use(exc)
        end

        begin
          work
        rescue KeyError => x
        rescue IndexError
          nil
        else
          use(x)
        end

        begin
          work
        rescue KeyError => e2
          nil
        end
        report(e2)

        pre = nil
        begin
          work
        rescue KeyError => pre
          nil
        ensure
          report(pre)
        end

        begin
          work
        rescue KeyError => e3
          nil
        rescue IndexError => e3
          nil
        end
      end
    RUBY
    lex_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/lex.rb", lexical_source)
    assert_lexical_invariants(lexical_source, lex_muts)
    assert_equal [21, 37, 45, 47], lex_muts.map(&:start_line)

    implicit_source = <<~RUBY
      def implicit_blocks(items)
        items.each do
          work
        rescue lookup(_1)
          nil
        end
        items.each do
          work(_1)
        rescue lookup(_1)
          nil
        end
        items.each do
          work
        rescue lookup(it)
          nil
        end
        items.each do
          work(it)
        rescue lookup(it)
          nil
        end
        items.each do
          work
        rescue lookup(_1)
          nil
        rescue lookup(_1)
          nil
        end
        items.each do
          work
        rescue (other { _1 }; KeyError)
          nil
        end
      end
    RUBY
    imp_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/imp.rb", implicit_source)
    before_it_param = RUBY_VERSION < "3.4"
    assert_equal [9, *([14] if before_it_param), 19, 24, 26, 31], imp_muts.map(&:start_line)

    # Rule 5: Heredoc contained in clause (exceptions/reference), outer heredoc crossed by clause (all 4 heredoc node types),
    # and =begin..=end in clause gap; non-heredoc `<<` strings and already-closed heredocs are allowed
    heredoc_and_embdoc = <<~RUBY
      def special(x)
        begin
          work
        rescue KeyError
          nil
        rescue lookup(<<~TXT)
          key
        TXT
          nil
        end

        begin
          work
        rescue KeyError => h[<<~TXT]
          key
        TXT
        end

        begin
          msg = <<''; rescue KeyError
      # plain

            nil
        end

        begin
          msg = <<""; rescue KeyError
      \#{x}

            nil
        end

        begin
          msg = <<``; rescue KeyError
      # cmd

            nil
        end

        begin
          msg = <<``; rescue KeyError
      \#{x}

            nil
        end

        begin
          msg = <<~TXT
            body
          TXT
        rescue KeyError
          nil
        end

        begin
          s = "<<FAKE"; rescue KeyError
          nil
        end

        <<~OUTER
          \#{begin; work; rescue KeyError; nil; end}
        OUTER

        begin
          work
        rescue KeyError
      =begin
      embedded doc
      =end
          nil
        rescue IndexError
          nil
        end
      end
    RUBY
    spec_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/spec.rb", heredoc_and_embdoc)
    assert_equal [4, 51, 56, 61, 71], spec_muts.map(&:start_line)

    # Zero-indent rescue starting at the exact byte offset where the prior heredoc closing_loc ends
    adjacent_heredoc = "begin\n  msg = <<~TXT\n    body\n  TXT\nrescue KeyError\n  nil\nend\n"
    assert_equal [5], Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/adj.rb", adjacent_heredoc).map(&:start_line)

    # Comments and non-UTF8 / BOM + CRLF preservation + standalone BeginNode call
    commented = <<~RUBY
      begin
        work
      rescue KeyError # keep c1
        # keep c2
        nil # keep c3
      rescue IndexError
        other
      end
    RUBY
    c_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/c.rb", commented)
    assert_equal(
      "begin\n  work\n # keep c1\n  # keep c2\n   # keep c3\nrescue IndexError\n  other\nend\n",
      c_muts.first.apply(commented)
    )

    crlf = "\xEF\xBB\xBFbegin\r\n  work\r\nrescue KeyError\r\n  nil\r\nend\r\n"
    crlf_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/crlf.rb", crlf)
    assert_equal 1, crlf_muts.size
    assert_equal "\xEF\xBB\xBFbegin\r\n  work\r\n\r\n  \r\nend\r\n".b, crlf_muts.first.apply(crlf)

    euc = "# encoding: euc-jp\nbegin\n  work\nrescue KeyError # 少\n  nil\nend\n".encode(Encoding::EUC_JP)
    euc_muts = nil
    assert_silent { euc_muts = Rbymtnts::Generator.for_mutators(["rescue_clause_removal"]).generate("lib/euc.rb", euc) }
    assert_equal 1, euc_muts.size
    assert_equal " # 少\n  ", euc_muts.first.replacement
    assert_equal replace_once(euc.b, "rescue KeyError # 少\n  nil".encode(Encoding::EUC_JP).b, " # 少\n  ".encode(Encoding::EUC_JP).b), euc_muts.first.apply(euc.b)

    standalone_begin = Prism.parse("begin\n  work\nrescue KeyError\n  nil\nend\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first
    assert_equal(
      [["rescue KeyError\n  nil", "\n  "]],
      Rbymtnts::Mutators::RescueClauseRemoval.new.mutate(standalone_begin).map { |loc, rep| [loc.slice, rep] }
    )
    standalone_same_line_hd = Prism.parse("begin; x = <<~T; rescue KeyError; nil; end\nbody\nT\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first
    assert_equal(
      [["rescue KeyError; nil", ""]],
      Rbymtnts::Mutators::RescueClauseRemoval.new.mutate(standalone_same_line_hd).map { |loc, rep| [loc.slice, rep] }
    )
    standalone_crossed = Prism.parse("begin; x = <<''; rescue KeyError\n# body\n\n  nil\nend\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first
    reused_clause_mutator = Rbymtnts::Mutators::RescueClauseRemoval.new
    reused_clause_mutator.mutate(Prism.parse("begin; work; rescue KeyError; nil; end\n", version: Rbymtnts::Generator::PRISM_VERSION).value)
    assert_equal [], reused_clause_mutator.mutate(standalone_crossed)

    standalone_exc_heredoc = Prism.parse("begin; work; rescue lookup(<<~T); end\nkey\nT\n", version: Rbymtnts::Generator::PRISM_VERSION)
      .value.statements.body.first
    assert_equal [], Rbymtnts::Mutators::RescueClauseRemoval.new.mutate(standalone_exc_heredoc)
  end

  private

  def assert_lexical_invariants(source, mutations)
    orig_bare = bare_call_names(source)
    orig_locals = local_read_names(source)
    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert Prism.parse_success?(mutated, version: Rbymtnts::Generator::PRISM_VERSION), "Invalid Ruby from #{mutation.inspect}"
      mut_bare = bare_call_names(mutated)
      mut_locals = local_read_names(mutated)
      new_bare = mut_bare - orig_bare
      assert_empty(new_bare, "Local read turned into bare call #{new_bare.to_a.inspect} by #{mutation.inspect}")
      new_locals = mut_locals - orig_locals
      assert_empty(new_locals, "Bare call hijacked into local read #{new_locals.to_a.inspect} by #{mutation.inspect}")
    end
  end

  def bare_call_names(code)
    names = Set.new
    stack = [Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).value]
    while (node = stack.pop)
      if node.is_a?(Prism::CallNode) && node.receiver.nil? && node.opening_loc.nil? && node.arguments.nil? && node.block.nil?
        names << node.name
      end
      stack.concat(node.compact_child_nodes)
    end
    names
  end

  def local_read_names(code)
    names = Set.new
    stack = [Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION).value]
    while (node = stack.pop)
      names << node.name if node.is_a?(Prism::LocalVariableReadNode)
      stack.concat(node.compact_child_nodes)
    end
    names
  end

  def regexp_results(code)
    source = "x = #{code}\n"
    mutations = []
    assert_silent { mutations = Rbymtnts::Generator.for_mutators(["regexp"]).generate("lib/x.rb", source) }
    warning_pattern = Rbymtnts::Mutators::RegexpLiteral::WARNING_MESSAGE
    original_warnings = begin
      ruby_compile_warnings(source).scan(warning_pattern).flatten
    rescue SyntaxError
      nil
    end
    mutations.map do |m|
      mutated = m.apply(source).force_encoding(Encoding::UTF_8)
      assert_empty ruby_compile_warnings(mutated).scan(warning_pattern).flatten - original_warnings, mutated if original_warnings
      mutated.delete_prefix("x = ").chomp
    end
  end

  def regexp_literal_in(source, line)
    nodes = [Prism.parse(source).value]
    while (node = nodes.shift)
      return node.slice if node.is_a?(Prism::RegularExpressionNode) && node.location.start_line == line
      nodes.concat(node.compact_child_nodes)
    end
  end

  def compiled_regexp(code)
    node = Prism.parse(code).value.statements.body.first
    Regexp.new(node.unescaped, node.options)
  end

  def ruby_compile_warnings(source)
    verbose = $VERBOSE
    $VERBOSE = true
    _out, err = capture_io { RubyVM::InstructionSequence.compile(source) }
    err
  ensure
    $VERBOSE = verbose
  end

  # The only call whose arguments the mutation changed, before and after; nothing else about it changes.
  def changed_argument_call(original_calls, mutation, source)
    changed = original_calls.zip(argument_calls(mutation.apply(source))).reject { |before, after| before == after }
    assert_equal 1, changed.size, "Expected one changed call for #{mutation.original.inspect} on line #{mutation.start_line}"
    before, after = changed.first
    assert_equal before.except(:arguments), after.except(:arguments)
    [before, after]
  end

  # Kind, receiver, name, arguments (keyword arguments one by one, then a block argument) and literal
  # block of every call, `super` and `yield`, in source order.
  def argument_calls(code)
    parsed = Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION)
    assert_predicate parsed, :success?, "Expected valid Ruby:\n#{code}"
    calls = []
    visit = lambda do |node|
      case node
      when Prism::CallNode, Prism::SuperNode, Prism::ForwardingSuperNode, Prism::YieldNode
        block = node.block if node.respond_to?(:block)
        arguments = (node.respond_to?(:arguments) && node.arguments&.arguments) || []
        arguments = arguments.flat_map { |argument| argument.is_a?(Prism::KeywordHashNode) ? argument.elements : [argument] }
        arguments += [block] if block.is_a?(Prism::BlockArgumentNode)
        calls << {
          kind: node.class.name, receiver: (node.receiver&.slice if node.respond_to?(:receiver)),
          name: (node.name if node.respond_to?(:name)), arguments: arguments.map(&:slice),
          block: (block.slice if block.is_a?(Prism::BlockNode))
        }
      end
      node.compact_child_nodes.each(&visit)
    end
    visit.call(parsed.value)
    calls
  end

  # Receiver, call operator, name, arguments and block of every call whose name is a persistence name, in source order.
  def persistence_calls(code)
    names = Rbymtnts::Mutators::RailsPersistence::REPLACEMENTS.flat_map { |bang, plain| [bang, plain.to_sym] }
    parsed = Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION)
    assert_predicate parsed, :success?, "Expected valid Ruby:\n#{code}"
    calls = []
    visit = lambda do |node|
      if node.is_a?(Prism::CallNode) && names.include?(node.name)
        calls << {
          receiver: node.receiver&.slice, operator: node.call_operator_loc&.slice, name: node.name,
          arguments: node.arguments&.slice, opening: node.opening_loc&.slice, block: node.block&.slice
        }
      end
      node.compact_child_nodes.each(&visit)
    end
    visit.call(parsed.value)
    calls
  end

  # Class and name of every node in the program, in pre-order.
  def node_shape(code)
    parsed = Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION)
    assert_predicate parsed, :success?, "Expected valid Ruby:\n#{code}"
    names = []
    visit = lambda do |node|
      names << [node.class.name, (node.name if node.respond_to?(:name))].join(":")
      node.compact_child_nodes.each(&visit)
    end
    visit.call(parsed.value)
    names
  end

  # The tree of the program as nested arrays, with every number, parenthesized or not, reduced to :number.
  def shape_ignoring_numbers(code)
    parsed = Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION)
    assert_predicate parsed, :success?, "Expected valid Ruby:\n#{code}"
    visit = lambda do |node|
      node = unwrap_parens(node)
      next :number if node.is_a?(Prism::IntegerNode) || node.is_a?(Prism::FloatNode)

      call = [node.name, node.call_operator] if node.is_a?(Prism::CallNode)
      [node.class, call, node.compact_child_nodes.map(&visit)]
    end
    visit.call(parsed.value)
  end

  # The value of every symbol in the program, in pre-order.
  def symbol_values(root)
    values = []
    visit = lambda do |node|
      values << node.unescaped if node.is_a?(Prism::SymbolNode)
      node.compact_child_nodes.each(&visit)
    end
    visit.call(root)
    values
  end

  def argument_swaps(source)
    Rbymtnts::Generator.for_mutators(["argument_swap"]).generate("lib/a.rb", source).map { |m| m.apply(source) }
  end

  def replace_once(source, from, to)
    assert_equal 1, source.scan(from).size, "Expected exactly one #{from.inspect} in source"
    source.sub(from) { to }
  end

  def each_namespace_node(node, &block)
    yield node if node.is_a?(Prism::ClassNode) || node.is_a?(Prism::ModuleNode) || node.is_a?(Prism::SingletonClassNode)
    node.compact_child_nodes.each { |child| each_namespace_node(child, &block) }
  end

  def assert_conditional_ast(code, expected_bool_class)
    parsed = Prism.parse(code, version: Rbymtnts::Generator::PRISM_VERSION)
    assert_predicate parsed, :success?, "Expected valid Ruby:\n#{code}"
    node = yield(parsed.value.statements.body)
    predicate = unwrap_parens(node.predicate)
    assert_instance_of expected_bool_class, predicate, "Expected #{expected_bool_class} predicate in:\n#{code}"
    node
  end

  def unwrap_parens(node)
    while node.is_a?(Prism::ParenthesesNode)
      assert_instance_of Prism::StatementsNode, node.body
      assert_equal 1, node.body.body.size
      node = node.body.body.first
    end
    node
  end
end
