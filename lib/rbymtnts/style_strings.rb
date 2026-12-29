# frozen_string_literal: true

require "prism"

module Rbymtnts
  # Finds the strings in Ruby that are part of the value of a `class` or `style` attribute.
  class StyleStrings
    KEY = /\A(?:class|style|classes)\z|[_-]class(?:es)?\z/n
    DATA_KEY = /\A(?:data\z|data-)/n
    JOINING_METHODS = %i[join compact compact_blank + << concat].freeze
    CLASS_METHODS = %i[class_names token_list].freeze

    # Takes the program and the nodes whose value goes into such an attribute in the HTML.
    def initialize(root, values)
      @locations = Set.new #: Set[[Integer, Integer]]
      values.each { |node| add_value(node) }
      find_keys(root)
    end

    # Whether the location is that of one of the strings or of an interpolation in it.
    def at?(location)
      @locations.include?([location.start_offset, location.end_offset])
    end

    private

    def find_keys(root)
      stack = [root] #: Array[Prism::Node]
      while (node = stack.pop)
        if node.is_a?(Prism::AssocNode)
          name = key_name(node.key)
          next if name.match?(DATA_KEY)

          add_value(node.value) if name.match?(KEY)
        end
        stack.concat(node.compact_child_nodes) unless node.is_a?(Prism::HashPatternNode)
      end
    end

    # Has a NUL for every interpolation.
    def key_name(key)
      case key
      when Prism::SymbolNode, Prism::StringNode then key.unescaped.b
      when Prism::InterpolatedSymbolNode, Prism::InterpolatedStringNode then key.parts.map { |part| key_name(part) }.join
      else "\0"
      end
    end

    # Follows the value to the strings that it is made of.
    def add_value(value)
      stack = [value] #: Array[Prism::Node?]
      until stack.empty?
        node = stack.pop
        case node
        when Prism::StringNode
          add(node)
        when Prism::InterpolatedStringNode
          [node, *node.parts].each { |part| add(part) }
          stack.concat(node.parts)
        else
          stack.concat(parts_of_value(node))
        end
      end
    end

    def add(node)
      @locations << [node.location.start_offset, node.location.end_offset]
    end

    # The nodes that the value of the node comes from, if that is clear.
    def parts_of_value(node)
      case node
      when Prism::ParenthesesNode then [node.body]
      when Prism::StatementsNode then [node.body.last]
      when Prism::EmbeddedStatementsNode, Prism::ElseNode, Prism::WhenNode, Prism::InNode then [node.statements]
      when Prism::IfNode then [node.statements, node.subsequent]
      when Prism::UnlessNode then [node.statements, node.else_clause]
      when Prism::CaseNode, Prism::CaseMatchNode then [*node.conditions, node.else_clause]
      when Prism::OrNode then [node.left, node.right]
      when Prism::AndNode then [node.right]
      when Prism::ArrayNode then node.elements
      when Prism::InterpolatedSymbolNode then node.parts
      when Prism::SplatNode then [node.expression]
      when Prism::HashNode, Prism::KeywordHashNode then node.elements
      when Prism::AssocNode then [node.key]
      when Prism::CallNode then parts_of_call(node)
      else []
      end
    end

    def parts_of_call(call)
      arguments = call.arguments&.arguments || []
      return arguments if CLASS_METHODS.include?(call.name)
      return [] if call.name == :join && arguments.size > 1 # Not of an array, but such as `File.join`.

      (call.receiver && JOINING_METHODS.include?(call.name)) ? [call.receiver, *arguments] : []
    end
  end
end
