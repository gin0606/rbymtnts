# frozen_string_literal: true

require "test_helper"
require "erb"

class TestErbSource < Minitest::Test
  RESCUES = %w[rescue_body rescue_clause_removal].freeze

  def test_mutates_the_ruby_in_each_kind_of_tag
    assert_mutations "<% foo %>\n<p>a</p>\n", [["statement_removal", "<%  %>\n<p>a</p>\n"]]
    assert_mutations "<p><%= foo %></p>", [["statement_removal", "<p><%=  %></p>"]]
    assert_mutations "<p><%== foo %></p>", [["statement_removal", "<p><%==  %></p>"]], standard_erb: false
    assert_mutations "<%- foo -%>\nx", [["statement_removal", "<%-  -%>\nx"]]
    assert_mutations "<%= yield 1 %>", [
      ["numeric_boundary", "<%= yield 2 %>"],
      ["numeric_literal", "<%= yield 0 %>"]
    ]
  end

  def test_makes_no_mutations_outside_the_ruby
    ["", "<p>1 && true</p>\n", "<%% foo(1) %>", "<%# foo(1) %>", "<%= yield %>"].each do |template|
      assert_mutations template, []
    end
    # The tag after them is still read.
    assert_mutations "<%% 1 %><%# 2 %><%= x + y %>", [
      ["arithmetic", "<%% 1 %><%# 2 %><%= x - y %>"],
      ["statement_removal", "<%% 1 %><%# 2 %><%=  %>"]
    ]
    assert_mutations "<%=%><%= foo %>", [["statement_removal", "<%=%><%=  %>"]]
  end

  def test_keeps_positions_in_multiline_multibyte_and_crlf_templates
    assert_mutations "<p>日本</p>\n<%\n  x = 1\n  bar(x)\n%>é\n", [
      ["numeric_boundary", "<p>日本</p>\n<%\n  x = 2\n  bar(x)\n%>é\n"],
      ["numeric_literal", "<p>日本</p>\n<%\n  x = 0\n  bar(x)\n%>é\n"],
      ["statement_removal", "<p>日本</p>\n<%\n  x = 1\n  \n%>é\n"]
    ]
    assert_mutations "<p>é\r\n<% if a %>\r\n<b></b>\r\n<% end %>\r\n", [
      ["conditional", "<p>é\r\n<% if false %>\r\n<b></b>\r\n<% end %>\r\n"],
      ["conditional", "<p>é\r\n<% if true %>\r\n<b></b>\r\n<% end %>\r\n"]
    ]
    assert_mutations "\u{FEFF}<%= '日本' %>", [["string_literal", "\u{FEFF}<%= \"\" %>"]]

    mutation = generate("<ul>\n<% items.each do |item| %>\n  <li>\n<% end %>\n").fetch(0)
    assert_equal [2, 4], [mutation.start_line, mutation.end_line]
    assert_equal "items.each do |item| %>\n  <li>\n<% end", mutation.original
    assert_equal ["<% items.each do |item| %>", "  <li>", "<% end %>"], mutation.before_lines
    assert_equal ["<%  %>"], mutation.after_lines
  end

  def test_separates_the_statements_of_tags
    assert_mutations "<% foo %><% bar # 1 %>\n", [
      ["statement_removal", "<%  %><% bar # 1 %>\n"],
      ["statement_removal", "<% foo %><%  # 1 %>\n"]
    ]
  end

  def test_mutates_a_tag_that_ends_with_a_comment
    assert_mutations "<% foo # 1 %>\n<% bar %>\n", [
      ["statement_removal", "<%  # 1 %>\n<% bar %>\n"],
      ["statement_removal", "<% foo # 1 %>\n<%  %>\n"]
    ]
    assert_mutations "<% foo # 1 %>", [["statement_removal", "<%  # 1 %>"]]
  end

  def test_mutates_case_when_over_tags
    template = "<% case a %>\n<% when 1 %>\nA\n<% when b %>\nB\n<% end %>\n"
    # Standard ERB outputs the line break between `case` and `when`, which is not valid Ruby.
    refute standard_erb_syntax?(template)
    assert_mutations template, [
      ["numeric_boundary", template.sub("1", "2")],
      ["numeric_literal", template.sub("1", "0")]
    ], standard_erb: false
    trimmed = template.gsub(" %>", " -%>")
    assert_mutations trimmed, [
      ["numeric_boundary", trimmed.sub("1", "2")],
      ["numeric_literal", trimmed.sub("1", "0")]
    ]
  end

  def test_removes_when_conditions_even_if_the_clause_has_only_html
    # A last clause with literal conditions and no body would be skipped.
    template = "<% case a -%>\n<% when c, d -%>\nC\n<% when :a, :b -%>\nA\n<% end %>\n"
    assert_mutations template, [
      ["case_branch", template.sub(":a, :b", ":a")],
      ["case_branch", template.sub(":a, :b", ":b")],
      ["case_branch", template.sub("c, d", "c")],
      ["case_branch", template.sub("c, d", "d")]
    ]

    # An ERB comment is not HTML.
    template = "<% case a -%>\n<% when b -%>\nB<% when :a, :b -%><%#%> <%# c %>\n<% end %>\n"
    assert_mutations template, []
    template = template.sub("<%#%> ", "<%#%>A")
    assert_mutations template, [
      ["case_branch", template.sub(":a, :b", ":a")],
      ["case_branch", template.sub(":a, :b", ":b")]
    ]
  end

  def test_mutates_branches_with_only_html
    template = "<% if a %>A<% elsif b %>B<% else %>C<% end %>"
    assert_mutations template, [
      ["conditional", template.sub("if a", "if false")],
      ["conditional", template.sub("if a", "if true")],
      ["conditional", template.sub("elsif b", "elsif false")],
      ["conditional", template.sub("elsif b", "elsif true")]
    ]
  end

  def test_removes_calls_with_a_block_over_tags
    assert_mutations "<% xs.each do |x| %><b>a</b><% end -%>\n", [["statement_removal", "<%  -%>\n"]]
    # Standard ERB does not take a block in `<%= %>`.
    output = "<%= tag do |x| %><b>a</b><% end %>c"
    refute standard_erb_syntax?(output)
    assert_mutations output, [["statement_removal", "<%=  %>c"]], standard_erb: false
  end

  def test_keeps_calls_whose_last_tag_ends_with_a_comment
    # `<%=  # b %>` is not valid in Rails.
    ["<%= foo do %>a<% end # b %>\n", "<% foo do %>a<% end # b\n # c -%>\n", "<% a && foo do %>a<% end # b %>\n"].each do |template|
      assert_equal [], generate(template, "statement_removal", "logical_side_removal").map { |mutation| mutation.apply(template) }
    end
    assert_mutations "<% foo do # a\n %>a<% end # b\n %>\n", [["statement_removal", "<%  # b\n %>\n"]]
    assert_mutations "<% foo do %>a<% end %>\n<% # b %>\n", [["statement_removal", "<%  %>\n<% # b %>\n"]]
  end

  def test_mutates_heredocs
    assert_mutations "<%= foo(<<~T)\n  a \#{b}\nT\n%>x", [
      ["heredoc", "<%= foo(<<~T)\nT\n%>x"],
      ["string_interpolation", "<%= foo(<<~T)\n  a \#{}\nT\n%>x"]
    ]
  end

  def test_mutates_methods_defined_in_a_template
    template = "<% def row(x)\n  x + y\nend %>\n"
    assert_mutations template, [
      ["arithmetic", template.sub("+", "-")],
      ["method_body", template.sub("x + y", "nil")]
    ]
    assert_equal [[2, 1]], generate(template, "method_body").map { |m| [m.start_line, m.def_line] }

    assert_mutations "<% def row(x) %><b><%= x + y %></b><% end %>", [
      ["arithmetic", "<% def row(x) %><b><%= x - y %></b><% end %>"],
      ["statement_removal", "<% def row(x) %><b><%=  %></b><% end %>"]
    ]
  end

  def test_skips_replacements_that_would_lose_html
    # Keeping only the right side would rewrite the block without its HTML.
    assert_mutations "<% a && foo do %>x<% end %>", [
      ["logical", "<% a || foo do %>x<% end %>"],
      ["logical_side_removal", "<% a %>"]
    ]
  end

  def test_skips_mutations_that_change_the_tag
    # `<%%` would be a literal and `<%-` another kind of tag.
    assert_mutations "<%foo%>", []
    assert_mutations "<%foo%>\n<%bar%>\n", []
    assert_mutations "<%0%>", [["numeric_boundary", "<%1%>"]]
    # `-%>` would trim, and the `-` would no longer be in the code.
    assert_mutations "<%= :- || x%>", [["logical", "<%= :- && x%>"], ["logical_side_removal", "<%= x%>"]]
    # `%>` would end the tag early.
    assert_mutations "<%= /a%?>/ %>", [["regexp", "<%= /a%?>/i %>"]]
    # The start of a tag is not written into another one either.
    assert_mutations "<%= '<%' || x %>", [
      ["logical", "<%= '<%' && x %>"],
      ["logical_side_removal", "<%= x %>"],
      ["string_literal", "<%= \"\" || x %>"]
    ]
  end

  def test_skips_mutations_with_invalid_syntax_or_no_change
    template = "<p>a</p><%= true %>"
    mutator = fake_mutator("fake") { |node| node.is_a?(Prism::TrueNode) ? ["(1", "true", "(1)"].map { |text| [node.location, text] } : [] }

    assert_equal ["<p>a</p><%= (1) %>"], generate_with(mutator, template)
  end

  def test_skips_mutations_that_do_not_start_and_end_in_a_tag
    template = "<p>a</p><%= foo %><p>b</p><%= bar %>"
    spans = ->(start_offset, end_offset) do
      # The name is one that may remove code over tags.
      fake_mutator("statement_removal") do |node|
        node.is_a?(Prism::ProgramNode) ? [[node.location.copy(start_offset: start_offset, length: end_offset - start_offset), ""]] : []
      end
    end
    offset = Rbymtnts::ErbSource::HEAD.bytesize
    foo = offset + template.index("foo")
    after_bar = offset + template.index("bar") + 3

    assert_equal ["<p>a</p><%=  %>"], generate_with(spans.call(foo, after_bar), template)
    [
      [0, after_bar], [offset, after_bar], [foo - 2, after_bar],
      [foo, after_bar + 2], [foo, foo + 9], [foo, offset + template.bytesize + 2]
    ].each { |span| assert_equal [], generate_with(spans.call(*span), template), span.inspect }
  end

  def test_does_not_mutate_the_method_it_wraps_the_ruby_in
    template = "<% x = 1 %>\n<%= x %>\n"
    assert_mutations template, [["numeric_boundary", template.sub("1", "2")], ["numeric_literal", template.sub("1", "0")]]
  end

  def test_skips_most_mutations_of_code_over_tags
    # Not conditional, which would replace the condition with its HTML.
    assert_mutations "<% if xs.all? do |x| %>a<% end %>b<% end %>", [["method_call", "<% if xs.any? do |x| %>a<% end %>b<% end %>"]]
    # A tag that starts with a comment can go on with the code before it.
    ["<%-#", "<% #"].each do |opening|
      template = "<% x = [a, -%>\n#{opening} note\nb] %>\n"
      assert_mutations template, [
        ["array_element_removal", template.sub("a, ", "")],
        ["array_element_removal", template.sub("\nb]", "\n]")]
      ]
    end
  end

  def test_replaces_only_block_bodies_in_one_tag
    assert_mutations "<%= xs.map { |x| x + y } %>", [
      ["arithmetic", "<%= xs.map { |x| x - y } %>"],
      ["block_body", "<%= xs.map { |x| nil } %>"],
      ["method_call", "<%= xs.each { |x| x + y } %>"],
      ["statement_removal", "<%=  %>"]
    ]
    # The bodies are each in one tag, but the blocks are not.
    [
      "<% xs.each do |x| %> <%= x %> <% end %>",
      "<% f = ->(x) { %> <%= x %> <% } %>",
      "<% foo do %> <% bar\nrescue\nbaz\nend %>",
      "<% foo do %>\n<% rescue\nbaz\nend %>",
      "<% foo do %>\n<% end %>"
    ].each { |template| assert_equal [], generate(template, "block_body"), template }
    assert_mutations "<% foo do\nbar\nrescue\nbaz\nend %>", [["block_body", "<% foo do\nnil\nend %>"]], mutators: ["block_body"]
  end

  def test_replaces_only_case_clauses_in_one_tag
    inner = "<% case b when 3 then x when c then y end %>"
    split = "<% case a -%>\n<% when 1 -%>\n#{inner}\n<% when 2 -%>\nB<% end %>"
    assert_mutations split, [
      ["case_branch", split.sub("when 3 then x", "")],
      ["case_branch", split.sub("when c then y", "")]
    ], mutators: ["case_branch"]
    assert_mutations "<% case a -%>\n<% when 1 -%>\n<% foo %>\n<% end %>", [], mutators: ["case_branch"]
    # Up to the next clause, `else` or `end`.
    assert_mutations "<% case a when 1 then x; when 2 %>B<% else %>C<% end %>",
      [["case_branch", "<% case a ; when 2 %>B<% else %>C<% end %>"]], mutators: ["case_branch"]
    assert_mutations "<% case a when 1 then foo %><% else %>C<% end %>", [], mutators: ["case_branch"]
    assert_mutations "<% case a when 1 then foo else %>C<% end %>",
      [["case_branch", "<% case a when 1 then nil else %>C<% end %>"]], mutators: ["case_branch"]
  end

  def test_replaces_only_rescue_clauses_in_one_tag
    assert_mutations "<% begin; foo; rescue A; end %>x", [["rescue_clause_removal", "<% begin; foo; ; end %>x"]], mutators: RESCUES
    assert_mutations "<% begin; foo; rescue; bar; end %>x", [["rescue_body", "<% begin; foo; rescue; nil; end %>x"]], mutators: RESCUES
    [
      "<% begin; foo; rescue A %><% end %>x",
      "<% begin; foo; rescue A %>a<% end %>x",
      "<% begin %><% foo %><% rescue %><% bar %><% end %>x",
      # What follows the clause is in the method around the template.
      "<% foo; rescue; bar %>"
    ].each { |template| assert_equal [], generate(template, *RESCUES), template }

    template = "<% begin; foo; rescue A; bar; rescue B; baz %><% else %><% end %>"
    assert_mutations template, [["rescue_body", template.sub("bar", "nil")]], mutators: RESCUES
    template = "<% begin; foo; rescue A; bar; else %><% end %>"
    assert_mutations template, [["rescue_body", template.sub("bar", "nil")]], mutators: RESCUES
    template = "<% begin; foo; rescue A; bar; ensure %><% end %>"
    assert_mutations template, [["rescue_body", template.sub("bar", "nil")]], mutators: RESCUES
    # The fallback of a modifier is not a clause.
    template = "<% begin %><% rescue A %><%= foo rescue bar %><% end %>"
    assert_mutations template, [["rescue_body", template.sub("rescue bar", "rescue nil")]], mutators: RESCUES
  end

  def test_reports_syntax_errors_with_the_lines_of_the_template
    {
      "<p>\n<% end %>\n</p>\n" => 2,
      "<p>\n<%= yield %>\n<%= foo( %>\n</p>\n" => 3,
      # Closes the method around the template and leaves valid Ruby.
      "<p>\n<% end %>\n<% if a %>\n" => 2,
      # Invalid only inside a method.
      "<p>\n<% class A; end %>\n</p>\n" => 2
    }.each do |template, line|
      error = assert_raises(Rbymtnts::ExecutionError, template) { generate(template) }
      assert_match(/\AFailed to parse app\/a\.html\.erb: line #{line}: /, error.message)
    end

    unclosed = assert_raises(Rbymtnts::ExecutionError) { generate("<p>\n<%= yield %>\n<% if a %>\n</p>\n") }
    assert_includes unclosed.message, "expected an `end` to close the conditional clause"
    refute_match(/yield|`def`/, unclosed.message)
  end

  def test_comment_directives_accept_a_template
    template = "<%# rbymtnts:disable unknown %>\n<% foo(<<~T) # rbymtnts:enable\n  a\nT\n%>\n\n"
    directives = Rbymtnts::CommentDirectives.parse(template, file_path: "app/a.html.erb")

    refute_empty generate(template)
    generate(template).each { |mutation| refute directives.ignored?(mutation) }
    source = Rbymtnts::SourceFile.parse(template, file_path: "app/a.html.erb")
    assert_equal [[], [], Set.new], [source.comments, source.heredocs, source.non_code_lines]
  end

  private

  def fake_mutator(name, &mutate)
    mutator = Object.new
    mutator.define_singleton_method(:name) { name }
    mutator.define_singleton_method(:mutate, &mutate)
    mutator
  end

  def generate_with(mutator, template)
    Rbymtnts::Generator.new(mutators: [mutator]).generate("app/a.html.erb", template).map { |mutation| mutation.apply(template) }
  end

  def generate(template, *mutators)
    generator = mutators.empty? ? Rbymtnts::Generator.new : Rbymtnts::Generator.for_mutators(mutators)
    generator.generate("app/a.html.erb", template)
  end

  # Takes pairs of a mutator and the template after its mutation.
  def assert_mutations(template, expected, mutators: [], standard_erb: true)
    mutations = generate(template, *mutators)
    mutated = mutations.map { |mutation| [mutation.mutator, mutation.apply(template).force_encoding(Encoding::UTF_8)] }
    assert_equal expected.sort, mutated.sort

    [template, *mutated.map(&:last)].each { |erb| assert standard_erb_syntax?(erb), erb } if standard_erb
    lines = template.split("\n").map { |line| line.chomp("\r") }
    mutations.each do |mutation|
      assert_nil mutation.method_scope
      assert_equal lines[(mutation.start_line - 1)..(mutation.end_line - 1)], mutation.before_lines
    end
  end

  def standard_erb_syntax?(template)
    ruby = ERB.new(template, trim_mode: "-").src
    Prism.parse_success?("def render\n#{ruby}\nend\n", version: Rbymtnts::Generator::PRISM_VERSION)
  end
end
