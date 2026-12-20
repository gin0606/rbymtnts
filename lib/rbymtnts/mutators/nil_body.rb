# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module NilBody
      TRAILING_SEPARATOR = /(?:\r?\n[ \t]*|[ \t]*;[ \t]*|[ \t]+)\z/

      private

      def nil_only_body?(root, allow_return:)
        stack = [root] #: Array[Prism::Node]
        while (node = stack.pop)
          case node
          when Prism::NilNode
            next
          when Prism::StatementsNode
            stack.concat(node.body)
          when Prism::ParenthesesNode
            body = node.body
            stack << body if body
          when Prism::ReturnNode
            return false unless allow_return && push_exit_nil_target(node, stack)
          when Prism::NextNode
            return false unless push_exit_nil_target(node, stack)
          when Prism::BeginNode
            push_begin_nil_targets(node, stack)
          else
            return false
          end
        end
        true
      end

      def push_exit_nil_target(exit_node, stack)
        arguments = exit_node.arguments
        return true if arguments.nil?
        return false unless arguments.arguments.size == 1

        arg = arguments.arguments.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        return false if arg.nil? || arg.is_a?(Prism::SplatNode) # rbymtnts:disable conditional, logical, logical_side_removal -- SplatNode is already rejected by nil_only_body?

        stack << arg
        true
      end

      def push_begin_nil_targets(begin_node, stack)
        stmts = begin_node.statements
        stack << stmts if stmts
        else_stmts = begin_node.else_clause&.statements
        stack << else_stmts if else_stmts
        ensure_stmts = begin_node.ensure_clause&.statements
        stack << ensure_stmts if ensure_stmts
      end

      def body_nil_span(owner_node, body, closing_loc)
        case body
        when Prism::StatementsNode
          statements_nil_span(owner_node, body, closing_loc)
        when Prism::BeginNode
          implicit_begin_span(body)
        end
      end

      def statements_nil_span(owner_node, body, closing_loc)
        start_offset = body.location.start_offset
        end_offset = body.location.end_offset

        max_heredoc_end = max_heredoc_closing_offset(body)
        return nil if max_heredoc_end == :unclosed # rbymtnts:disable conditional -- unclosed heredoc is unreachable on valid AST

        if max_heredoc_end.is_a?(Integer) && max_heredoc_end > end_offset # rbymtnts:disable comparison -- heredoc closing offset never equals body end_offset
          return nil unless closing_loc && max_heredoc_end <= closing_loc.start_offset

          end_offset = trim_trailing_line_break(owner_node, max_heredoc_end)
        end

        if end_offset == body.location.end_offset # rbymtnts:disable conditional -- fast path equivalent to location.copy
          body.location
        else
          body.location.copy(start_offset: start_offset, length: end_offset - start_offset)
        end
      end

      def implicit_begin_span(body)
        end_keyword_loc = body.end_keyword_loc
        return nil if end_keyword_loc.nil? # rbymtnts:disable conditional -- implicit BeginNode inside def/block always has end_keyword_loc

        children = [body.statements, body.rescue_clause, body.ensure_clause].compact
        return nil if children.empty? # rbymtnts:disable conditional -- implicit BeginNode always has at least one clause

        start_offset = children.map { |child| child.location.start_offset }.min
        end_kw_start = end_keyword_loc.start_offset
        return nil if start_offset.nil? || start_offset >= end_kw_start # rbymtnts:disable conditional, logical, logical_side_removal, comparison -- defensive guard (non-empty children always start before end_keyword_loc)

        max_heredoc_end = max_heredoc_closing_offset(body)
        return nil if max_heredoc_end == :unclosed # rbymtnts:disable conditional -- unclosed heredoc is unreachable on valid AST
        return nil if max_heredoc_end.is_a?(Integer) && max_heredoc_end > end_kw_start

        rel_start = start_offset - body.location.start_offset
        span_bytes = body.slice.b.byteslice(rel_start, end_kw_start - start_offset) || "".b # rbymtnts:disable logical_side_removal -- Steep type narrowing (valid offset range never returns nil)
        trailing = span_bytes[TRAILING_SEPARATOR]
        trimmed_end = trailing ? end_kw_start - trailing.bytesize : end_kw_start
        body.location.copy(start_offset: start_offset, length: trimmed_end - start_offset)
      end

      def max_heredoc_closing_offset(root)
        max_end = nil #: Integer?
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          locs = heredoc_locations(current)
          return :unclosed if locs == :unclosed # rbymtnts:disable conditional -- unclosed heredoc is unreachable on valid AST
          if locs.is_a?(Array)
            closing_end = locs[1].end_offset
            max_end = closing_end if max_end.nil? || closing_end > max_end # rbymtnts:disable comparison -- assigning equal max_end is equivalent
          end

          stack.concat(current.compact_child_nodes)
        end
        max_end
      end

      def heredoc_locations(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          return nil if opening.nil? || !opening.slice.start_with?("<<")

          closing = node.closing_loc
          return :unclosed if closing.nil? # rbymtnts:disable conditional -- unclosed heredoc is unreachable on valid AST

          [opening, closing]
        end
      end

      def trim_trailing_line_break(owner_node, end_offset)
        owner_start = owner_node.location.start_offset
        slice = owner_node.slice.b.byteslice(0, end_offset - owner_start) || "".b # rbymtnts:disable logical_side_removal -- Steep type narrowing (valid offset range never returns nil)
        if slice.end_with?("\r\n".b)
          end_offset - 2
        elsif slice.end_with?("\n".b) # rbymtnts:disable conditional, string_literal -- heredoc before closing token always ends with line break
          end_offset - 1
        else
          end_offset
        end
      end
    end
  end
end
