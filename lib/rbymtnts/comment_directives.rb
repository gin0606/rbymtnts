# frozen_string_literal: true

require "prism"

module Rbymtnts
  class CommentDirectives
    DIRECTIVE_PREFIX = /\A#\s*rbymtnts:/
    DIRECTIVE_PATTERN = /\A#\s*rbymtnts:([^\s]+)(?:\s+(.*))?\z/
    REASON_SUFFIX = /(?:\A|\s)--(?:\s.*|\z)/
    VALID_ACTIONS = %w[disable disable-next-line enable].freeze
    UTF8_BOM = "\xEF\xBB\xBF".b

    def self.parse(source_bytes, file_path: nil)
      binary = source_bytes.b
      parse_result = Generator.parse_source(binary, file_path: file_path)

      line_disables = {} #: Hash[Integer, Set[String]]
      block_transitions = [] #: Array[[Integer, Set[String]]]
      active_block = Set.new #: Set[String]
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

        action, mutators = parse_directive(text, standalone: standalone, file_path: file_path, line: line)

        case action
        when "disable"
          if standalone
            active_block.merge(mutators)
            transition = [line, active_block.dup.freeze] #: [Integer, Set[String]]
            transition.freeze
            block_transitions << transition
          else
            (line_disables[line] ||= Set.new).merge(mutators)
          end
        when "disable-next-line"
          (line_disables[line + 1] ||= Set.new).merge(mutators)
        when "enable"
          active_block.subtract(mutators)
          transition = [line, active_block.dup.freeze] #: [Integer, Set[String]]
          transition.freeze
          block_transitions << transition
        end
      end

      frozen_line_disables = line_disables.transform_values { |set| set.freeze }.freeze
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

      mutators = parse_mutators(match[2], file_path: file_path, line: line, text: text)
      [action, mutators]
    end
    private_class_method :parse_directive

    def self.parse_mutators(rest, file_path:, line:, text:)
      spec = (rest || "").sub(REASON_SUFFIX, "").strip
      return Mutators::NAMES if spec.empty?

      if spec.start_with?(",") || spec.end_with?(",") || spec.match?(/,\s*,/)
        raise DirectiveError, "#{location_prefix(file_path, line)}Invalid mutator list in directive: #{text}"
      end

      names = spec.split(/(?:\s*,\s*|\s+)/)
      unknown = names.reject { |name| Mutators::NAMES.include?(name) }.uniq.sort
      unless unknown.empty?
        raise DirectiveError,
          "#{location_prefix(file_path, line)}Unknown mutator(s) in directive: #{unknown.join(", ")} (valid: #{Mutators::NAMES.join(", ")})"
      end

      names.uniq
    end
    private_class_method :parse_mutators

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

    def disabled?(line, mutator)
      return true if @line_disables[line]&.include?(mutator)

      active = block_mutators_at(line)
      !active.nil? && active.include?(mutator)
    end

    def ignored?(mutation)
      mutator = mutation.mutator
      def_line = mutation.def_line
      if def_line
        return true if disabled?(def_line, mutator)

        code_lines = (mutation.start_line..mutation.end_line).reject { |line| @non_code_lines.include?(line) }
        !code_lines.empty? && code_lines.all? { |line| disabled?(line, mutator) }
      else
        disabled?(mutation.start_line, mutator) || disabled?(mutation.end_line, mutator)
      end
    end

    private

    def block_mutators_at(line)
      first_after = @block_transitions.bsearch_index { |entry| entry[0] > line }
      idx = first_after ? first_after - 1 : @block_transitions.size - 1
      return nil if idx < 0

      @block_transitions.fetch(idx)[1]
    end
  end
end
