# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Removes the `when` clauses of a `case` with two or more of them one at a time, and the conditions
    # of a `when` with two or more of them one at a time. A `case` needs a `when`, so the body of a
    # single clause is replaced with `nil` instead: a value that matches it then gives `nil` rather than
    # reaching `else`. `else` is kept, and `case`/`in` is another node and is not mutated.
    class CaseBranch
      include ArgumentList
      include LayoutKeeping

      NAME = "case_branch"
      LITERALS = [
        Prism::IntegerNode, Prism::FloatNode, Prism::RationalNode, Prism::ImaginaryNode, Prism::StringNode,
        Prism::SymbolNode, Prism::NilNode, Prism::TrueNode, Prism::FalseNode
      ].freeze

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::CaseNode)

        clauses = node.conditions.grep(Prism::WhenNode)
        # When else (or its absence) gives nil, a value matching one of the clauses at the end that give nil
        # gives nil whether the clause or its condition is there or not. Removing them could still be
        # detected through the conditions it skips or newly reaches, unless those are literals.
        if nil_body?(node.else_clause&.statements)
          clauses = clauses.take(clauses.rindex { |clause| !undetectable?(clause) }&.succ || 0)
        end
        reads = implicit_parameter_reads(node).tally
        # In source order: a clause starts before its conditions, and a body comes after them.
        if node.conditions.size > 1
          clauses.flat_map { |clause| [clause_removal(clause, reads), *condition_removals(clause, reads)].compact }
        else
          clauses.flat_map { |clause| [*condition_removals(clause, reads), body_to_nil(clause, reads)].compact }
        end
      end

      private

      # Removes the clause, keeping the line breaks and comments in it, so the lines after it do not move.
      def clause_removal(clause, reads)
        return nil unless removable?(clause, reads)

        parts = [clause.keyword_loc, *clause.conditions.map(&:location), clause.then_keyword_loc]
        parts.concat(clause.statements&.body&.map(&:location) || [])
        keep_layout(clause.location, parts.compact, "")
      end

      # Replaces the statements of the only clause with `nil`, keeping the line breaks and comments
      # between them. An empty body is already `nil`.
      def body_to_nil(clause, reads)
        statements = clause.statements
        return nil if statements.nil? || !removable?(statements, reads)

        keep_layout(clause.location, statements.body.map(&:location), "nil")
      end

      def condition_removals(clause, reads)
        conditions = clause.conditions
        return [] if conditions.size < 2

        location = clause.location
        # Conditions are never wrapped in parentheses, so no name or closing is given.
        list = [conditions, nil, nil] #: ArgumentList::list
        conditions.each_with_index.filter_map do |condition, index|
          next unless removable?(condition, reads)

          following = conditions[index + 1]
          if following
            removal_with_following_comma(location, list, condition.location, following.location.start_offset)
          else
            last_condition_removal(location, conditions.fetch(index - 1).location, condition.location)
          end
        end
      end

      # Removes the last condition with the comma before it. A comma left at the end of a line would
      # make the next line, the clause's body, another condition, so the comma goes even when the
      # condition is on a line of its own; the line breaks and comments in between stay.
      def last_condition_removal(location, previous, item)
        gap = slice(location, previous.end_offset, item.start_offset).b
        return nil unless CLAUSE_GAP.match?(gap)
        # The body of a heredoc opened on the previous condition's line lies in the gap, and may consist
        # of what the gap allows (`<<""` ends at an empty line).
        return nil if gap.include?("\n") && heredoc_opened_before?(location, previous.end_offset)

        [span(location, previous.end_offset, item.end_offset), source_text(location, kept_gap(gap) + line_breaks(item))]
      end

      def nil_body?(statements)
        return true if statements.nil?

        statements.body.size == 1 && statements.body.fetch(0).is_a?(Prism::NilNode)
      end

      def undetectable?(clause)
        nil_body?(clause.statements) && clause.conditions.all? { |condition| literal?(condition) }
      end

      # Whether matching against the condition runs no code of the program besides methods of the value
      # matched (such as `==`, `<=>` or `coerce`) and of any object reached from their results, unlike a
      # method call, a constant (which may hold a Proc) or a regular expression (which sets `$~`).
      def literal?(node)
        return [node.left, node.right].compact.all? { |bound| literal?(bound) } if node.is_a?(Prism::RangeNode)

        LITERALS.any? { |type| node.is_a?(type) }
      end

      # Whether the bytes can go without taking a heredoc body with them, leaving later reads of a local
      # variable they define to become method calls, or changing the parameters of the enclosing block
      # by removing the only reads in the case of one of its implicit parameters.
      def removable?(node, reads)
        return false unless heredoc_free?(node) && !declares_local?(node)

        implicit_parameter_reads(node).tally.all? { |parameter, count| reads.fetch(parameter) > count }
      end
    end
  end
end
