# frozen_string_literal: true

require "test_helper"

class TestCommentDirectives < Minitest::Test
  def test_inline_disable_applies_only_to_current_line
    source = <<~RUBY
      def check(a, b)
        x = true # rbymtnts:disable
        y = true # rbymtnts:disable boolean -- equivalent
        z = a + b # rbymtnts:disable arithmetic, comparison -- keep plus
        w = a + b # rbymtnts:disable conditional method_call
        t = a + b # rbymtnts:disable boolean,arithmetic
        after = true
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/sample.rb")

    Rbymtnts::Mutators::NAMES.each do |mutator|
      assert directives.disabled?(2, mutator), "Line 2 should disable #{mutator}"
    end
    assert directives.disabled?(3, "boolean")
    refute directives.disabled?(3, "arithmetic")

    assert directives.disabled?(4, "arithmetic")
    assert directives.disabled?(4, "comparison")
    refute directives.disabled?(4, "boolean")

    assert directives.disabled?(5, "conditional")
    assert directives.disabled?(5, "method_call")
    refute directives.disabled?(5, "logical")

    assert directives.disabled?(6, "boolean")
    assert directives.disabled?(6, "arithmetic")
    refute directives.disabled?(6, "comparison")

    Rbymtnts::Mutators::NAMES.each do |mutator|
      refute directives.disabled?(7, mutator), "Inline disable must not leak to line 7"
    end
  end

  def test_disable_next_line_applies_only_to_following_line_and_merges_with_inline
    source = <<~RUBY
      # rbymtnts:disable-next-line
      a = true
      b = true
      # rbymtnts:disable-next-line boolean -- intentional constant
      c = true
      d = true
      # rbymtnts:disable-next-line boolean
      e = 1 + 2 # rbymtnts:disable arithmetic
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source)

    Rbymtnts::Mutators::NAMES.each do |mutator|
      assert directives.disabled?(2, mutator)
      refute directives.disabled?(3, mutator)
    end

    assert directives.disabled?(5, "boolean")
    refute directives.disabled?(5, "arithmetic")
    refute directives.disabled?(6, "boolean")

    assert directives.disabled?(8, "boolean")
    assert directives.disabled?(8, "arithmetic")
    refute directives.disabled?(8, "comparison")
  end

  def test_block_disable_and_enable_with_stacked_partial_and_unclosed_to_eof
    source = <<~RUBY
      before = true
      # rbymtnts:disable -- disable all temporarily
      in_all = true
      # rbymtnts:enable boolean -- re-enable boolean only
      still_other = true
      # rbymtnts:enable -- re-enable everything
      after_enable = true
      # rbymtnts:disable boolean
      # rbymtnts:disable arithmetic
      stacked = true
      # rbymtnts:enable arithmetic
      only_boolean_left = true
      # rbymtnts:enable
      # rbymtnts:disable arithmetic, logical -- unclosed block
      tail_1 = 1 + 2
      tail_2 = a && b
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source)

    refute directives.disabled?(1, "boolean")
    refute directives.disabled?(1, "arithmetic")

    assert directives.disabled?(2, "boolean")
    assert directives.disabled?(3, "boolean")
    assert directives.disabled?(3, "arithmetic")

    refute directives.disabled?(4, "boolean")
    refute directives.disabled?(5, "boolean")
    assert directives.disabled?(5, "arithmetic")
    assert directives.disabled?(5, "logical")

    refute directives.disabled?(7, "boolean")
    refute directives.disabled?(7, "arithmetic")

    # Stacked block disable merges without overwriting outer block
    assert directives.disabled?(10, "boolean")
    assert directives.disabled?(10, "arithmetic")
    refute directives.disabled?(10, "logical")

    assert directives.disabled?(12, "boolean")
    refute directives.disabled?(12, "arithmetic")

    # Unclosed block applies through EOF
    assert directives.disabled?(15, "arithmetic")
    assert directives.disabled?(15, "logical")
    refute directives.disabled?(15, "boolean")

    assert directives.disabled?(16, "arithmetic")
    assert directives.disabled?(16, "logical")
    assert directives.disabled?(999, "arithmetic")
    refute directives.disabled?(999, "boolean")
  end

  def test_directives_accept_optional_and_named_mutators
    source = <<~RUBY
      xs.map(&:to_s) # rbymtnts:disable alias_swap -- known equivalent
      # rbymtnts:disable-next-line alias_swap
      xs.collect(&:to_s)
      # rbymtnts:disable alias_swap
      xs.select(&:nil?)
      # rbymtnts:enable alias_swap
      xs.filter(&:nil?)
      xs.count # rbymtnts:disable cardinality_swap -- equivalent on Array
      # rbymtnts:disable-next-line cardinality_swap
      xs.size
      # rbymtnts:disable cardinality_swap
      xs.length
      # rbymtnts:enable cardinality_swap
      xs.count
      xs.find(&:even?) # rbymtnts:disable find_detect_swap -- known equivalent
      # rbymtnts:disable-next-line find_detect_swap
      xs.detect(&:odd?)
      # rbymtnts:disable find_detect_swap
      xs.find(&:nil?)
      # rbymtnts:enable find_detect_swap
      xs.detect(&:nil?)
      xs.each { |x| log(x) } # rbymtnts:disable block_body -- intentional side effect
      # rbymtnts:disable-next-line block_body
      xs.each { |x| notify(x) }
      # rbymtnts:disable block_body
      xs.each { |x| audit(x) }
      # rbymtnts:enable block_body
      xs.each { |x| keep(x) }
      def a(x = 1); x; end # rbymtnts:disable default_argument -- covered via callers
      # rbymtnts:disable-next-line default_argument
      def b(x = 1); x; end
      # rbymtnts:disable default_argument
      def c(x = 1); x; end
      # rbymtnts:enable default_argument
      def d(x = 1); x; end
      s.strip # rbymtnts:disable method_chain_removal -- normalized intentionally
      # rbymtnts:disable-next-line method_chain_removal
      s.downcase
      # rbymtnts:disable method_chain_removal
      xs.compact
      # rbymtnts:enable method_chain_removal
      xs.uniq
      begin; a; rescue KeyError, IndexError; end # rbymtnts:disable rescue_exception_removal -- covered elsewhere
      # rbymtnts:disable-next-line rescue_exception_removal
      begin; a; rescue KeyError, IndexError; end
      # rbymtnts:disable rescue_exception_removal
      begin; a; rescue KeyError, IndexError; end
      # rbymtnts:enable rescue_exception_removal
      begin; a; rescue KeyError, IndexError; end
      begin; a; rescue KeyError; b; end # rbymtnts:disable rescue_clause_removal -- covered elsewhere
      # rbymtnts:disable-next-line rescue_clause_removal
      begin; a; rescue KeyError; b; end
      # rbymtnts:disable rescue_clause_removal
      begin; a; rescue KeyError; b; end
      # rbymtnts:enable rescue_clause_removal
      begin; a; rescue KeyError; b; end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/alias.rb")

    assert directives.disabled?(1, "alias_swap")
    refute directives.disabled?(1, "method_call")
    refute directives.disabled?(1, "cardinality_swap")
    refute directives.disabled?(1, "find_detect_swap")
    refute directives.disabled?(1, "block_body")
    refute directives.disabled?(1, "default_argument")
    refute directives.disabled?(1, "method_chain_removal")
    refute directives.disabled?(1, "rescue_exception_removal")
    refute directives.disabled?(1, "rescue_clause_removal")
    assert directives.disabled?(3, "alias_swap")
    assert directives.disabled?(5, "alias_swap")
    refute directives.disabled?(7, "alias_swap")
    assert directives.disabled?(8, "cardinality_swap")
    refute directives.disabled?(8, "alias_swap")
    assert directives.disabled?(10, "cardinality_swap")
    assert directives.disabled?(12, "cardinality_swap")
    refute directives.disabled?(14, "cardinality_swap")
    assert directives.disabled?(15, "find_detect_swap")
    refute directives.disabled?(15, "alias_swap")
    assert directives.disabled?(17, "find_detect_swap")
    assert directives.disabled?(19, "find_detect_swap")
    refute directives.disabled?(21, "find_detect_swap")
    assert directives.disabled?(22, "block_body")
    refute directives.disabled?(22, "find_detect_swap")
    assert directives.disabled?(24, "block_body")
    assert directives.disabled?(26, "block_body")
    refute directives.disabled?(28, "block_body")
    assert directives.disabled?(29, "default_argument")
    refute directives.disabled?(29, "block_body")
    assert directives.disabled?(31, "default_argument")
    assert directives.disabled?(33, "default_argument")
    refute directives.disabled?(35, "default_argument")
    assert directives.disabled?(36, "method_chain_removal")
    refute directives.disabled?(36, "default_argument")
    assert directives.disabled?(38, "method_chain_removal")
    assert directives.disabled?(40, "method_chain_removal")
    refute directives.disabled?(42, "method_chain_removal")
    assert directives.disabled?(43, "rescue_exception_removal")
    refute directives.disabled?(43, "rescue_clause_removal")
    assert directives.disabled?(45, "rescue_exception_removal")
    assert directives.disabled?(47, "rescue_exception_removal")
    refute directives.disabled?(49, "rescue_exception_removal")
    assert directives.disabled?(50, "rescue_clause_removal")
    refute directives.disabled?(50, "rescue_exception_removal")
    assert directives.disabled?(52, "rescue_clause_removal")
    assert directives.disabled?(54, "rescue_clause_removal")
    refute directives.disabled?(56, "rescue_clause_removal")
  end

  def test_directives_accept_numeric_and_string_literal_mutator_names
    source = <<~RUBY
      LIMIT = 10 # rbymtnts:disable numeric_literal -- configured threshold
      # rbymtnts:disable-next-line string_literal
      LABEL = "prod"
      # rbymtnts:disable numeric_literal, string_literal
      RATE = 1.5
      TAG = "v1"
      # rbymtnts:enable numeric_literal, string_literal
      AFTER_NUM = 2
      AFTER_STR = "ok"
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/literals.rb")

    assert directives.disabled?(1, "numeric_literal")
    refute directives.disabled?(1, "string_literal")
    assert directives.disabled?(3, "string_literal")
    refute directives.disabled?(3, "numeric_literal")
    assert directives.disabled?(5, "numeric_literal")
    assert directives.disabled?(5, "string_literal")
    assert directives.disabled?(6, "numeric_literal")
    assert directives.disabled?(6, "string_literal")
    refute directives.disabled?(8, "numeric_literal")
    refute directives.disabled?(9, "string_literal")
  end

  def test_directives_ignore_declaration_mutators_inline_next_line_and_block
    source = <<~RUBY
      class Child < Base # rbymtnts:disable superclass_removal -- required hierarchy
        # rbymtnts:disable-next-line mixin_removal
        include Auditable
        extend Trackable
        # rbymtnts:disable declaration_removal, attr_accessor
        alias_method :full_name, :name
        delegate :email,
          to: :profile
        attr_accessor :title
        # rbymtnts:enable declaration_removal, attr_accessor
        attr_reader :code
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/child.rb")
    generator = Rbymtnts::Generator.new(
      mutators: Rbymtnts::Mutators.build(%w[superclass_removal mixin_removal declaration_removal attr_accessor])
    )
    active, ignored_count = generator.generate_filtered("lib/child.rb", source) { |m| directives.ignored?(m) }

    assert_equal 2, active.size
    assert_equal ["mixin_removal", "attr_accessor"], active.map(&:mutator)
    assert_equal ["extend Trackable", "attr_reader :code"], active.map(&:original)
    # Ignored: superclass_removal(1) + include(1) + alias_method(1) + delegate(1) + attr_accessor(3) = 7
    assert_equal 7, ignored_count
  end

  def test_directives_ignore_declarations_inside_concern_blocks_inline_next_line_and_block
    source = <<~RUBY
      module Trackable
        extend ActiveSupport::Concern # rbymtnts:disable mixin_removal -- required
        included do
          # rbymtnts:disable-next-line mixin_removal
          include Auditable
          extend Finders
          delegate :email, to: :profile # rbymtnts:disable declaration_removal
          # rbymtnts:disable attr_accessor, visibility_removal
          attr_accessor :title
          private :secret,
                  :token
          # rbymtnts:enable attr_accessor, visibility_removal
          alias_method :label, :name
          private :hidden, # rbymtnts:disable visibility_removal -- only hidden
                  :internal
        end
        class_methods do
          attr_reader :registry # rbymtnts:disable attr_accessor
          public
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/trackable.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[mixin_removal declaration_removal attr_accessor visibility_removal])
    active, ignored_count = generator.generate_filtered("lib/trackable.rb", source) { |m| directives.ignored?(m) }

    assert_equal(
      [[6, "mixin_removal", "extend Finders"], [13, "declaration_removal", "alias_method :label, :name"],
        [15, "visibility_removal", ":internal"], [19, "visibility_removal", "public"]],
      active.map { |m| [m.start_line, m.mutator, m.original] }
    )
    # Ignored: extend Concern(1) + include(1) + delegate(1) + attr_accessor(3) + secret/token(2) + hidden(1) + registry(1) = 10
    assert_equal 10, ignored_count
  end

  def test_directives_ignore_rails_validation_removal_inline_next_line_block_and_multiline
    source = <<~RUBY
      class User < ApplicationRecord
        validates :name, presence: true # rbymtnts:disable rails_validation_removal -- covered elsewhere
        # rbymtnts:disable-next-line rails_validation_removal
        validates_presence_of :email
        validate :check_owner
        # rbymtnts:disable rails_validation_removal
        validates_uniqueness_of :email
        validate do
          errors.add(:base, "blocked") if blocked?
        end
        # rbymtnts:enable rails_validation_removal
        validates_each :first_name do |record, attr, value| # rbymtnts:disable rails_validation_removal
          record.errors.add(attr, "blank") if value.blank?
        end
        validates(
          :nickname,
          presence: true
        ) # rbymtnts:disable rails_validation_removal
      end

      module Trackable
        extend ActiveSupport::Concern
        included do
          # rbymtnts:disable-next-line rails_validation_removal
          validates :note, presence: true
          validates! :token, presence: true
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "app/models/user.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[rails_validation_removal])
    active, ignored_count = generator.generate_filtered("app/models/user.rb", source) { |m| directives.ignored?(m) }

    assert_equal(
      [[5, "validate :check_owner"], [26, "validates! :token, presence: true"]],
      active.map { |m| [m.start_line, m.original] }
    )
    # Ignored: inline(1) + next-line(1) + block(2) + first line of a multi-line declaration(1) + last line of a multi-line declaration(1) + concern next-line(1) = 7
    assert_equal 7, ignored_count
  end

  def test_directives_ignore_rails_callback_removal_inline_next_line_block_and_multiline
    source = <<~RUBY
      class PostsController < ApplicationController
        before_action :authenticate, only: :show # rbymtnts:disable rails_callback_removal -- covered elsewhere
        # rbymtnts:disable-next-line rails_callback_removal
        skip_before_action :verify_authenticity_token
        after_action :log_request
        # rbymtnts:disable rails_callback_removal
        around_action :measure
        prepend_before_action do
          head :forbidden unless allowed?
        end
        # rbymtnts:enable rails_callback_removal
        before_action do # rbymtnts:disable rails_callback_removal
          @loaded = true
        end
        after_action(
          :track,
          only: :show
        ) # rbymtnts:disable rails_callback_removal
      end

      module Trackable
        extend ActiveSupport::Concern
        included do
          # rbymtnts:disable-next-line rails_callback_removal
          after_save :touch_owner
          after_commit :publish
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "app/controllers/posts_controller.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[rails_callback_removal])
    active, ignored_count = generator.generate_filtered("app/controllers/posts_controller.rb", source) { |m| directives.ignored?(m) }

    assert_equal(
      [[5, "after_action :log_request"], [26, "after_commit :publish"]],
      active.map { |m| [m.start_line, m.original] }
    )
    # Ignored: inline(1) + next-line(1) + block(2) + first line of a multi-line declaration(1) + last line of a multi-line declaration(1) + concern next-line(1) = 7
    assert_equal 7, ignored_count
  end

  def test_directives_ignore_case_branch_inline_next_line_block_and_per_condition
    source = <<~RUBY
      def label(x)
        case x
        when 1 then :one # rbymtnts:disable case_branch -- one is a placeholder
        # rbymtnts:disable-next-line case_branch
        when 2, 3 then :few
        when 4
          :four
        # rbymtnts:disable case_branch
        when 5 then :five
        # rbymtnts:enable case_branch
        when 6,
          7 # rbymtnts:disable case_branch
          :many
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/label.rb")
    generator = Rbymtnts::Generator.for_mutators(["case_branch"])
    active, ignored_count = generator.generate_filtered("lib/label.rb", source) { |m| directives.ignored?(m) }

    # The removal of the last condition spans only the lines from the comma before it, so a directive on
    # its line ignores that removal alone, not the removal of the clause, whose lines go on to the body
    assert_equal(
      [
        [6, "when 4\n    :four"],
        [11, "when 6,\n    7 # rbymtnts:disable case_branch\n    :many"],
        [11, "6,"]
      ],
      active.map { |m| [m.start_line, m.original] }
    )
    # Ignored: inline(1) + next-line(the clause and its 2 conditions) + block(1) + condition 7(1) = 6
    assert_equal 6, ignored_count
  end

  def test_directives_ignore_rescue_body_inline_next_line_block_and_per_body
    source = <<~RUBY
      def load(path)
        read(path)
      rescue KeyError
        :missing # rbymtnts:disable rescue_body -- callers check for a missing key
      rescue TypeError
        # rbymtnts:disable-next-line rescue_body
        :wrong
      rescue IOError
        # rbymtnts:disable rescue_body
        :io
        # rbymtnts:enable rescue_body
      rescue ArgumentError
        log
        :bad
      rescue RangeError
        log
        :far # rbymtnts:disable rescue_body
      end

      def parse(s) = Integer(s) rescue 0 # rbymtnts:disable rescue_body
      def size = count rescue -1
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/load.rb")
    generator = Rbymtnts::Generator.for_mutators(["rescue_body"])
    active, ignored_count = generator.generate_filtered("lib/load.rb", source) { |m| directives.ignored?(m) }

    assert_equal [[13, "log\n  :bad"], [21, "-1"]], active.map { |m| [m.start_line, m.original] }
    # Ignored: inline(1) + next-line(1) + block(1) + inline on the last line of a body(1) + modifier(1) = 5
    assert_equal 5, ignored_count
  end

  def test_directives_ignore_regexp_inline_next_line_block_and_inside_multi_line_literals
    source = <<~'RUBY'
      class Format
        CODE = /\A\d+\z/ # rbymtnts:disable regexp -- legacy codes
        # rbymtnts:disable-next-line regexp
        NAME = /^[a-z]+$/
        # rbymtnts:disable regexp
        TAG = /v?/
        # rbymtnts:enable regexp
        SLUG = /
          \A [a-z]+   # words
          \z
        /x # rbymtnts:disable regexp
        WORD = /^w+$/
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/format.rb")
    generator = Rbymtnts::Generator.for_mutators(["regexp"])
    active, ignored_count = generator.generate_filtered("lib/format.rb", source) { |m| directives.ignored?(m) }

    # The # on line 9 starts a comment of the pattern, so only the flag on the closing line is ignored there
    assert_equal [[9, '\A'], [9, "+"], [10, '\z'], [12, "^"], [12, "+"], [12, "$"], [12, "/"]], active.map { |m| [m.start_line, m.original] }
    # Ignored: inline(3) + next-line(4) + block(2) + flag on the closing line(1) = 10
    assert_equal 10, ignored_count
  end

  def test_directives_ignore_collection_mutators_inline_next_line_block_and_per_element
    source = <<~RUBY
      class Catalog
        CODES = [1, 2] # rbymtnts:disable array_element_removal -- order is fixed
        # rbymtnts:disable-next-line collection_empty
        NAMES = {a: 1, b: 2}
        # rbymtnts:disable hash_element_removal, collection_empty
        LIMITS = {min: 1, max: 2}
        # rbymtnts:enable hash_element_removal, collection_empty
        TAGS = [
          :new, # rbymtnts:disable array_element_removal
          :old
        ]
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/catalog.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[array_element_removal hash_element_removal collection_empty])
    active, ignored_count = generator.generate_filtered("lib/catalog.rb", source) { |m| directives.ignored?(m) }

    # Element removals change only their element's line, so a directive there selects that element alone;
    # emptying a multi-line literal is ignored by a directive on its first or last line
    assert_equal(
      [
        [2, "collection_empty", "[1, 2]"],
        [4, "hash_element_removal", "a: 1, "],
        [4, "hash_element_removal", ", b: 2"],
        [10, "array_element_removal", ":old"],
        [8, "collection_empty", "[\n    :new, # rbymtnts:disable array_element_removal\n    :old\n  ]"]
      ],
      active.map { |m| [m.start_line, m.mutator, m.original] }
    )
    # Ignored: inline(2) + next-line(1) + block(hash 2 + empty 1) + per-element(1) = 7
    assert_equal 7, ignored_count
  end

  def test_directives_ignore_string_interpolation_and_heredoc_inline_next_line_and_block
    source = <<~RUBY
      def render(name)
        a = "a\#{name}" # rbymtnts:disable string_interpolation -- covered elsewhere
        # rbymtnts:disable-next-line string_interpolation
        b = "b\#{name}"
        c = "c\#{name}"
        # rbymtnts:disable heredoc, string_interpolation
        d = <<~EOS
          d \#{name}
        EOS
        # rbymtnts:enable heredoc, string_interpolation
        e = <<~EOS # rbymtnts:disable heredoc -- opener inline ignores heredoc body only
          e \#{name}
        EOS
        [a, b, c, d, e]
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/render.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[string_interpolation heredoc])
    active, ignored_count = generator.generate_filtered("lib/render.rb", source) { |m| directives.ignored?(m) }

    assert_equal(
      [
        [5, "string_interpolation", "\#{name}"],
        [5, "string_interpolation", "\"c\#{name}\""],
        [12, "string_interpolation", "\#{name}"]
      ],
      active.map { |m| [m.start_line, m.mutator, m.original] }
    )
    # Ignored: inline(2) + next-line(2) + block around the heredoc(heredoc 1 + string_interpolation 1) + opener inline(heredoc 1) = 7
    assert_equal 7, ignored_count
  end

  def test_directives_ignore_rails_scope_removal_inline_next_line_block_and_multiline
    source = <<~RUBY
      class Post < ApplicationRecord
        scope :published, -> { where(published: true) } # rbymtnts:disable rails_scope_removal -- covered elsewhere
        # rbymtnts:disable-next-line rails_scope_removal
        default_scope { where(deleted_at: nil) }
        scope :recent, -> { order(created_at: :desc) }
        # rbymtnts:disable rails_scope_removal
        scope :draft, -> { where(published: false) }
        scope :named, ->(name) { where(name:) } do
          def labels = map(&:name)
        end
        # rbymtnts:enable rails_scope_removal
        default_scope do # rbymtnts:disable rails_scope_removal
          order(:position)
        end
        scope(
          :pinned,
          -> { where(pinned: true) }
        ) # rbymtnts:disable rails_scope_removal
      end

      module Visible
        extend ActiveSupport::Concern
        included do
          # rbymtnts:disable-next-line rails_scope_removal
          scope :visible, -> { where(visible: true) }
          default_scope { order(:id) }
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "app/models/post.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[rails_scope_removal])
    active, ignored_count = generator.generate_filtered("app/models/post.rb", source) { |m| directives.ignored?(m) }

    assert_equal(
      [[5, "scope :recent, -> { order(created_at: :desc) }"], [26, "default_scope { order(:id) }"]],
      active.map { |m| [m.start_line, m.original] }
    )
    # Ignored: inline(1) + next-line(1) + block(2) + first line of a multi-line declaration(1) + last line of a multi-line declaration(1) + concern next-line(1) = 7
    assert_equal 7, ignored_count
  end

  def test_directives_ignore_statement_removal_inline_next_line_block_and_multiline
    source = <<~RUBY
      class Poster
        def post(log, id)
          log.push(:inline_ignored) # rbymtnts:disable statement_removal -- audit only
          # rbymtnts:disable-next-line statement_removal
          log.push(:next_line_ignored)
          log.push(:kept_a)
          # rbymtnts:disable statement_removal
          log.push(
            :block_multiline
          )
          log << :block_shovel
          # rbymtnts:enable statement_removal
          log.push(
            :kept_multiline
          )
          :ok
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/poster.rb")
    generator = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::StatementRemoval.new])
    active, ignored_count = generator.generate_filtered("lib/poster.rb", source) { |m| directives.ignored?(m) }

    assert_equal ["statement_removal", "statement_removal"], active.map(&:mutator)
    assert_equal ["log.push(:kept_a)", "log.push(\n      :kept_multiline\n    )"], active.map(&:original)
    assert_equal 4, ignored_count
  end

  def test_directives_ignore_numeric_boundary_inline_next_line_block_and_literal_dedup
    source = <<~RUBY
      class Thresholds
        INLINE_IGNORED = 10 # rbymtnts:disable numeric_boundary -- boundary intentionally relaxed
        # rbymtnts:disable-next-line numeric_boundary
        NEXT_LINE_IGNORED = 0
        KEPT_ZERO = 0
        # rbymtnts:disable numeric_boundary
        BLOCK_A = -5
        BLOCK_B = 0x10
        # rbymtnts:enable numeric_boundary
        ONLY_LITERAL_DISABLED = 1 # rbymtnts:disable numeric_literal
        ONLY_BOUNDARY_DISABLED = 1 # rbymtnts:disable numeric_boundary
        BOTH_DISABLED = 1 # rbymtnts:disable numeric_literal, numeric_boundary
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/thresholds.rb")
    boundary_only = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::NumericBoundary.new])
    active_b, ignored_b = boundary_only.generate_filtered("lib/thresholds.rb", source) { |m| directives.ignored?(m) }

    assert_equal [["0", "-1"], ["0", "1"], ["1", "0"], ["1", "2"]],
      active_b.map { |m| [m.original, m.replacement] }
    assert_equal 12, ignored_b

    combined = Rbymtnts::Generator.new(
      mutators: [Rbymtnts::Mutators::NumericLiteral.new, Rbymtnts::Mutators::NumericBoundary.new]
    )
    active_c, ignored_c = combined.generate_filtered("lib/thresholds.rb", source) { |m| directives.ignored?(m) }

    by_line = active_c.group_by(&:start_line).transform_values { |ms| ms.map { |m| [m.mutator, m.replacement] } }
    assert_equal [["numeric_literal", "0"]], by_line[2]
    assert_nil by_line[4]
    assert_equal [["numeric_boundary", "-1"], ["numeric_boundary", "1"]], by_line[5]
    assert_equal [["numeric_literal", "0"]], by_line[7]
    assert_equal [["numeric_literal", "0"]], by_line[8]
    # Disabling only numeric_literal on `1` keeps numeric_boundary's `0` and `2` active
    assert_equal [["numeric_boundary", "0"], ["numeric_boundary", "2"]], by_line[10]
    # Disabling only numeric_boundary on `1` keeps numeric_literal's `0` active
    assert_equal [["numeric_literal", "0"]], by_line[11]
    # Disabling both hides both `0` and `2`
    assert_nil by_line[12]
    # Ignored: line 2 (2), line 4 (2), line 7 (2), line 8 (2), line 10 (0: shared 0 active), line 11 (1: `2`), line 12 (2: shared `0` + `2`) = 11
    assert_equal 11, ignored_c
  end

  def test_directives_ignore_visibility_removal_inline_next_line_block_and_unselected
    source = <<~RUBY
      class Account
        private :pin, :token # rbymtnts:disable visibility_removal -- intentionally hidden
        # rbymtnts:disable-next-line visibility_removal
        protected
        def compare_key; end
        public
        def summary; end
        # rbymtnts:disable visibility_removal
        private def audit; end
        private_class_method :build,
          :create
        # rbymtnts:enable visibility_removal
        private
        def internal; end
        private :a,
                :b, # rbymtnts:disable visibility_removal -- only b
                :c
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/account.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[mixin_removal visibility_removal])
    active, ignored_count = generator.generate_filtered("lib/account.rb", source) { |m| directives.ignored?(m) }

    # An end-of-line directive inside a multi-line list ignores only the name on its line.
    assert_equal [[6, "public"], [13, "private"], [15, ":a"], [17, ":c"]], active.map { |m| [m.start_line, m.original] }
    # Ignored: line 2 (2 names) + line 4 (1) + line 9 (1) + lines 10-11 (2 names) + line 16 (1) = 7
    assert_equal 7, ignored_count

    # Without visibility_removal selected, the same directives are valid and nothing is generated or ignored
    default_active, default_ignored = Rbymtnts::Generator.for_mutators(%w[mixin_removal])
      .generate_filtered("lib/account.rb", source) { |m| directives.ignored?(m) }
    assert_empty default_active
    assert_equal 0, default_ignored
  end

  def test_directives_ignore_argument_mutators_inline_next_line_block_and_unselected
    source = <<~RUBY
      class Mailer
        def deliver(to, subject, body)
          send_mail(to, subject) # rbymtnts:disable argument_removal -- both are required
          # rbymtnts:disable-next-line argument_swap
          send_mail(subject, body)
          send_mail(body, to)
          # rbymtnts:disable argument_removal, argument_swap
          log(to, body)
          # rbymtnts:enable argument_removal, argument_swap
          notify(to,
            body) # rbymtnts:disable argument_swap
          notify subject, # rbymtnts:disable argument_removal
            body
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/mailer.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[mixin_removal argument_removal argument_swap])
    active, ignored_count = generator.generate_filtered("lib/mailer.rb", source) { |m| directives.ignored?(m) }

    # A mutation is ignored by a directive on its first or last line: the swap on lines 10-11 by the one
    # on line 11 (removing `body` there changes only line 11), and both removals from `notify subject, ...`
    # (which start on line 12) by the one there
    assert_equal(
      [
        [3, "argument_swap", "to, subject"],
        [5, "argument_removal", "subject, "],
        [5, "argument_removal", ", body"],
        [6, "argument_removal", "body, "],
        [6, "argument_removal", ", to"],
        [6, "argument_swap", "body, to"],
        [10, "argument_removal", "to,"],
        [11, "argument_removal", "body"],
        [12, "argument_swap", " subject, # rbymtnts:disable argument_removal\n      body"]
      ],
      active.map { |m| [m.start_line, m.mutator, m.original] }
    )
    # Ignored: removals on lines 3, 8 and 12 (2 each), swaps on lines 5, 8 and 10-11
    assert_equal 9, ignored_count

    # Without the argument mutators selected, the same directives are valid and nothing is generated or ignored
    default_active, default_ignored = Rbymtnts::Generator.for_mutators(%w[mixin_removal])
      .generate_filtered("lib/mailer.rb", source) { |m| directives.ignored?(m) }
    assert_empty default_active
    assert_equal 0, default_ignored
  end

  def test_directives_ignore_symbol_literal_inline_next_line_block_and_unselected
    source = <<~RUBY
      class Order
        def status(paid)
          return :paid if paid # rbymtnts:disable symbol_literal -- the caller only checks truthiness
          # rbymtnts:disable-next-line symbol_literal
          log(:pending)
          # rbymtnts:disable symbol_literal
          notify(:audit, level: :info)
          # rbymtnts:enable symbol_literal
          [:draft,
            :open] # rbymtnts:disable symbol_literal
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/order.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[mixin_removal symbol_literal])
    active, ignored_count = generator.generate_filtered("lib/order.rb", source) { |m| directives.ignored?(m) }

    # Each symbol is a mutation of its own line, so only `:open` on line 10 is ignored there
    assert_equal [[9, "symbol_literal", ":draft"]], active.map { |m| [m.start_line, m.mutator, m.original] }
    # Ignored: :paid, :pending, :audit, :info and :open
    assert_equal 5, ignored_count

    # Without symbol_literal selected, the same directives are valid and nothing is generated or ignored
    default_active, default_ignored = Rbymtnts::Generator.for_mutators(%w[mixin_removal])
      .generate_filtered("lib/order.rb", source) { |m| directives.ignored?(m) }
    assert_empty default_active
    assert_equal 0, default_ignored
  end

  def test_directives_ignore_rails_persistence_inline_next_line_block_and_unselected
    source = <<~RUBY
      class ImportJob
        def perform(rows, user)
          user.save! # rbymtnts:disable rails_persistence -- failure is reported by the caller
          # rbymtnts:disable-next-line rails_persistence
          User.create!(name: rows.first)
          user.update!(imported: true)
          # rbymtnts:disable rails_persistence
          user.destroy!
          User.find_or_create_by!(name: rows.last)
          # rbymtnts:enable rails_persistence
          User.where(name: rows).first_or_create!
          User.create_or_find_by!(name: rows.first) # rbymtnts:disable mixin_removal
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "app/jobs/import_job.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[mixin_removal rails_persistence])
    active, ignored_count = generator.generate_filtered("app/jobs/import_job.rb", source) { |m| directives.ignored?(m) }

    assert_equal(
      [[6, "update!"], [11, "first_or_create!"], [12, "create_or_find_by!"]],
      active.map { |m| [m.start_line, m.original] }
    )
    # Ignored: lines 3, 5, 8 and 9
    assert_equal 4, ignored_count

    # Without rails_persistence selected, the same directives are valid and nothing is generated or ignored
    default_active, default_ignored = Rbymtnts::Generator.for_mutators(%w[mixin_removal])
      .generate_filtered("app/jobs/import_job.rb", source) { |m| directives.ignored?(m) }
    assert_empty default_active
    assert_equal 0, default_ignored
  end

  def test_multibyte_inline_vs_standalone_distinction_bom_crlf_and_non_utf8
    source = <<~RUBY
      "あいうえお" # rbymtnts:disable
      x = true
      "かきくけこ"
        # rbymtnts:disable-next-line boolean -- 日本語の理由
      y = true
      z = true
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source)

    # Line 1 has multibyte code before `#`, so it is inline (line 1 only, NOT a block)
    assert directives.disabled?(1, "boolean")
    refute directives.disabled?(2, "boolean")

    # Line 4 is indented standalone disable-next-line -> disables line 5 only
    assert directives.disabled?(5, "boolean")
    refute directives.disabled?(5, "arithmetic")
    refute directives.disabled?(6, "boolean")

    # UTF-8 BOM on line 1 before standalone vs inline disable
    bom_source = "\xEF\xBB\xBF  # rbymtnts:disable boolean\nx = true\n"
    bom_directives = Rbymtnts::CommentDirectives.parse(bom_source)
    assert bom_directives.disabled?(2, "boolean")

    bom_inline_source = "\xEF\xBB\xBFx = true # rbymtnts:disable boolean\ny = true\n"
    bom_inline_directives = Rbymtnts::CommentDirectives.parse(bom_inline_source)
    assert bom_inline_directives.disabled?(1, "boolean")
    refute bom_inline_directives.disabled?(2, "boolean")

    short_line1_inline = "a # rbymtnts:disable boolean\ny = true\n"
    short_line1_directives = Rbymtnts::CommentDirectives.parse(short_line1_inline)
    assert short_line1_directives.disabled?(1, "boolean")
    refute short_line1_directives.disabled?(2, "boolean")

    non_line1_bom = "x = 1\n\xEF\xBB\xBF# rbymtnts:disable boolean\ny = true\n"
    non_line1_directives = Rbymtnts::CommentDirectives.parse(non_line1_bom)
    assert non_line1_directives.disabled?(2, "boolean")
    refute non_line1_directives.disabled?(3, "boolean")

    # CRLF line endings
    crlf_source = "x = true # rbymtnts:disable boolean -- crlf\r\ny = true\r\n"
    crlf_directives = Rbymtnts::CommentDirectives.parse(crlf_source)
    assert crlf_directives.disabled?(1, "boolean")
    refute crlf_directives.disabled?(2, "boolean")

    # EUC-JP encoding with multibyte code and Japanese reason
    euc_source = "# encoding: euc-jp\n\"あいう\" # rbymtnts:disable boolean -- 理由\ny = true\n".encode("EUC-JP")
    euc_directives = Rbymtnts::CommentDirectives.parse(euc_source)
    assert euc_directives.disabled?(2, "boolean")
    refute euc_directives.disabled?(3, "boolean")
  end

  def test_excludes_embdoc_comments_strings_heredocs_and_non_directive_comments
    source = <<~RUBY
      =begin
      # rbymtnts:disable
      # rbymtnts:disable unknown_mutator
      =end
      a = true
      s = "# rbymtnts:disable unknown_mutator"
      h = <<~TXT
        # rbymtnts:disable unknown_mutator
      TXT
      # Note: see rbymtnts:disable unknown_mutator for details
      b = true
      __END__
      # rbymtnts:disable unknown_mutator
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source)
    refute directives.disabled?(5, "boolean")
    refute directives.disabled?(11, "boolean")
  end

  def test_heredoc_interpolation_comment_order_is_sorted_by_source_offset
    source = <<~RUBY
      # rbymtnts:disable boolean
      s = <<~TXT # rbymtnts:disable arithmetic
        \#{
          # rbymtnts:enable boolean
          true
        }
      TXT
      after = true
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source)
    assert directives.disabled?(2, "boolean")
    assert directives.disabled?(2, "arithmetic")
    refute directives.disabled?(5, "boolean")
    refute directives.disabled?(8, "boolean")

    # Prism emits the interpolation comment (line 3) before the opener line comment (line 1);
    # sorting by start_offset guarantees line 1's invalid directive is reported first.
    error_source = <<~RUBY
      s = <<~TXT # rbymtnts:disable opener_bogus
        \#{
          # rbymtnts:disable interp_bogus
          true
        }
      TXT
    RUBY
    error = assert_raises(Rbymtnts::DirectiveError) do
      Rbymtnts::CommentDirectives.parse(error_source, file_path: "lib/heredoc.rb")
    end
    assert_match(/lib\/heredoc\.rb:1:.*opener_bogus/, error.message)
  end

  def test_method_body_and_multiline_expression_directive_boundaries
    source = <<~RUBY
      class Sample
        # rbymtnts:disable-next-line
        def disabled_above_all
          a = true
          a
        end

        def disabled_inline_all # rbymtnts:disable
          a = true
          a
        end

        def disabled_single_line_body
          compute # rbymtnts:disable method_body
        end

        def disabled_body_block(x)
          # rbymtnts:disable
          y = x + 1
          y
          # rbymtnts:enable
        end

        def disabled_rescue_body_block
          # rbymtnts:disable
          risky
        rescue StandardError
          nil
          # rbymtnts:enable

          # trailing comment before end
        end

        def partial_rescue_body_block
          # rbymtnts:disable
          risky
          # rbymtnts:enable
        rescue StandardError
          fallback
        end

        def disabled_first_body_line
          x = true # rbymtnts:disable
          x
        end

        def disabled_last_body_line
          x = 1
          x + 2 # rbymtnts:disable
        end

        def disabled_first_and_last_body_lines
          x = true # rbymtnts:disable
          y = 1 + 2
          x && y # rbymtnts:disable
        end

        def endless_disabled = true # rbymtnts:disable

        def multiline_start_next_line(a, b)
          # rbymtnts:disable-next-line conditional
          if a &&
             b
            1
          end
        end

        def multiline_start_inline(a, b)
          if a && # rbymtnts:disable conditional
             b
            1
          end
        end

        def multiline_end_inline(a, b)
          if a &&
             b # rbymtnts:disable conditional
            1
          end
        end

        def multiline_end_next_line(a, b)
          if a &&
             # rbymtnts:disable-next-line conditional
             b
            1
          end
        end

        def multiline_inner_disable(items)
          if items.any? { |i|
               i.ok? && true # rbymtnts:disable
             }
            1
          end
        end

        # rbymtnts:disable
        def skipped_block(a)
          a + 1
        end
        # rbymtnts:enable
      end
    RUBY

    mutations = Rbymtnts::Generator.new.generate("lib/sample.rb", source)
    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/sample.rb")

    find_m = ->(scope, mutator) { mutations.find { |m| m.method_scope == scope && m.mutator == mutator } }

    # Untyped def-line disable-next-line & inline disable ignore method_body only, NOT inner statements
    assert directives.ignored?(find_m.call("Sample#disabled_above_all", "method_body"))
    refute directives.ignored?(find_m.call("Sample#disabled_above_all", "boolean"))

    assert directives.ignored?(find_m.call("Sample#disabled_inline_all", "method_body"))
    refute directives.ignored?(find_m.call("Sample#disabled_inline_all", "boolean"))

    # Single-line body & whole-body block disable (including rescue/ensure with trailing enable/blank/comment)
    assert directives.ignored?(find_m.call("Sample#disabled_single_line_body", "method_body"))
    assert directives.ignored?(find_m.call("Sample#disabled_body_block", "method_body"))
    assert directives.ignored?(find_m.call("Sample#disabled_body_block", "arithmetic"))
    assert directives.ignored?(find_m.call("Sample#disabled_rescue_body_block", "method_body"))
    refute directives.ignored?(find_m.call("Sample#partial_rescue_body_block", "method_body"))

    # Partial body line disables (first only, last only, first+last with middle enabled) must NOT ignore method_body
    assert directives.ignored?(find_m.call("Sample#disabled_first_body_line", "boolean"))
    refute directives.ignored?(find_m.call("Sample#disabled_first_body_line", "method_body"))
    assert directives.ignored?(find_m.call("Sample#disabled_last_body_line", "arithmetic"))
    refute directives.ignored?(find_m.call("Sample#disabled_last_body_line", "method_body"))
    assert directives.ignored?(find_m.call("Sample#disabled_first_and_last_body_lines", "boolean"))
    assert directives.ignored?(find_m.call("Sample#disabled_first_and_last_body_lines", "logical"))
    refute directives.ignored?(find_m.call("Sample#disabled_first_and_last_body_lines", "method_body"))

    # Endless def has def and body on the same line -> both ignored
    assert directives.ignored?(find_m.call("Sample#endless_disabled", "method_body"))
    assert directives.ignored?(find_m.call("Sample#endless_disabled", "boolean"))

    # Multi-line conditional disabled on start_line or end_line (inline or disable-next-line)
    %w[
      Sample#multiline_start_next_line
      Sample#multiline_start_inline
      Sample#multiline_end_inline
      Sample#multiline_end_next_line
    ].each do |scope|
      conds = mutations.select { |m| m.method_scope == scope && m.mutator == "conditional" }
      refute_empty conds, "Expected conditional mutations for #{scope}"
      assert conds.all? { |m| directives.ignored?(m) }, "Expected conditional ignored for #{scope}"
    end
    refute directives.ignored?(find_m.call("Sample#multiline_end_inline", "logical"))

    # Disabling a middle line inside a 3-line conditional does NOT ignore the outer conditional
    inner_conds = mutations.select { |m| m.method_scope == "Sample#multiline_inner_disable" && m.mutator == "conditional" }
    refute_empty inner_conds
    assert inner_conds.none? { |m| directives.ignored?(m) }
    assert directives.ignored?(find_m.call("Sample#multiline_inner_disable", "boolean"))
    assert directives.ignored?(find_m.call("Sample#multiline_inner_disable", "logical"))

    # Block disable around whole method ignores method_body and inner mutations
    skipped = mutations.select { |m| m.method_scope == "Sample#skipped_block" }
    refute_empty skipped
    assert skipped.all? { |m| directives.ignored?(m) }

    # Rescue method body with trailing =begin/=end after # rbymtnts:enable also ignores method_body
    embdoc_rescue = "def q\n  # rbymtnts:disable\n  risky\nrescue StandardError\n  nil\n  # rbymtnts:enable\n=begin\n  # rbymtnts:disable bogus\n=end\nend\n"
    embdoc_mut = Rbymtnts::Generator.new.generate("lib/embdoc.rb", embdoc_rescue).find { |m| m.mutator == "method_body" }
    embdoc_dir = Rbymtnts::CommentDirectives.parse(embdoc_rescue, file_path: "lib/embdoc.rb")
    assert embdoc_dir.ignored?(embdoc_mut)

    # Code immediately after =end must remain a code line (not swallowed by EmbDocComment end_line)
    embdoc_before_active = "def q\n  # rbymtnts:disable\n  risky\n  # rbymtnts:enable\n=begin\ndoc\n=end\n  after_code\nend\n"
    embdoc_active_mut = Rbymtnts::Generator.new.generate("lib/embdoc.rb", embdoc_before_active).find { |m| m.mutator == "method_body" }
    embdoc_active_dir = Rbymtnts::CommentDirectives.parse(embdoc_before_active, file_path: "lib/embdoc.rb")
    refute embdoc_active_dir.ignored?(embdoc_active_mut)

    embdoc_before_single_disabled = "def q\n=begin\ndoc\n=end\n  risky # rbymtnts:disable method_body\nend\n"
    embdoc_single_mut = Rbymtnts::Generator.new.generate("lib/embdoc.rb", embdoc_before_single_disabled).find { |m| m.mutator == "method_body" }
    embdoc_single_dir = Rbymtnts::CommentDirectives.parse(embdoc_before_single_disabled, file_path: "lib/embdoc.rb")
    assert embdoc_single_dir.ignored?(embdoc_single_mut)
  end

  def test_constructor_is_private_and_mutation_validates_def_line
    assert_raises(NoMethodError) do
      Rbymtnts::CommentDirectives.new(line_disables: {}, block_transitions: [])
    end

    [0, -1, 1.5, "1"].each do |bad_def_line|
      error = assert_raises(ArgumentError, "Expected ArgumentError for def_line=#{bad_def_line.inspect}") do
        Rbymtnts::Mutation.new(
          file_path: "lib/a.rb",
          mutator: "method_body",
          start_offset: 0,
          end_offset: 4,
          start_line: 2,
          end_line: 2,
          original: "true",
          replacement: "nil",
          before_lines: ["true"],
          after_lines: ["nil"],
          def_line: bad_def_line
        )
      end
      assert_match(/Invalid def_line/, error.message)
    end

    [[0, 1], [5, 3], [nil, 1], [1, nil], [1.5, 2], [1, 2.5], [1, "2"]].each do |bad_start, bad_end|
      error = assert_raises(ArgumentError, "Expected ArgumentError for lines #{bad_start.inspect}..#{bad_end.inspect}") do
        Rbymtnts::Mutation.new(
          file_path: "lib/a.rb",
          mutator: "method_body",
          start_offset: 0,
          end_offset: 4,
          start_line: bad_start,
          end_line: bad_end,
          original: "true",
          replacement: "nil",
          before_lines: ["true"],
          after_lines: ["nil"],
          def_line: 1
        )
      end
      assert_match(/Invalid line range/, error.message)
    end
  end

  def test_syntax_errors_raise_execution_error_before_directive_validation
    broken_string = <<~RUBY
      def foo
        x = ("hello
        bar("# rbymtnts:disable-next-line boolean")
      end
    RUBY
    err1 = assert_raises(Rbymtnts::ExecutionError) do
      Rbymtnts::CommentDirectives.parse(broken_string, file_path: "lib/broken.rb")
    end
    assert_match(%r{Failed to parse lib/broken\.rb}, err1.message)

    broken_with_bad_directive = "def foo(\n  # rbymtnts:disable bogus\n"
    err2 = assert_raises(Rbymtnts::ExecutionError) do
      Rbymtnts::CommentDirectives.parse(broken_with_bad_directive)
    end
    assert_match(/Failed to parse source:/, err2.message)
  end

  def test_raises_directive_error_on_unknown_mutators_invalid_syntax_and_invalid_placement
    cases = [
      ["x = true # rbymtnts:disable bogus\n", %r{lib/bad\.rb:1: Unknown mutator\(s\) in directive: bogus \(valid: #{Regexp.escape(Rbymtnts::Mutators::NAMES.join(", "))}\)}],
      ["x = true # rbymtnts:disable bogus_b, bogus_a\n", /Unknown mutator\(s\) in directive: bogus_a, bogus_b \(valid: /],
      ["# rbymtnts:disable-next-line boolean, bogus\nx = true\n", /Unknown mutator.*bogus/],
      ["# rbymtnts:enable bogus\n", /Unknown mutator.*bogus/],
      ["# rbymtnts:\n", /Invalid rbymtnts directive/],
      ["# rbymtnts:disable-line boolean\n", /Unknown rbymtnts directive 'disable-line'/],
      ["# rbymtnts:DISABLE boolean\n", /Unknown rbymtnts directive 'DISABLE'/],
      ["# rbymtnts:disable ,\n", %r{\Alib/bad\.rb:1: Invalid mutator list in directive: # rbymtnts:disable ,\z}],
      ["# rbymtnts:disable boolean,\n", %r{\Alib/bad\.rb:1: Invalid mutator list in directive: # rbymtnts:disable boolean,\z}],
      ["# rbymtnts:disable ,boolean\n", %r{\Alib/bad\.rb:1: Invalid mutator list in directive: # rbymtnts:disable ,boolean\z}],
      ["# rbymtnts:disable boolean,,arithmetic\n", %r{\Alib/bad\.rb:1: Invalid mutator list in directive: # rbymtnts:disable boolean,,arithmetic\z}],
      ["# rbymtnts:disable boolean, -- reason\n", %r{\Alib/bad\.rb:1: Invalid mutator list in directive: # rbymtnts:disable boolean, -- reason\z}],
      ["# rbymtnts:disable --reason\n", /Unknown mutator.*--reason/],
      ["# rbymtnts:disable boolean-- reason\n", /Unknown mutator.*boolean--/],
      ["x = true # rbymtnts:disable-next-line\n", /disable-next-line must be on its own line/],
      ["\"あいう\" # rbymtnts:disable-next-line boolean\n", /disable-next-line must be on its own line/],
      ["x = true # rbymtnts:enable\n", /enable must be on its own line/]
    ]

    cases.each do |source, pattern|
      error = assert_raises(Rbymtnts::DirectiveError, "Expected DirectiveError for #{source.inspect}") do
        Rbymtnts::CommentDirectives.parse(source, file_path: "lib/bad.rb")
      end
      assert_match pattern, error.message
    end

    no_path_error = assert_raises(Rbymtnts::DirectiveError) do
      Rbymtnts::CommentDirectives.parse("# rbymtnts:disable bogus\n")
    end
    assert_match(/\Aline 1:/, no_path_error.message)
  end

  def test_ignore_match_captures_directive_line_reason_and_precedence
    source = <<~RUBY
      class Sample
        def inline_cases
          a = true # rbymtnts:disable boolean -- keep true -- extra dashes
          b = true # rbymtnts:disable boolean --
          c = true # rbymtnts:disable boolean
          # rbymtnts:disable-next-line boolean -- above reason
          d = true
          # rbymtnts:disable-next-line boolean -- overwritten next-line
          e = true # rbymtnts:disable boolean -- inline wins
        end

        def block_cases
          # rbymtnts:disable -- outer block reason
          f = true
          # rbymtnts:disable boolean -- inner block reason
          g = true
          h = 1 + 2
          i = true # rbymtnts:disable boolean -- inline beats block
          # rbymtnts:enable boolean
          j = true
          k = 1 + 2
          # rbymtnts:enable
        end

        # rbymtnts:disable-next-line method_body -- def header reason
        def body_by_header
          true
        end

        def body_by_lines
          # rbymtnts:disable -- whole body block
          x = 1
          x + 2
          # rbymtnts:enable
        end

        def body_by_distinct_lines
          x = 1 # rbymtnts:disable method_body -- first body line wins
          x + 2 # rbymtnts:disable method_body -- second body line loses
        end

        def multiline_both(a, b)
          if a && # rbymtnts:disable conditional -- start line wins
             b # rbymtnts:disable conditional -- end line loses
            1
          end
        end

        def multiline_end_only(a, b)
          if a &&
             b # rbymtnts:disable conditional -- end line reason
            1
          end
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/sample.rb")
    mutations = Rbymtnts::Generator.new(
      mutators: Rbymtnts::Mutators.build(%w[boolean arithmetic method_body conditional])
    ).generate("lib/sample.rb", source)

    match_at = ->(line, mutator) {
      mut = mutations.find { |m| m.start_line == line && m.mutator == mutator }
      refute_nil mut, "Expected #{mutator} mutation on line #{line}"
      directives.ignore_match(mut)
    }

    m3 = match_at.call(3, "boolean")
    assert_equal "inline_directive", m3.source
    assert_equal 3, m3.directive_line
    assert_equal "keep true -- extra dashes", m3.reason
    assert_nil m3.rule_index

    m4 = match_at.call(4, "boolean")
    assert_equal 4, m4.directive_line
    assert_nil m4.reason

    m5 = match_at.call(5, "boolean")
    assert_equal 5, m5.directive_line
    assert_nil m5.reason

    # disable-next-line records the comment's own line (line 6), not the code line (line 7)
    m7 = match_at.call(7, "boolean")
    assert_equal 6, m7.directive_line
    assert_equal "above reason", m7.reason

    # Inline disable beats disable-next-line on the same code line
    m9 = match_at.call(9, "boolean")
    assert_equal 9, m9.directive_line
    assert_equal "inline wins", m9.reason

    # Outer block -> inner block override -> inline override -> partial enable preserves outer for other mutators
    m14 = match_at.call(14, "boolean")
    assert_equal 13, m14.directive_line
    assert_equal "outer block reason", m14.reason

    m16 = match_at.call(16, "boolean")
    assert_equal 15, m16.directive_line
    assert_equal "inner block reason", m16.reason

    m17 = match_at.call(17, "arithmetic")
    assert_equal 13, m17.directive_line
    assert_equal "outer block reason", m17.reason

    m18 = match_at.call(18, "boolean")
    assert_equal 18, m18.directive_line
    assert_equal "inline beats block", m18.reason

    assert_nil match_at.call(20, "boolean")
    m21 = match_at.call(21, "arithmetic")
    assert_equal 13, m21.directive_line
    assert_equal "outer block reason", m21.reason

    # method_body via def header vs whole body block
    mb_header = mutations.find { |m| m.method_scope == "Sample#body_by_header" && m.mutator == "method_body" }
    mh = directives.ignore_match(mb_header)
    assert_equal 25, mh.directive_line
    assert_equal "def header reason", mh.reason

    mb_lines = mutations.find { |m| m.method_scope == "Sample#body_by_lines" && m.mutator == "method_body" }
    ml = directives.ignore_match(mb_lines)
    assert_equal 31, ml.directive_line
    assert_equal "whole body block", ml.reason

    mb_distinct = mutations.find { |m| m.method_scope == "Sample#body_by_distinct_lines" && m.mutator == "method_body" }
    md = directives.ignore_match(mb_distinct)
    assert_equal 38, md.directive_line
    assert_equal "first body line wins", md.reason

    # Multi-line conditional: start_line beats end_line; end_line alone still records end_line
    cond_both = mutations.find { |m| m.method_scope == "Sample#multiline_both" && m.mutator == "conditional" }
    cb = directives.ignore_match(cond_both)
    assert_equal 43, cb.directive_line
    assert_equal "start line wins", cb.reason

    cond_end = mutations.find { |m| m.method_scope == "Sample#multiline_end_only" && m.mutator == "conditional" }
    ce = directives.ignore_match(cond_end)
    assert_equal 51, ce.directive_line
    assert_equal "end line reason", ce.reason

    # Non-UTF-8 EUC-JP reason is decoded to UTF-8
    euc_source = "# encoding: euc-jp\nx = true # rbymtnts:disable boolean -- 日本語の理由\n".encode("EUC-JP")
    euc_dir = Rbymtnts::CommentDirectives.parse(euc_source)
    euc_mut = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/euc.rb", euc_source).first
    euc_match = euc_dir.ignore_match(euc_mut)
    assert_equal 2, euc_match.directive_line
    assert_equal "日本語の理由", euc_match.reason
    assert_equal Encoding::UTF_8, euc_match.reason.encoding
  end

  def test_heredoc_opener_inline_and_next_line_directives_cover_all_body_mutation_types
    source = <<~'RUBY'
      class HeredocCases
        def inline_specific_and_all(x)
          a = <<EOS # rbymtnts:disable heredoc -- plain inline specific
      plain #{x + 1}
      EOS
          b = <<-'EOS' # rbymtnts:disable -- dash quoted inline all
            quoted body
          EOS
          c = <<~EOS # rbymtnts:disable string_interpolation -- squiggly interp inline specific
            val #{x + 2}
          EOS
          d = <<~"EOS" # rbymtnts:disable -- double-quoted inline all
            val #{x + 3}
          EOS
          e = User.order(<<~SQL) # rbymtnts:disable rails_ar_order -- order inline specific
            created_at DESC
          SQL
          f = User.order(Arel.sql(<<~SQL)) # rbymtnts:disable -- arel inline all
            score ASC
          SQL
          g = <<~EOS # rbymtnts:disable numeric_literal, arithmetic -- expr inline specific
            sum #{1 + 2}
          EOS
          h = <<~`CMD` # rbymtnts:disable numeric_literal, arithmetic -- backtick inline specific
            echo #{3 + 4}
          CMD
          i = <<`CMD` # rbymtnts:disable -- backtick inline all
      echo #{5 + 6}
      CMD
          j = <<-`CMD` # rbymtnts:disable -- plain backtick no interpolation
            echo static
          CMD
          [a, b, c, d, e, f, g, h, i, j]
        end

        def next_line_specific_and_all(x)
          # rbymtnts:disable-next-line heredoc -- plain next-line specific
          a = <<EOS
      plain #{x + 1}
      EOS
          # rbymtnts:disable-next-line -- dash next-line all
          b = <<-EOS
            val #{x + 2}
          EOS
          # rbymtnts:disable-next-line string_interpolation -- interp next-line specific
          c = <<~EOS
            val #{x + 3}
          EOS
          # rbymtnts:disable-next-line rails_ar_order -- order next-line specific
          d = User.order(<<~SQL)
            created_at DESC
          SQL
          # rbymtnts:disable-next-line -- arel next-line all
          e = User.order(Arel.sql(<<~SQL))
            score ASC
          SQL
          # rbymtnts:disable-next-line numeric_literal, arithmetic -- expr next-line specific
          f = <<~EOS
            sum #{1 + 2}
          EOS
          # rbymtnts:disable-next-line numeric_literal, arithmetic -- backtick next-line specific
          g = <<~`CMD`
            echo #{3 + 4}
          CMD
          # rbymtnts:disable-next-line -- backtick next-line all
          h = <<-`CMD`
            echo #{5 + 6}
          CMD
          [a, b, c, d, e, f, g, h]
        end

        def method_body_inside_heredoc
          a = <<~EOS # rbymtnts:disable method_body -- opener disables inner def
            #{
              def inner_by_opener
                1 + 2
              end
            }
          EOS
          b = <<~EOS # rbymtnts:disable method_body -- opener loses to def line
            #{
              def inner_by_def_line # rbymtnts:disable method_body -- inner def wins
                3 + 4
              end
            }
          EOS
          [a, b]
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/heredoc_cases.rb")
    generator = Rbymtnts::Generator.for_mutators(%w[heredoc string_interpolation rails_ar_order numeric_literal arithmetic method_body])
    mutations = generator.generate("lib/heredoc_cases.rb", source)

    find_all = ->(scope, line, mutator) {
      found = mutations.select { |m| m.method_scope == scope && m.start_line == line && m.mutator == mutator }
      refute_empty found, "Expected #{mutator} mutation in #{scope} on line #{line}"
      found
    }

    assert_ignored_with = ->(scope, line, mutator, expected_dir_line, expected_reason) {
      find_all.call(scope, line, mutator).each do |mut|
        assert directives.ignored?(mut), "Expected #{mutator} on line #{line} to be ignored"
        match = directives.ignore_match(mut)
        refute_nil match
        assert_equal "inline_directive", match.source
        assert_equal expected_dir_line, match.directive_line
        assert_equal expected_reason, match.reason
      end
    }

    assert_not_ignored = ->(scope, line, mutator) {
      find_all.call(scope, line, mutator).each do |mut|
        refute directives.ignored?(mut), "Expected #{mutator} on line #{line} NOT to be ignored"
        assert_nil directives.ignore_match(mut)
      end
    }

    # --- inline_specific_and_all ---
    s1 = "HeredocCases#inline_specific_and_all"
    assert_ignored_with.call(s1, 4, "heredoc", 3, "plain inline specific")
    assert_not_ignored.call(s1, 4, "string_interpolation")
    assert_not_ignored.call(s1, 4, "arithmetic")
    assert_not_ignored.call(s1, 4, "numeric_literal")

    assert_ignored_with.call(s1, 7, "heredoc", 6, "dash quoted inline all")

    assert_ignored_with.call(s1, 10, "string_interpolation", 9, "squiggly interp inline specific")
    assert_not_ignored.call(s1, 10, "heredoc")
    assert_not_ignored.call(s1, 10, "arithmetic")

    assert_ignored_with.call(s1, 13, "heredoc", 12, "double-quoted inline all")
    assert_ignored_with.call(s1, 13, "string_interpolation", 12, "double-quoted inline all")
    assert_ignored_with.call(s1, 13, "arithmetic", 12, "double-quoted inline all")
    assert_ignored_with.call(s1, 13, "numeric_literal", 12, "double-quoted inline all")

    assert_ignored_with.call(s1, 16, "rails_ar_order", 15, "order inline specific")
    assert_not_ignored.call(s1, 16, "heredoc")

    assert_ignored_with.call(s1, 19, "rails_ar_order", 18, "arel inline all")
    assert_ignored_with.call(s1, 19, "heredoc", 18, "arel inline all")

    assert_ignored_with.call(s1, 22, "numeric_literal", 21, "expr inline specific")
    assert_ignored_with.call(s1, 22, "arithmetic", 21, "expr inline specific")
    assert_not_ignored.call(s1, 22, "heredoc")
    assert_not_ignored.call(s1, 22, "string_interpolation")

    assert_ignored_with.call(s1, 25, "numeric_literal", 24, "backtick inline specific")
    assert_ignored_with.call(s1, 25, "arithmetic", 24, "backtick inline specific")

    assert_ignored_with.call(s1, 28, "numeric_literal", 27, "backtick inline all")
    assert_ignored_with.call(s1, 28, "arithmetic", 27, "backtick inline all")

    # Plain non-interpolated backtick heredoc (Prism::XStringNode) body byte range
    xstring_body_offset = source.byteindex("echo static")
    xstring_mut = Rbymtnts::Mutation.new(
      file_path: "lib/heredoc_cases.rb",
      mutator: "string_literal",
      start_offset: xstring_body_offset,
      end_offset: xstring_body_offset + "echo static".bytesize,
      start_line: 31,
      end_line: 31,
      original: "echo static",
      replacement: "",
      before_lines: ["      echo static"],
      after_lines: ["      "]
    )
    xstring_match = directives.ignore_match(xstring_mut)
    refute_nil xstring_match
    assert_equal 30, xstring_match.directive_line
    assert_equal "plain backtick no interpolation", xstring_match.reason

    # --- next_line_specific_and_all ---
    s2 = "HeredocCases#next_line_specific_and_all"
    assert_ignored_with.call(s2, 39, "heredoc", 37, "plain next-line specific")
    assert_not_ignored.call(s2, 39, "string_interpolation")
    assert_not_ignored.call(s2, 39, "arithmetic")

    assert_ignored_with.call(s2, 43, "heredoc", 41, "dash next-line all")
    assert_ignored_with.call(s2, 43, "string_interpolation", 41, "dash next-line all")
    assert_ignored_with.call(s2, 43, "arithmetic", 41, "dash next-line all")
    assert_ignored_with.call(s2, 43, "numeric_literal", 41, "dash next-line all")

    assert_ignored_with.call(s2, 47, "string_interpolation", 45, "interp next-line specific")
    assert_not_ignored.call(s2, 47, "heredoc")
    assert_not_ignored.call(s2, 47, "arithmetic")

    assert_ignored_with.call(s2, 51, "rails_ar_order", 49, "order next-line specific")
    assert_not_ignored.call(s2, 51, "heredoc")

    assert_ignored_with.call(s2, 55, "rails_ar_order", 53, "arel next-line all")
    assert_ignored_with.call(s2, 55, "heredoc", 53, "arel next-line all")

    assert_ignored_with.call(s2, 59, "numeric_literal", 57, "expr next-line specific")
    assert_ignored_with.call(s2, 59, "arithmetic", 57, "expr next-line specific")
    assert_not_ignored.call(s2, 59, "heredoc")

    assert_ignored_with.call(s2, 63, "numeric_literal", 61, "backtick next-line specific")
    assert_ignored_with.call(s2, 63, "arithmetic", 61, "backtick next-line specific")

    assert_ignored_with.call(s2, 67, "numeric_literal", 65, "backtick next-line all")
    assert_ignored_with.call(s2, 67, "arithmetic", 65, "backtick next-line all")

    # --- method_body inside heredoc ---
    mb_opener = mutations.find { |m| m.method_scope == "HeredocCases#inner_by_opener" && m.mutator == "method_body" }
    refute_nil mb_opener
    mb_opener_match = directives.ignore_match(mb_opener)
    assert_equal 73, mb_opener_match.directive_line
    assert_equal "opener disables inner def", mb_opener_match.reason

    mb_def = mutations.find { |m| m.method_scope == "HeredocCases#inner_by_def_line" && m.mutator == "method_body" }
    refute_nil mb_def
    mb_def_match = directives.ignore_match(mb_def)
    assert_equal 82, mb_def_match.directive_line
    assert_equal "inner def wins", mb_def_match.reason
  end

  def test_heredoc_opener_covers_multiple_heredocs_on_same_line_and_multiline_bodies
    source = <<~'RUBY'
      def multi
        pair_inline = [<<~A, <<~B] # rbymtnts:disable -- both inline
          first line
          a #{1 + 2}
        A
          second line
          b #{3 + 4}
        B
        # rbymtnts:disable-next-line heredoc -- both next-line heredoc only
        pair_next = [<<~C, <<~D]
          c #{5 + 6}
        C
          d #{7 + 8}
        D
        [pair_inline, pair_next]
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/multi.rb")
    mutations = Rbymtnts::Generator.for_mutators(%w[heredoc string_interpolation arithmetic]).generate("lib/multi.rb", source)

    # First pair: all mutations in both A (lines 3-4) and B (lines 6-7) ignored with line 2
    [3, 4, 6, 7].each do |line|
      line_muts = mutations.select { |m| m.start_line == line }
      refute_empty line_muts, "Expected mutations on line #{line}"
      line_muts.each do |mut|
        match = directives.ignore_match(mut)
        refute_nil match, "Expected #{mut.mutator} on line #{line} to be ignored"
        assert_equal 2, match.directive_line
        assert_equal "both inline", match.reason
      end
    end

    # Second pair: heredoc on C (line 11) and D (line 13) ignored with line 9; arithmetic & interpolation remain active
    [11, 13].each do |line|
      heredoc_mut = mutations.find { |m| m.start_line == line && m.mutator == "heredoc" }
      refute_nil heredoc_mut
      match = directives.ignore_match(heredoc_mut)
      assert_equal 9, match.directive_line
      assert_equal "both next-line heredoc only", match.reason

      %w[string_interpolation arithmetic].each do |mutator|
        other = mutations.find { |m| m.start_line == line && m.mutator == mutator }
        refute_nil other
        assert_nil directives.ignore_match(other)
      end
    end
  end

  def test_nested_heredoc_opener_precedence_and_outer_fallback
    source = <<~'RUBY'
      def nested
        with_inner_directive = <<~OUTER # rbymtnts:disable -- outer reason
          outer #{1 + 2}
          #{
            <<~INNER # rbymtnts:disable arithmetic -- inner arithmetic only
              inner #{3 + 4}
            INNER
          }
        OUTER

        with_inner_next_line = <<~OUTER # rbymtnts:disable -- outer next-line fallback
          #{
            # rbymtnts:disable-next-line -- inner next-line wins
            <<~INNER
              inner #{5 + 6}
            INNER
          }
        OUTER

        single_line_inner = <<~OUTER # rbymtnts:disable -- outer covers single-line inner
          #{<<~INNER}
            inner #{7 + 8}
          INNER
        OUTER

        multiline_inner_no_directive = <<~OUTER # rbymtnts:disable -- outer covers multi-line inner
          #{
            <<~INNER
              inner #{9 + 10}
            INNER
          }
        OUTER

        [with_inner_directive, with_inner_next_line, single_line_inner, multiline_inner_no_directive]
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/nested.rb")
    mutations = Rbymtnts::Generator.for_mutators(%w[heredoc string_interpolation arithmetic numeric_literal]).generate("lib/nested.rb", source)

    match_for = ->(line, mutator) {
      mut = mutations.find { |m| m.start_line == line && m.mutator == mutator }
      refute_nil mut, "Expected #{mutator} on line #{line}"
      directives.ignore_match(mut)
    }

    # Outer expression uses outer directive
    m_outer_arith = match_for.call(3, "arithmetic")
    assert_equal 2, m_outer_arith.directive_line
    assert_equal "outer reason", m_outer_arith.reason

    # Inner arithmetic matches inner opener (line 5)
    m_inner_arith = match_for.call(6, "arithmetic")
    assert_equal 5, m_inner_arith.directive_line
    assert_equal "inner arithmetic only", m_inner_arith.reason

    # Inner numeric_literal & inner heredoc don't match inner's arithmetic-only directive -> fall back to outer (line 2)
    m_inner_num = match_for.call(6, "numeric_literal")
    assert_equal 2, m_inner_num.directive_line
    assert_equal "outer reason", m_inner_num.reason

    m_inner_hd = match_for.call(6, "heredoc")
    assert_equal 2, m_inner_hd.directive_line
    assert_equal "outer reason", m_inner_hd.reason

    # Inner disable-next-line (line 13) wins over outer (line 11)
    %w[heredoc string_interpolation arithmetic numeric_literal].each do |mutator|
      m = match_for.call(15, mutator)
      assert_equal 13, m.directive_line
      assert_equal "inner next-line wins", m.reason
    end

    # Single-line #{<<~INNER} has no directive on line 21 -> outer (line 20) applies
    %w[heredoc string_interpolation arithmetic numeric_literal].each do |mutator|
      m = match_for.call(22, mutator)
      assert_equal 20, m.directive_line
      assert_equal "outer covers single-line inner", m.reason
    end

    # Multi-line <<~INNER with no directive -> outer (line 26) applies
    %w[heredoc string_interpolation arithmetic numeric_literal].each do |mutator|
      m = match_for.call(29, mutator)
      assert_equal 26, m.directive_line
      assert_equal "outer covers multi-line inner", m.reason
    end
  end

  def test_heredoc_directive_precedence_and_block_reenable_inside_interpolation
    source = <<~'RUBY'
      def precedence(a, b)
        # rbymtnts:disable -- outer block
        x = <<~EOS # rbymtnts:disable arithmetic, conditional -- opener line
          #{
            1 + 2 # rbymtnts:disable arithmetic -- inner inline wins
          }
          #{
            # rbymtnts:disable-next-line arithmetic -- inner next-line wins
            3 + 4
          }
          #{
            5 + 6
          }
          #{
            true
          }
          #{
            if a &&
               b # rbymtnts:disable conditional -- multiline end-line wins
              1
            end
          }
          #{
            if a && # rbymtnts:disable conditional -- multiline start-line wins
               b # rbymtnts:disable conditional -- multiline end-line loses
              1
            end
          }
        EOS
        # rbymtnts:enable

        # rbymtnts:disable boolean -- block before heredoc
        y = <<~EOS # rbymtnts:disable heredoc -- opener disables heredoc only
          #{
            # rbymtnts:enable boolean
            true
          }
        EOS
        # rbymtnts:enable

        # rbymtnts:disable boolean -- block without opener directive
        z = <<~EOS
          #{
            # rbymtnts:enable boolean
            false
          }
        EOS
        # rbymtnts:enable

        [x, y, z]
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/precedence.rb")
    mutations = Rbymtnts::Generator.for_mutators(%w[heredoc arithmetic boolean conditional]).generate("lib/precedence.rb", source)

    match_for = ->(line, mutator) {
      mut = mutations.find { |m| m.start_line == line && m.mutator == mutator }
      refute_nil mut, "Expected #{mutator} on line #{line}"
      directives.ignore_match(mut)
    }

    # 1. Inner inline (line 5) > opener (line 3) > outer block (line 2)
    m5 = match_for.call(5, "arithmetic")
    assert_equal 5, m5.directive_line
    assert_equal "inner inline wins", m5.reason

    # 2. Inner disable-next-line (line 8) > opener (line 3) > outer block (line 2)
    m9 = match_for.call(9, "arithmetic")
    assert_equal 8, m9.directive_line
    assert_equal "inner next-line wins", m9.reason

    # 3. Opener (line 3) > outer block (line 2) when no inner line directive
    m12 = match_for.call(12, "arithmetic")
    assert_equal 3, m12.directive_line
    assert_equal "opener line", m12.reason

    # 4. Outer block (line 2) still applies when opener didn't specify boolean
    m15 = match_for.call(15, "boolean")
    assert_equal 2, m15.directive_line
    assert_equal "outer block", m15.reason

    # 5. Multiline expression inside #{} with end-line inline directive beats opener (line 3) and outer block (line 2)
    m18 = match_for.call(18, "conditional")
    assert_equal 19, m18.directive_line
    assert_equal "multiline end-line wins", m18.reason

    # 6. Multiline expression inside #{} with start-line inline directive beats both end-line and opener
    m24 = match_for.call(24, "conditional")
    assert_equal 24, m24.directive_line
    assert_equal "multiline start-line wins", m24.reason

    # 7. Outer block disable + # rbymtnts:enable inside #{} must NOT inherit block state from opener
    assert_nil match_for.call(36, "boolean")
    assert_equal 33, match_for.call(34, "heredoc").directive_line

    assert_nil match_for.call(45, "boolean")
  end

  def test_heredoc_opener_non_regression_outer_scopes_disabled_api_non_utf8_and_crlf
    source = <<~'RUBY'
      class NonRegression
        def only_heredoc
          <<~EOS # rbymtnts:disable -- heredoc only
            hello #{1 + 2}
          EOS
        end

        def with_surrounding(items)
          before = 1 + 2
          h = foo(3 + 4, <<~EOS) # rbymtnts:disable heredoc -- heredoc only
            body #{5 + 6}
          EOS
          after = 7 + 8
          empty = <<~EMPTY # rbymtnts:disable -- empty heredoc
          EMPTY
          items.each do |item|
            keep = item
            <<~IN_BLOCK # rbymtnts:disable -- block body must stay active
              inside #{keep}
            IN_BLOCK
          end
          [before, h, after, empty]
        end

        def outside_multiline_block_beats_end_inline(a, b)
          # rbymtnts:disable conditional -- outer block on start_line
          if a &&
          # rbymtnts:enable conditional
             b # rbymtnts:disable conditional -- end line inline
            1
          end
        end

        def regular_multiline_string
          # rbymtnts:disable-next-line arithmetic -- regular string opener must not cover body lines
          "first line
          #{1 + 2}
          "
        end
      end
    RUBY

    directives = Rbymtnts::CommentDirectives.parse(source, file_path: "lib/non_regression.rb")
    mutations = Rbymtnts::Generator.for_mutators(%w[method_body block_body heredoc arithmetic conditional]).generate("lib/non_regression.rb", source)

    # Enclosing def's method_body must NOT be ignored by heredoc opener directive
    only_hd_mb = mutations.find { |m| m.method_scope == "NonRegression#only_heredoc" && m.mutator == "method_body" }
    refute_nil only_hd_mb
    refute directives.ignored?(only_hd_mb)

    # Enclosing block_body must NOT be ignored by heredoc opener directive
    bb = mutations.find { |m| m.method_scope == "NonRegression#with_surrounding" && m.mutator == "block_body" }
    refute_nil bb
    refute directives.ignored?(bb)

    # Mutations before heredoc, on opener line for different mutator, and after heredoc remain active
    [9, 10, 11, 13].each do |line|
      arith = mutations.find { |m| m.start_line == line && m.mutator == "arithmetic" }
      refute_nil arith, "Expected arithmetic on line #{line}"
      refute directives.ignored?(arith), "Expected arithmetic on line #{line} NOT to be ignored"
    end
    hd_line11 = mutations.find { |m| m.start_line == 11 && m.mutator == "heredoc" }
    assert_equal 10, directives.ignore_match(hd_line11).directive_line

    # Existing disabled?(line, mutator) contract is unchanged: body line itself is NOT disabled
    assert directives.disabled?(3, "heredoc")
    refute directives.disabled?(4, "heredoc")
    refute directives.disabled?(4, "arithmetic")

    # Outside heredoc: start_line block directive still beats end_line inline directive
    outside_cond = mutations.find { |m| m.method_scope == "NonRegression#outside_multiline_block_beats_end_inline" && m.mutator == "conditional" }
    refute_nil outside_cond
    outside_match = directives.ignore_match(outside_cond)
    assert_equal 26, outside_match.directive_line
    assert_equal "outer block on start_line", outside_match.reason

    # Regular multi-line string opener directive must NOT propagate to body lines
    regular_str_arith = mutations.find { |m| m.method_scope == "NonRegression#regular_multiline_string" && m.mutator == "arithmetic" }
    refute_nil regular_str_arith
    refute directives.ignored?(regular_str_arith)

    # Non-UTF-8 (EUC-JP) encoding preserves byte-offset matching and decodes reason to UTF-8
    euc_source = <<~'RUBY'.encode("EUC-JP")
      # encoding: euc-jp
      def euc_check
        before = 1 + 2
        "あいう"; s = <<~EOS # rbymtnts:disable -- 日本語ヒアドキュメント
          かきく #{3 + 4}
        EOS
        after = 5 + 6
        [before, s, after]
      end
    RUBY
    euc_dir = Rbymtnts::CommentDirectives.parse(euc_source, file_path: "lib/euc_hd.rb")
    euc_muts = Rbymtnts::Generator.for_mutators(%w[heredoc string_interpolation arithmetic method_body]).generate("lib/euc_hd.rb", euc_source)

    %w[heredoc string_interpolation arithmetic].each do |mutator|
      m = euc_muts.find { |mut| mut.start_line == 5 && mut.mutator == mutator }
      refute_nil m, "Expected #{mutator} in EUC-JP heredoc body"
      match = euc_dir.ignore_match(m)
      refute_nil match
      assert_equal 4, match.directive_line
      assert_equal "日本語ヒアドキュメント", match.reason
      assert_equal Encoding::UTF_8, match.reason.encoding
    end
    refute euc_dir.ignored?(euc_muts.find { |m| m.start_line == 3 && m.mutator == "arithmetic" })
    refute euc_dir.ignored?(euc_muts.find { |m| m.start_line == 7 && m.mutator == "arithmetic" })
    refute euc_dir.ignored?(euc_muts.find { |m| m.mutator == "method_body" })

    # CRLF line endings preserve byte-offset matching
    crlf_source = [
      "def crlf_check",
      "  before = 1 + 2",
      "  # rbymtnts:disable-next-line -- crlf next-line",
      "  s = User.order(<<~SQL)",
      "    created_at DESC -- \#{3 + 4}",
      "  SQL",
      "  after = 5 + 6",
      "  [before, s, after]",
      "end",
      ""
    ].join("\r\n")
    crlf_dir = Rbymtnts::CommentDirectives.parse(crlf_source, file_path: "lib/crlf_hd.rb")
    crlf_muts = Rbymtnts::Generator.for_mutators(%w[heredoc string_interpolation rails_ar_order arithmetic method_body]).generate("lib/crlf_hd.rb", crlf_source)

    %w[heredoc string_interpolation rails_ar_order arithmetic].each do |mutator|
      m = crlf_muts.find { |mut| mut.start_line == 5 && mut.mutator == mutator }
      refute_nil m, "Expected #{mutator} in CRLF heredoc body"
      match = crlf_dir.ignore_match(m)
      refute_nil match
      assert_equal 3, match.directive_line
      assert_equal "crlf next-line", match.reason
    end
    refute crlf_dir.ignored?(crlf_muts.find { |m| m.start_line == 2 && m.mutator == "arithmetic" })
    refute crlf_dir.ignored?(crlf_muts.find { |m| m.start_line == 7 && m.mutator == "arithmetic" })
    refute crlf_dir.ignored?(crlf_muts.find { |m| m.mutator == "method_body" })
  end
end
