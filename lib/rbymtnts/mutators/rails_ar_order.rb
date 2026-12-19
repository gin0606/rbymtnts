# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    class RailsArOrder
      include HeredocGuard

      NAME = "rails_ar_order"
      TARGET_NAMES = %i[order reorder].freeze
      AREL_MODULE = %i[Arel].freeze
      INTERPOLATION_PLACEHOLDER = "_0"
      DIRECTION_MAP = {
        "asc" => "desc",
        "desc" => "asc",
        "ASC" => "DESC",
        "DESC" => "ASC"
      }.freeze
      SQL_DIRECTION_PATTERN = /\A(?:asc|desc)\z/i
      SQL_TOKEN_PATTERN = /
        --[^\n]*
        | \/\*[\s\S]*?(?:\*\/|\z)
        | '(?:''|\\.|[^'\\])*'?
        | "(?:""|\\.|[^"\\])*"?
        | `(?:``|[^`])*`?
        | \[[^\]]*\]?
        | ((?:[A-Za-z_]|[^\x00-\x7F])(?:[A-Za-z0-9_$]|[^\x00-\x7F])*)
        | ([0-9]+)
        | \S
      /x
      SQL_QUOTED_STARTS = %w[' " ` \[].freeze
      SQL_PREFIX_KEYWORDS = %w[by not and or].freeze

      class SqlWordToken
        attr_reader :text, :part, :start_byte, :end_byte

        def initialize(text:, part:, start_byte:, end_byte:)
          @text = text
          @part = part
          @start_byte = start_byte
          @end_byte = end_byte
        end
      end

      def name
        NAME
      end

      def mutate(node)
        return [] unless node.is_a?(Prism::CallNode)
        return [] unless TARGET_NAMES.include?(node.name) && node.block.nil?

        arguments = node.arguments&.arguments
        return [] if arguments.nil?

        mutations = [] #: Array[[Prism::Location, String]]
        arguments.each do |argument|
          mutations.concat(mutate_order_argument(unwrap_parens(argument)))
        end
        mutations
      end

      private

      def unwrap_parens(node)
        while node.is_a?(Prism::ParenthesesNode)
          body = node.body
          return node unless body.is_a?(Prism::StatementsNode) && body.body.size == 1

          node = body.body.first # rbymtnts:disable method_call -- size == 1 makes first and last identical
        end
        node
      end

      def mutate_order_argument(argument)
        case argument
        when Prism::KeywordHashNode, Prism::HashNode
          mutate_hash_elements(argument)
        when Prism::StringNode, Prism::InterpolatedStringNode
          mutate_sql_string(argument)
        when Prism::CallNode
          mutate_arel_sql_call(argument)
        else
          []
        end
      end

      def mutate_arel_sql_call(call)
        return [] unless call.name == :sql && call.block.nil?
        return [] unless RailsContext.constant_path_segments(call.receiver) == AREL_MODULE

        args = call.arguments&.arguments
        return [] if args.nil? || args.empty?

        first = unwrap_parens(args.fetch(0))
        case first
        when Prism::StringNode, Prism::InterpolatedStringNode
          mutate_sql_string(first)
        else
          []
        end
      end

      def mutate_hash_elements(hash_node)
        mutations = [] #: Array[[Prism::Location, String]]
        hash_node.elements.each do |element|
          next unless element.is_a?(Prism::AssocNode)

          mutations.concat(mutate_hash_value(unwrap_parens(element.value)))
        end
        mutations
      end

      def mutate_hash_value(value)
        case value
        when Prism::SymbolNode
          mutate_direction_symbol(value)
        when Prism::StringNode
          mutate_direction_string(value)
        when Prism::HashNode
          mutate_hash_elements(value)
        else
          []
        end
      end

      def mutate_direction_symbol(node)
        target = DIRECTION_MAP[node.unescaped]
        return [] unless target

        opening = node.opening_loc
        return [] if opening.nil? # rbymtnts:disable conditional -- Steep type narrowing (value SymbolNode always has opening_loc)

        [[node.location, "#{opening.slice}#{target}#{node.closing_loc&.slice}"]]
      end

      def mutate_direction_string(node)
        target = DIRECTION_MAP[node.unescaped]
        return [] if target.nil? || heredoc_node?(node)

        if node.content_loc.slice.b == node.unescaped.b
          return [[node.content_loc, target]]
        end

        opening = node.opening_loc
        closing = node.closing_loc
        return [] unless opening && closing # rbymtnts:disable conditional, logical -- Steep type narrowing (non-heredoc StringNode always has paired delimiters)

        [[node.location, "#{opening.slice}#{target}#{closing.slice}"]]
      end

      def mutate_sql_string(outer_node)
        parts = extract_sql_parts(outer_node)
        string_parts = collect_string_parts(parts)
        first_part = string_parts.first # rbymtnts:disable method_call -- all StringNode parts share the parsed source encoding
        return [] if first_part.nil? || !valid_sql_parts?(string_parts)

        tokens = tokenize_sql_parts(parts, first_part.unescaped.encoding)
        mutations = [] #: Array[[Prism::Location, String]]
        tokens.each_with_index do |token, idx|
          next unless token.is_a?(SqlWordToken)
          next unless sql_direction_token?(tokens, token, idx)

          target = flip_sql_direction(token.text)
          loc = resolve_sql_keyword_location(outer_node, token, target)
          mutations << [loc, target] if loc
        end
        mutations
      end

      def extract_sql_parts(node)
        return [node] if node.is_a?(Prism::StringNode)

        flat = [] #: Array[Prism::Node]
        node.parts.each do |part|
          if part.is_a?(Prism::InterpolatedStringNode)
            flat.concat(extract_sql_parts(part))
          else
            flat << part
          end
        end
        flat
      end

      def collect_string_parts(parts)
        result = [] #: Array[Prism::StringNode]
        parts.each { |part| result << part if part.is_a?(Prism::StringNode) }
        result
      end

      def valid_sql_parts?(string_parts)
        string_parts.all? { |part| part.unescaped.encoding.ascii_compatible? && part.unescaped.valid_encoding? }
      end

      def tokenize_sql_parts(parts, encoding)
        combined, spans = join_sql_parts(parts, encoding)
        tokens = [] #: Array[Symbol | SqlWordToken]
        combined.scan(SQL_TOKEN_PATTERN) do
          match = Regexp.last_match
          next unless match # rbymtnts:disable conditional -- Steep type narrowing (Regexp.last_match is always present inside String#scan)

          token = build_sql_token(match, spans)
          tokens << token if token
        end
        tokens
      end

      def join_sql_parts(parts, encoding)
        combined = String.new(encoding: encoding)
        placeholder = INTERPOLATION_PLACEHOLDER.encode(encoding)
        spans = [] #: Array[[Prism::StringNode, Integer, Integer]]
        parts.each do |part|
          if part.is_a?(Prism::StringNode)
            start_byte = combined.bytesize
            combined << part.unescaped
            spans << [part, start_byte, combined.bytesize]
          else
            combined << placeholder
          end
        end
        [combined, spans]
      end

      def build_sql_token(match, spans)
        text = match[0]
        return nil if text.start_with?("--", "/*")
        return :expr if match[2] || SQL_QUOTED_STARTS.any? { |prefix| text.start_with?(prefix) }

        if match[1]
          b0, b1 = match.byteoffset(0) # rbymtnts:disable numeric_boundary -- group 1 spans the entire match when present
          return :expr unless b0 && b1 # rbymtnts:disable conditional, logical -- Steep type narrowing (group 0 always matches)

          span = spans.find { |_part, s, e| b0 >= s && b1 <= e }
          return span ? SqlWordToken.new(text: text, part: span[0], start_byte: b0 - span[1], end_byte: b1 - span[1]) : :expr
        end

        classify_sql_punctuation(text)
      end

      def classify_sql_punctuation(text)
        case text
        when "," then :comma
        when ")" then :rparen
        else :other
        end
      end

      def sql_direction_token?(tokens, token, idx)
        return false if idx == 0 || !SQL_DIRECTION_PATTERN.match?(token.text)

        valid_preceding_sql_token?(tokens.fetch(idx - 1)) &&
          valid_following_sql_token?(tokens[idx + 1])
      end

      def valid_preceding_sql_token?(prev_token)
        case prev_token
        when :expr, :rparen
          true
        when SqlWordToken
          !SQL_PREFIX_KEYWORDS.include?(prev_token.text.downcase)
        else
          false
        end
      end

      def valid_following_sql_token?(next_token)
        return true if next_token.nil? || next_token == :comma || next_token == :rparen

        next_token.is_a?(SqlWordToken) && next_token.text.casecmp?("nulls")
      end

      def flip_sql_direction(word)
        going_asc = word.casecmp?("desc")
        return going_asc ? "ASC" : "DESC" if word == word.upcase
        return going_asc ? "Asc" : "Desc" if word.start_with?("A", "D")

        going_asc ? "asc" : "desc"
      end

      def resolve_sql_keyword_location(outer_node, token, target)
        part = token.part
        content_loc = part.content_loc
        raw = content_loc.slice.b
        word_bytes = token.text.b
        unesc = part.unescaped.b
        prefix = unesc.byteslice(0, token.start_byte) || "".b
        suffix = unesc.byteslice(token.end_byte..) || "".b
        expected = prefix + target.b + suffix
        source_bytes = outer_node.location.source_lines.join.b

        found = raw.bytesize.times.find do |pos|
          raw.byteslice(pos, word_bytes.bytesize) == word_bytes &&
            matching_unescaped_replacement?(
              source_bytes,
              content_loc.start_offset,
              content_loc.start_offset + pos,
              word_bytes.bytesize,
              target.b,
              expected
            )
        end
        found ? content_loc.copy(start_offset: content_loc.start_offset + found, length: word_bytes.bytesize) : nil
      end

      def matching_unescaped_replacement?(source_bytes, part_start, cand_offset, word_len, target_bytes, expected_unesc)
        mutated = Mutation.replace_bytes(source_bytes, cand_offset, cand_offset + word_len, target_bytes)
        parsed = Prism.parse(mutated, version: Generator::PRISM_VERSION)
        updated_part = find_string_part_at(parsed.value, part_start)
        !updated_part.nil? && updated_part.unescaped.b == expected_unesc
      end

      def find_string_part_at(root, part_start)
        stack = [root] #: Array[Prism::Node]
        while (current = stack.pop)
          return current if current.is_a?(Prism::StringNode) && current.content_loc.start_offset == part_start

          stack.concat(current.compact_child_nodes)
        end
        nil
      end
    end
  end
end
