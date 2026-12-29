# frozen_string_literal: true

require "test_helper"
require "erb"

class TestErbSource < Minitest::Test
  ERB_MUTATORS = %w[erb_output_removal erb_block_body].freeze
  RESCUES = %w[rescue_body rescue_clause_removal].freeze

  def test_mutates_the_ruby_in_each_kind_of_tag
    assert_mutations "<% foo %>\n<p>a</p>\n", [["statement_removal", "<%  %>\n<p>a</p>\n"]]
    assert_mutations "<p><%= foo %></p>", [["erb_output_removal", "<p><%=  %></p>"]]
    assert_mutations "<p><%== foo %></p>", [["erb_output_removal", "<p><%==  %></p>"]], standard_erb: false
    assert_mutations "<%- foo -%>\nx", [["statement_removal", "<%-  -%>\nx"]]
    assert_mutations "<%= yield 1 %>", [
      ["erb_output_removal", "<%=  %>"],
      ["numeric_boundary", "<%= yield 2 %>"],
      ["numeric_literal", "<%= yield 0 %>"]
    ]
  end

  def test_makes_no_mutations_outside_the_ruby
    ["", "<p>1 && true</p>\n", "<%% foo(1) %>", "<%# foo(1) %>", "<% yield %>"].each do |template|
      assert_mutations template, []
    end
    # The tag after them is still read.
    assert_mutations "<%% 1 %><%# 2 %><%= x + y %>", [
      ["arithmetic", "<%% 1 %><%# 2 %><%= x - y %>"],
      ["erb_output_removal", "<%% 1 %><%# 2 %><%=  %>"]
    ]
    assert_mutations "<%=%><%= foo %>", [["erb_output_removal", "<%=%><%=  %>"]]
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
    assert_mutations "\u{FEFF}<%= '日本' %>", [
      ["erb_output_removal", "\u{FEFF}<%=  %>"],
      ["string_literal", "\u{FEFF}<%= \"\" %>"]
    ]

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
    assert_mutations "<% xs.each do |x| %><b>a</b><% end -%>\n", [
      ["erb_block_body", "<% xs.each do |x| %><% end -%>\n"],
      ["statement_removal", "<%  -%>\n"]
    ]
    # Standard ERB does not take a block in `<%= %>`.
    output = "<%= tag do |x| %><b>a</b><% end %>c"
    refute standard_erb_syntax?(output)
    assert_mutations output, [
      ["erb_block_body", "<%= tag do |x| %><% end %>c"],
      ["erb_output_removal", "<%=  %>c"]
    ], standard_erb: false
  end

  def test_keeps_calls_whose_last_tag_ends_with_a_comment
    # `<%=  # b %>` is not valid in Rails.
    ["<%= foo do %>a<% end # b %>\n", "<% foo do %>a<% end # b\n # c -%>\n", "<% a && foo do %>a<% end # b %>\n"].each do |template|
      assert_equal [], generate(template, "statement_removal", "logical_side_removal", *ERB_MUTATORS).map { |mutation| mutation.apply(template) }
    end
    assert_mutations "<% foo do # a\n %>a<% end # b\n %>\n", [
      ["erb_block_body", "<% foo do # a\n %><% end # b\n %>\n"],
      ["statement_removal", "<%  # b\n %>\n"]
    ]
    assert_mutations "<% foo do %>a<% end %>\n<% # b %>\n", [
      ["erb_block_body", "<% foo do %><% end %>\n<% # b %>\n"],
      ["statement_removal", "<%  %>\n<% # b %>\n"]
    ]
  end

  def test_mutates_heredocs
    assert_mutations "<%= foo(<<~T)\n  a \#{b}\nT\n%>x", [
      ["erb_output_removal", "<%= \n%>x"],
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
      ["erb_output_removal", "<% def row(x) %><b><%=  %></b><% end %>"]
    ]
  end

  def test_skips_replacements_that_would_lose_html
    # Keeping only the right side would rewrite the block without its HTML.
    assert_mutations "<% a && foo do %>x<% end %>", [
      ["erb_block_body", "<% a && foo do %><% end %>"],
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
    assert_mutations "<%= :- || x%>", [
      ["erb_output_removal", "<%= %>"],
      ["logical", "<%= :- && x%>"],
      ["logical_side_removal", "<%= x%>"]
    ]
    # `%>` would end the tag early.
    assert_mutations "<%= /a%?>/ %>", [["erb_output_removal", "<%=  %>"], ["regexp", "<%= /a%?>/i %>"]]
    # The start of a tag is not written into another one either.
    assert_mutations "<%= '<%' || x %>", [
      ["erb_output_removal", "<%=  %>"],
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
    assert_mutations template, [
      ["erb_output_removal", "<% x = 1 %>\n<%=  %>\n"],
      ["numeric_boundary", template.sub("1", "2")],
      ["numeric_literal", template.sub("1", "0")]
    ]
  end

  def test_skips_most_mutations_of_code_over_tags
    # Not conditional, which would replace the condition with its HTML.
    assert_mutations "<% if xs.all? do |x| %>a<% end %>b<% end %>", [
      ["erb_block_body", "<% if xs.all? do |x| %><% end %>b<% end %>"],
      ["method_call", "<% if xs.any? do |x| %>a<% end %>b<% end %>"]
    ]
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
      ["erb_output_removal", "<%=  %>"],
      ["method_call", "<%= xs.each { |x| x + y } %>"]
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

  def test_removes_outputs
    {
      "<p><%= foo(1) %></p>" => "<p><%=  %></p>",
      "<%= @foo -%>\n" => "<%=  -%>\n",
      "<%='a'%>" => "<%=%>",
      "<%= a ? b : c %>" => "<%=  %>",
      "<%= foo if a %>" => "<%=  %>",
      "<%= foo rescue a %>" => "<%=  %>",
      "<%= (foo) %>" => "<%=  %>",
      "<%= foo; %>" => "<%= ; %>",
      "<%= # a\n  foo %>" => "<%= # a\n   %>",
      "<%= foo # a\n%>" => "<%=  # a\n%>",
      "<%= foo # undo\n%>" => "<%=  # undo\n%>",
      "<%= foo # TO DO\n%>" => "<%=  # TO DO\n%>",
      "<%= # do it\n foo %>" => "<%= # do it\n  %>",
      "<%= foo {\n|x| x } %>" => "<%=  %>",
      "<% if a %><%= foo %><% end %>" => "<% if a %><%=  %><% end %>",
      "<%= foo(<<~T, <<~U).bar\n  a\nT\n  b\nU\n%>" => "<%= \n%>",
      "<%= foo(<<~T,\n  a\nT\n  b) %>" => "<%=  %>",
      "<%= foo(<<~T).bar\r\n  a\r\nT\r\n%>" => "<%= \r\n%>"
    }.each { |template, mutated| assert_mutations template, [["erb_output_removal", mutated]], mutators: ERB_MUTATORS + ["statement_removal"] }

    template = "<% foo do %><%= a %><%= b %><% end %><%= c %>"
    assert_mutations template, %w[a b c].map { |name| ["erb_output_removal", template.sub("= #{name} ", "=  ")] }, mutators: ["erb_output_removal"]

    # Rails does not take `<%= ; end %>`.
    ["<% foo do %><%= bar do %>a<% end; end %>", "<% foo { %><%= bar do %>a<% end} %>"].each do |template|
      assert_mutations template, [], mutators: ["erb_output_removal"], standard_erb: false
    end
    assert_mutations "<%= foo do %>a<% end.bar(<<~T)\n  b\nT\n%>", [["erb_output_removal", "<%= \n%>"]],
      mutators: ["erb_output_removal"], standard_erb: false
    ["<%= foo do %>a<% end ; %>", "<%= foo do %>a<% end # b\n %>", "<%= foo do %>a<% end;\n#\n # c\n %>"].each do |template|
      assert_mutations template, [["erb_output_removal", template.sub("foo do %>a<% end", "")]],
        mutators: ["erb_output_removal"], standard_erb: false
    end
    # Rails takes the comment for the start of a block.
    ["<%= foo # to do\n %>", "<%= # {\n foo %>", "<%= foo # (a)do |b, c| \n %>", "<%= foo # {||\n %>", "<%= foo do %>a<% end # do\n %>"].each do |template|
      assert_mutations template, [], mutators: ["erb_output_removal"], standard_erb: false
    end
    # The `else` is on the line before the heredoc.
    template = "<% if a %><%= foo do %>b<% end.bar(<<~T)LAST\n  c\nT\n%>d<% end %>"
    assert_mutations template.sub("LAST", " # else"), [["erb_output_removal", "<% if a %><%= \n%>d<% end %>"]],
      mutators: ["erb_output_removal"], standard_erb: false
    assert_mutations template.sub("LAST", "; else"), [], mutators: ["erb_output_removal"], standard_erb: false
    template = "<%= foo do |x| %>a<%= x %><% end.bar(1) %>b"
    assert_mutations template, [
      ["erb_output_removal", "<%=  %>b"],
      ["erb_output_removal", template.sub("= x ", "=  ")]
    ], mutators: ["erb_output_removal"], standard_erb: false
  end

  def test_leaves_tags_with_several_statements_to_statement_removal
    assert_mutations "<%= foo; bar %>", [
      ["statement_removal", "<%= ; bar %>"],
      ["statement_removal", "<%= foo;  %>"]
    ]
    template = "<%= foo do %><%= a %><% end; bar %>"
    assert_mutations template, [
      ["erb_output_removal", "<%= foo do %><%=  %><% end; bar %>"],
      ["statement_removal", "<%= ; bar %>"],
      ["statement_removal", "<%= foo do %><%= a %><% end;  %>"]
    ], mutators: ["erb_output_removal", "statement_removal"], standard_erb: false
    assert_mutations "<% foo do %>a<%= bar; end; baz do %>b<% end %>", [], mutators: ["erb_output_removal"], standard_erb: false
    assert_mutations "<%= (foo; bar) %>", [
      ["erb_output_removal", "<%=  %>"],
      ["statement_removal", "<%= (; bar) %>"],
      ["statement_removal", "<%= (foo; ) %>"]
    ]
    # Whole outputs have one mutator, also when it is disabled.
    ["foo", "(foo)", "((foo))", "foo do %>a<% end"].each do |output|
      assert_mutations "<%= #{output} %>", [], mutators: ["statement_removal"], standard_erb: false
    end
    assert_mutations "<%= () %><% foo %>", [["statement_removal", "<%= () %><%  %>"]], mutators: ["statement_removal"]
    # What is inside the block does not count.
    assert_mutations "<%= foo do bar %>a<% baz; end %>", [["erb_output_removal", "<%=  %>"]], mutators: ["erb_output_removal"], standard_erb: false
  end

  def test_removes_the_content_of_blocks_over_tags
    {
      "<% xs.each do |x| %>\n  <%= x %>\n<% end %>\n" => ["<% xs.each do |x| %><% end %>\n"],
      "<% xs.each { |x| -%>\na<%- } -%>\n" => ["<% xs.each { |x| -%><%- } -%>\n"],
      "<% f = ->(x) do %>a<% end %>" => ["<% f = ->(x) do %><% end %>"],
      "<% foo do a %><% b %><% c; end %>" => ["<% foo do a %><% c; end %>"],
      "<% foo do %>a<% bar do %>b<% end %>c<% end %>" => [
        "<% foo do %><% end %>",
        "<% foo do %>a<% bar do %><% end %>c<% end %>"
      ],
      "<% foo do bar { %>a<% } end %>" => ["<% foo do bar { %><% } end %>"],
      "<% foo { a } %>b<% bar do c end %>" => [],
      # Nothing would be missing from the page.
      "<% foo do %> \n<%# a %> <% end %>" => [],
      "<% foo do %><% end %>" => [],
      # The comment would hide the end of the block, or in Rails what follows it.
      "<% foo do # a %>\nb\n<% end %>" => [],
      "<% foo do # a %>\nb\n<% end; bar do %>c\n<% end %>" => ["<% foo do # a %>\nb\n<% end; bar do %><% end %>"],
      "<% foo do %>\nb\n<% end # a %>\nc" => []
    }.each { |template, mutated| assert_mutations template, mutated.map { |erb| ["erb_block_body", erb] }, mutators: ["erb_block_body"] }
  end

  def test_keeps_definitions_of_local_variables_read_later
    template = "<%= x = foo %><%= x %>"
    assert_mutations template, [["erb_output_removal", "<%= x = foo %><%=  %>"]], mutators: ERB_MUTATORS + ["statement_removal"]
    # The other assignments may not run, or need the first one.
    ["x += 1", "x = 1 if foo", "x"].each do |last|
      assert_mutations "<% x = 1 if a %><%= x = 2 %><% #{last} %><% x %>", [], mutators: ERB_MUTATORS
    end
    assert_mutations "<%= x = foo %>", [["erb_output_removal", "<%=  %>"]], mutators: ERB_MUTATORS

    assert_mutations "<% foo do %>a<% if b %><% x = 1; x %><% end %><% bar(x); end %>", [], mutators: ERB_MUTATORS
    assert_mutations "<% foo do x = 1 %>a<% y = 2; y %><% bar(x); end %>",
      [["erb_block_body", "<% foo do x = 1 %><% bar(x); end %>"]], mutators: ERB_MUTATORS
    # Those of the variables around the block stay defined.
    assert_mutations "<% x = 0 %><% foo do %>a<% x += 1 %><% end %><% x %>",
      [["erb_block_body", "<% x = 0 %><% foo do %><% end %><% x %>"]], mutators: ERB_MUTATORS
    # Only what is between the tags is lost.
    assert_mutations "<% foo do x = 1 %>a<% bar(x); y = 1; y end %>",
      [["erb_block_body", "<% foo do x = 1 %><% bar(x); y = 1; y end %>"]], mutators: ERB_MUTATORS
  end

  def test_keeps_starts_of_nodes_that_end_in_the_last_tag
    # What is after the content of `baz` would be in `bar`.
    ["baz do |y|", "x = baz do", "x ||= baz do", "x, y = baz do", "f = -> do", "x ? y : baz do", "if y", "def baz(y)"].each do |opening|
      assert_mutations "<% foo do bar do %>a<% end; #{opening} %>b<% x; y; end; end %>", [
        ["erb_block_body", "<% foo do bar do %><% end; #{opening} %>b<% x; y; end; end %>"],
        *([["erb_block_body", "<% foo do bar do %>a<% end; #{opening} %><% x; y; end; end %>"]] unless opening.match?(/\A(def|if)/))
      ], mutators: ["erb_block_body"]
    end
    # Statements and clauses can go on in the last tag.
    [
      ["<% foo do %>", ["<% a %>b", "<% ensure %>b", "<% rescue A %>b", "<% rescue A %>b<% else %>c"], "<% c; end %>"],
      ["<% foo do if a %>", ["b<% else %>c", "b<% elsif c %>c"], "<% c; end; end %>"],
      ["<% foo do case a when 1 %>", ["b<% else %>c", "b<% when 2 %>c"], "<% c; end; end %>"],
      ["<% foo do case a; in 1 %>", ["b<% in 2 %>c"], "<% c; end; end %>"]
    ].each do |first, contents, last|
      contents.each do |content|
        assert_mutations "#{first}#{content}#{last}", [["erb_block_body", "#{first}#{last}"]], mutators: ["erb_block_body"]
      end
    end
  end

  def test_removes_reads_of_numbered_parameters
    assert_mutations "<% foo do %><%= _1 %><% end %>", [
      ["erb_block_body", "<% foo do %><% end %>"],
      ["erb_output_removal", "<% foo do %><%=  %><% end %>"]
    ], mutators: ERB_MUTATORS
    # Without `_2`, `_1` would be the whole item.
    assert_mutations "<% foo do %><%= _1 %><%= _2 %><% end %>", [
      ["erb_block_body", "<% foo do %><% end %>"],
      ["erb_output_removal", "<% foo do %><%=  %><%= _2 %><% end %>"]
    ], mutators: ERB_MUTATORS
    assert_mutations "<% foo do %><%= _1 %><%= _2 %><%= _2 %><% end %>", [
      ["erb_block_body", "<% foo do %><% end %>"],
      ["erb_output_removal", "<% foo do %><%=  %><%= _2 %><%= _2 %><% end %>"],
      ["erb_output_removal", "<% foo do %><%= _1 %><%=  %><%= _2 %><% end %>"],
      ["erb_output_removal", "<% foo do %><%= _1 %><%= _2 %><%=  %><% end %>"]
    ], mutators: ERB_MUTATORS
    assert_mutations "<% foo do bar(_1) %>a<% baz(_2) %><% end %>", [], mutators: ERB_MUTATORS
    assert_mutations "<% foo do %><%= _1 + _2 %><% end %>", [
      ["erb_block_body", "<% foo do %><% end %>"],
      ["erb_output_removal", "<% foo do %><%=  %><% end %>"]
    ], mutators: ERB_MUTATORS
  end

  def test_keeps_the_arity_of_lambdas
    ["f = -> {", "f = lambda {", "f = Kernel.lambda {", "define_method(:f) {", "define_singleton_method(:f) {"].each do |opening|
      assert_mutations "<% #{opening} %><%= _1 %><% } %>", [], mutators: ERB_MUTATORS
      assert_mutations "<% #{opening} %><%= _1 %><%= _2 %><% } %>", [], mutators: ERB_MUTATORS
      assert_mutations "<% #{opening} foo(_1) %><%= _1 %><% } %>", [
        ["erb_block_body", "<% #{opening} foo(_1) %><% } %>"],
        ["erb_output_removal", "<% #{opening} foo(_1) %><%=  %><% } %>"]
      ], mutators: ERB_MUTATORS
      # A block in a lambda is not one.
      assert_mutations "<% #{opening} foo do %><%= _1 %><% end } %>", [
        ["erb_block_body", "<% #{opening} foo do %><% end } %>"],
        ["erb_output_removal", "<% #{opening} foo do %><%=  %><% end } %>"]
      ], mutators: ERB_MUTATORS
    end
    assert_mutations "<% foo do lambda(&a) %><%= _1 %><% end %>", [
      ["erb_block_body", "<% foo do lambda(&a) %><% end %>"],
      ["erb_output_removal", "<% foo do lambda(&a) %><%=  %><% end %>"]
    ], mutators: ERB_MUTATORS
    # A lambda that is removed as a whole has no callers left.
    ["-> { _1 }", "lambda { _1 }"].each do |code|
      assert_mutations "<% foo do %>a<% bar(#{code}) %><% end %>", [["erb_block_body", "<% foo do %><% end %>"]], mutators: ERB_MUTATORS
    end
    # The content of the outer block is that of the lambda.
    assert_mutations "<% foo do bar -> { %>a<%= _1 %><% } end %>", [], mutators: ERB_MUTATORS
  end

  def test_removes_reads_of_it_only_from_blocks
    skip "`it` is a method call before Ruby 3.4" if Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4")

    assert_mutations "<% foo do %><%= it %><% end %>", [
      ["erb_block_body", "<% foo do %><% end %>"],
      ["erb_output_removal", "<% foo do %><%=  %><% end %>"]
    ], mutators: ERB_MUTATORS
    assert_mutations "<% f = -> { %><%= it %><% } %>", [], mutators: ERB_MUTATORS
    assert_mutations "<% f = -> { %><%= it %><%= it %><% } %>", [
      ["erb_output_removal", "<% f = -> { %><%=  %><%= it %><% } %>"],
      ["erb_output_removal", "<% f = -> { %><%= it %><%=  %><% } %>"]
    ], mutators: ERB_MUTATORS
  end

  def test_erb_mutators_ignore_ruby_files_after_a_template
    generator = Rbymtnts::Generator.for_mutators(ERB_MUTATORS)
    # Its block has the positions of tags of the template.
    ruby = "foobar 1 do\n  x; y\n  zz\nend\n"

    refute_empty generator.generate("app/a.html.erb", "<% foo do %>a<% end %>")
    assert_empty generator.generate("app/a.rb", ruby)
    assert_empty Rbymtnts::Generator.for_mutators(ERB_MUTATORS).generate("app/a.rb", ruby)
  end

  def test_leaves_strings_under_class_and_style_keys
    [
      '<%= f.label :name, class: "a" %>',
      "<%= f.label :name, class: 'a' %>",
      '<%= f.label :name, style: "a" %>',
      '<%= f.label :name, classes: "a" %>',
      '<%= f.label :name, form_class: "a" %>',
      '<%= f.label :name, form_classes: "a" %>',
      '<%= f.label :name, "form-class": "a" %>',
      '<%= f.label :name, {:class => "a"} %>',
      '<%= f.label :name, html: {class: "a"}, form: {style: "a"} %>',
      '<%= link_to root_path, class: "a" do %>x<% end %>',
      '<%= f.label :name, database: {class: "a"}, form_data: {class: "a"}, data_table: {class: "a"} %>',
      %(<%= f.label :name, "\#{a}_class": "a" %>),
      '<p x-data-b="<%= tag.p class: "a" %>"></p>',
      '<% options = {class: "a"} %>'
    ].each { |template| assert_strings([], template) }
  end

  def test_leaves_strings_that_the_value_of_a_class_is_made_of
    [
      %("a\#{b}c\#{@d}"),
      %("a" "b\#{c}"),
      %("a \#{"b" if c}"),
      %("a \#{b ? "c" : "d"}"),
      "a ? 'b' : 'c'",
      '("a" if b)',
      '("a" unless b)',
      '(if a then "b" elsif c then "d" else "e" end)',
      '(unless a then "b" else "c" end)',
      '(case a when 1 then "b" else "c" end)',
      '(case a; in 1 then "b" else "c" end)',
      '(a; "b")',
      'a || "b"',
      '"a" || b',
      'a && "b"',
      '["a", ("b" if c), *["d"]]',
      '["a", b && "c"].compact.join(" ")',
      %(["a\#{b}", ("c" if d)].compact_blank.join(" ")),
      '"a" + b + "c"',
      '"a" << "b"',
      '"a".concat("b", "c")',
      'class_names("a", b, "c" => d)',
      %(helpers.token_list("a", {"b" => c, "d\#{e}": f})),
      %({"a" => b, "c\#{d}" => e}),
      %({"a\#{b || "c"}": d}),
      '["a", {"b" => c}]',
      '["a", class_names]'
    ].each do |value|
      assert_strings([], "<%= tag.p class: #{value} %>")
      assert_strings([], "<p class='<%= #{value} %>'></p>")
    end
  end

  def test_empties_strings_that_only_affect_the_value_of_a_class
    [
      ['("a" if b == "c")', ['"c"']],
      ['("a" unless b.key?("c"))', ['"c"']],
      ['a == "b" ? "c" : "d"', ['"b"']],
      ['(case a when "b" then "c" end)', ['"b"']],
      ['(case "a" when b then "c" end)', ['"a"']],
      ['(case a; in {class: "b"} then "c" end)', ['"b"']],
      ['"a" && b', ['"a"']],
      ['("a"; b)', ['"a"']],
      [%("a \#{b["c"]}"), ['"c"']],
      ['a["b"]', ['"b"']],
      ['{"a" => "b"}[c]', ['"a"', '"b"']],
      ['class_names("a", "b" => c == "d")', ['"d"']],
      ['{"a" => b == "c"}', ['"c"']],
      ['{a: "b"}', ['"b"']],
      ['classes("a")', ['"a"']],
      ['"a".html_safe', ['"a"']],
      ['["a", "b"].first', ['"a"', '"b"']],
      ['join("a")', ['"a"']],
      ['File.join("a", "b")', ['"a"', '"b"']],
      ['concat("a")', ['"a"']],
      [%(t("a", default: "b\#{c}")), ['"a"', %("b\#{c}"), "\#{c}"]],
      ['(a = "b")', ['"b"']]
    ].each do |value, remaining|
      assert_strings(remaining, "<%= tag.p class: #{value} %>")
      assert_strings(remaining, "<p class='<%= #{value} %>'></p>")
    end
  end

  def test_empties_strings_that_are_not_for_a_class_or_style
    [
      [%(<%= tag.p id: "a", name: "b", href: "c\#{d}" %>), ['"a"', '"b"', %("c\#{d}"), "\#{d}"]],
      ['<%= tag.p data: {active_class: "a", class: "b"} %>', ['"a"', '"b"']],
      ['<%= tag.p "data" => {b: tag.p(class: "a")} %>', ['"a"', '"data"']],
      ['<%= tag.p "data-active-class": "a", "data-b": {class: "b"} %>', ['"a"', '"b"']],
      [%(<%= tag.p "data-\#{a}": {class: "b"}, "data-\#{c}" => {class: "d"} %>), ['"b"', '"d"', %("data-\#{c}"), "\#{c}"]],
      ['<%= tag.p class_name: "a", subclass: "b", styles: "c", form_class_name: "d" %>', ['"a"', '"b"', '"c"', '"d"']],
      ['<%= tag.p form_style: "a", title: class_names("b") %>', ['"a"', '"b"']],
      [%(<%= tag.p title: ["a\#{b}", "c"].compact_blank %>), ['"c"', %("a\#{b}"), "\#{b}"]],
      [%(<%= tag.p "\#{a}class": "b" %>), ['"b"']],
      ['<%= tag.p "class" => "a" %>', ['"class"']],
      ['<%= render "a", title: t("b"), icon: "c", class: "d" %>', ['"a"', '"b"', '"c"']],
      ['<%= tag.p class: tag.p("a", class: "b", id: "c") %>', ['"a"', '"c"']],
      ['<% a = "b" %><%= tag.p class: a %>', ['"b"']],
      ['<% def a(class: "b") = nil %>', ['"b"']],
      ['<%= content_tag "style", a do %><p class="<%= "b" %>"></p><% end %>', ['"b"', '"style"']]
    ].each { |template, remaining| assert_strings(remaining, template) }
  end

  def test_leaves_strings_in_class_and_style_attributes
    [
      '<p class="<%= "a" if b %>"></p>',
      "<p class='<%= 'a' if b %>'></p>",
      '<p class=<%= "a" %>></p>',
      '<p class=b-<%= "a" %>-c id="d"></p>',
      %(<p style="color: <%= "a\#{b}" %>;"></p>),
      '<P ID="b" CLASS="<%== "a" -%>">',
      %(<p\n  id="b"\n  class="\n    c\n    <%= "a" if d %>\n    e\n  "\n>\n</p>),
      '<p class="<%= "a" %> b <%= "c" if d %><%= "e" %>"></p>',
      '<p class="<% if a %><%= "b" %><% end %>"></p>',
      '<p class="a > <%= "b" %>"></p>',
      %(<p title='"' class="<%= "a" %>"></p>),
      '<p <%= b %> hidden class="<%= "a" %>"></p>',
      '<p title="<%= b > c %>" class="<%= "a" %>"></p>',
      '<%= b %><p class="<%# "c" %><%= "a" %>"></p>',
      '<br/><p/class="<%= "a" %>"></p>',
      '<<%= b %> class="<%= "a" %>"></<%= b %>>',
      '<b-c class="<%= "a" %>"></b-c>',
      %(<% javascript_tag do %>b<c(d, "e')<% end %><p class="<%= "a" %>"></p><% javascript_tag b %>),
      '<% c.title do %><p class="<%= "a" %>"></p><% end %>',
      '<%= content_tag do %><p class="<%= "a" %>"></p><% end %>',
      '<%= content_tag b do %><p class="<%= "a" %>"></p><% end %>',
      '<%= content_tag :div do %><p class="<%= "a" %>"></p><% end %>',
      '<%= javascript_tag do %>b("<%= tag.p class: "a" %>")<% end %>',
      '<p <% if b %>class="<%= "a" %>"<% end %><%# c %>style="<%= "a" %>"></p>',
      '<p<% if b %> class="<%= "a" %>"<% end %>></p>',
      '<p class="data-[b=c]:<%= "a" %> [&_[data-b=c]]:<%= "a" %>"></p>',
      '<p @click.prevent="b" x-on:click=c <% if d %>hidden<% end %> class="<%= "a" %>"<% if e %> f<% end %>></p>',
      %(<p id="" title='' class="<%= "a" %>"></p>),
      %(<p {{b}} id="" title=''><p class="<%= "a" %>"></p>),
      '<!-- b --><script class="<%= "a" %>">1 < 2</script><p class="<%= "a" %>"></p>',
      '1 < 2 <p class="<%= "a" %>"></p>',
      '<!----><p class="<%= "a" %>"></p>',
      '<title-b><p class="<%= "a" %>"></p></title-b><b-title><p class="<%= "a" %>"></p></b-title>',
      "é<p title=\"é\" class=\"é<%= 'é' %>\"></p>",
      '<textarea><p class="</textarea><p class="<%= "a" %>"></p>'
    ].each { |template| assert_strings([], template) }
  end

  def test_empties_strings_outside_class_and_style_attributes
    [
      '<p class="b"><%= "a" %></p>',
      '<p class="b" <%= "a" %>></p>',
      '<p class="<%= b %>"><%= "a" %></p><p class="<%= c %>"></p>',
      '<p class=b><%= "a" %></p>',
      '<p id="<%= "a" %>" class="b"></p>',
      '<p class="" id="<%= "a" %>"></p>',
      '<p class id="<%= "a" %>"></p>',
      '<p <%= b %>class="<%= "a" %>"></p>',
      '<p class= ><%= "a" %></p>',
      '<p data-class="<%= "a" %>"></p>',
      '<p data-b="<%= tag.p class: "a" %>"></p>',
      "<p DATA-B = '<b>\"<%= tag.p class: \"a\" %></b>'></p>",
      '<p data-b=c-<%= tag.p class: "a" %>></p>',
      '<p data-b[c]="<%= tag.p class: "a" %>"></p>',
      '<p data-<%= b %>-c="<%= tag.p class: "a" %>"></p>',
      '<p <% if b %>data-b="<%= tag.p class: "a" %>"<% end %>></p>',
      '<p data-b="<% if b %><% concat tag.p(class: "a") %><% end %>"></p>',
      '<p data-b="<%= b; tag.p class: "a" %>"></p>',
      %(b("<p data-b=\\"c <%= tag.p class: "a" %>\\">")),
      '<p :class="<%= "a" %>" x-bind:style="b"></p>',
      '<p class<%= b %>="<%= "a" %>"></p>',
      '<p class<% b %>="<%= "a" %>"></p>',
      '<p title="class=<%= "a" %>"></p>',
      'class="<%= "a" %>"',
      '</p class="<%= "a" %>">',
      '<script>b = \'<p class="<%= "a" %>"></p>\'</script>',
      '<SCRIPT type="b">\'<p class="<%= "a" %>"></p>\'</SCRIPT>',
      '<style><p class="<%= "a" %>"></p></style>',
      '<textarea><p class="<%= "a" %>"></p></textarea>',
      '<title><p class="<%= "a" %>"></p></title>',
      '<!-- <p class="<%= "a" %>"></p> -->',
      '<!-- <p> --><!-- <p class="<%= "a" %>"></p> -->',
      %(<!--\n<p class="<%= "a" %>"></p>\n-->),
      '<textarea><b></b><p class="<%= "a" %>"></p></textarea>',
      '<script<%= b %>><p class="<%= "a" %>"></p></script>',
      '<script "><p class="<%= "a" %>"></p></script>',
      '<p class="<% b = "a" %>"></p>',
      '<p class="<%= b; "a" %>"></p>'
    ].each { |template| assert_strings(['"a"'], template) }
  end

  def test_empties_strings_where_the_end_of_an_attribute_is_in_doubt
    [
      '<p class="b><%= "a" %></p>',
      '<p class="b><%= "a" %></p><p id="c"></p>',
      '<p class="b><%= "a" %><BR ID="c">',
      '<p class="b><%= "a" %><!-- " -->',
      '<p id="b><b></b><p id="c" class="<%= "a" %>"></p>',
      '<p id="b"" class="<%= "a" %>"></p>',
      '<p class="b><%= "a" %></p> "c>',
      '<p class="b><%= "a" %><BR> "c>',
      %(<p {{b}} title='<b class="<%= "a" %>"></b>'>),
      %(<p {{b}} data-b='<b class="<%= "a" %>"></b>'>),
      %(<<%= b %> title='<b class="<%= "a" %>"></b>'>),
      %(b("<p class=\\"<%= "a" %>\\">")),
      %(b("<p class=\\"c <%= "a" %>\\">")),
      %(<% javascript_tag do %>\nb = c<d\nvar style = "<%= "a" %>"\nif (e > f) g()\n<% end %>),
      %(<% javascript_tag do %>\nb = c<d\nstyle = "<%= "a" %>"\ne = f>g\n<% end %>),
      %(<% tag.script do %>\nb = c<d\nstyle = "<%= "a" %>"\ne = f>g\n<% end %>),
      '<% javascript_tag do %>if (a<b) { style = "<%= "a" %>" }<% end %>',
      '<%= javascript_tag do %>b=c<d style="<%= "a" %>" >e<% end %>',
      '<% b do %><%= javascript_tag do %><% if b %>c("<p class=<%= "a" %>>")<% end %><% end %><% end %>',
      '<%= content_tag :script do %><p class="<%= "a" %>"></p><% end %>',
      '<%= b.tag.script do %><p class="<%= "a" %>"></p><% end %>',
      '<%= tag.textarea do %><p class="<%= "a" %>"></p><% end %>',
      '<% javascript_tag do %>if (a<b) style = "<%= "a" %>"<% end %>',
      '<% javascript_tag do %>if (a<b && c) { style = "<%= "a" %>" }<% end %>',
      '<% javascript_tag do %>if (a<b || c) { style = "<%= "a" %>" }<% end %>',
      "<p class='<%= \"a\" %>",
      '<!-- <p class="<%= "a" %>"></p>',
      '<script><p class="<%= "a" %>"></p>'
    ].each { |template| assert_strings(['"a"'], template) }
  end

  def test_reads_attributes_in_html_templates_only
    template = %(<p class="<%= "a" %>"><%= tag.p class: "b" %></p>)
    names = %w[a.html.erb a.en.html+b.erb a.turbo_stream.erb _a.erb b.c/a.erb a.js.erb a.js+html.erb a.html.js.erb html.xml.erb]
    read = names.reject do |name|
      mutations = Rbymtnts::Generator.for_mutators(%w[string_literal]).generate("app/#{name}", template)
      refute_includes mutations.map(&:original), '"b"'
      mutations.any?
    end

    assert_equal %w[a.html.erb a.en.html+b.erb a.turbo_stream.erb _a.erb b.c/a.erb], read
  end

  def test_makes_the_other_mutations_in_a_class
    assert_mutations '<p class="<%= "a" %>"></p>', [["erb_output_removal", '<p class="<%=  %>"></p>']]
    assert_mutations(
      '<p class="<%= "a" if b %>"></p>',
      [
        ["conditional", '<p class="<%= "a" if true %>"></p>'],
        ["conditional", '<p class="<%= "a" if false %>"></p>'],
        ["erb_output_removal", '<p class="<%=  %>"></p>']
      ]
    )
    assert_mutations(
      '<%= tag.p class: ["a", b && "c"] %>',
      [
        ["array_element_removal", '<%= tag.p class: [b && "c"] %>'],
        ["array_element_removal", '<%= tag.p class: ["a"] %>'],
        ["collection_empty", "<%= tag.p class: [] %>"]
      ],
      mutators: %w[array_element_removal collection_empty string_literal]
    )
  end

  def test_empties_class_strings_in_ruby_files
    mutations = Rbymtnts::Generator.for_mutators(%w[string_literal]).generate("app/a.rb", 'tag.p(class: "a")')

    assert_equal ['"a"'], mutations.map(&:original)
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

  def test_directives_in_erb_comments
    # At the end of a line, and before or between other tags and HTML.
    assert_ignored %w[2], %w[1 3], "<%= 1 %>\n<%= 2 %> <%# rbymtnts:disable %>\n<%= 3 %>\n"
    assert_ignored %w[2 3], %w[1 4], "<%= 1 %>\n<%# rbymtnts:disable %><%= 2 %><p><%= 3 %></p>\n<%= 4 %>\n"
    assert_ignored %w[1 2], %w[3], "<p><%= 1 %><%#rbymtnts:disable -- why -%><%= 2 %></p>\r\n<%= 3 %>\r\n"
    # On its own line.
    assert_ignored %w[2], %w[1 3], "<%= 1 %>\n\t<%# rbymtnts:disable-next-line %> \t\n<%= 2 %>\n<%= 3 %>\n"
    assert_ignored %w[2 3], %w[1 4],
      "<%= 1 %>\n<%# rbymtnts:disable %>\n<%= 2 %>\n<p>\n<%= 3 %>\n  <%# rbymtnts:enable %>\n<%= 4 %>\n"
    assert_ignored %w[1], [], "<%\n=begin %>\n<%\n=end %>\n<%# rbymtnts:disable %>\n<%= 1 %>\n"
    assert_ignored %w[1 2], [], "<%# rbymtnts:disable %>\n<%= 1 %>\n<%\n=begin\n%>\n<%# rbymtnts:enable %>\n<%\n=end\n%>\n<%= 2 %>\n"
    assert_ignored %w[1], %w[2],
      "\u{FEFF}<%# rbymtnts:disable %>\r\n<p>é</p><%= 1 %>\r\n<%# rbymtnts:enable -%>\r\n<%= 2 %>\r\n<%# rbymtnts:disable %>"
  end

  def test_a_disable_with_anything_else_on_its_line_is_for_that_line
    [
      "<p><%# rbymtnts:disable %>",
      "<%# rbymtnts:disable %></p>",
      "é <%# rbymtnts:disable %>",
      "<% foo %><%# rbymtnts:disable %>",
      "<%# rbymtnts:disable %><%# note %>",
      "<%# note %> <%# rbymtnts:disable %>",
      "<%# rbymtnts:disable %> <% foo(\n) %>",
      "<% foo(\n) %> <%# rbymtnts:disable %>",
      "<% # rbymtnts:disable\n%>",
      "<% foo # rbymtnts:disable\n%>"
    ].each { |line| assert_ignored [], %w[1], "#{line}\n<%= 1 %>\n" }
  end

  def test_directives_in_ruby_comments
    assert_ignored %w[2], %w[1 3], "<% foo(1,\n  2, # rbymtnts:disable\n  3) %>\n"
    assert_ignored %w[1], %w[2], "<%= foo 1, # rbymtnts:disable\n  2 %>\n"
    assert_ignored %w[2], %w[1 3], "<%\n  foo 1\n  # rbymtnts:disable-next-line\n  foo 2\n  foo 3\n%>\n"
    # Until it is enabled, in the same tag or not.
    assert_ignored %w[2], %w[1 3], "<%\n  foo 1\n  # rbymtnts:disable\n  foo 2\n  # rbymtnts:enable\n  foo 3 %>\n"
    assert_ignored %w[2 3], %w[1 4],
      "<%= 1 %><%\n  # rbymtnts:disable\n  foo 2 %>\n<%= 3 %>\n<%# rbymtnts:enable %>\n<%= 4 %>\n"
    assert_ignored %w[1 2], %w[3],
      "<%# rbymtnts:disable %>\n<%= 1 %>\n<%\n  foo 2\n  # rbymtnts:enable\n  foo 3\n%>\n"
  end

  def test_directives_take_mutator_names
    mutators = %w[numeric_literal erb_output_removal argument_removal]
    assert_ignored ["foo(1)", "1"], ["1"], "<%= foo(1) %> <%# rbymtnts:disable numeric_literal, erb_output_removal -- why %>\n",
      mutators: mutators
    assert_ignored ["foo(1)"], ["1", "1"], "<%# rbymtnts:disable-next-line erb_output_removal %>\n<%= foo(1) %>\n", mutators: mutators
    assert_ignored ["1"], ["foo(1)", "1"], "<%=\n  # rbymtnts:disable argument_removal\n  foo(1) %>\n", mutators: mutators
  end

  def test_the_last_directive_of_a_line_gives_the_reason
    template = "<%= 1 %>#{(1..20).map { |number| "<%# rbymtnts:disable -- #{number} %>" }.join}\n"
    directives = Rbymtnts::CommentDirectives.parse(template, file_path: "app/a.html.erb")
    assert_equal ["20"], generate(template, "numeric_literal").map { |mutation| directives.ignore_match(mutation).reason }
  end

  def test_directives_where_a_heredoc_starts
    heredoc = "  \#{1}\nT\n"
    assert_ignored %w[1], %w[2], "<%= foo(<<~T) # rbymtnts:disable\n#{heredoc}%><%= 2 %>\n"
    assert_ignored %w[1], %w[2], "<%# rbymtnts:disable %><%= foo(<<~T)\n#{heredoc}%><%= 2 %>\n"
    assert_ignored %w[1], %w[2], "\n<%# rbymtnts:disable-next-line %>\n<%= foo(<<~T)\n#{heredoc}%><%= 2 %>\n"
    assert_ignored %w[1], %w[2], "<%= foo(<<~T, # rbymtnts:disable\n#{heredoc}2) %>\n"
    # Of the two heredocs, only the inner one starts on the line.
    assert_ignored %w[2], %w[1 3], "<%= foo(<<~A)\n  \#{1}\n  \#{bar(<<~B) # rbymtnts:disable\n    \#{2}\n  B\n  }\n  \#{3}\nA\n%>\n"
  end

  def test_directives_for_a_block_over_several_lines
    other = "<% bar do %>\n  a\n<% end %>\n"
    {
      "<% foo do %>\n  <p>\n  </p>\n<% end %><%# rbymtnts:disable %>\n" => "\n  <p>\n  </p>\n",
      "<%# rbymtnts:disable %><% foo do %>\n  <p>\n  </p>\n<% end %>\n" => "\n  <p>\n  </p>\n",
      "<% foo do %> <%# rbymtnts:disable erb_block_body %>\n  <p>\n<% end %>\n" => " <%# rbymtnts:disable erb_block_body %>\n  <p>\n",
      "<%# rbymtnts:disable-next-line %>\n<% foo do %>\n  <p>\n  </p>\n<% end %>\n" => "\n  <p>\n  </p>\n"
    }.each { |block, content| assert_ignored [content], ["\n  a\n"], block + other, mutators: %w[erb_block_body] }
    # Neither on the first nor on the last line of the block.
    assert_ignored [], ["\n  <p><%# rbymtnts:disable %>\n  </p>\n"],
      "<% foo do %>\n  <p><%# rbymtnts:disable %>\n  </p>\n<% end %>\n", mutators: %w[erb_block_body]
  end

  def test_directives_for_every_line_of_a_method_body
    method = "<%\n  def foo\n    # rbymtnts:disable\n\n    a\n    # note\n=begin\nnote\n=end\n    b\n    # rbymtnts:enable\n    c\n  end\n%>\n"
    assert_ignored [], [method[/a\n.*c/m]], method, mutators: %w[method_body]
    assert_ignored [method[/a\n.*    b/m]], [], method.sub("    c\n", ""), mutators: %w[method_body]
  end

  def test_comments_without_a_directive
    [
      "<%= foo # note %>",
      "<%= foo # not rbymtnts:disable %>",
      "<%# note\n not rbymtnts:disable\n%>",
      "<!-- rbymtnts:disable -->",
      "<!-- # rbymtnts:disable -->",
      "<%%# rbymtnts:disable %>",
      "<%\n=begin\n# rbymtnts:disable\n=end\n%>",
      "<%\n=begin\n%>\n<%# rbymtnts:disable %>\n<%# rbymtnts:disable\n%>\n<%\n=end\n%>",
      "<%= '# rbymtnts:disable' %>",
      "<% foo(<<~T)\n  # rbymtnts:disable\nT\n%>"
    ].each { |comment| assert_ignored [], %w[1], "#{comment}\n<%= 1 %>\n" }
  end

  def test_rejects_directives_that_do_not_work_where_they_are
    hiding = "Invalid directive placement: a comment at the end of a tag can hide what follows the tag; use <%# rbymtnts:... %>"
    multiline = "Invalid directive placement: a directive in <%# %> must have the tag on a single line"
    alone = "must be on its own line"
    {
      "<%= foo # rbymtnts:disable %>" => [1, hiding],
      "\n<% foo # rbymtnts:disable -%>\n" => [2, hiding],
      "\n<% # rbymtnts:disable %>\n" => [2, hiding],
      "<% foo(\n) # rbymtnts:unknown %><% bar %>" => [2, hiding],
      "<%\n  foo\n  # rbymtnts:enable %>" => [3, hiding],
      "<%= foo # rbymtnts:disable %><%\n1 %>" => [1, hiding],
      # Hides the end of the block or the call, which is a syntax error.
      "\n<% if a # rbymtnts:disable %><%= b %><% end %>\n\n" => [2, hiding],
      "\n<%= foo(1 # rbymtnts:disable %>\n\n" => [2, hiding],
      "<%# rbymtnts:disable\n%>" => [1, multiline],
      "<%#\n  note\n  rbymtnts:disable %>" => [3, multiline],
      "<%# note\r\n  # rbymtnts:disable\r\n%>" => [2, multiline],
      "<%#\n  rbymtnts:disable -- see #1\n%>" => [2, multiline],
      "<p><%# rbymtnts:disable-next-line %>\n" => [1, "rbymtnts:disable-next-line #{alone}"],
      "\n<%# rbymtnts:enable %> <% foo %>\n" => [2, "rbymtnts:enable #{alone}"],
      "<%\n  foo # rbymtnts:enable\n%>" => [2, "rbymtnts:enable #{alone}"],
      "<% # rbymtnts:disable-next-line\n  foo %>" => [1, "rbymtnts:disable-next-line #{alone}"],
      "\n<%# rbymtnts:unknown %>" => [2, "Unknown rbymtnts directive 'unknown'"],
      "\n<%# rbymtnts: disable %>" => [2, "Invalid rbymtnts directive: # rbymtnts: disable"],
      "\n<%# rbymtnts:disable foo %>" => [2, "Unknown mutator(s) in directive: foo "],
      "<%\n  foo # rbymtnts:disable foo\n%>" => [2, "Unknown mutator(s) in directive: foo "],
      # The first in the template, whichever kind of comment it is in.
      "<% foo # rbymtnts:unknown\n%>\n<%# rbymtnts:enable foo %>" => [1, "Unknown rbymtnts directive 'unknown'"],
      "<%# rbymtnts:enable foo %>\n<% foo # rbymtnts:unknown\n%>" => [1, "Unknown mutator(s) in directive: foo "]
    }.each do |template, (line, message)|
      error = assert_raises(Rbymtnts::DirectiveError, template) { Rbymtnts::CommentDirectives.parse(template, file_path: "app/a.html.erb") }
      assert_match(/\Aapp\/a\.html\.erb:#{line}: .*#{Regexp.escape(message)}/, error.message, template)
    end
  end

  def test_reports_a_syntax_error_that_no_misplaced_directive_is_in
    [
      "<% if a # note %>b<% end %>",
      "<% if a %>\n<%# rbymtnts:unknown %>",
      "<% if a # rbymtnts:disable\n%>"
    ].each do |template|
      error = assert_raises(Rbymtnts::ExecutionError, template) { Rbymtnts::CommentDirectives.parse(template, file_path: "app/a.html.erb") }
      assert_match(/\AFailed to parse app\/a\.html\.erb: line \d+: /, error.message)
    end
  end

  def test_directives_change_neither_the_mutations_nor_the_lines_after_them
    lines = ["<ul>", "<% xs.each do |x| %>", "  <li><%= x ? 1 : foo(x, 2) %></li>", "<% end %>", "<%= bar do %>", "  a", "<% end %>"]
    directive = "<%# rbymtnts:disable %>"
    expected = generate(lines.join("\n")).map { |mutation| [mutation.mutator, mutation.start_line, mutation.end_line, mutation.apply(lines.join("\n"))] }

    refute_empty expected
    [["", directive], [directive, ""]].each do |before, after|
      template = lines.map { |line| before + line + after }.join("\n")
      mutations = generate(template).map { |mutation| [mutation.mutator, mutation.start_line, mutation.end_line, mutation.apply(template).gsub(directive, "")] }
      assert_equal expected, mutations
    end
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

  # Takes the code that the mutators of strings change.
  def assert_strings(expected, template)
    actual = generate(template, "string_literal", "string_interpolation").map(&:original)
    assert_equal expected.sort, actual.sort, template
  end

  # Takes the code whose mutations the directives of the template ignore, and the code of the other mutations.
  def assert_ignored(ignored, active, template, mutators: %w[numeric_literal])
    directives = Rbymtnts::CommentDirectives.parse(template, file_path: "app/a.html.erb")
    actual = generate(template, *mutators).partition { |mutation| directives.ignored?(mutation) }
    assert_equal [ignored, active], actual.map { |mutations| mutations.map(&:original) }, template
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
