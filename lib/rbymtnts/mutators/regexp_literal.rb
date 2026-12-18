# frozen_string_literal: true

require "prism"

module Rbymtnts
  module Mutators
    # Mutates static regular expression literals: removes each anchor (\A, \z, \Z, ^, $), swaps the
    # quantifiers + and *, removes each optional ? (with its lazy or possessive marker), and flips the
    # trailing i flag. The pattern (in the encoding Prism resolves for the literal) is tokenized first
    # so escapes, character classes, group syntax, comments, and markers after quantifiers are never
    # mistaken for targets. A pattern whose structure cannot be determined reliably is left alone.
    # Each mutation is kept only if the edited code still parses as the same static literal and the
    # running Ruby compiles it without an error or a warning the original did not produce.
    class RegexpLiteral
      NAME = "regexp"

      ATOM_TYPES = %i[literal escape class group_close].freeze
      QUANTIFIED_TYPES = %i[quantifier interval].freeze
      CASE_TYPES = %i[literal escape class].freeze
      SPACE_CHARACTERS = [" ", "\t", "\n", "\r", "\f"].freeze
      QUANTIFIER_CHARACTERS = ["*", "+", "?"].freeze
      ANCHOR_ESCAPES = ["A", "z", "Z"].freeze
      ASSERTION_ESCAPES = ["b", "B", "G", "K"].freeze
      DIGITS = ("0".."9").to_a.freeze
      OCTAL_DIGITS = ("0".."7").to_a.freeze
      HEX_DIGITS = (DIGITS + ("a".."f").to_a + ("A".."F").to_a).freeze
      SIMPLE_GROUP_STARTS = [":", "=", "!", ">", "~"].freeze
      OPTION_CHARACTERS = ["i", "m", "x", "a", "d", "u", "-"].freeze
      CONTROL_ESCAPES = ["c", "C", "M"].freeze
      DIVISION_STARTS = [" ", "\t", "\v", "\f", "\r", "\n", "="].freeze
      INVARIANT_ESCAPES = %w[\a \d \D \e \f \h \H \n \r \R \s \S \t \v \w \W \X].freeze
      ASCII_CASE_LETTER = /\A[A-Za-z]\z/
      NON_ALNUM_ESCAPE = /\A\\[^A-Za-z0-9]\z/
      HEX_ESCAPE = /\A\\x\h\h\z/n
      # One byte escape, which may be part of a multibyte character.
      BYTE_ESCAPE = /\A\\x\h\h\z/
      CODE_POINTS = /\A\\u\{\s*(\h+(?:\s+\h+)+)\s*\}\z/
      # A backreference, subexpression call, or \N escape (backreference or octal byte by group count).
      REFERENCE = /\A\\(?:[1-9]\d*|[kg]<[^>]+>|[kg]'[^']+')\z/
      WARNING_MESSAGE = /warning: (.*?)(?:: \/|\z)/m
      COMPILE_LOCK = Mutex.new
      ASCII_LETTERS = [*"A".."Z", *"a".."z"].freeze
      # Escaped backslashes first so [\\303] does not decode \303; then byte and code-point escapes.
      TEXT_ESCAPES = /\\\\|(?:\\x\h\h|\\[0-7]{1,3})+|\\u\h{4}|\\u\{[\h\s]+\}/

      # Raised when a pattern uses syntax whose token boundaries cannot be determined reliably.
      class UnsupportedSyntax < StandardError; end

      class Token
        attr_reader :type, :start, :finish, :text, :fixed_case

        def initialize(type, start, finish, text, fixed_case = false)
          @type = type
          @start = start
          @finish = finish
          @text = text
          @fixed_case = fixed_case
        end
      end

      class WarningCollector
        attr_reader :messages

        def initialize
          @messages = [] #: Array[String]
        end

        def write(*texts)
          texts.each { |text| @messages << text.to_s }
          texts.sum { |text| text.to_s.bytesize }
        end
      end

      # Tokenizes a pattern while tracking extended mode (`x` / inline `(?x)`) and inline `i` scope.
      class Scanner
        def initialize(content, extended)
          @chars = content.each_char.to_a
          @offsets = [0] #: Array[Integer]
          @chars.each { |char| @offsets << (@offsets.last.to_i + char.bytesize) }
          @extended = extended
          @extended_stack = [extended]
          @case_stack = [false]
        end

        def scan
          tokens = [] #: Array[Token]
          @extended_stack = [@extended]
          @case_stack = [false]
          index = 0
          while index < @chars.size
            finish, type = token_end(index)
            tokens << build_token(type, index, finish)
            index = finish
          end
          raise UnsupportedSyntax, "unbalanced group" unless @extended_stack.size == 1

          tokens
        end

        # Returns the char index just after the control/meta escape starting at index.
        def control_escape_end(index)
          escape_end(index)
        end

        private

        def build_token(type, start, finish)
          Token.new(type, @offsets.fetch(start), @offsets.fetch(finish), @chars[start...finish].to_a.join, @case_stack.last)
        end

        def token_end(index)
          char = @chars[index]
          extended = @extended_stack.last
          if extended && SPACE_CHARACTERS.include?(char)
            [count_run(index, SPACE_CHARACTERS, @chars.size), :space]
          elsif extended && char == "#"
            finish = index + 1
            finish += 1 while finish < @chars.size && @chars[finish] != "\n"
            [finish, :comment]
          elsif char == "\\"
            [escape_end(index), escape_type(index)]
          elsif char == "["
            [class_end(index), :class]
          elsif char == "("
            group_start(index, extended)
          elsif char == ")"
            raise UnsupportedSyntax, "unbalanced group" if @extended_stack.size == 1

            @extended_stack.pop
            @case_stack.pop
            [index + 1, :group_close]
          elsif QUANTIFIER_CHARACTERS.include?(char)
            marker = @chars[index + 1] == "?" || @chars[index + 1] == "+"
            [marker ? index + 2 : index + 1, :quantifier]
          elsif char == "{" && (finish = interval_end(index))
            [finish, :interval]
          elsif char == "^" || char == "$"
            [index + 1, :anchor]
          elsif char == "|"
            [index + 1, :alternation]
          else
            [index + 1, :literal]
          end
        end

        def group_start(index, extended)
          unless @chars[index + 1] == "?"
            @extended_stack.push(extended)
            @case_stack.push(@case_stack.last)
            return [index + 1, :group_open]
          end

          finish, type, group_extended, group_case = group_header(index, extended)
          # Inside a group, Onigmo restores x at `)` while Ruby's literal lexer continues skipping `#`
          # comments after it, so patterns toggling x with a bare `(?x)` inside a group are skipped.
          if type == :option && @extended_stack.size > 1 && @chars[index...finish].to_a.include?("x")
            raise UnsupportedSyntax, "option changing extended mode inside a group"
          end

          case type
          when :option
            @extended_stack[-1] = group_extended
            @case_stack[-1] = true if group_case
          when :group_open
            @extended_stack.push(group_extended)
            @case_stack.push(@case_stack.last == true || group_case == true)
          end
          [finish, type]
        end

        def fetch(index)
          char = @chars[index]
          raise UnsupportedSyntax, "unterminated escape" if char.nil?

          char
        end

        def find(index, terminator, reason)
          index += 1 while index < @chars.size && @chars[index] != terminator
          raise UnsupportedSyntax, reason if index >= @chars.size

          index + 1
        end

        def escape_end(index)
          char = fetch(index + 1)
          following = @chars[index + 2]
          case char
          when "x"
            count_run(index + 2, HEX_DIGITS, 2)
          when "u"
            return find(index + 3, "}", "unterminated escape") if following == "{"

            count_run(index + 2, HEX_DIGITS, 4)
          when "0"
            count_run(index + 2, OCTAL_DIGITS, 2)
          when *DIGITS
            count_run(index + 2, DIGITS, @chars.size)
          when "k", "g"
            return find(index + 3, ">", "unterminated escape") if following == "<"
            return find(index + 3, "'", "unterminated escape") if following == "'"

            index + 2
          when "p", "P"
            return find(index + 3, "}", "unterminated escape") if following == "{"

            index + 2
          when "c"
            control_end(index + 2)
          when "C", "M"
            return index + 2 unless following == "-"

            control_end(index + 3)
          else
            index + 2
          end
        end

        def control_end(index)
          return index + 1 unless fetch(index) == "\\"

          case fetch(index + 1)
          when "x" then count_run(index + 2, HEX_DIGITS, 2)
          when *OCTAL_DIGITS then count_run(index + 1, OCTAL_DIGITS, 3)
          when "c" then control_end(index + 2)
          when "C", "M" then (@chars[index + 2] == "-") ? control_end(index + 3) : index + 2
          else index + 2
          end
        end

        def count_run(index, characters, limit)
          finish = index
          finish += 1 while finish - index < limit && characters.include?(@chars[finish])
          finish
        end

        def escape_type(index)
          char = @chars[index + 1]
          return :anchor if ANCHOR_ESCAPES.include?(char)
          return :assertion if ASSERTION_ESCAPES.include?(char)

          :escape
        end

        def class_end(index)
          finish = class_body_start(index + 1)
          depth = 1
          while finish < @chars.size
            char = @chars[finish]
            if char == "\\"
              # Inside a class, \k and \g are ordinary letters rather than delimited references.
              finish = %w[k g].include?(@chars[finish + 1]) ? finish + 2 : escape_end(finish)
            elsif char == "["
              depth += 1
              finish = class_body_start(finish + 1)
            elsif char == "]"
              depth -= 1
              finish += 1
              return finish if depth == 0
            else
              finish += 1
            end
          end
          raise UnsupportedSyntax, "unterminated class"
        end

        def class_body_start(index)
          index += 1 if @chars[index] == "^"
          raise UnsupportedSyntax, "class starting with bracket" if @chars[index] == "]"

          index
        end

        def interval_end(index)
          finish = count_run(index + 1, DIGITS, @chars.size)
          lower = finish > index + 1
          upper = false
          if @chars[finish] == ","
            upper_start = finish + 1
            finish = count_run(upper_start, DIGITS, @chars.size)
            upper = finish > upper_start
          end
          return nil if !lower && !upper
          return nil unless @chars[finish] == "}"

          finish + 1
        end

        def group_header(index, extended)
          char = fetch(index + 2)
          case char
          when "#"
            finish = index + 3
            finish += (@chars[finish] == "\\") ? 2 : 1 while finish < @chars.size && @chars[finish] != ")"
            raise UnsupportedSyntax, "unterminated group" if finish >= @chars.size

            [finish + 1, :comment, extended]
          when *SIMPLE_GROUP_STARTS
            [index + 3, :group_open, extended]
          when "<"
            return [index + 4, :group_open, extended] if @chars[index + 3] == "=" || @chars[index + 3] == "!"

            [find(index + 3, ">", "unterminated group"), :group_open, extended]
          when "'"
            [find(index + 3, "'", "unterminated group"), :group_open, extended]
          when "("
            [find(index + 3, ")", "unterminated group"), :group_open, extended]
          when *OPTION_CHARACTERS
            option_header(index, extended)
          else
            raise UnsupportedSyntax, "unknown group"
          end
        end

        def option_header(index, extended)
          finish = index + 2
          enable = true
          fixed_case = false
          while OPTION_CHARACTERS.include?(@chars[finish])
            case @chars[finish]
            when "-" then enable = false
            when "x" then extended = enable
            when "i" then fixed_case = true
            end
            finish += 1
          end
          case @chars[finish]
          when ")" then [finish + 1, :option, extended, fixed_case]
          when ":" then [finish + 1, :group_open, extended, fixed_case]
          else raise UnsupportedSyntax, "unknown group"
          end
        end
      end

      def name
        NAME
      end

      def mutate(node)
        case node
        when Prism::RegularExpressionNode, Prism::MatchLastLineNode
          mutate_literal(node)
        else
          []
        end
      end

      private

      def mutate_literal(node)
        source_encoding = node.unescaped.encoding
        node_encoding = regexp_encoding(node)
        pattern = node.unescaped.b.force_encoding(node_encoding)
        return [] unless pattern.valid_encoding?

        original_regexp, original_warnings = compile(pattern, node_encoding, node.options)
        return [] unless original_regexp && original_warnings

        content_loc = node.content_loc
        raw_content = content_loc.slice.b.force_encoding(source_encoding)
        offsets = (raw_content.b == pattern.b) ? nil : source_offsets(raw_content, pattern)
        return [] if raw_content.b != pattern.b && offsets.nil?

        tokens = Scanner.new(pattern, node.extended?).scan
        mutations = token_candidates(tokens, pattern, node.extended?).filter_map do |start, finish, replacement|
          location = token_location(content_loc, offsets, start, finish)
          next unless location

          mutated_pattern = replace_pattern(pattern, start, finish, replacement)
          next unless valid_mutation?(
            node, location, replacement, mutated_pattern, node.options,
            original_regexp, original_warnings, source_encoding
          )

          [location, replacement]
        end #: Array[[Prism::Location, String]]

        flip = case_flip(node, tokens, pattern, original_regexp, original_warnings, source_encoding)
        mutations << flip if flip
        mutations
      rescue UnsupportedSyntax
        []
      end

      def token_location(content_loc, offsets, start, finish)
        if offsets.nil?
          content_loc.copy(start_offset: content_loc.start_offset + start, length: finish - start)
        else
          source_start = offsets.fetch(start)
          source_finish = offsets.fetch(finish - 1)
          # Skip tokens split across a line continuation so removing them does not drop the newline.
          return nil unless source_finish - source_start == finish - 1 - start

          content_loc.copy(start_offset: content_loc.start_offset + source_start, length: source_finish + 1 - source_start)
        end
      end

      def replace_pattern(pattern, start, finish, replacement)
        replaced = pattern.byteslice(0, start).to_s.b + replacement.b + pattern.byteslice(finish..).to_s.b
        replaced.force_encoding(pattern.encoding)
      end

      def compile(pattern, encoding, options)
        collector = WarningCollector.new
        regexp = quietly(collector) { ::Regexp.new(pattern.b.force_encoding(encoding), options) }
        warnings = collector.messages.map { |message| message[WARNING_MESSAGE, 1] || message }
        [regexp, warnings]
      rescue RegexpError, ArgumentError
        nil
      end

      # Maps each byte of the compiled pattern back to its byte offset in raw literal content,
      # accounting for line continuations, CRLF normalization, control/meta escapes, and dropped
      # backslashes before non-metachar delimiters or non-ASCII characters.
      def source_offsets(content, pattern)
        chars = content.each_char.to_a
        escapes = Scanner.new(content, false)
        pattern_bytes = pattern.b
        offsets = [] #: Array[Integer]
        starts = [0] #: Array[Integer]
        chars.each { |char| starts << starts.last.to_i + char.bytesize }
        index = 0
        while index < chars.size
          index = next_source_index(chars, starts, escapes, index, pattern_bytes, offsets)
          return nil unless index
        end
        (offsets.size == pattern_bytes.bytesize) ? offsets : nil
      end

      def next_source_index(chars, starts, escapes, index, pattern_bytes, offsets)
        char = chars[index]
        following = chars[index + 1]
        if char == "\\" && following == "\n"
          return index + 2
        elsif char == "\\" && following == "\r" && chars[index + 2] == "\n"
          return index + 3
        elsif char == "\r" && following == "\n" && pattern_bytes.byteslice(offsets.size, 1) == "\n"
          offsets << starts.fetch(index + 1)
          return index + 2
        elsif char == "\\" && following && pattern_bytes.byteslice(offsets.size, 1 + following.bytesize) != (char + following).b
          return escaped_source_index(starts, escapes, index, following, pattern_bytes, offsets)
        end

        length = (char == "\\" && following) ? 2 : 1
        text = chars[index, length].to_a.join.b
        return nil unless pattern_bytes.byteslice(offsets.size, text.bytesize) == text

        text.bytesize.times { |byte| offsets << starts.fetch(index) + byte }
        index + length
      end

      def escaped_source_index(starts, escapes, index, following, pattern_bytes, offsets)
        return index + 1 unless CONTROL_ESCAPES.include?(following) && pattern_bytes.byteslice(offsets.size, 4).to_s.match?(HEX_ESCAPE)

        finish = escapes.control_escape_end(index)
        4.times { |byte| offsets << [starts.fetch(index) + byte, starts.fetch(finish) - 1].min }
        finish
      end

      def valid_mutation?(node, location, replacement, expected_pattern, expected_node_options, original_regexp, original_warnings, source_encoding)
        literal_loc = node.location
        head_len = location.start_offset - literal_loc.start_offset
        tail_start = location.end_offset - literal_loc.start_offset
        literal_bytes = literal_loc.slice.b
        edited_code = literal_bytes.byteslice(0, head_len).to_s + replacement.b + literal_bytes.byteslice(tail_start..).to_s

        return false unless valid_snippet?(node, edited_code, expected_pattern, expected_node_options, source_encoding)
        return false if division_start?(node, location, edited_code) && !keeps_literal_in_context?(node, edited_code)

        expected_regexp_options = original_regexp.options ^ (expected_node_options ^ node.options)
        compiles_like?(expected_pattern, regexp_encoding(node), expected_regexp_options, original_regexp, original_warnings)
      end

      def valid_snippet?(node, edited_code, expected_pattern, expected_node_options, source_encoding)
        snippet = String.new("# encoding: #{source_encoding.name}\n", encoding: Encoding::BINARY) << edited_code
        result = Prism.parse(snippet, version: Generator::PRISM_VERSION)
        return false unless result.success?

        statements = result.value.statements.body
        edited = statements.first
        return false unless statements.size == 1 && edited.is_a?(Prism::RegularExpressionNode)
        return false unless edited.location.slice.bytesize == edited_code.bytesize

        edited.unescaped.b == expected_pattern.b &&
          edited.options == expected_node_options &&
          edited.once? == node.once? &&
          regexp_encoding(edited) == regexp_encoding(node)
      end

      def regexp_encoding(node)
        if node.forced_utf8_encoding? || node.utf_8?
          Encoding::UTF_8
        elsif node.forced_binary_encoding? || node.ascii_8bit?
          Encoding::ASCII_8BIT
        elsif node.euc_jp?
          Encoding::EUC_JP
        elsif node.windows_31j?
          Encoding::Windows_31J
        else
          node.unescaped.encoding
        end
      end

      def division_start?(node, location, edited_code)
        node.opening == "/" &&
          location.start_offset == node.content_loc.start_offset &&
          DIVISION_STARTS.include?(edited_code.byteslice(1, 1))
      end

      def keeps_literal_in_context?(node, edited_code)
        literal_loc = node.location
        before = literal_loc.copy(start_offset: 0, length: literal_loc.start_offset).slice.b
        literal_end = literal_loc.start_offset + edited_code.bytesize
        nodes = [Prism.parse(before + edited_code, version: Generator::PRISM_VERSION).value] #: Array[Prism::Node]
        while (current = nodes.shift)
          if (current.is_a?(Prism::RegularExpressionNode) || current.is_a?(Prism::MatchLastLineNode)) &&
              current.location.start_offset == literal_loc.start_offset &&
              current.location.end_offset == literal_end
            return true
          end
          nodes.concat(current.compact_child_nodes)
        end
        false
      end

      def compiles_like?(pattern, encoding, options, original_regexp, original_warnings)
        compiled = compile(pattern, encoding, options)
        return false unless compiled

        regexp, warnings = compiled
        return false unless regexp.source.b == pattern.b && regexp.options == options
        if !original_regexp.fixed_encoding? && !regexp.fixed_encoding? && matches_utf8?(original_regexp) && !matches_utf8?(regexp)
          return false
        end

        remaining = original_warnings.dup
        warnings.all? do |warning|
          index = remaining.index(warning)
          index ? remaining.delete_at(index) : false
        end
      end

      def matches_utf8?(regexp)
        quietly { regexp.match?("\u00E9") }
        true
      rescue RegexpError, ArgumentError
        false
      end

      def token_candidates(tokens, pattern, extended)
        significant = tokens.reject { |token| token.type == :space || token.type == :comment }
        candidates = [] #: Array[[Integer, Integer, String]]
        significant.each_with_index do |token, index|
          # Skip quantified anchors and chained quantifiers (a{2}?, a+ ? in x mode).
          following = significant[index + 1]
          next if following && QUANTIFIED_TYPES.include?(following.type)

          case token.type
          when :anchor
            candidates << [token.start, token.finish, ""]
          when :quantifier
            preceding = (index > 0) ? significant[index - 1] : nil
            next unless preceding && ATOM_TYPES.include?(preceding.type)

            candidates << case token.text[0]
            when "+" then [token.start, token.start + 1, "*"]
            when "*" then [token.start, token.start + 1, "+"]
            else [token.start, token.finish, ""]
            end
          end
        end
        candidates.select { |start, finish, replacement| keeps_structure?(significant, pattern, extended, start, finish, replacement) }
      end

      # Rejects removals that merge neighbours into a different token (\x4^1 -> \x41, \1^0 -> \10).
      def keeps_structure?(significant, pattern, extended, start, finish, replacement)
        return true unless replacement.empty?

        mutated = replace_pattern(pattern, start, finish, "")
        expected = significant.reject { |token| token.start == start }.map { |token| [token.type, token.text] }
        actual = Scanner.new(mutated, extended).scan.reject { |token| token.type == :space || token.type == :comment }
        actual.map { |token| [token.type, token.text] } == expected
      rescue UnsupportedSyntax
        false
      end

      def case_flip(node, tokens, pattern, original_regexp, original_warnings, source_encoding)
        active_tokens = tokens.reject(&:fixed_case)
        referring = active_tokens.any? { |token| token.type == :escape && token.text.match?(REFERENCE) }
        return nil unless referring || folds_any?(case_elements(active_tokens), original_regexp)

        closing = node.closing_loc.slice
        delimiter = closing[0].to_s
        flags = closing[1..].to_s
        replacement = node.ignore_case? ? "#{delimiter}#{flags.delete("i")}" : "#{closing}i"
        return nil unless valid_mutation?(
          node, node.closing_loc, replacement, pattern, node.options ^ ::Regexp::IGNORECASE,
          original_regexp, original_warnings, source_encoding
        )

        [node.closing_loc, replacement]
      end

      def folds_any?(elements, regexp)
        options = regexp.options & ~::Regexp::EXTENDED
        encoding = regexp.source.encoding
        probes = nil #: Array[String]?
        quietly do
          elements.any? do |text|
            if text.ascii_only?
              next false if text.bytesize == 1 && !text.match?(ASCII_CASE_LETTER)
              next true if text.bytesize == 1
              next false if INVARIANT_ESCAPES.include?(text) || text.match?(NON_ALNUM_ESCAPE)
            end

            current_probes = (probes ||= case_probes(elements, encoding))
            element_folds?(text, options, current_probes)
          end
        end
      end

      def element_folds?(text, options, probes)
        source = String.new("\\A(?:", encoding: text.encoding) << text << ")\\z"
        plain = ::Regexp.new(source, options & ~::Regexp::IGNORECASE)
        folded = ::Regexp.new(source, options | ::Regexp::IGNORECASE)
        probes.any? { |probe| plain.match?(probe) != folded.match?(probe) }
      rescue RegexpError, ArgumentError
        false
      end

      def case_elements(tokens)
        elements = [] #: Array[String]
        bytes = [] #: Array[Token]
        tokens.each do |token|
          next unless CASE_TYPES.include?(token.type)

          if token.type == :escape && token.text.match?(BYTE_ESCAPE)
            bytes << token
            next
          end
          elements.concat(byte_characters(bytes))
          bytes = []
          code_points = token.text[CODE_POINTS, 1]
          if token.type == :escape && code_points
            code_points.split.each { |code_point| elements << String.new("\\u{#{code_point}}", encoding: token.text.encoding) }
          else
            elements << token.text
          end
        end
        elements.concat(byte_characters(bytes))
      end

      def byte_characters(escapes)
        return [] if escapes.empty?

        encoding = escapes.fetch(0).text.encoding
        text = escapes.map { |escape| escape.text[2, 2].to_s.to_i(16) }.pack("C*").force_encoding(encoding)
        return escapes.map(&:text) unless text.valid_encoding?

        text.each_char.map { |char| String.new(char.bytes.map { |byte| format("\\x%02X", byte) }.join, encoding: encoding) }
      end

      # Probes ASCII letters plus non-ASCII letters explicitly written in the pattern (in their
      # upper, lower, and title cases), omitting compatibility-only folds on broad classes/properties.
      def case_probes(elements, encoding)
        probes = ASCII_LETTERS.map { |letter| String.new(letter, encoding: encoding) }
        elements.each do |text|
          letters_of(text).each_char { |char| probes.concat(case_variants(char, encoding)) unless char.ascii_only? }
        end
        probes.uniq
      end

      def case_variants(char, encoding)
        unicode = char.encode(Encoding::UTF_8)
        [unicode.upcase, unicode.downcase, unicode.capitalize].filter_map do |variant|
          variant.encode(encoding)
        rescue EncodingError
          nil
        end
      rescue EncodingError
        []
      end

      def letters_of(text)
        text.gsub(TEXT_ESCAPES) { |escapes| decode_escape(escapes, text.encoding) }
      end

      def decode_escape(escapes, encoding)
        return "" if escapes == "\\\\"

        if escapes.start_with?("\\u")
          escapes.delete_prefix("\\u").split(/[{}\s]+/).reject(&:empty?).map { |code_point| code_point.to_i(16).chr(Encoding::UTF_8).encode(encoding) }.join
        else
          bytes = escapes.split("\\").drop(1).map { |escape| escape.start_with?("x") ? escape[1..].to_s.to_i(16) : escape.to_i(8) }
          text = bytes.pack("C*").force_encoding(encoding)
          text.valid_encoding? ? text : ""
        end
      rescue EncodingError, RangeError
        ""
      end

      def quietly(collector = WarningCollector.new)
        COMPILE_LOCK.synchronize do
          original_stderr = $stderr
          original_verbose = $VERBOSE
          begin
            $stderr = collector
            $VERBOSE = true
            yield
          ensure
            $stderr = original_stderr
            $VERBOSE = original_verbose
          end
        end
      end
    end
  end
end
