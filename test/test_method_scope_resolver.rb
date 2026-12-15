# frozen_string_literal: true

require "test_helper"
require "fileutils"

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

  def test_normalizes_non_utf8_method_scopes_to_utf8_and_freezes_scope_namespace
    euc_source = "# encoding: euc-jp\nclass Foo漢字\n  def テスト\n    true\n  end\nend\n".encode("EUC-JP")
    mutations = Rbymtnts::Generator.new(mutators: [Rbymtnts::Mutators::Boolean.new]).generate("lib/euc.rb", euc_source)

    assert_equal 1, mutations.size
    assert_equal Encoding::UTF_8, mutations.first.method_scope.encoding
    assert_equal "Foo漢字#テスト", mutations.first.method_scope

    caller_ns = [+"Foo"]
    scope = Rbymtnts::MethodScopeResolver::Scope.new(
      namespace: caller_ns,
      singleton: false,
      resolvable: true,
      in_def: false,
      method_scope: nil
    )
    refute caller_ns.frozen?
    assert scope.namespace.frozen?
    assert scope.namespace.first.frozen?
  end

  def test_characterizes_class_declaration_method_scope_under_def_singleton_class_suspected_bug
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

    # Argument mutations inside class/module bodies already have method_scope: nil.
    %w[target mod_target blk bmod].each do |str|
      assert_equal [nil], scopes_by.call("string_literal", %("#{str}"))
    end
    %w[top tm].each do |str|
      assert_equal [nil], scopes_by.call("string_literal", %("#{str}"))
    end
    assert_equal [nil, nil, nil, nil, nil, nil],
      mutations.select { |m| m.mutator == "boolean" }.map(&:method_scope)

    # SUSPECTED_BUG: ClassDeclaration mutators visiting ClassNode/ModuleNode under
    # `def -> class << obj` currently attach the outer method_scope instead of nil
    # (the body's method_scope), disagreeing with argument/body mutations in the same class/module.
    # Expected behavior: all entries below should be nil.
    assert_equal ["Outer#build"], scopes_by.call("mixin_removal", "include InnerMixin")
    assert_equal ["Outer#build"], scopes_by.call("mixin_removal", "include RescuedMixin")
    assert_equal ["Outer#build"], scopes_by.call("declaration_removal", "delegate :inner_call")
    assert_equal ["Outer#build"] * 3, scopes_by.call("attr_accessor", "attr_accessor :inner_attr")

    assert_equal ["Outer#build"], scopes_by.call("mixin_removal", "extend ModMixin")
    assert_equal ["Outer#build", "Outer#build"], [
      *scopes_by.call("declaration_removal", "alias_method :mod_alias"),
      *scopes_by.call("declaration_removal", "delegate :mod_call")
    ]
    assert_equal ["Outer#build"] * 3, scopes_by.call("attr_accessor", "attr_accessor :mod_attr")

    assert_equal ["Outer#build"], scopes_by.call("mixin_removal", "include BlockMixin")
    assert_equal ["Outer#build"], scopes_by.call("declaration_removal", "delegate :block_call")
    assert_equal ["Outer#build"] * 3, scopes_by.call("attr_accessor", "attr_accessor :block_attr")

    assert_equal ["Outer#build"], scopes_by.call("mixin_removal", "prepend BlockModMixin")
    assert_equal ["Outer#build"], scopes_by.call("declaration_removal", "delegate :bmod_call")
    assert_equal ["Outer#build"] * 3, scopes_by.call("attr_accessor", "attr_accessor :bmod_attr")

    assert_equal ["#top_fn"], scopes_by.call("mixin_removal", "include TopInnerMixin")
    assert_equal ["#top_fn"], scopes_by.call("declaration_removal", "delegate :top_call")
    assert_equal ["#top_fn"] * 3, scopes_by.call("attr_accessor", "attr_accessor :top_attr")

    assert_equal ["#top_fn"], scopes_by.call("mixin_removal", "extend TopModMixin")
    assert_equal ["#top_fn"], scopes_by.call("declaration_removal", "delegate :tm_call")
    assert_equal ["#top_fn"] * 3, scopes_by.call("attr_accessor", "attr_accessor :tm_attr")
  end

  def test_characterizes_ignore_rule_for_class_declarations_under_def_singleton_class_suspected_bug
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

      # Argument mutations inside Inner / InnerMod remain active with method_scope: nil.
      inner_str = active.select { |m| m.mutator == "string_literal" && m.before_lines.join("\n").include?("inner_call") }
      mod_str = active.select { |m| m.mutator == "string_literal" && m.before_lines.join("\n").include?("mod_call") }
      assert_equal [nil], inner_str.map(&:method_scope)
      assert_equal [nil], mod_str.map(&:method_scope)
      assert_equal [nil, nil], active.select { |m| m.mutator == "boolean" }.map(&:method_scope)

      # SUSPECTED_BUG: `ignore: [{ method: "Outer#build" }]` currently ignores Inner/InnerMod
      # body declarations too because their method_scope erroneously stayed "Outer#build".
      # Expected behavior: those class/module body declarations should remain active with method_scope: nil.
      refute active.any? { |m| m.before_lines.join("\n").include?("InnerMixin") && m.mutator == "mixin_removal" }
      refute active.any? { |m| m.before_lines.join("\n").include?("inner_call") && m.mutator == "declaration_removal" }
      refute active.any? { |m| m.before_lines.join("\n").include?("inner_attr") && m.mutator == "attr_accessor" }
      refute active.any? { |m| m.before_lines.join("\n").include?("ModMixin") && m.mutator == "mixin_removal" }
      refute active.any? { |m| m.before_lines.join("\n").include?("mod_call") && m.mutator == "declaration_removal" }
      refute active.any? { |m| m.before_lines.join("\n").include?("mod_attr") && m.mutator == "attr_accessor" }
    end
  end
end
