# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    module RailsOptionMutation
      include CollectionLiteral

      ON_KEY = "on"
      ON_REPLACEMENTS = {
        "create" => "update",
        "update" => "create"
      }.freeze

      private

      def mutate_call_options(call, removable_keys:, key_replacements: nil, replace_on: false, context_node: call)
        last_argument = (call.arguments&.arguments || []).last
        mutations = case last_argument
        when Prism::KeywordHashNode
          mutate_keyword_options(call, last_argument.elements, removable_keys, key_replacements, replace_on, context_node)
        when Prism::HashNode
          mutate_hash_options(last_argument, removable_keys, key_replacements, replace_on, context_node: context_node)
        else
          return []
        end
        mutations.concat(yield(last_argument.elements)) if block_given?
        mutations
      end

      def mutate_keyword_options(call, peers, removable_keys, key_replacements, replace_on, context_node)
        list = call_argument_list(call)
        items = list.fetch(0)
        mutate_option_list(items, peers, removable_keys, key_replacements, replace_on) do |mutations, item, shared, index|
          next unless option_removable?(item, context_node) && shared.fetch(index)

          removal = remove_argument(call, list, index)
          mutations << removal if removal
        end
      end

      def mutate_hash_options(hash_node, removable_keys, key_replacements, replace_on, context_node: hash_node)
        elements = hash_node.elements
        mutate_option_list(elements, elements, removable_keys, key_replacements, replace_on) do |mutations, _item, shared, index|
          append_hash_removal(mutations, hash_node, elements, shared, index, context_node)
        end
      end

      def mutate_option_list(items, peers, removable_keys, key_replacements, replace_on)
        shared = implicit_reads_shared(items.map { |item| implicit_parameter_reads(item) })
        mutations = [] #: Array[[Prism::Location, String]]
        items.each_with_index do |item, index|
          next unless item.is_a?(Prism::AssocNode)

          append_option_mutations(mutations, item, peers, removable_keys, key_replacements, replace_on) do
            yield(mutations, item, shared, index)
          end
        end
        mutations
      end

      def append_hash_removal(mutations, hash_node, elements, shared, index, context_node)
        return unless option_removable?(elements.fetch(index), context_node)

        if elements.size == 1
          mutations.concat(emptying(hash_node, context_node: context_node))
        elsif shared.fetch(index)
          removal = comma_removal(hash_node.location, elements, index, hash_node.closing_loc)
          mutations << removal if removal
        end
      end

      def append_option_mutations(mutations, item, peers, removable_keys, key_replacements, replace_on)
        key = item.key
        return unless key.is_a?(Prism::SymbolNode)

        value = unwrap_parentheses(item.value)
        return if value.is_a?(Prism::NilNode)

        key_name = key.unescaped
        yield if removable_keys.include?(key_name)
        append_key_replacement(mutations, item, key, peers, key_replacements&.[](key_name))
        append_on_replacement(mutations, key_name, value) if replace_on
      end

      def append_key_replacement(mutations, item, key, peers, target_key)
        return unless target_key && !has_symbol_key?(peers, target_key)

        mutations << replace_option_key(item, key, target_key)
      end

      def append_on_replacement(mutations, key_name, value)
        return unless key_name == ON_KEY && value.is_a?(Prism::SymbolNode)

        target_on = ON_REPLACEMENTS[value.unescaped]
        mutations << replace_symbol(value, target_on) if target_on
      end

      def replace_option_key(item, key, target_key)
        return replace_symbol(key, target_key) unless item.value.is_a?(Prism::ImplicitNode)

        location = item.location
        next_byte = slice(location, location.end_offset, location.end_offset + 1).b
        suffix = SymbolLiteral::FUSING_BYTE.match?(next_byte) ? " " : ""
        [location, "#{target_key}: #{key.unescaped}#{suffix}"]
      end

      def replace_symbol(symbol_node, target)
        location = symbol_node.location
        opening = slice(location, location.start_offset, symbol_node.value_loc.start_offset)
        closing = symbol_node.closing_loc&.slice
        [location, "#{opening}#{target}#{closing}"]
      end

      def has_symbol_key?(elements, expected)
        elements.any? do |element|
          next false unless element.is_a?(Prism::AssocNode)

          key = element.key
          key.is_a?(Prism::SymbolNode) && key.unescaped == expected
        end
      end

      def option_removable?(item, context_node)
        removable?(item, context_node) && !defines_method?(item)
      end

      def defines_method?(root)
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          return true if current.is_a?(Prism::DefNode)

          stack.concat(current.compact_child_nodes)
        end
        false
      end
    end
  end
end
