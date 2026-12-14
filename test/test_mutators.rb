# frozen_string_literal: true

require "test_helper"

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

    # Multi-statement and empty parens are not treated as boolean literals
    multi_parens = Prism.parse("if (a; b); 1; end").value.statements.body.first
    assert_equal ["true", "false"], Rbymtnts::Mutators::Conditional.new.mutate(multi_parens).map(&:last)
    empty_parens = Prism.parse("if (); 1; end").value.statements.body.first
    assert_equal ["true", "false"], Rbymtnts::Mutators::Conditional.new.mutate(empty_parens).map(&:last)
  end

  def test_conditional_mutator_handles_spaceless_ternary_and_skips_heredoc_predicates
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Conditional.new])

    ternary_src = "def m(x, a, b) = x==1?a:b\n"
    ternary_mutations = generator.generate("lib/ternary.rb", ternary_src)
    assert_equal ["(true)", "(false)"], ternary_mutations.map(&:replacement)
    ternary_mutations.each do |m|
      parsed = Prism.parse(m.apply(ternary_src), version: "current")
      assert_predicate parsed, :success?
      body_node = parsed.value.statements.body.first.body.body.first
      assert_instance_of Prism::IfNode, body_node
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

    applied.each do |code|
      assert Prism.parse(code).success?, "Expected valid Ruby:\n#{code}"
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

    assert_equal 4, mutations.size
    mutations.each do |mutation|
      mutated = mutation.apply(source)
      assert Prism.parse(mutated).success?, "Expected valid Ruby:\n#{mutated.force_encoding("UTF-8")}"
    end

    cond_true = mutations.find { |m| m.mutator == "conditional" && m.replacement == "true" }
    refute_nil cond_true
    assert_equal ['  if 名前 == "太郎" # 判定'], cond_true.before_lines
    assert_equal ["  if true # 判定"], cond_true.after_lines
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
    assert_equal 1, mutations.size
    assert_equal "false", mutations.first.replacement

    paren_mutations = generator.generate("lib/dup_paren.rb", "if(true)\n  1\nend\n")
    assert_equal 1, paren_mutations.size
    assert_equal "if(false)\n  1\nend\n", paren_mutations.first.apply("if(true)\n  1\nend\n")
  end

  def test_handles_deeply_nested_expressions_without_stack_overflow
    source = "x = #{(["1"] * 6000).join(" + ")}\nflag = true\n"
    mutations = Rbymtnts::Generator.new.generate("lib/deep.rb", source)

    assert_equal 1, mutations.size
    assert_equal "false", mutations.first.replacement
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
  end
end
