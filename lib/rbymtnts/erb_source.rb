# frozen_string_literal: true

require "prism"

module Rbymtnts
  # An ERB template. Its Ruby is parsed in place, with the HTML around it replaced by filler of the same
  # size, so an edit of the Ruby is an edit of the template.
  class ErbSource < SourceFile
    # Wraps the Ruby in a method, since some mutators only look inside one and `yield` is an error outside
    # one. The 0 keeps the last statement of the template from being taken for a return value.
    HEAD = "def _;".b
    TAIL = "\n0\nend".b
    # A blank to Ruby, but one that code does not use, so that it tells HTML from code.
    FILLER = "\v".b
    # Stands for HTML in the place of a `%>`, so that a branch with nothing but HTML is not empty.
    HTML_STATEMENT = ";0".b
    # Filler in a replacement is HTML that would be lost, and `<%` is not code. keeps_tag? finds `%>`.
    UNWRITABLE = /\v|<%/n
    # How Action View finds the outputs that it compiles without parentheses.
    BLOCK_START = /(?:[\s)]do|\{)(?:\s*\|[^|]*\|)?\s*\z/n
    # Those that may remove a tag's code up to that of another tag, with the HTML between them.
    CROSSING_MUTATORS = [
      Mutators::StatementRemoval::NAME, Mutators::LogicalSideRemoval::NAME, Mutators::ErbOutputRemoval::NAME
    ].freeze

    def initialize(bytes, file_path:)
      super(bytes)
      @tags = ErbTags.new(bytes)
      @ruby = ruby_only
      @parse_result = parse_template(file_path)
      @split_parts = split_parts
      @outputs = outputs
      @unwrapped_outputs = @outputs.to_set { |statement| range_of(unwrap(statement).location) }
    end

    def root
      @parse_result.value
    end

    def encoding
      Encoding::UTF_8
    end

    def erb_template
      self
    end

    # Whether the statement is all that a `<%= %>` prints.
    def output?(statement)
      @outputs.include?(statement)
    end

    # From the end of the tag with the start of the block to the start of the tag with its end. nil if both
    # are in one tag or nothing is between them. A comment at the end of either tag would hide the code after
    # it: Rails only adds a line break after `<% end # foo %>` if the tag is alone on its line.
    def block_content(block)
      first = @tags.holding(offset_in_file(block.opening_loc))
      last = @tags.holding(offset_in_file(block.closing_loc))
      return nil unless first && last && first != last
      return nil if ends_with_comment?(first) || ends_with_comment?(last)

      start_offset = first.end_offset
      end_offset = last.start_offset
      return nil if @tags.blank?(start_offset...end_offset)

      block.location.copy(start_offset: start_offset + HEAD.bytesize, length: end_offset - start_offset)
    end

    # The method around the Ruby is not in the template.
    def method_scope(_name)
      nil
    end

    def edit(mutator_name, location, replacement)
      start_offset = offset_in_file(location)
      end_offset = start_offset + location.length
      # What block_content gives is made of whole tags.
      return build_edit(start_offset, end_offset, replacement) if mutator_name == Mutators::ErbBlockBody::NAME

      first = @tags.holding(start_offset)
      last = @tags.holding(end_offset)
      return nil unless first && last
      return nil unless first == last || CROSSING_MUTATORS.include?(mutator_name)
      return nil if first != last && ends_with_comment?(last)
      return nil if mutator_name == Mutators::ErbOutputRemoval::NAME && !blank_without?(start_offset...end_offset, first, last)
      return nil if @split_parts[mutator_name]&.include?(start_offset)
      return nil if mutator_name == Mutators::StatementRemoval::NAME && @unwrapped_outputs.include?(range_of(location))
      return nil if replacement.b.match?(UNWRITABLE)

      edit = build_edit(start_offset, end_offset, replacement)
      edit if edit && keeps_tag?(edit, first, last)
    end

    def syntax_valid?(edit)
      ruby = Mutation.replace_bytes(@ruby, edit.start_offset, edit.end_offset, edit.replacement)
      Prism.parse_success?(HEAD + ruby + TAIL, version: Generator::PRISM_VERSION)
    end

    # Directives in templates are not supported.
    def comments
      []
    end

    def heredocs
      []
    end

    def non_code_lines
      Set.new
    end

    private

    def ruby_only
      ruby = bytes.gsub(/[^\r\n]/n, FILLER)
      @tags.each do |tag|
        code = bytes.byteslice(tag.code_range).to_s
        ruby[tag.code_range] = code
        ruby[tag.start_offset] = ";" unless code.match?(/\A\s*#/n)
      end
      @tags.followed_by_html.each { |tag| ruby[tag.closing_range] = HTML_STATEMENT }
      ruby
    end

    # An extra `end` in the template can close the method early and still leave valid Ruby.
    def parse_template(file_path)
      parse_result = parse_ruby(HEAD + @ruby + TAIL)
      return parse_result if parse_result.success? && parse_result.value.statements.body.one?

      # The errors without the method are about the template alone.
      errors = parse_ruby(@ruby).errors.reject { |error| error.type == :invalid_yield }
      raise syntax_error(errors.empty? ? parse_result.errors : errors, file_path)
    end

    # The comment would move into the first tag, where it can hide what the engine puts after the code.
    # `<%= foo do %>a<% end # b %>` is valid in Rails, but `<%=  # b %>` is not.
    def ends_with_comment?(tag)
      @parse_result.comments.any? do |comment|
        start_offset = offset_in_file(comment.location)
        @tags.holding(start_offset) == tag && @tags.holding(start_offset + comment.location.length) != tag
      end
    end

    # Whether Rails can compile the output tag without the range. It cannot if code follows, as in
    # `<%= ; end %>`, or if a comment that stays looks like the start of a block.
    def blank_without?(range, first, last)
      before = bytes.byteslice(first.code_start...range.begin).to_s
      after = bytes.byteslice(range.end...last.code_end).to_s
      !after.match?(Mutators::ErbContext::CODE) && !(before + after).match?(BLOCK_START)
    end

    # StatementRemoval removes a statement in parentheses without them.
    def unwrap(statement)
      return statement unless statement.is_a?(Prism::ParenthesesNode)

      statements = statement.body
      return statement unless statements.is_a?(Prism::StatementsNode) && statements.body.one?

      unwrap(statements.body.fetch(0))
    end

    def range_of(location)
      [location.start_offset, location.end_offset]
    end

    # The first statements of output tags, unless another follows in the tag where they end.
    def outputs
      by_tag = statements_by_tag
      outputs = Set.new.compare_by_identity #: Set[Prism::Node]
      by_tag.each do |tag, statements|
        next unless tag.output?

        statement = statements.min_by { |node| node.location.start_offset } #: Prism::Node
        end_offset = statement.location.end_offset
        last_tag = @tags.holding(end_offset - HEAD.bytesize)
        followed = by_tag.fetch(last_tag, []).any? { |other| other.location.start_offset >= end_offset }
        outputs << statement unless followed
      end
      outputs
    end

    # The outermost of the statements that start in each tag.
    def statements_by_tag
      statements = {} #: Hash[ErbTags::Tag, Array[Prism::Node]]
      stack = [[root, nil]] #: Array[[Prism::Node, ErbTags::Tag?]]
      while (entry = stack.pop)
        node, outer_tag = entry
        node.compact_child_nodes.each do |child|
          tag = node.is_a?(Prism::StatementsNode) ? @tags.holding(offset_in_file(child.location)) : outer_tag
          (statements[tag] ||= []) << child if tag && tag != outer_tag
          stack << [child, tag]
        end
      end
      statements
    end

    # Whether the tags that the edit touches are now one tag of the same kind that ends in the same place.
    # `<%x%>` without x is a literal `<%`, and `<%0%>` with -1 is `<%-1%>`.
    def keeps_tag?(edit, first, last)
      tag = ErbTags.read(edit.mutated_bytes, first.start_offset)
      growth = edit.mutated_bytes.bytesize - bytes.bytesize
      !tag.nil? && tag.kind == first.kind && tag.code_end == last.code_end + growth
    end

    # Where the block bodies, clauses and clause bodies that are not in a single tag start, by the names of
    # the mutators that replace such a part as a whole.
    def split_parts
      blocks = Set.new #: Set[Integer]
      whens = Set.new #: Set[Integer]
      rescues = Set.new #: Set[Integer]
      stack = [root] #: Array[Prism::Node]
      while (node = stack.pop)
        case node
        when Prism::BlockNode, Prism::LambdaNode
          # Not the start of the body, which for one with a rescue is that of the `do`.
          first = node.body&.compact_child_nodes&.first
          blocks << offset_in_file(first.location) if first && !in_one_tag?(node.opening_loc, node.closing_loc)
        when Prism::CaseNode
          whens.merge(split_clauses(node.conditions, node.else_clause&.location || node.end_keyword_loc))
        when Prism::BeginNode
          following = node.else_clause || node.ensure_clause
          rescues.merge(split_clauses(rescue_clauses(node), following&.location || node.end_keyword_loc))
        end
        stack.concat(node.compact_child_nodes)
      end

      {
        Mutators::BlockBody::NAME => blocks,
        Mutators::CaseBranch::NAME => whens,
        Mutators::RescueBody::NAME => rescues,
        Mutators::RescueClauseRemoval::NAME => rescues
      }
    end

    # Takes the clauses in order and the location of what follows the last one.
    def split_clauses(clauses, following)
      split = clauses.reject.with_index { |clause, index| in_one_tag?(clause.location, clauses[index + 1]&.location || following) }
      split.flat_map { |clause| [clause, clause.statements].compact }.map { |part| offset_in_file(part.location) }
    end

    def rescue_clauses(begin_node)
      clauses = [] #: Array[Prism::RescueNode]
      clause = begin_node.rescue_clause
      while clause
        clauses << clause
        clause = clause.subsequent
      end
      clauses
    end

    # Whether both locations start in the same tag.
    def in_one_tag?(from, to)
      !to.nil? && @tags.holding(offset_in_file(from)) == @tags.holding(offset_in_file(to)) # rbymtnts:disable logical_side_removal -- Steep type narrowing (valid Ruby always has the end keyword)
    end

    def offset_in_file(location)
      location.start_offset - HEAD.bytesize
    end
  end
end
