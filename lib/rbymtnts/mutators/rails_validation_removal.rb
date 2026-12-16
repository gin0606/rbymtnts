# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsValidationRemoval
      include ClassDeclaration

      NAME = "rails_validation_removal"
      # The validation class methods of ActiveModel::Validations and ActiveRecord::Validations
      # in Rails 8.1 (validates_size_of is an alias of validates_length_of).
      TARGET_NAMES = %i[
        validates validates! validate validates_with validates_each validates_associated
        validates_absence_of validates_acceptance_of validates_comparison_of validates_confirmation_of
        validates_exclusion_of validates_format_of validates_inclusion_of validates_length_of
        validates_size_of validates_numericality_of validates_presence_of validates_uniqueness_of
      ].freeze

      def name
        NAME
      end

      def mutate(node)
        mutations = [] #: Array[[Prism::Location, String]]
        model_declaration_statements(node).each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && validation_call?(stmt)
          next if heredoc_body_outside?(stmt) || after_heredoc_opener?(stmt)

          definition = sole_def_argument(stmt)
          if definition
            mutations << modifier_removal(stmt, definition)
          elsif !defines_method_or_local?(stmt)
            mutations << [stmt.location, ""]
          end
        end
        mutations
      end

      private

      # Rails rejects these calls without an attribute or validator, and `validate` without a
      # method or a block registers nothing, so other shapes are same-name DSLs or no-ops. Rails
      # takes a trailing hash, braced or not, as the options.
      def validation_call?(call)
        return false unless call.receiver.nil?
        return false unless TARGET_NAMES.include?(call.name)
        return true if call.name == :validate && !call.block.nil?

        case (call.arguments&.arguments || []).reject { |argument| argument.is_a?(Prism::KeywordHashNode) }
        in [] | [Prism::HashNode] then false
        else true
        end
      end

      # Returns the only argument when it is a method definition, possibly in parentheses.
      def sole_def_argument(call)
        case call.arguments&.arguments
        in [argument] if unwrap_parentheses(argument).is_a?(Prism::DefNode) then argument
        else nil
        end
      end

      # `validate def check ... end` defines the method that other code may call, so only the
      # registration is removed and the definition is kept. With parentheses around the arguments
      # or a block the rest of the call is left unbalanced, so the Generator's syntax check drops
      # the mutation.
      def modifier_removal(call, argument)
        location = call.location
        [location.copy(length: argument.location.start_offset - location.start_offset), ""]
      end

      # Removing a method definition, or a local variable of the class body that later code reads,
      # would break that code (the reads would turn into method calls). Other side effects of the
      # arguments are removed with the declaration, as with the other removal mutators. A local
      # written inside blocks or lambdas belongs to the class body when its depth reaches past
      # them. The bodies of classes, modules and singleton classes are scopes of their own (a nil
      # nesting) for locals, but their definitions count, and their names, superclasses and
      # receivers are evaluated in the class body.
      def defines_method_or_local?(call)
        stack = (call.arguments&.arguments || []).map { |argument| [argument, 0] } #: Array[[Prism::Node?, Integer?]]
        block = call.block
        stack << [block, 0] if block.is_a?(Prism::BlockArgumentNode)
        while (entry = stack.pop)
          current, nesting = entry
          case current
          when nil
            next
          when Prism::DefNode
            return true
          when Prism::LocalVariableWriteNode, Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode,
               Prism::LocalVariableOrWriteNode, Prism::LocalVariableTargetNode
            return true if nesting && current.depth >= nesting
          when Prism::ClassNode
            stack.push([current.constant_path, nesting], [current.superclass, nesting], [current.body, nil])
            next
          when Prism::ModuleNode
            stack.push([current.constant_path, nesting], [current.body, nil])
            next
          when Prism::SingletonClassNode
            stack.push([current.expression, nesting], [current.body, nil])
            next
          end

          inner = (nesting && (current.is_a?(Prism::BlockNode) || current.is_a?(Prism::LambdaNode))) ? nesting + 1 : nesting
          current.compact_child_nodes.each { |child| stack << [child, inner] }
        end
        false
      end

      # A heredoc body follows the line that opens it, so removing a call whose heredoc ends
      # after the call itself would leave the body behind.
      def heredoc_body_outside?(call)
        end_offset = call.location.end_offset
        stack = [call] #: Array[Prism::Node]
        while (current = stack.pop)
          case current
          when Prism::StringNode, Prism::InterpolatedStringNode, Prism::XStringNode, Prism::InterpolatedXStringNode
            closing = current.closing_loc
            return true if heredoc_node?(current) && closing && closing.end_offset > end_offset # rbymtnts:disable comparison -- a heredoc terminator line never ends exactly where a call ends
          end
          stack.concat(current.compact_child_nodes)
        end
        false
      end

      # A heredoc opened earlier on the call's first line has its body inside a multi-line call,
      # so removing the call would also remove that body.
      def after_heredoc_opener?(call)
        location = call.location
        return false if location.start_line == location.end_line

        prefix = location.copy(start_offset: location.start_offset - location.start_column, length: location.start_column)
        prefix.slice.b.include?("<<".b)
      end
    end
  end
end
