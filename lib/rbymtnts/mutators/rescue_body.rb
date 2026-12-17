# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Replaces the body of each `rescue` clause, and the fallback of each `rescue` modifier, with `nil`
    # one at a time: the exception is still caught, but what handles it (a fallback value, logging, a
    # `raise`, `retry` or `return`) is gone. The exception classes, the exception variable, the other
    # clauses, `else` and `ensure` stay. A body that is empty or only `nil` already gives `nil`.
    #
    # It mutates the bodies when given the node that starts their scope of local variables (the program,
    # a method, block, lambda, class, module or singleton class), so that it can tell whether a local
    # variable a body assigns is defined before it, or read after it before being defined again.
    class RescueBody
      include LayoutKeeping

      NAME = "rescue_body"

      def name
        NAME
      end

      def mutate(node)
        roots = scope_roots(node)
        nodes = roots.flat_map { |root| scope_nodes(root) }
        scope = [
          definitions(nodes),
          reads(roots),
          roots.flat_map { |root| implicit_parameter_reads(root) }.tally
        ] #: scope
        mutations = nodes.filter_map do |current|
          case current
          when Prism::RescueNode
            clause_to_nil(current, scope)
          when Prism::RescueModifierNode
            fallback_to_nil(current, scope)
          end
        end
        mutations.sort_by { |location, _| location.start_offset }
      end

      private

      # The parts of a node evaluated in the scope of local variables it starts.
      def scope_roots(node)
        case node
        when Prism::ProgramNode
          [node.statements]
        when Prism::DefNode, Prism::BlockNode, Prism::LambdaNode
          [node.parameters, node.body].compact
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          [node.body].compact
        else
          []
        end
      end

      # Where each local variable of the scope is defined, by a parameter or an assignment, in source order.
      def definitions(nodes)
        definitions = {} #: Hash[Symbol, Array[Integer]]
        nodes.each do |node|
          name = defined_name(node)
          (definitions[name] ||= []) << node.location.start_offset if name
        end
        definitions.transform_values(&:sort)
      end

      def defined_name(node)
        case node
        when Prism::RequiredParameterNode, Prism::OptionalParameterNode, Prism::RestParameterNode,
             Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode, Prism::KeywordRestParameterNode,
             Prism::BlockParameterNode, Prism::BlockLocalVariableNode
          node.name
        else
          local_definition(node)&.name
        end
      end

      def local_definition(node)
        case node
        when Prism::LocalVariableWriteNode, Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode,
             Prism::LocalVariableOrWriteNode, Prism::LocalVariableTargetNode
          node
        end
      end

      # Where each local variable is read in the scope, including its blocks and lambdas, which see its
      # local variables. A block's own variable of the same name counts too, which only skips mutations.
      def reads(roots)
        reads = {} #: Hash[Symbol, Array[Integer]]
        stack = roots.dup
        while (current = stack.pop)
          case current
          when Prism::LocalVariableReadNode
            (reads[current.name] ||= []) << current.location.start_offset
          # The bodies of methods, classes and modules have local variables of their own.
          when Prism::DefNode
            stack.concat([current.receiver].compact)
            next
          when Prism::ClassNode
            stack.concat([current.constant_path, current.superclass].compact)
            next
          when Prism::ModuleNode
            stack << current.constant_path
            next
          when Prism::SingletonClassNode
            stack << current.expression
            next
          end
          stack.concat(current.compact_child_nodes)
        end
        reads
      end

      # Replaces the statements of the clause with `nil`, keeping the line breaks and comments between them.
      def clause_to_nil(clause, scope)
        statements = clause.statements
        return nil if statements.nil? || nil_only?(statements.body) || !removable?(statements, scope)

        keep_layout(statements.location, statements.body.map(&:location), "nil")
      end

      # Replaces the expression after `rescue` with `nil`. The line breaks in it go before `nil`, where the
      # expression may continue after `rescue`: after `nil`, they would end it, and what follows on its last
      # line (another `rescue`, an `if` or `and`) would start a statement of its own.
      def fallback_to_nil(modifier, scope)
        fallback = modifier.rescue_expression
        return nil if nil_only?([fallback]) || !removable?(fallback, scope)

        location = fallback.location
        [location, source_text(location, line_breaks(location) + "nil")]
      end

      def nil_only?(statements)
        statements.all? { |statement| statement.is_a?(Prism::NilNode) }
      end

      # Whether the bytes can go without taking a heredoc body with them, leaving later reads of a local
      # variable they define first to become method calls, or changing the parameters of the enclosing
      # block by removing the only reads in it of one of its implicit parameters.
      def removable?(node, scope)
        return false unless heredoc_free?(node)

        definitions, reads, implicit_reads = scope
        location = node.location
        defines_read_local = scope_nodes(node).any? do |current|
          definition = local_definition(current)
          next false unless definition && definition.depth == 0

          read_without_definition?(location, definitions.fetch(definition.name), reads.fetch(definition.name, []))
        end
        return false if defines_read_local

        implicit_parameter_reads(node).tally.all? { |parameter, count| implicit_reads.fetch(parameter) > count }
      end

      # Whether, without the code at location, a read of a local variable it defines first would come
      # before any other definition of it, and so call a method instead.
      def read_without_definition?(location, definitions, reads)
        return false if definitions.fetch(0) < location.start_offset

        end_offset = location.end_offset
        later_definition = definitions.find { |offset| offset >= end_offset }
        reads.any? { |offset| offset >= end_offset && (later_definition.nil? || offset < later_definition) }
      end
    end
  end
end
