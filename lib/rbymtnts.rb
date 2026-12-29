# frozen_string_literal: true

require_relative "rbymtnts/version"

module Rbymtnts
  class Error < StandardError; end

  class ConfigError < Error; end

  class DirectiveError < Error; end

  class BaselineError < Error; end

  class ExecutionError < Error; end

  class GitError < Error; end

  class InterruptedError < Error
    attr_reader :signal_name

    def initialize(signal_name = "INT", message = nil)
      @signal_name = signal_name.to_s.freeze
      super(message || "Interrupted by SIG#{@signal_name}")
    end

    def signal_number
      Signal.list[@signal_name] || 2
    end

    def exit_status
      128 + signal_number
    end
  end
end

require_relative "rbymtnts/path_matcher"
require_relative "rbymtnts/file_finder"
require_relative "rbymtnts/mutation"
require_relative "rbymtnts/mutators/body_statements"
require_relative "rbymtnts/mutators/node_unwrapping"
require_relative "rbymtnts/mutators/rails_context"
require_relative "rbymtnts/method_scope_resolver"
require_relative "rbymtnts/mutators/binary_operator"
require_relative "rbymtnts/mutators/heredoc_guard"
require_relative "rbymtnts/mutators/program_heredocs"
require_relative "rbymtnts/mutators/lexical_scope"
require_relative "rbymtnts/mutators/boolean"
require_relative "rbymtnts/mutators/conditional"
require_relative "rbymtnts/mutators/logical"
require_relative "rbymtnts/mutators/comparison"
require_relative "rbymtnts/mutators/arithmetic"
require_relative "rbymtnts/mutators/nil_body"
require_relative "rbymtnts/mutators/method_body"
require_relative "rbymtnts/mutators/block_body"
require_relative "rbymtnts/mutators/default_argument"
require_relative "rbymtnts/mutators/statement_removal"
require_relative "rbymtnts/mutators/erb_context"
require_relative "rbymtnts/mutators/erb_output_removal"
require_relative "rbymtnts/mutators/erb_block_body"
require_relative "rbymtnts/mutators/call_name_swap"
require_relative "rbymtnts/mutators/method_call"
require_relative "rbymtnts/mutators/safe_navigation"
require_relative "rbymtnts/mutators/numeric_replacement"
require_relative "rbymtnts/mutators/numeric_literal"
require_relative "rbymtnts/mutators/numeric_boundary"
require_relative "rbymtnts/mutators/string_literal"
require_relative "rbymtnts/mutators/string_interpolation"
require_relative "rbymtnts/mutators/heredoc"
require_relative "rbymtnts/mutators/regexp_literal"
require_relative "rbymtnts/mutators/class_declaration"
require_relative "rbymtnts/mutators/superclass_removal"
require_relative "rbymtnts/mutators/mixin_removal"
require_relative "rbymtnts/mutators/declaration_removal"
require_relative "rbymtnts/mutators/attr_accessor"
require_relative "rbymtnts/mutators/rails_declaration_removal"
require_relative "rbymtnts/mutators/rails_validation_removal"
require_relative "rbymtnts/mutators/rails_callback_removal"
require_relative "rbymtnts/mutators/rails_scope_removal"
require_relative "rbymtnts/mutators/alias_swap"
require_relative "rbymtnts/mutators/find_detect_swap"
require_relative "rbymtnts/mutators/cardinality_swap"
require_relative "rbymtnts/mutators/visibility_removal"
require_relative "rbymtnts/mutators/rails_persistence"
require_relative "rbymtnts/mutators/argument_list"
require_relative "rbymtnts/mutators/layout_keeping"
require_relative "rbymtnts/mutators/argument_removal"
require_relative "rbymtnts/mutators/argument_swap"
require_relative "rbymtnts/mutators/collection_literal"
require_relative "rbymtnts/mutators/array_element_removal"
require_relative "rbymtnts/mutators/hash_element_removal"
require_relative "rbymtnts/mutators/collection_empty"
require_relative "rbymtnts/mutators/case_branch"
require_relative "rbymtnts/mutators/rescue_nil_body"
require_relative "rbymtnts/mutators/rescue_body"
require_relative "rbymtnts/mutators/rescue_removal"
require_relative "rbymtnts/mutators/rescue_exception_removal"
require_relative "rbymtnts/mutators/rescue_clause_removal"
require_relative "rbymtnts/mutators/symbol_literal"
require_relative "rbymtnts/mutators/rails_association_dependent"
require_relative "rbymtnts/mutators/rails_normalizes_removal"
require_relative "rbymtnts/mutators/ast_spine"
require_relative "rbymtnts/mutators/logical_side_removal"
require_relative "rbymtnts/mutators/range_boundary"
require_relative "rbymtnts/mutators/rails_ar_order"
require_relative "rbymtnts/mutators/chain_removal"
require_relative "rbymtnts/mutators/rails_ar_query"
require_relative "rbymtnts/mutators/method_chain_removal"
require_relative "rbymtnts/mutators/rails_option_mutation"
require_relative "rbymtnts/mutators/rails_validation_option"
require_relative "rbymtnts/mutators/rails_callback_option"
require_relative "rbymtnts/mutators/time_direction"
require_relative "rbymtnts/mutators/rails_http_status"
require_relative "rbymtnts/mutators"
require_relative "rbymtnts/ignore_rule"
require_relative "rbymtnts/test_command_rule"
require_relative "rbymtnts/config"
require_relative "rbymtnts/source_file"
require_relative "rbymtnts/ruby_source"
require_relative "rbymtnts/erb_tags"
require_relative "rbymtnts/html_attributes"
require_relative "rbymtnts/style_strings"
require_relative "rbymtnts/erb_source"
require_relative "rbymtnts/comment_directives"
require_relative "rbymtnts/git_diff"
require_relative "rbymtnts/generator"
require_relative "rbymtnts/workspace"
require_relative "rbymtnts/command_runner"
require_relative "rbymtnts/output_excerpt"
require_relative "rbymtnts/result"
require_relative "rbymtnts/baseline_durations"
require_relative "rbymtnts/mutation_queue"
require_relative "rbymtnts/quiet_thread"
require_relative "rbymtnts/worker_group"
require_relative "rbymtnts/runner"
require_relative "rbymtnts/reporter/text"
require_relative "rbymtnts/reporter/json"
require_relative "rbymtnts/reporter/jsonl"
require_relative "rbymtnts/reporter/progress"
require_relative "rbymtnts/cli"
