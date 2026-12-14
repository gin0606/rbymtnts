# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class MethodBody
      NAME = "method_body"
      TRAILING_SEPARATOR = /(?:\r?\n[ \t]*|[ \t]*;[ \t]*|[ \t]+)\z/

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::DefNode)

        body = node.body
        return [] if body.nil? || nil_only_body?(body)

        case body
        when Prism::StatementsNode
          mutate_statements(node, body)
        when Prism::BeginNode
          mutate_implicit_begin(body)
        else
          []
        end
      end

      private

      def mutate_statements(def_node, body)
        start_offset = body.location.start_offset
        end_offset = body.location.end_offset
        end_keyword_loc = def_node.end_keyword_loc

        max_heredoc_end = max_heredoc_closing_offset(body)
        return [] if max_heredoc_end == :unclosed

        if max_heredoc_end.is_a?(Integer) && max_heredoc_end > end_offset
          return [] unless end_keyword_loc && max_heredoc_end <= end_keyword_loc.start_offset

          end_offset = trim_trailing_line_break(def_node, max_heredoc_end)
        end

        location = if end_offset == body.location.end_offset
          body.location
        else
          body.location.copy(start_offset: start_offset, length: end_offset - start_offset)
        end

        replacement = if !end_keyword_loc.nil? && location.end_offset == end_keyword_loc.start_offset
          "nil; "
        else
          "nil"
        end

        [[location, replacement]]
      end

      def mutate_implicit_begin(body)
        end_keyword_loc = body.end_keyword_loc
        return [] if end_keyword_loc.nil?

        children = [body.statements, body.rescue_clause, body.else_clause, body.ensure_clause].compact
        return [] if children.empty?

        start_offset = children.map { |child| child.location.start_offset }.min
        end_kw_start = end_keyword_loc.start_offset
        return [] if start_offset.nil? || start_offset >= end_kw_start

        max_heredoc_end = max_heredoc_closing_offset(body)
        return [] if max_heredoc_end == :unclosed
        return [] if max_heredoc_end.is_a?(Integer) && max_heredoc_end > end_kw_start

        rel_start = start_offset - body.location.start_offset
        span_bytes = body.slice.b.byteslice(rel_start, end_kw_start - start_offset) || "".b
        trailing = span_bytes[TRAILING_SEPARATOR]

        if trailing && end_kw_start - trailing.bytesize > start_offset
          trimmed_end = end_kw_start - trailing.bytesize
          location = body.location.copy(start_offset: start_offset, length: trimmed_end - start_offset)
          [[location, "nil"]]
        else
          location = body.location.copy(start_offset: start_offset, length: end_kw_start - start_offset)
          [[location, "nil; "]]
        end
      end

      def nil_only_body?(root)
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
            return false unless push_return_nil_target(node, stack)
          when Prism::BeginNode
            push_begin_nil_targets(node, stack)
          else
            return false
          end
        end
        true
      end

      def push_return_nil_target(return_node, stack)
        arguments = return_node.arguments
        return true if arguments.nil?
        return false unless arguments.arguments.size == 1

        arg = arguments.arguments.first
        return false if arg.nil? || arg.is_a?(Prism::SplatNode)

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

      def max_heredoc_closing_offset(root)
        max_end = nil #: Integer?
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          closing_end = heredoc_closing_end(current)
          return :unclosed if closing_end == :unclosed
          if closing_end.is_a?(Integer) && (max_end.nil? || closing_end > max_end)
            max_end = closing_end
          end

          stack.concat(current.compact_child_nodes)
        end
        max_end
      end

      def heredoc_closing_end(node)
        case node
        when Prism::StringNode, Prism::InterpolatedStringNode,
             Prism::XStringNode, Prism::InterpolatedXStringNode
          opening = node.opening_loc
          return nil if opening.nil? || !opening.slice.start_with?("<<")

          closing = node.closing_loc
          closing ? closing.end_offset : :unclosed
        end
      end

      def trim_trailing_line_break(def_node, end_offset)
        def_start = def_node.location.start_offset
        slice = def_node.slice.b.byteslice(0, end_offset - def_start) || "".b
        if slice.end_with?("\r\n".b)
          end_offset - 2
        elsif slice.end_with?("\n".b)
          end_offset - 1
        else
          end_offset
        end
      end
    end
  end
end
