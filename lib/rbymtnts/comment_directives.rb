# frozen_string_literal: true

require "prism"

module Rbymtnts
  class CommentDirectives
    DIRECTIVE_PREFIX = /\A#\s*rbymtnts:/
    DIRECTIVE_PATTERN = /\A#\s*rbymtnts:([^\s]+)(?:\s+(.*))?\z/
    REASON_SUFFIX = /(?:\A|\s)--(?:\s+(.+)|\z)/
    VALID_ACTIONS = %w[disable disable-next-line enable].freeze
    UTF8_BOM = "\xEF\xBB\xBF".b

    class Directive
      attr_reader :line, :reason

      def initialize(line:, reason: nil)
        @line = line
        @reason = reason
      end
    end

    def self.parse(source_bytes, file_path: nil)
      binary = source_bytes.b
      parse_result = Generator.parse_source(binary, file_path: file_path)

      line_disables = {} #: Hash[Integer, Hash[String, Directive]]
      block_transitions = [] #: Array[[Integer, Hash[String, Directive]]]
      active_block = {} #: Hash[String, Directive]
      non_code_lines = blank_lines(binary)

      inline_comments = [] #: Array[Prism::InlineComment]
      parse_result.comments.each do |comment|
        if comment.is_a?(Prism::InlineComment)
          inline_comments << comment
        else
          loc = comment.location
          end_line = (loc.end_column == 0) ? loc.end_line - 1 : loc.end_line # rbymtnts:disable conditional -- =end inside a def body always ends with a newline
          (loc.start_line..end_line).each { |ln| non_code_lines.add(ln) }
        end
      end
      inline_comments.sort_by! { |comment| comment.location.start_offset }

      inline_comments.each do |comment|
        location = comment.location
        line = location.start_line
        standalone = standalone_comment?(binary, location)
        non_code_lines.add(line) if standalone

        text = Mutation.utf8_display(comment.slice).strip
        next unless text.match?(DIRECTIVE_PREFIX)

        action, mutators, reason = parse_directive(text, standalone: standalone, file_path: file_path, line: line)

        case action
        when "disable"
          directive = Directive.new(line: line, reason: reason)
          if standalone
            mutators.each { |mutator| active_block[mutator] = directive }
            transition = [line, active_block.dup.freeze] #: [Integer, Hash[String, Directive]]
            transition.freeze
            block_transitions << transition
          else
            target = (line_disables[line] ||= {})
            mutators.each { |mutator| target[mutator] = directive }
          end
        when "disable-next-line"
          directive = Directive.new(line: line, reason: reason)
          target = (line_disables[line + 1] ||= {})
          mutators.each { |mutator| target[mutator] = directive }
        when "enable"
          mutators.each { |mutator| active_block.delete(mutator) }
          transition = [line, active_block.dup.freeze] #: [Integer, Hash[String, Directive]]
          transition.freeze
          block_transitions << transition
        end
      end

      frozen_line_disables = line_disables.transform_values { |map| map.freeze }.freeze
      new(
        line_disables: frozen_line_disables,
        block_transitions: block_transitions.freeze,
        non_code_lines: non_code_lines.freeze
      )
    end

    def self.blank_lines(binary)
      lines = Set.new #: Set[Integer]
      binary.each_line.with_index(1) do |raw_line, line_no|
        lines.add(line_no) if raw_line.match?(/\A[ \t\f\v\r\n]*\z/)
      end
      lines
    end
    private_class_method :blank_lines

    def self.standalone_comment?(binary, location)
      line_start_offset = location.start_offset - location.start_column
      prefix = binary.byteslice(line_start_offset, location.start_column) || "".b
      prefix = prefix.delete_prefix(UTF8_BOM) if location.start_line == 1

      prefix.match?(/\A[ \t\f\v]*\z/)
    end
    private_class_method :standalone_comment?

    def self.parse_directive(text, standalone:, file_path:, line:)
      match = DIRECTIVE_PATTERN.match(text)
      if match.nil?
        raise DirectiveError, "#{location_prefix(file_path, line)}Invalid rbymtnts directive: #{text}"
      end

      action = match[1] || ""
      unless VALID_ACTIONS.include?(action)
        raise DirectiveError, "#{location_prefix(file_path, line)}Unknown rbymtnts directive '#{action}': #{text}"
      end

      if !standalone && action != "disable"
        raise DirectiveError, "#{location_prefix(file_path, line)}Invalid directive placement: rbymtnts:#{action} must be on its own line"
      end

      mutators, reason = parse_mutators_and_reason(match[2], file_path: file_path, line: line, text: text)
      [action, mutators, reason]
    end
    private_class_method :parse_directive

    def self.parse_mutators_and_reason(rest, file_path:, line:, text:)
      raw = rest || ""
      reason = nil #: String?
      if (reason_match = REASON_SUFFIX.match(raw))
        spec = reason_match.pre_match.strip
        captured_reason = reason_match[1]
        reason = captured_reason ? captured_reason.strip.freeze : nil
      else
        spec = raw.strip
      end
      return [Mutators::NAMES, reason] if spec.empty?

      if spec.start_with?(",") || spec.end_with?(",") || spec.match?(/,\s*,/)
        raise DirectiveError, "#{location_prefix(file_path, line)}Invalid mutator list in directive: #{text}"
      end

      names = spec.split(/(?:\s*,\s*|\s+)/)
      unknown = names.reject { |name| Mutators::NAMES.include?(name) }.uniq.sort
      unless unknown.empty?
        raise DirectiveError,
          "#{location_prefix(file_path, line)}Unknown mutator(s) in directive: #{unknown.join(", ")} (valid: #{Mutators::NAMES.join(", ")})"
      end

      [names.uniq, reason]
    end
    private_class_method :parse_mutators_and_reason

    def self.location_prefix(file_path, line)
      file_path ? "#{file_path}:#{line}: " : "line #{line}: "
    end
    private_class_method :location_prefix

    private_class_method :new

    def initialize(line_disables:, block_transitions:, non_code_lines:)
      @line_disables = line_disables
      @block_transitions = block_transitions
      @non_code_lines = non_code_lines
    end

    def directive_for(line, mutator)
      line_directive = @line_disables[line]&.[](mutator)
      return line_directive if line_directive

      block_mutators_at(line)&.[](mutator)
    end

    def disabled?(line, mutator)
      !directive_for(line, mutator).nil?
    end

    def ignore_match(mutation)
      directive = directive_for_mutation(mutation)
      return nil unless directive

      IgnoredMutation.new(
        mutation: mutation,
        source: "inline_directive",
        reason: directive.reason,
        directive_line: directive.line
      )
    end

    def ignored?(mutation)
      !directive_for_mutation(mutation).nil?
    end

    private

    def directive_for_mutation(mutation)
      mutator = mutation.mutator
      def_line = mutation.def_line
      if def_line
        def_directive = directive_for(def_line, mutator)
        return def_directive if def_directive

        code_lines = (mutation.start_line..mutation.end_line).reject { |line| @non_code_lines.include?(line) }
        first_directive = nil #: Directive?
        code_lines.each do |line|
          directive = directive_for(line, mutator)
          return nil unless directive

          first_directive ||= directive
        end
        first_directive
      else
        directive_for(mutation.start_line, mutator) || directive_for(mutation.end_line, mutator)
      end
    end

    def block_mutators_at(line)
      first_after = @block_transitions.bsearch_index { |entry| entry[0] > line }
      idx = first_after ? first_after - 1 : @block_transitions.size - 1
      return nil if idx < 0

      @block_transitions.fetch(idx)[1]
    end
  end
end
