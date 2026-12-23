# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "json"
require "stringio"

class TestMethodScopeResolver < Minitest::Test
  def test_resolves_nested_module_class_instance_singleton_and_toplevel_scopes
    source = <<~RUBY
      TOP_FLAG = true

      def fn
        true
      end

      def self.top_singleton
        true
      end

      class << self
        def top_sclass
          true
        end
      end

      module Foo
        MODULE_FLAG = true

        class Bar
          CLASS_FLAG = true

          def baz
            true
          end

          def self.qux
            true
          end

          class << self
            def s_qux
              true
            end
          end

          def after_sclass
            true
          end
        end

        def mod_method
          true
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/scopes.rb", source)
    scopes_by_line = mutations.each_with_object({}) { |m, map| map[m.start_line] = m.method_scope }

    assert_equal(
      {
        1 => nil,
        4 => "#fn",
        8 => ".top_singleton",
        13 => ".top_sclass",
        18 => nil,
        21 => nil,
        24 => "Foo::Bar#baz",
        28 => "Foo::Bar.qux",
        33 => "Foo::Bar.s_qux",
        38 => "Foo::Bar#after_sclass",
        43 => "Foo#mod_method"
      },
      scopes_by_line
    )
  end

  def test_resolves_compact_and_root_anchored_constant_paths
    source = <<~RUBY
      class Foo::Bar
        def baz
          true
        end
      end

      module Outer
        class Inner::Sub
          def work
            true
          end
        end

        class ::Global::Thing
          def act
            true
          end
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/paths.rb", source)
    assert_equal(
      ["Foo::Bar#baz", "Outer::Inner::Sub#work", "Global::Thing#act"],
      mutations.map(&:method_scope)
    )
  end

  def test_resolves_explicit_constant_receivers_and_singleton_class_targets
    source = <<~RUBY
      def Foo.direct
        true
      end

      def (Foo::Bar).paren_path
        true
      end

      def ((Foo)).nested_paren_path
        true
      end

      class << ()
        def empty_paren_sclass
          true
        end
      end

      class << Foo
        def top_sclass_const
          true
        end
      end

      module A
        def (::Root).abs_const
          true
        end

        class << ::Root
          def sclass_abs
            true
          end
        end

        class << (self)
          def sclass_paren_self
            true
          end
        end

        # Relative constant receivers inside a namespace are ambiguous in Ruby's
        # constant lookup and must return nil rather than fabricating a scope.
        def Bar.rel_const
          true
        end

        class << Bar
          def sclass_rel
            true
          end
        end
      end

      class SelfRef
        def SelfRef.bar
          true
        end

        class << SelfRef
          def baz
            true
          end
        end
      end

      class A::B
        def B.x
          true
        end
      end

      module OuterRef
        class OuterRef
          def z
            true
          end
        end

        def OuterRef.x
          true
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/explicit.rb", source)
    assert_equal(
      [
        "Foo.direct",
        "Foo::Bar.paren_path",
        "Foo.nested_paren_path",
        nil,
        "Foo.top_sclass_const",
        "Root.abs_const",
        "Root.sclass_abs",
        "A.sclass_paren_self",
        nil,
        nil,
        nil,
        nil,
        nil,
        "OuterRef::OuterRef#z",
        nil
      ],
      mutations.map(&:method_scope)
    )
  end

  def test_assigns_scope_to_def_node_method_body_parameters_blocks_and_operator_names
    source = <<~RUBY
      class Foo
        def bar(flag = true)
          items.select { |x| x > 0 }
        end

        def ==(other)
          true
        end

        def valid?
          true
        end

        def save!
          true
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new.generate("lib/def_scope.rb", source)
    by_mutator_and_scope = mutations.map { |m| [m.mutator, m.method_scope] }

    assert_includes by_mutator_and_scope, ["method_body", "Foo#bar"]
    assert_includes by_mutator_and_scope, ["boolean", "Foo#bar"]
    assert_includes by_mutator_and_scope, ["method_call", "Foo#bar"]
    assert_includes by_mutator_and_scope, ["comparison", "Foo#bar"]
    assert_includes by_mutator_and_scope, ["method_body", "Foo#=="]
    assert_includes by_mutator_and_scope, ["method_body", "Foo#valid?"]
    assert_includes by_mutator_and_scope, ["method_body", "Foo#save!"]
  end

  def test_handles_nested_classes_inside_sclass_nested_defs_and_outer_expressions
    source = <<~RUBY
      class Foo
        class << self
          class Nested
            def m
              true
            end
          end

          class ::TopFromSclass
            def m
              true
            end
          end
        end

        def outer
          def inner
            true
          end
          false
        end

        class Child < (true ? Base : Other)
          def c
            true
          end
        end

        def with_sclass_body
          obj = Object.new
          class << obj
            true
          end
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/nested.rb", source)
    assert_equal(
      [nil, "TopFromSclass#m", "Foo#inner", "Foo#outer", nil, "Foo::Child#c", "Foo#with_sclass_body"],
      mutations.map(&:method_scope)
    )
  end

  def test_resolves_defs_inside_blocks_and_lambdas_as_nil_while_preserving_enclosing_method_scope
    source = <<~RUBY
      module Geo
        Point = Struct.new(:x) do
          def dist
            true
          end
        end

        String.class_eval do
          def shout
            true
          end
        end

        def helper(items)
          items.each do |_x|
            true
          end
          -> { def lambda_def; true; end }
          -> { false }
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/blocks.rb", source)
    assert_equal(
      [nil, nil, "Geo#helper", nil, "Geo#helper"],
      mutations.map(&:method_scope)
    )
  end

  def test_returns_nil_for_dynamic_and_unresolvable_scopes_and_recovers_on_root_anchor
    source = <<~RUBY
      class Foo
        class << obj
          def dyn_sclass
            true
          end
        end

        def obj.dyn_recv
          true
        end

        def obj.setup
          class << self
            def helper
              true
            end
          end

          def self.another
            true
          end
        end

        class self::Sub
          def dyn_const
            true
          end

          class NestedUnderDyn
            def nested_dyn
              true
            end
          end

          def Bar.rel_recv_in_dyn
            true
          end

          class << Bar
            def rel_sclass_in_dyn
              true
            end
          end

          class ::Recovered
            def ok
              true
            end
          end
        end

        class << ::Root
          def Baz.rel_in_sclass
            true
          end

          class << Baz
            def nested_sclass_in_sclass
              true
            end
          end
        end

        def instance_method
          class << self
            def per_instance_sclass
              true
            end
          end

          def self.per_instance_def
            true
          end
        end

        class << self
          class << self
            def double_sclass
              true
            end
          end

          def self.sclass_self_def
            true
          end
        end

        class << (a; self)
          def multi_stmt_sclass
            true
          end
        end

        class << (self; a)
          def multi_stmt_sclass_first_self
            true
          end
        end

        def ((a; self)).multi_stmt_def
          true
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/dynamic.rb", source)
    assert_equal(
      [nil, nil, nil, nil, nil, nil, nil, nil, "Recovered#ok", nil, nil, nil, nil, nil, nil, nil, nil, nil],
      mutations.map(&:method_scope)
    )
  end

  def test_resolves_self_and_relative_constant_receivers_only_where_their_target_is_known
    source = <<~RUBY
      def top
        def Foo.in_top_def
          true
        end

        def self.self_in_top_def
          true
        end
      end

      class << self
        def Foo.in_top_sclass
          true
        end

        class << Foo
          def sclass_in_top_sclass
            true
          end
        end
      end

      class self::Dynamic
        def self.self_in_dynamic
          true
        end

        class << self
          def sclass_self_in_dynamic
            true
          end
        end

        def (::Root).absolute_in_dynamic
          true
        end
      end

      module Trackable
        extend ActiveSupport::Concern

        included do
          def Foo.in_included
            true
          end
        end
      end
    RUBY

    assert_equal(
      ["Foo.in_top_def", nil, nil, nil, nil, nil, "Root.absolute_in_dynamic", nil],
      boolean_method_scopes(source)
    )
  end

  def test_keeps_enclosing_method_scope_in_singleton_class_bodies_but_not_in_class_bodies
    source = <<~RUBY
      def top
        class << Foo
          true
        end
      end

      class Outer
        def build(obj)
          class << ::Root
            true
          end

          class << obj
            class ::Inner
              true
            end
          end
        end
      end
    RUBY

    assert_equal ["#top", "Outer#build", nil], boolean_method_scopes(source)
  end

  def test_keeps_receiver_kind_for_defs_nested_in_defs
    source = <<~RUBY
      module Outer
        extend ActiveSupport::Concern

        class << self
          def sclass_outer
            def sclass_inner
              true
            end

            def self.sclass_self_inner
              true
            end
            true
          end
        end

        included do
          def included_outer
            def included_inner
              true
            end

            def self.included_self_inner
              true
            end
            true
          end
        end

        class_methods do
          def class_methods_outer
            def class_methods_inner
              true
            end
            true
          end
        end

        items.each do
          def (::Root).block_outer
            def block_inner
              true
            end
            true
          end
        end
      end
    RUBY

    assert_equal(
      [
        "Outer.sclass_inner", nil, "Outer.sclass_outer",
        "Outer#included_inner", nil, "Outer#included_outer",
        "Outer.class_methods_inner", "Outer.class_methods_outer",
        nil, "Root.block_outer"
      ],
      boolean_method_scopes(source)
    )
  end

  def test_normalizes_non_utf8_method_scopes_to_utf8_and_freezes_scope_namespace
    euc_source = "# encoding: euc-jp\nclass Foo漢字\n  def テスト\n    true\n  end\nend\n".encode("EUC-JP")
    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/euc.rb", euc_source)

    assert_equal 1, mutations.size
    assert_equal Encoding::UTF_8, mutations.first.method_scope.encoding
    assert_equal "Foo漢字#テスト", mutations.first.method_scope

    caller_ns = [+"Foo"]
    scope = Rbymtnts::MethodScopeResolver::Namespace.new(caller_ns, nil)
    refute caller_ns.frozen?
    assert scope.namespace.frozen?
    assert scope.namespace.first.frozen?
  end

  def test_resets_method_scope_to_nil_for_class_and_module_declarations_under_def_singleton_class
    source = <<~RUBY
      class Outer
        def build(obj)
          class << obj
            include DirectMixin
            delegate :direct_call, to: "direct"
            attr_accessor :direct_attr

            class Inner < Base
              include InnerMixin
              delegate :inner_call, to: "target", allow_nil: true
              attr_accessor :inner_attr
            rescue StandardError
              include RescuedMixin
            end

            module InnerMod
              extend ModMixin
              alias_method :mod_alias, :orig
              delegate :mod_call, to: "mod_target", allow_nil: false
              attr_accessor :mod_attr
            end

            obj.tap do
              class BlockInner
                include BlockMixin
                delegate :block_call, to: "blk", allow_nil: true
                attr_accessor :block_attr
              end

              module BlockMod
                prepend BlockModMixin
                delegate :bmod_call, to: "bmod", allow_nil: false
                attr_accessor :bmod_attr
              end
            end
          end
        end
      end

      def top_fn(obj)
        class << obj
          include TopDirectMixin

          class TopInner < Base
            include TopInnerMixin
            delegate :top_call, to: "top", allow_nil: true
            attr_accessor :top_attr
          end

          obj.tap do
            module TopMod
              extend TopModMixin
              delegate :tm_call, to: "tm", allow_nil: false
              attr_accessor :tm_attr
            end
          end
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new.generate("lib/sclass_nested.rb", source)
    scopes_by = ->(mutator, snippet) {
      mutations.select { |m| m.mutator == mutator && m.before_lines.join("\n").include?(snippet) }.map(&:method_scope)
    }

    # Direct declarations inside `def -> class << obj` retain the enclosing method_scope.
    assert_equal ["Outer#build"], scopes_by.call("mixin_removal", "include DirectMixin")
    assert_equal ["Outer#build"], scopes_by.call("declaration_removal", "delegate :direct_call")
    assert_equal ["Outer#build"] * 3, scopes_by.call("attr_accessor", "attr_accessor :direct_attr")
    assert_equal ["#top_fn"], scopes_by.call("mixin_removal", "include TopDirectMixin")

    # `superclass_removal` on `class Inner < Base` / `class TopInner < Base` retains the outer method_scope.
    assert_equal ["Outer#build"], scopes_by.call("superclass_removal", "class Inner < Base")
    assert_equal ["#top_fn"], scopes_by.call("superclass_removal", "class TopInner < Base")

    # Argument mutations inside class/module bodies have method_scope: nil.
    %w[target mod_target blk bmod top tm].each do |str|
      assert_equal [nil], scopes_by.call("string_literal", %("#{str}"))
    end
    assert_equal [nil, nil, nil, nil, nil, nil],
      mutations.select { |m| m.mutator == "boolean" }.map(&:method_scope)

    # ClassDeclaration mutators on ClassNode/ModuleNode under `def -> class << obj`
    # reset method_scope to nil to match the body scope and argument mutations.
    assert_equal [nil], scopes_by.call("mixin_removal", "include InnerMixin")
    assert_equal [nil], scopes_by.call("mixin_removal", "include RescuedMixin")
    assert_equal [nil], scopes_by.call("declaration_removal", "delegate :inner_call")
    assert_equal [nil, nil, nil], scopes_by.call("attr_accessor", "attr_accessor :inner_attr")

    assert_equal [nil], scopes_by.call("mixin_removal", "extend ModMixin")
    assert_equal [nil], scopes_by.call("declaration_removal", "alias_method :mod_alias")
    assert_equal [nil], scopes_by.call("declaration_removal", "delegate :mod_call")
    assert_equal [nil, nil, nil], scopes_by.call("attr_accessor", "attr_accessor :mod_attr")

    assert_equal [nil], scopes_by.call("mixin_removal", "include BlockMixin")
    assert_equal [nil], scopes_by.call("declaration_removal", "delegate :block_call")
    assert_equal [nil, nil, nil], scopes_by.call("attr_accessor", "attr_accessor :block_attr")

    assert_equal [nil], scopes_by.call("mixin_removal", "prepend BlockModMixin")
    assert_equal [nil], scopes_by.call("declaration_removal", "delegate :bmod_call")
    assert_equal [nil, nil, nil], scopes_by.call("attr_accessor", "attr_accessor :bmod_attr")

    assert_equal [nil], scopes_by.call("mixin_removal", "include TopInnerMixin")
    assert_equal [nil], scopes_by.call("declaration_removal", "delegate :top_call")
    assert_equal [nil, nil, nil], scopes_by.call("attr_accessor", "attr_accessor :top_attr")

    assert_equal [nil], scopes_by.call("mixin_removal", "extend TopModMixin")
    assert_equal [nil], scopes_by.call("declaration_removal", "delegate :tm_call")
    assert_equal [nil, nil, nil], scopes_by.call("attr_accessor", "attr_accessor :tm_attr")
  end

  def test_ignore_rule_excludes_sclass_declarations_but_keeps_nested_class_and_module_declarations
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        class Outer
          def build(obj)
            class << obj
              include DirectMixin
              delegate :direct_call, to: "direct"
              attr_accessor :direct_attr

              class Inner < Base
                include InnerMixin
                delegate :inner_call, to: "inner", allow_nil: true
                attr_accessor :inner_attr
              end

              module InnerMod
                extend ModMixin
                delegate :mod_call, to: "mod", allow_nil: false
                attr_accessor :mod_attr
              end
            end
          end
        end
      RUBY
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        ignore:
          - method: Outer#build
      YAML

      config = Rbymtnts::Config.load(root: dir)
      list_result = Rbymtnts::Runner.new(config: config, root: dir).list
      active = list_result.mutations

      # Direct declarations in `class << obj` and `superclass_removal` on `class Inner < Base` are ignored.
      refute active.any? { |m| m.before_lines.join("\n").include?("DirectMixin") && m.mutator == "mixin_removal" }
      refute active.any? { |m| m.before_lines.join("\n").include?("direct_call") && m.mutator == "declaration_removal" }
      refute active.any? { |m| m.before_lines.join("\n").include?("direct_attr") && m.mutator == "attr_accessor" }
      refute active.any? { |m| m.mutator == "superclass_removal" }

      # Argument mutations and ClassDeclaration mutations inside Inner / InnerMod remain active with method_scope: nil.
      active_by = ->(mutator, snippet) {
        active.select { |m| m.mutator == mutator && m.before_lines.join("\n").include?(snippet) }
      }
      assert_equal [nil], active_by.call("string_literal", "inner_call").map(&:method_scope)
      assert_equal [nil], active_by.call("string_literal", "mod_call").map(&:method_scope)
      assert_equal [nil, nil], active.select { |m| m.mutator == "boolean" }.map(&:method_scope)

      assert_equal [nil], active_by.call("mixin_removal", "InnerMixin").map(&:method_scope)
      assert_equal [nil], active_by.call("declaration_removal", "inner_call").map(&:method_scope)
      assert_equal [nil, nil, nil], active_by.call("attr_accessor", "inner_attr").map(&:method_scope)
      assert_equal [nil], active_by.call("mixin_removal", "ModMixin").map(&:method_scope)
      assert_equal [nil], active_by.call("declaration_removal", "mod_call").map(&:method_scope)
      assert_equal [nil, nil, nil], active_by.call("attr_accessor", "mod_attr").map(&:method_scope)

      json = JSON.parse(Rbymtnts::Reporter::Json.new.format_list(active, ignored_count: list_result.ignored_count))
      decl_muts = json["mutations"].select { |m| %w[mixin_removal declaration_removal attr_accessor].include?(m["mutator"]) }
      assert_equal 10, decl_muts.size
      assert(decl_muts.all? { |m| m["method_scope"].nil? })
    end
  end

  def test_resets_method_scope_to_nil_for_rescue_body_in_nested_class_and_module_bodies
    source = <<~RUBY
      class Outer
        def build(obj)
          class << obj
            direct_risky rescue :direct_mod
            begin
              direct_work
            rescue StandardError
              :direct_clause
            end

            class Inner < (resolve_base rescue Base)
              inner_risky rescue :inner_postfix
              begin
                inner_work
              rescue StandardError
                :inner_begin_clause
              end

              def unresolvable_def
                def_risky rescue :unresolvable_def_postfix
              rescue StandardError
                :unresolvable_def_clause
              end
            rescue StandardError
              :inner_class_clause
            end

            class ::ScopedInner
              scoped_risky rescue :scoped_inner_postfix

              def work
                work_risky rescue :scoped_def_postfix
              rescue StandardError
                :scoped_def_clause
              end
            rescue StandardError
              :scoped_inner_clause
            end

            module InnerMod
              mod_risky rescue :mod_postfix
              begin
                mod_work
              rescue StandardError
                :mod_begin_clause
              end
            rescue StandardError
              :mod_body_clause
            end

            module ::ScopedMod
              def mod_work
                smod_risky rescue :scoped_mod_def_postfix
              rescue StandardError
                :scoped_mod_def_clause
              end
            end

            obj.tap do
              class BlockInner
                blk_risky rescue :block_inner_postfix
              rescue StandardError
                :block_inner_clause
              end

              module BlockMod
                bmod_risky rescue :block_mod_postfix
              rescue StandardError
                :block_mod_clause
              end
            end
          rescue StandardError
            :sclass_clause
          end
        end
      end

      def top_fn(obj)
        class << obj
          top_direct_risky rescue :top_direct_postfix

          class TopInner
            top_inner_risky rescue :top_inner_postfix
          rescue StandardError
            :top_inner_clause
          end

          obj.tap do
            module TopMod
              top_mod_risky rescue :top_mod_postfix
            rescue StandardError
              :top_mod_clause
            end
          end
        rescue StandardError
          :top_sclass_clause
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::RescueBody.new]).generate("lib/sclass_rescue.rb", source)
    scopes_by = ->(snippet) {
      mutations.select { |m| m.before_lines.join("\n").include?(snippet) }.map(&:method_scope)
    }

    # Direct rescue_body in `def -> class << obj` and superclass expressions retain the outer method_scope.
    assert_equal ["Outer#build"], scopes_by.call(":direct_mod")
    assert_equal ["Outer#build"], scopes_by.call(":direct_clause")
    assert_equal ["Outer#build"], scopes_by.call(":sclass_clause")
    assert_equal ["Outer#build"], scopes_by.call("resolve_base rescue Base")
    assert_equal ["#top_fn"], scopes_by.call(":top_direct_postfix")
    assert_equal ["#top_fn"], scopes_by.call(":top_sclass_clause")

    # rescue_body inside methods nested in classes/modules keeps each method's own scope.
    assert_equal [nil], scopes_by.call(":unresolvable_def_postfix")
    assert_equal [nil], scopes_by.call(":unresolvable_def_clause")
    assert_equal ["ScopedInner#work"], scopes_by.call(":scoped_def_postfix")
    assert_equal ["ScopedInner#work"], scopes_by.call(":scoped_def_clause")
    assert_equal ["ScopedMod#mod_work"], scopes_by.call(":scoped_mod_def_postfix")
    assert_equal ["ScopedMod#mod_work"], scopes_by.call(":scoped_mod_def_clause")

    # RescueBody on ClassNode/ModuleNode under `def -> class << obj` resets method_scope to nil.
    assert_equal [nil], scopes_by.call(":inner_postfix")
    assert_equal [nil], scopes_by.call(":inner_begin_clause")
    assert_equal [nil], scopes_by.call(":inner_class_clause")
    assert_equal [nil], scopes_by.call(":scoped_inner_postfix")
    assert_equal [nil], scopes_by.call(":scoped_inner_clause")
    assert_equal [nil], scopes_by.call(":mod_postfix")
    assert_equal [nil], scopes_by.call(":mod_begin_clause")
    assert_equal [nil], scopes_by.call(":mod_body_clause")
    assert_equal [nil], scopes_by.call(":block_inner_postfix")
    assert_equal [nil], scopes_by.call(":block_inner_clause")
    assert_equal [nil], scopes_by.call(":block_mod_postfix")
    assert_equal [nil], scopes_by.call(":block_mod_clause")
    assert_equal [nil], scopes_by.call(":top_inner_postfix")
    assert_equal [nil], scopes_by.call(":top_inner_clause")
    assert_equal [nil], scopes_by.call(":top_mod_postfix")
    assert_equal [nil], scopes_by.call(":top_mod_clause")
  end

  def test_ignore_rule_excludes_sclass_rescue_body_but_keeps_nested_class_and_module_rescue_body
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/sample.rb"), <<~RUBY)
        class Outer
          def build(obj)
            class << obj
              direct_risky rescue :direct_mod

              class Inner
                inner_risky rescue :inner_mod
              rescue StandardError
                :inner_clause
              end

              module InnerMod
                mod_risky rescue :mod_inline
              rescue StandardError
                :mod_clause
              end
            rescue StandardError
              :sclass_clause
            end
          end
        end
      RUBY
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        ignore:
          - method: Outer#build
      YAML

      out = StringIO.new
      err = StringIO.new
      code = Rbymtnts::CLI.run(["--list", "--format", "json"], stdout: out, stderr: err, root: dir)
      assert_equal 0, code
      assert_equal "", err.string

      json = JSON.parse(out.string)
      rescue_muts = json["mutations"].select { |m| m["mutator"] == "rescue_body" }

      # Direct rescue_body in `class << obj` is ignored by `ignore: [{ method: "Outer#build" }]`.
      refute rescue_muts.any? { |m| m["before_lines"].join("\n").include?(":direct_mod") }
      refute rescue_muts.any? { |m| m["before_lines"].join("\n").include?(":sclass_clause") }

      # Nested class/module body rescue_body mutations stay active with method_scope: nil.
      assert_equal [":inner_mod", ":inner_clause", ":mod_inline", ":mod_clause"],
        rescue_muts.map { |m| m["original"] }
      assert(rescue_muts.all? { |m| m["method_scope"].nil? })
    end
  end

  def test_traverses_constant_paths_singleton_expressions_def_receivers_and_block_parameters
    source = <<~RUBY
      class Outer
        module (true ? A : B)::Mod
        end

        class (false ? C : D)::Cls
        end

        def build
          class << (true ? obj_a : obj_b)
          end

          def (false ? obj_c : obj_d).dyn
          end

          items.each do |_x = true|
            nil
          end

          ->(_y = false) { nil }
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/children.rb", source)
    assert_equal(
      [
        [2, "true", nil],
        [5, "false", nil],
        [9, "true", "Outer#build"],
        [12, "false", "Outer#build"],
        [15, "true", "Outer#build"],
        [19, "false", "Outer#build"]
      ],
      mutations.map { |m| [m.start_line, m.original, m.method_scope] }
    )
  end

  def test_resolves_active_support_concern_included_and_class_methods_scopes
    source = <<~RUBY
      module Outer
        module Trackable
          extend ActiveSupport::Concern

          def direct_before
            true
          end

          included do
            DIRECT_IN_INCLUDED = true

            def foo
              items.each { true }
            end

            def self.baz
              true
            end

            def (self).paren_baz
              true
            end

            class << self
              def sclass_baz
                true
              end
            end

            class NestedInIncluded
              def nested_m
                true
              end
            end

            class ::GlobalFromIncluded
              def global_m
                true
              end
            end

            items.each do
              def dynamic_def
                true
              end
            end

            included do
              def nested_included_def
                true
              end
            end
          end

          class_methods do
            DIRECT_IN_CLASS_METHODS = true

            def bar
              true
            end

            def self.cm_self
              true
            end

            class << self
              def cm_sclass
                true
              end
            end

            class NestedInClassMethods
              def cm_nested
                true
              end
            end
          end

          def direct_after
            true
          end
        end

        module RootExtended
          extend OtherMod, ::ActiveSupport::Concern

          included { |base| def brace_inc; true; end }
          class_methods { def brace_cm; true; end }
        end

        module BeforeExtend
          included do
            def too_early
              true
            end
          end

          extend ActiveSupport::Concern
        end

        module NotConcern
          include ActiveSupport::Concern

          included do
            def not_extended
              true
            end
          end

          class_methods do
            def not_extended_cm
              true
            end
          end
        end

        module NonConcernForms
          extend ActiveSupport::Concern

          prepended do
            def prepended_m
              true
            end
          end

          included(:arg) do
            def with_arg
              true
            end
          end

          self.included do
            def with_receiver
              true
            end
          end
        end

        class NotAModule
          extend ActiveSupport::Concern

          included do
            def in_class
              true
            end
          end
        end

        module self::DynamicConcern
          extend ActiveSupport::Concern

          included do
            def in_dynamic_mod
              true
            end
          end
        end
      end
    RUBY

    mutations = Rbymtnts::Generator.new(
      mutators: [Rbymtnts::Mutators::Boolean.new, Rbymtnts::Mutators::MethodBody.new]
    ).generate("lib/concern_scopes.rb", source)
    bool_scopes = mutations.select { |m| m.mutator == "boolean" }.map(&:method_scope)
    body_scopes = mutations.select { |m| m.mutator == "method_body" }.map(&:method_scope)

    assert_equal(
      [
        "Outer::Trackable#direct_before",
        nil,                                # DIRECT_IN_INCLUDED
        "Outer::Trackable#foo",             # included -> def foo (inside block)
        nil,                                # included -> def self.baz
        nil,                                # included -> def (self).paren_baz
        nil,                                # included -> class << self -> def sclass_baz
        nil,                                # included -> class NestedInIncluded -> def nested_m
        "GlobalFromIncluded#global_m",      # included -> class ::GlobalFromIncluded
        nil,                                # included -> dynamic block -> def dynamic_def
        nil,                                # included -> nested included -> def nested_included_def
        nil,                                # DIRECT_IN_CLASS_METHODS
        "Outer::Trackable.bar",             # class_methods -> def bar
        nil,                                # class_methods -> def self.cm_self
        nil,                                # class_methods -> class << self -> def cm_sclass
        nil,                                # class_methods -> class NestedInClassMethods
        "Outer::Trackable#direct_after",
        "Outer::RootExtended#brace_inc",
        "Outer::RootExtended.brace_cm",
        nil,                                # BeforeExtend
        nil,                                # NotConcern included
        nil,                                # NotConcern class_methods
        nil,                                # prepended
        nil,                                # included(:arg)
        nil,                                # self.included
        nil,                                # NotAModule
        nil                                 # DynamicConcern
      ],
      bool_scopes
    )

    assert_includes body_scopes, "Outer::Trackable#foo"
    assert_includes body_scopes, "Outer::Trackable.bar"
    assert_includes body_scopes, "Outer::RootExtended#brace_inc"
    assert_includes body_scopes, "Outer::RootExtended.brace_cm"
  end

  def test_ignore_rule_excludes_concern_included_and_class_methods_while_keeping_def_self
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/trackable.rb"), <<~RUBY)
        module Trackable
          extend ActiveSupport::Concern

          included do
            def foo
              true
            end

            def self.baz
              true
            end
          end

          class_methods do
            def bar
              false
            end

            def kept
              false
            end
          end
        end
      RUBY
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: rake test
        disabled_mutators:
          - mixin_removal
        ignore:
          - method: Trackable#foo
          - method: Trackable.bar
      YAML

      out = StringIO.new
      err = StringIO.new
      code = Rbymtnts::CLI.run(["--list", "--format", "json", "--show-ignored"], stdout: out, stderr: err, root: dir)
      assert_equal 0, code
      assert_equal "", err.string

      parsed = JSON.parse(out.string)
      active_pairs = parsed["mutations"].map { |m| [m["mutator"], m["method_scope"]] }
      assert_equal(
        [
          ["method_body", nil],
          ["boolean", nil],
          ["method_body", "Trackable.kept"],
          ["boolean", "Trackable.kept"]
        ],
        active_pairs
      )

      ignored = parsed["ignored_mutations"]
      assert_equal parsed["ignored"], ignored.size
      assert_equal(
        [
          ["mixin_removal", nil, "disabled_mutator", nil],
          ["method_body", "Trackable#foo", "config_ignore", 0],
          ["boolean", "Trackable#foo", "config_ignore", 0],
          ["method_body", "Trackable.bar", "config_ignore", 1],
          ["boolean", "Trackable.bar", "config_ignore", 1]
        ],
        ignored.map { |m| [m["mutator"], m["method_scope"], m["ignore_source"], m["ignore_rule_index"]] }
      )
    end
  end

  private

  def boolean_method_scopes(source)
    Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/sample.rb", source).map(&:method_scope)
  end
end
