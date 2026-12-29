# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

class TestConfig < Minitest::Test
  def test_loads_all_settings_from_yaml_and_merges_copy_exclude
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: bundle exec rake test
        paths:
          - lib/**/*.rb
        exclude:
          - lib/generated/**/*.rb
        jobs: 2
        timeout: 45
        copy_exclude:
          - coverage
          - .git
      YAML

      config = Rbymtnts::Config.load(root: dir)

      assert_equal "bundle exec rake test", config.test_command
      assert_equal ["lib/**/*.rb"], config.paths
      assert_equal ["lib/generated/**/*.rb"], config.exclude
      assert_equal 2, config.jobs
      assert_equal 45.0, config.timeout
      assert_equal "text", config.format
      assert_equal Rbymtnts::Config::DEFAULT_COPY_EXCLUDE + ["coverage"], config.copy_exclude
      refute_predicate config, :list?
      refute_predicate config, :include_output?
      assert_nil config.output_jsonl
    end
  end

  def test_defaults_when_config_file_is_absent
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))

      config = Rbymtnts::Config.load(root: dir, test_command: "ruby -e true")

      assert_equal "ruby -e true", config.test_command
      assert_equal Rbymtnts::Config.default_paths(dir), config.paths
      assert_equal [], config.exclude
      assert_equal 1, config.jobs
      assert_nil config.timeout
      assert_equal Rbymtnts::Config::DEFAULT_COPY_EXCLUDE, config.copy_exclude
    end
  end

  def test_default_paths_find_source_files_in_only_existing_lib_and_app
    Dir.mktmpdir do |dir|
      add_files = ->(*rel_paths) do
        rel_paths.each do |rel|
          FileUtils.mkdir_p(File.join(dir, File.dirname(rel)))
          File.write(File.join(dir, rel), "true\n")
        end
      end
      find = -> { Rbymtnts::FileFinder.new(root: dir, paths: Rbymtnts::Config.default_paths(dir)).find }

      add_files.call("root.rb", "test/a.rb")
      assert_equal [], Rbymtnts::Config.default_paths(dir)

      add_files.call("app/a.rb", "app/views/b.html.erb", "app/note.txt", "app/crb", "app/cerb", "app/d.erb.txt")
      assert_equal ["app/a.rb", "app/views/b.html.erb"], find.call

      add_files.call("lib/c.rb", "lib/d.erb")
      assert_equal ["app/a.rb", "app/views/b.html.erb", "lib/c.rb", "lib/d.erb"], find.call
    end
  end

  def test_list_mode_does_not_require_test_command
    Dir.mktmpdir do |dir|
      config = Rbymtnts::Config.load(root: dir, list: true)

      assert_nil config.test_command
      assert_predicate config, :list?
    end
  end

  def test_overrides_take_precedence_over_yaml
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: original cmd
        paths:
          - lib/a.rb
        jobs: 4
        timeout: 10
      YAML

      config = Rbymtnts::Config.load(
        root: dir,
        test_command: "override cmd",
        paths: ["lib/b.rb"],
        jobs: 2,
        timeout: 2.5,
        format: "json",
        include_output: true
      )

      assert_equal "override cmd", config.test_command
      assert_equal ["lib/b.rb"], config.paths
      assert_equal 2, config.jobs
      assert_equal 2.5, config.timeout
      assert_equal "json", config.format
      assert_predicate config.format, :frozen?
      assert_predicate config, :include_output?
      assert_equal true, config.include_output
      assert_nil config.output_jsonl
    end
  end

  def test_validates_output_jsonl_option
    Dir.mktmpdir do |dir|
      raw_path = +"results.jsonl"
      config = Rbymtnts::Config.load(root: dir, test_command: "ruby -e true", output_jsonl: raw_path)
      raw_path << ".mutated"
      assert_equal "results.jsonl", config.output_jsonl
      assert_predicate config.output_jsonl, :frozen?

      ["", "   ", 123, :path, true].each do |bad_path|
        err = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for output_jsonl=#{bad_path.inspect}") do
          Rbymtnts::Config.load(root: dir, test_command: "ruby -e true", output_jsonl: bad_path)
        end
        assert_match(/output_jsonl must be a non-empty string/, err.message)
      end

      combo_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, output_jsonl: "results.jsonl")
      end
      assert_match(/Cannot specify both --list and --output-jsonl/, combo_err.message)

      File.write(File.join(dir, ".rbymtnts.yml"), "test_command: ruby -e true\noutput_jsonl: out.jsonl\n")
      yaml_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/Unknown configuration key\(s\): output_jsonl/, yaml_err.message)
    end
  end

  def test_validates_format_option
    Dir.mktmpdir do |dir|
      assert_equal "text", Rbymtnts::Config.load(root: dir, list: true).format
      assert_equal "json", Rbymtnts::Config.load(root: dir, list: true, format: +"json").format

      ["xml", "", "JSON", :json, 123, nil].each do |bad_format|
        error = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for format=#{bad_format.inspect}") do
          Rbymtnts::Config.load(root: dir, list: true, format: bad_format)
        end
        assert_match(/format must be one of text, json/, error.message)
      end
    end
  end

  def test_raises_on_missing_test_command
    Dir.mktmpdir do |dir|
      error = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir)
      end

      assert_match(/test_command/, error.message)
    end
  end

  def test_raises_on_unknown_keys
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        bogus_option: 123
        include_output: true
        42: numeric_key
      YAML

      error = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir)
      end

      assert_equal "Unknown configuration key(s): 42, bogus_option, include_output", error.message
    end
  end

  def test_loads_custom_config_path_and_empty_yaml
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "custom.yml"), "test_command: custom test\ntimeout: 5\n")
      config = Rbymtnts::Config.load(root: dir, config_path: "custom.yml")
      assert_equal "custom test", config.test_command
      assert_equal 5.0, config.timeout

      File.write(File.join(dir, "empty.yml"), "")
      empty_config = Rbymtnts::Config.load(root: dir, config_path: "empty.yml", list: true)
      assert_nil empty_config.test_command
      assert_equal 1, empty_config.jobs
    end
  end

  def test_raises_on_broken_symlink_or_directory_config_file
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, ".rbymtnts.yml"))
      err_dir = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir, list: true) }
      assert_match(/not a regular file/, err_dir.message)

      FileUtils.rm_rf(File.join(dir, ".rbymtnts.yml"))
      File.symlink(File.join(dir, "nonexistent.yml"), File.join(dir, ".rbymtnts.yml"))
      err_link = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir, list: true) }
      assert_match(/not a regular file/, err_link.message)
    end
  end

  def test_direct_constructor_enforces_invariants_and_freezes_values
    assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "",
        paths: [],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: []
      )
    end

    assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "ok",
        paths: [],
        exclude: [],
        jobs: 1,
        timeout: Float::NAN,
        copy_exclude: []
      )
    end

    list_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "ok",
        paths: [],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        list: "true"
      )
    end
    assert_equal "list must be a boolean", list_err.message

    include_output_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "ok",
        paths: [],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        include_output: "true"
      )
    end
    assert_equal "include_output must be a boolean", include_output_err.message

    paths_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(test_command: "ok", paths: "lib/a.rb", exclude: [], jobs: 1, timeout: nil, copy_exclude: [])
    end
    assert_equal "paths must be an array of non-empty strings", paths_err.message

    exclude_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(test_command: "ok", paths: [], exclude: "lib/a.rb", jobs: 1, timeout: nil, copy_exclude: [])
    end
    assert_equal "exclude must be an array of non-empty strings", exclude_err.message

    copy_exclude_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(test_command: "ok", paths: [], exclude: [], jobs: 1, timeout: nil, copy_exclude: "tmp")
    end
    assert_equal "copy_exclude must be an array of non-empty strings", copy_exclude_err.message

    disabled_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(test_command: "ok", paths: [], exclude: [], jobs: 1, timeout: nil, copy_exclude: [], disabled_mutators: ["unknown"])
    end
    assert_match(/Unknown mutator\(s\) in disabled_mutators: unknown/, disabled_err.message)

    default_items = [+"lib/**/*.rb"]
    validated_default = Rbymtnts::Config.validate_string_array(nil, "paths", default: default_items)
    assert_equal ["lib/**/*.rb"], validated_default
    assert_predicate validated_default, :frozen?
    assert_predicate validated_default.first, :frozen?
    refute_predicate default_items.first, :frozen?

    config = Rbymtnts::Config.new(
      test_command: +"ruby -e true",
      paths: [+"lib/**/*.rb"],
      exclude: [],
      jobs: 1,
      timeout: 5,
      copy_exclude: [+".git"]
    )
    refute_predicate config, :list?
    refute_predicate config, :include_output?
    assert_nil config.base
    refute_predicate config, :uncommitted?
    refute_predicate config, :diff_mode?
    assert_predicate config.test_command, :frozen?
    assert_predicate config.paths.first, :frozen?
    assert_predicate config.copy_exclude.first, :frozen?
  end

  def test_raises_on_unexpandable_config_path
    Dir.mktmpdir do |dir|
      error = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, config_path: "~nonexistent_rbymtnts_user_xyz/config.yml", list: true)
      end

      assert_match(%r{~nonexistent_rbymtnts_user_xyz/config\.yml}, error.message)
    end
  end

  def test_raises_on_missing_explicit_config_path
    Dir.mktmpdir do |dir|
      error = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, config_path: "custom.yml", list: true)
      end

      assert_match(/custom\.yml/, error.message)
    end
  end

  def test_raises_on_invalid_yaml_or_non_mapping_root
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rbymtnts.yml"), "- not\n- a\n- mapping\n")
      assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir, list: true) }

      File.write(File.join(dir, ".rbymtnts.yml"), "test_command: [unterminated\n")
      assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir, list: true) }
    end
  end

  def test_validates_field_types_and_ranges
    Dir.mktmpdir do |dir|
      invalid_configs = [
        ["test_command: '   '\n", /\Atest_command must be a non-empty string\z/],
        ["test_command: 123\n", /\Atest_command must be a non-empty string\z/],
        ["test_command: ok\njobs: 0\n", /\Ajobs must be an integer >= 1\z/],
        ["test_command: ok\njobs: -1\n", /\Ajobs must be an integer >= 1\z/],
        ["test_command: ok\njobs: 1.5\n", /\Ajobs must be an integer >= 1\z/],
        ["test_command: ok\ntimeout: 0\n", /\Atimeout must be a positive number\z/],
        ["test_command: ok\ntimeout: -5\n", /\Atimeout must be a positive number\z/],
        ["test_command: ok\ntimeout: '10'\n", /\Atimeout must be a positive number\z/],
        ["test_command: ok\ntimeout: .inf\n", /\Atimeout must be a positive number\z/],
        ["test_command: ok\npaths: lib/a.rb\n", /\Apaths must be an array of non-empty strings\z/],
        ["test_command: ok\nexclude: ['']\n", /\Aexclude must be an array of non-empty strings\z/],
        ["test_command: ok\ncopy_exclude: [123]\n", /\Acopy_exclude must be an array of non-empty strings\z/]
      ]

      invalid_configs.each do |yaml, pattern|
        File.write(File.join(dir, ".rbymtnts.yml"), yaml)
        error = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for:\n#{yaml}") do
          Rbymtnts::Config.load(root: dir)
        end
        assert_match pattern, error.message
      end
    end
  end

  def test_file_finder_resolves_globs_directories_files_and_applies_exclude
    Dir.mktmpdir do |dir|
      %w[
        lib/alpha.rb
        lib/nested/beta.rb
        lib/generated/schema.rb
        lib/skip.rb
        app/models/user.rb
      ].each do |rel|
        path = File.join(dir, rel)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "true\n")
      end

      finder = Rbymtnts::FileFinder.new(
        root: dir,
        paths: ["lib/**/*", "app/models", "./lib/alpha.rb", File.join(dir, "lib/nested/beta.rb")],
        exclude: ["lib/generated/**/*.rb", "lib/skip.rb"]
      )

      assert_equal ["app/models/user.rb", "lib/alpha.rb", "lib/nested/beta.rb"], finder.find

      root_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["."], exclude: ["lib/generated/**/*.rb", "lib/skip.rb"])
      assert_equal ["app/models/user.rb", "lib/alpha.rb", "lib/nested/beta.rb"], root_finder.find
    end
  end

  def test_file_finder_excludes_directory_prefix_without_false_prefix_match
    Dir.mktmpdir do |dir|
      %w[
        lib/gen/a.rb
        lib/generated/b.rb
        lib/generated/sub/c.rb
        lib/generated_v2/d.rb
      ].each do |rel|
        path = File.join(dir, rel)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "true\n")
      end

      prefix_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"], exclude: ["lib/gen"])
      assert_equal ["lib/generated/b.rb", "lib/generated/sub/c.rb", "lib/generated_v2/d.rb"], prefix_finder.find

      globstar_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"], exclude: ["lib/generated/**"])
      assert_equal ["lib/gen/a.rb", "lib/generated_v2/d.rb"], globstar_finder.find

      glob_base_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"], exclude: ["**/generated/**"])
      assert_equal ["lib/gen/a.rb", "lib/generated_v2/d.rb"], glob_base_finder.find

      File.write(File.join(dir, "lib/generator.rb"), "true\n")
      dir_glob_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"], exclude: ["lib/gen*/"])
      assert_equal ["lib/generator.rb"], dir_glob_finder.find

      ancestor_only_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"], exclude: ["**/generated"])
      assert_equal ["lib/gen/a.rb", "lib/generated_v2/d.rb", "lib/generator.rb"], ancestor_only_finder.find

      FileUtils.mkdir_p(File.join(dir, "lib/.internal"))
      File.write(File.join(dir, "lib/.internal/hidden.rb"), "true\n")
      dotdir_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb", "lib/.internal/hidden.rb"], exclude: ["lib/**"])
      assert_equal [], dotdir_finder.find
    end
  end

  def test_file_finder_excludes_copy_exclude_including_ancestor_globs
    Dir.mktmpdir do |dir|
      %w[
        lib/keep.rb
        vendor/bundle/gem.rb
        tmp/scratch.rb
        tmp_work/x.rb
        app/javascript/node_modules/pkg/y.rb
        lib/gen_cache/sub/c.rb
      ].each do |rel|
        path = File.join(dir, rel)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "true\n")
      end

      finder = Rbymtnts::FileFinder.new(
        root: dir,
        paths: ["**/*.rb"],
        copy_exclude: Rbymtnts::Config::DEFAULT_COPY_EXCLUDE + ["tmp_*", "**/node_modules", "lib/gen*/**"]
      )
      assert_equal ["lib/keep.rb"], finder.find
    end
  end

  def test_file_finder_accepts_absolute_path_via_symlinked_root
    Dir.mktmpdir do |parent|
      real_project = File.join(parent, "real_project")
      symlink_project = File.join(parent, "link_project")
      FileUtils.mkdir_p(File.join(real_project, "lib"))
      File.write(File.join(real_project, "lib/sample.rb"), "true\n")
      File.symlink(real_project, symlink_project)

      finder = Rbymtnts::FileFinder.new(
        root: File.realpath(real_project),
        paths: [File.join(symlink_project, "lib/sample.rb")]
      )
      assert_equal ["lib/sample.rb"], finder.find

      glob_finder = Rbymtnts::FileFinder.new(
        root: File.realpath(real_project),
        paths: [File.join(symlink_project, "lib/*.rb")]
      )
      assert_equal ["lib/sample.rb"], glob_finder.find

      deep_glob_finder = Rbymtnts::FileFinder.new(
        root: File.realpath(real_project),
        paths: [File.join(symlink_project, "lib/**/*.rb")]
      )
      assert_equal ["lib/sample.rb"], deep_glob_finder.find

      missing_glob_finder = Rbymtnts::FileFinder.new(
        root: File.realpath(real_project),
        paths: [File.join(symlink_project, "missing/sub/*.rb")]
      )
      assert_equal [], missing_glob_finder.find

      missing_literal_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(
          root: File.realpath(real_project),
          paths: [File.join(symlink_project, "missing/sub/a.rb")]
        ).find
      end
      assert_match(/Path not found/, missing_literal_err.message)
    end
  end

  def test_file_finder_rejects_symlinks_escaping_root_and_skips_glob_symlinks
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib/real.rb"), "true\n")
      outside = File.join(parent, "outside.rb")
      File.write(outside, "true\n")
      File.symlink(outside, File.join(dir, "lib/outside_link.rb"))
      File.symlink("real.rb", File.join(dir, "lib/internal_link.rb"))
      File.symlink(outside, File.join(dir, "lib/outside_link.erb"))

      # Glob skips symlinks so internal link isn't duplicated and external link isn't mutated
      glob_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"])
      assert_equal ["lib/real.rb"], glob_finder.find

      # So does a directory
      assert_equal ["lib/real.rb"], Rbymtnts::FileFinder.new(root: dir, paths: ["lib"]).find

      # Explicit literal symlink pointing outside root is rejected
      %w[lib/outside_link.rb lib/outside_link.erb].each do |path|
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::FileFinder.new(root: dir, paths: [path]).find }
        assert_match(/outside project root/, err.message)
      end
    end
  end

  def test_file_finder_rejects_missing_literal_path_and_paths_outside_root
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      FileUtils.mkdir_p(dir)
      outside = File.join(parent, "outside.rb")
      File.write(outside, "true\n")

      err_missing = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["lib/missing.rb"]).find
      end
      assert_match(/Path not found/, err_missing.message)

      err_rel_outside = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["../outside.rb"]).find
      end
      assert_match(/outside project root/, err_rel_outside.message)

      err_abs_outside = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: [outside]).find
      end
      assert_match(/outside project root/, err_abs_outside.message)

      err_rel_missing_outside = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["../nonexistent.rb"]).find
      end
      assert_match(/Path is outside project root/, err_rel_missing_outside.message)

      err_abs_glob_outside = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: [File.join(parent, "*.rb")]).find
      end
      assert_match(/Path is outside project root/, err_abs_glob_outside.message)
    end
  end

  def test_path_matcher_dotmatch_directory_and_ancestor_semantics
    default_matcher = Rbymtnts::PathMatcher.new(["*.rb"])
    refute default_matcher.match?(".hidden.rb")

    dot_matcher = Rbymtnts::PathMatcher.new(["*.rb"], dotmatch: true)
    assert dot_matcher.match?(".hidden.rb")

    dir_only = Rbymtnts::PathMatcher.new(["tmp/"])
    refute dir_only.match?("tmp")
    assert dir_only.match?("tmp", directory: true)
    assert dir_only.match?("tmp/sub", directory: true)
    refute dir_only.match_path_or_ancestor?("tmp")
    assert dir_only.match_path_or_ancestor?("tmp/a.rb")

    plain = Rbymtnts::PathMatcher.new(["tmp"])
    assert plain.match?("tmp/sub.rb")
    assert Rbymtnts::PathMatcher.new(["a/b/"]).match_path_or_ancestor?("a/b/c.rb")
    assert Rbymtnts::PathMatcher.new(["t*p/"]).match_path_or_ancestor?("tmp/a.rb")

    original = +"./lib/a.rb"
    normalized = Rbymtnts::PathMatcher.normalize(original)
    assert_equal "lib/a.rb", normalized
    assert_equal "./lib/a.rb", original
    refute_same original, normalized

    unchanged = +"lib/a.rb"
    normalized_unchanged = Rbymtnts::PathMatcher.normalize(unchanged)
    assert_equal "lib/a.rb", normalized_unchanged
    refute_same unchanged, normalized_unchanged

    assert_equal "lib/a.rb", Rbymtnts::PathMatcher.normalize("././lib/a.rb")
    assert_equal "", Rbymtnts::PathMatcher.normalize("./")
    assert_equal "", Rbymtnts::PathMatcher.normalize("")
    assert_equal "lib/./a.rb", Rbymtnts::PathMatcher.normalize("lib/./a.rb")
    assert_equal "../lib/a.rb", Rbymtnts::PathMatcher.normalize("../lib/a.rb")
    assert_equal ".hidden.rb", Rbymtnts::PathMatcher.normalize(".hidden.rb")

    prefixed = Rbymtnts::PathMatcher.new(["./lib/*.rb", "././tmp/"])
    assert prefixed.match?("lib/a.rb")
    assert prefixed.match?("tmp/x.rb")
  end

  def test_file_finder_dotmatch_distinction_directory_symlinks_non_files_and_abs_symlink_escape
    Dir.mktmpdir do |parent|
      dir = File.join(parent, "project")
      FileUtils.mkdir_p([File.join(dir, "lib/dir.rb"), File.join(dir, "other")])
      File.write(File.join(dir, "lib/.hidden.rb"), "true\n")
      File.write(File.join(dir, "lib/keep.rb"), "true\n")
      File.write(File.join(dir, "other/target.rb"), "true\n")
      File.symlink(File.join(dir, "other/target.rb"), File.join(dir, "lib/internal_link.rb"))

      outside = File.join(parent, "outside.rb")
      File.write(outside, "true\n")
      File.symlink(outside, File.join(dir, "lib/escape_link.rb"))

      fifo = File.join(dir, "lib/pipe.rb")
      File.mkfifo(fifo)

      # exclude uses dotmatch: false (lib/*.rb does not exclude lib/.hidden.rb)
      exclude_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/.hidden.rb"], exclude: ["lib/*.rb"])
      assert_equal ["lib/.hidden.rb"], exclude_finder.find

      # copy_exclude uses dotmatch: true (lib/*.rb excludes lib/.hidden.rb)
      copy_exclude_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/.hidden.rb"], copy_exclude: ["lib/*.rb"])
      assert_equal [], copy_exclude_finder.find

      # Directory literal skips internal symlinks and non-regular files (like directory named dir.rb)
      dir_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib"])
      assert_equal ["lib/keep.rb"], dir_finder.find

      # Literal FIFO raises Path not found
      err_fifo = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["lib/pipe.rb"]).find
      end
      assert_match(/Path not found/, err_fifo.message)

      # Absolute path lexically inside root that symlinks outside raises "resolves outside"
      err_abs_escape = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: [File.join(dir, "lib/escape_link.rb")]).find
      end
      assert_match(/Path resolves outside project root/, err_abs_escape.message)
    end
  end

  def test_loads_disabled_mutators_and_ignore_rules_and_matches_and_conditions
    expected_default_mutators = %w[boolean conditional case_branch rescue_body rescue_exception_removal rescue_clause_removal logical logical_side_removal comparison arithmetic range_boundary method_body block_body default_argument method_call time_direction safe_navigation numeric_literal numeric_boundary string_literal string_interpolation heredoc regexp array_element_removal hash_element_removal collection_empty superclass_removal mixin_removal declaration_removal attr_accessor statement_removal erb_output_removal erb_block_body rails_validation_removal rails_validation_option rails_callback_removal rails_callback_option rails_scope_removal rails_normalizes_removal rails_ar_order rails_ar_query rails_http_status]
    expected_optional_mutators = %w[alias_swap find_detect_swap cardinality_swap visibility_removal rails_persistence argument_removal argument_swap symbol_literal rails_association_dependent method_chain_removal]
    expected_known_mutators = expected_default_mutators + expected_optional_mutators
    assert_equal expected_default_mutators, Rbymtnts::Mutators::DEFAULT_NAMES
    assert_equal expected_optional_mutators, Rbymtnts::Mutators::OPTIONAL_NAMES
    assert_equal expected_known_mutators, Rbymtnts::Mutators::NAMES
    assert_equal Rbymtnts::Generator.default_mutators.map(&:name), Rbymtnts::Mutators::DEFAULT_NAMES

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - safe_navigation
          - safe_navigation
          - conditional
          - method_call
        ignore:
          - path: lib/generated/**/*.rb
          - method: Foo::Bar#legacy
          - mutators:
              - method_body
              - method_body
          - path: lib/service/**/*.rb
            method: Service#call
          - path: lib/math/*.rb
            mutators:
              - arithmetic
          - method: Calc.sum
            mutators:
              - comparison
          - path: lib/app/**/*.rb
            method: App#run
            mutators:
              - boolean
              - logical
          - path: lib/a..b.rb
            mutators:
              - conditional
              - method_call
          - path: "**/generated_anc"
          - path: lib/gen_dir*/
          - method: "#top_fn"
          - method: ".top_singleton"
      YAML

      config = Rbymtnts::Config.load(root: dir)

      assert_equal [], config.enabled_mutators
      assert_equal expected_default_mutators, config.generator_mutators
      assert_equal %w[safe_navigation conditional method_call], config.disabled_mutators
      assert_predicate config.disabled_mutators, :frozen?
      assert_predicate config.disabled_mutators.first, :frozen?
      assert_equal 12, config.ignore.size
      assert_predicate config.ignore, :frozen?

      # disabled_mutators matches anywhere (including conditional and method_call)
      assert config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "safe_navigation", method_scope: nil))
      assert config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "conditional", method_scope: nil))
      assert config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "method_call", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "boolean", method_scope: nil))

      # path only
      assert config.ignored?(build_mutation(file_path: "lib/generated/a.rb", mutator: "boolean", method_scope: nil))
      assert config.ignored?(build_mutation(file_path: "lib/generated/sub/b.rb", mutator: "boolean", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "lib/other/a.rb", mutator: "boolean", method_scope: nil))

      # method only (nil scope never matches)
      assert config.ignored?(build_mutation(file_path: "lib/x.rb", mutator: "boolean", method_scope: "Foo::Bar#legacy"))
      refute config.ignored?(build_mutation(file_path: "lib/x.rb", mutator: "boolean", method_scope: "Foo::Bar#other"))
      refute config.ignored?(build_mutation(file_path: "lib/x.rb", mutator: "boolean", method_scope: nil))

      # mutators only
      assert config.ignored?(build_mutation(file_path: "lib/x.rb", mutator: "method_body", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "lib/x.rb", mutator: "arithmetic", method_scope: nil))

      # path containing ".." inside a filename is allowed (only ".." segments are rejected)
      assert config.ignore[7].match?(build_mutation(file_path: "lib/a..b.rb", mutator: "conditional", method_scope: nil))
      assert config.ignore[7].match?(build_mutation(file_path: "lib/a..b.rb", mutator: "method_call", method_scope: nil))

      # ancestor directory path patterns match nested files without false prefix matches
      assert config.ignored?(build_mutation(file_path: "app/generated_anc/a.rb", mutator: "boolean", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "app/generated_anc_v2/a.rb", mutator: "boolean", method_scope: nil))
      assert config.ignored?(build_mutation(file_path: "lib/gen_dir_one/sub/a.rb", mutator: "boolean", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "lib/gen_dir_one.rb", mutator: "boolean", method_scope: nil))

      # top-level method scopes (#fn, .top_singleton) are accepted and matched exactly
      assert config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "boolean", method_scope: "#top_fn"))
      refute config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "boolean", method_scope: "Foo#top_fn"))
      assert config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "boolean", method_scope: ".top_singleton"))
      refute config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "boolean", method_scope: "Foo.top_singleton"))

      # path AND method
      assert config.ignored?(build_mutation(file_path: "lib/service/main.rb", mutator: "boolean", method_scope: "Service#call"))
      refute config.ignored?(build_mutation(file_path: "lib/service/main.rb", mutator: "boolean", method_scope: "Service#other"))
      refute config.ignored?(build_mutation(file_path: "lib/other/main.rb", mutator: "boolean", method_scope: "Service#call"))

      # path AND mutators
      assert config.ignored?(build_mutation(file_path: "lib/math/add.rb", mutator: "arithmetic", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "lib/math/add.rb", mutator: "boolean", method_scope: nil))
      refute config.ignored?(build_mutation(file_path: "lib/math/sub/add.rb", mutator: "arithmetic", method_scope: nil))

      # method AND mutators
      assert config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "comparison", method_scope: "Calc.sum"))
      refute config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "arithmetic", method_scope: "Calc.sum"))
      refute config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "comparison", method_scope: "Calc#sum"))

      # path AND method AND mutators
      assert config.ignored?(build_mutation(file_path: "./lib/app/v1/run.rb", mutator: "boolean", method_scope: "App#run"))
      assert config.ignored?(build_mutation(file_path: "lib/app/run.rb", mutator: "logical", method_scope: "App#run"))
      refute config.ignored?(build_mutation(file_path: "lib/app/run.rb", mutator: "arithmetic", method_scope: "App#run"))
      refute config.ignored?(build_mutation(file_path: "lib/app/run.rb", mutator: "boolean", method_scope: "App#stop"))
      refute config.ignored?(build_mutation(file_path: "lib/other/run.rb", mutator: "boolean", method_scope: "App#run"))
    end
  end

  def test_enabled_and_disabled_mutators_combinations_and_validation
    Dir.mktmpdir do |dir|
      # Enabling an optional mutator adds it to generator_mutators (deduplicated & frozen)
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - alias_swap
          - alias_swap
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[alias_swap], enabled_config.enabled_mutators
      assert_predicate enabled_config.enabled_mutators, :frozen?
      assert_predicate enabled_config.enabled_mutators.first, :frozen?
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[alias_swap], enabled_config.generator_mutators
      refute enabled_config.ignored?(build_mutation(file_path: "lib/a.rb", mutator: "alias_swap", method_scope: nil))

      # Enabling only cardinality_swap selects cardinality_swap without alias_swap
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - cardinality_swap
      YAML
      card_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[cardinality_swap], card_config.enabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[cardinality_swap], card_config.generator_mutators

      # Enabling both swap mutators selects them in registry order without visibility_removal
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - cardinality_swap
          - alias_swap
      YAML
      both_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[cardinality_swap alias_swap], both_config.enabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[alias_swap cardinality_swap], both_config.generator_mutators

      # Enabling an already-default mutator is allowed without duplicating generator_mutators
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - boolean
          - statement_removal
      YAML
      redundant_enable = Rbymtnts::Config.load(root: dir)
      assert_equal %w[boolean statement_removal], redundant_enable.enabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, redundant_enable.generator_mutators
      assert_includes redundant_enable.generator_mutators, "statement_removal"
      refute redundant_enable.ignored?(build_mutation(file_path: "lib/a.rb", mutator: "statement_removal", method_scope: "Poster#post"))

      # Disabling and ignoring statement_removal works cleanly
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - statement_removal
      YAML
      disabled_stmt = Rbymtnts::Config.load(root: dir)
      assert disabled_stmt.ignored?(build_mutation(file_path: "lib/a.rb", mutator: "statement_removal", method_scope: "Poster#post"))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        ignore:
          - path: lib/poster.rb
            method: Poster#post
            mutators:
              - statement_removal
      YAML
      ignored_stmt = Rbymtnts::Config.load(root: dir)
      assert ignored_stmt.ignored?(build_mutation(file_path: "lib/poster.rb", mutator: "statement_removal", method_scope: "Poster#post"))
      refute ignored_stmt.ignored?(build_mutation(file_path: "lib/poster.rb", mutator: "method_body", method_scope: "Poster#post"))
      refute ignored_stmt.ignored?(build_mutation(file_path: "lib/poster.rb", mutator: "statement_removal", method_scope: "Poster#other"))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - statement_removal
        disabled_mutators:
          - statement_removal
      YAML
      overlap_stmt_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: statement_removal/, overlap_stmt_err.message)

      # Disabling already-optional mutators is allowed and does not select them for generation
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - alias_swap
          - cardinality_swap
      YAML
      redundant_disable = Rbymtnts::Config.load(root: dir)
      assert_equal [], redundant_disable.enabled_mutators
      assert_equal %w[alias_swap cardinality_swap], redundant_disable.disabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, redundant_disable.generator_mutators

      # Combining enabled_mutators with disjoint disabled_mutators and ignore rules for optional mutators
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - alias_swap
          - cardinality_swap
        disabled_mutators:
          - method_body
        ignore:
          - path: lib/a.rb
            mutators:
              - alias_swap
              - cardinality_swap
      YAML
      combined = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[alias_swap cardinality_swap], combined.generator_mutators
      assert combined.ignored?(build_mutation(file_path: "lib/a.rb", mutator: "method_body", method_scope: nil))
      assert combined.ignored?(build_mutation(file_path: "lib/a.rb", mutator: "alias_swap", method_scope: nil))
      assert combined.ignored?(build_mutation(file_path: "lib/a.rb", mutator: "cardinality_swap", method_scope: nil))
      refute combined.ignored?(build_mutation(file_path: "lib/b.rb", mutator: "alias_swap", method_scope: nil))
      refute combined.ignored?(build_mutation(file_path: "lib/b.rb", mutator: "cardinality_swap", method_scope: nil))

      # Invalid enabled_mutators values and overlap with disabled_mutators raise ConfigError
      invalid_cases = [
        ["enabled_mutators: alias_swap\n", /enabled_mutators must be an array/],
        ["enabled_mutators:\n  - ''\n", /enabled_mutators must be an array/],
        ["enabled_mutators:\n  - 123\n", /enabled_mutators must be an array/],
        [
          "enabled_mutators:\n  - unknown_b\n  - unknown_a\n",
          /\AUnknown mutator\(s\) in enabled_mutators: unknown_a, unknown_b \(valid: #{Regexp.escape(Rbymtnts::Mutators::NAMES.join(", "))}\)\z/
        ],
        [
          "enabled_mutators:\n  - alias_swap\ndisabled_mutators:\n  - alias_swap\n",
          /cannot be in both enabled_mutators and disabled_mutators: alias_swap/
        ],
        [
          "enabled_mutators:\n  - cardinality_swap\ndisabled_mutators:\n  - cardinality_swap\n",
          /cannot be in both enabled_mutators and disabled_mutators: cardinality_swap/
        ],
        [
          "enabled_mutators:\n  - boolean\n  - alias_swap\ndisabled_mutators:\n  - boolean\n  - alias_swap\n",
          /cannot be in both enabled_mutators and disabled_mutators: alias_swap, boolean/
        ]
      ]

      invalid_cases.each do |snippet, pattern|
        File.write(File.join(dir, ".rbymtnts.yml"), "test_command: ok\n#{snippet}")
        error = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for:\n#{snippet}") do
          Rbymtnts::Config.load(root: dir)
        end
        assert_match pattern, error.message
      end
    end

    # Direct Config.new also validates enabled_mutators and rejects overlap
    enabled_err = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "ok",
        paths: [],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        enabled_mutators: ["unknown"]
      )
    end
    assert_match(/Unknown mutator\(s\) in enabled_mutators: unknown/, enabled_err.message)

    overlap_error = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "ok",
        paths: [],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        enabled_mutators: ["boolean"],
        disabled_mutators: ["boolean"]
      )
    end
    assert_match(/cannot be in both enabled_mutators and disabled_mutators: boolean/, overlap_error.message)
  end

  def test_rejects_invalid_disabled_mutators_and_ignore_rules
    Dir.mktmpdir do |dir|
      invalid_cases = [
        ["disabled_mutators: boolean\n", /disabled_mutators must be an array/],
        ["disabled_mutators:\n  - ''\n", /disabled_mutators must be an array/],
        ["disabled_mutators:\n  - 123\n", /disabled_mutators must be an array/],
        ["disabled_mutators:\n  - unknown_mut\n", /Unknown mutator\(s\) in disabled_mutators: unknown_mut/],
        ["ignore: lib/a.rb\n", /ignore must be an array/],
        ["ignore:\n  - lib/a.rb\n", /ignore\[0\] must be a mapping/],
        ["ignore:\n  - {}\n", /ignore\[0\] must specify at least one/],
        ["ignore:\n  - unknown_field: foo\n    99: bar\n", /\AUnknown key\(s\) in ignore\[0\]: 99, unknown_field\z/],
        ["ignore:\n  - path:\n", /ignore\[0\]\.path must be a non-empty string/],
        ["ignore:\n  - path: '   '\n", /ignore\[0\]\.path must be a non-empty string/],
        ["ignore:\n  - path: 123\n", /ignore\[0\]\.path must be a non-empty string/],
        ["ignore:\n  - path: /abs/lib/a.rb\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: .//lib/a.rb\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: .//\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: ../lib/a.rb\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: lib/../app/a.rb\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: lib/./a.rb\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: lib//a.rb\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: lib/a.rb//\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: \"lib/a.rb \"\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: \" lib/a.rb\"\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: \"lib/a\\0b.rb\"\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: ./\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: .\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - path: ./.\n", /ignore\[0\]\.path must be a relative path pattern/],
        ["ignore:\n  - method:\n", /ignore\[0\]\.method must be a non-empty string/],
        ["ignore:\n  - method: ''\n", /ignore\[0\]\.method must be a non-empty string/],
        ["ignore:\n  - method: [Foo#bar]\n", /ignore\[0\]\.method must be a non-empty string/],
        ["ignore:\n  - method: legacy\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo#'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo.'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: '::Foo#bar'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo::#bar'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo:::Bar#baz'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo#bar#baz'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo#bar.baz'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: ' Foo#bar'\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - method: 'Foo#bar '\n", /ignore\[0\]\.method must be a valid method scope/],
        ["ignore:\n  - mutators: []\n", /ignore\[0\]\.mutators must be a non-empty array/],
        ["ignore:\n  - mutators:\n", /ignore\[0\]\.mutators must be an array/],
        ["ignore:\n  - mutators: boolean\n", /ignore\[0\]\.mutators must be an array/],
        ["ignore:\n  - mutators:\n      - bogus\n", /Unknown mutator\(s\) in ignore\[0\]\.mutators: bogus/],
        ["ignore:\n  - path: lib/a.rb\n    mutators: []\n", /ignore\[0\]\.mutators must be a non-empty array/]
      ]

      invalid_cases.each do |snippet, pattern|
        File.write(File.join(dir, ".rbymtnts.yml"), "test_command: ok\n#{snippet}")
        error = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for:\n#{snippet}") do
          Rbymtnts::Config.load(root: dir)
        end
        assert_match pattern, error.message
      end
    end
  end

  def test_ignore_rule_direct_constructor_equality_and_empty_config_defaults
    empty_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new }
    assert_equal "ignore rule must specify at least one of path, method, or mutators", empty_err.message
    path_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(path: " ") }
    assert_equal "ignore.path must be a non-empty string", path_err.message
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(path: "/abs/a.rb") }
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(path: "../a.rb") }
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(path: "./") }
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(path: ".//lib/a.rb") }
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(path: "lib/a\0b.rb") }
    method_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(method_scope: "") }
    assert_equal "ignore.method must be a non-empty string", method_err.message
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(method_scope: "legacy") }
    mutators_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(mutators: []) }
    assert_equal "ignore.mutators must be a non-empty array of valid mutator names", mutators_err.message
    assert_raises(Rbymtnts::ConfigError) { Rbymtnts::IgnoreRule.new(mutators: ["bogus"]) }

    rule1 = Rbymtnts::IgnoreRule.new(path: +"lib/a.rb", method_scope: +"A#b", mutators: [+"boolean", +"boolean"])
    rule2 = Rbymtnts::IgnoreRule.new(path: "lib/a.rb", method_scope: "A#b", mutators: ["boolean"])
    other_path = Rbymtnts::IgnoreRule.new(path: "lib/b.rb", method_scope: "A#b", mutators: ["boolean"])
    other_method = Rbymtnts::IgnoreRule.new(path: "lib/a.rb", method_scope: "A#c", mutators: ["boolean"])
    other_mutators = Rbymtnts::IgnoreRule.new(path: "lib/a.rb", method_scope: "A#b", mutators: ["comparison"])

    assert_equal rule1, rule2
    assert rule1.eql?(rule2)
    assert_equal rule1.hash, rule2.hash
    refute_equal rule1, other_path
    refute_equal rule1, other_method
    refute_equal rule1, other_mutators
    refute_equal rule1, "not a rule"
    assert_predicate rule1.path, :frozen?
    assert_predicate rule1.method_scope, :frozen?
    assert_predicate rule1.mutators, :frozen?
    assert_predicate rule1.mutators.first, :frozen?
    assert_equal true, rule1.method(:match?).call(build_mutation(file_path: "lib/a.rb", mutator: "boolean", method_scope: "A#b"))

    config = Rbymtnts::Config.new(
      test_command: "ok",
      paths: [],
      exclude: [],
      jobs: 1,
      timeout: nil,
      copy_exclude: [],
      disabled_mutators: ["boolean"],
      ignore: [rule1]
    )
    assert_equal ["boolean"], config.disabled_mutators
    assert_equal [rule1], config.ignore
  end

  def test_diff_mode_options_and_validation
    Dir.mktmpdir do |dir|
      base_config = Rbymtnts::Config.load(root: dir, list: true, base: +"main")
      assert_equal "main", base_config.base
      assert_predicate base_config.base, :frozen?
      refute_predicate base_config, :uncommitted?
      assert_predicate base_config, :diff_mode?

      uncommitted_config = Rbymtnts::Config.load(root: dir, list: true, uncommitted: true)
      assert_nil uncommitted_config.base
      assert_predicate uncommitted_config, :uncommitted?
      assert_predicate uncommitted_config, :diff_mode?

      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_nil default_config.base
      refute_predicate default_config, :uncommitted?
      refute_predicate default_config, :diff_mode?

      # Simultaneous --base and --uncommitted raises even when test_command is nil
      err_both = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, base: "main", uncommitted: true)
      end
      assert_match(/Cannot specify both --base and --uncommitted/, err_both.message)

      # Blank or non-string base raises
      ["", "   ", 123].each do |bad_base|
        err_base = assert_raises(Rbymtnts::ConfigError) do
          Rbymtnts::Config.load(root: dir, list: true, base: bad_base)
        end
        assert_match(/base must be a non-empty string/, err_base.message)
      end

      # Non-boolean uncommitted raises
      err_uncommitted = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, uncommitted: "true")
      end
      assert_match(/uncommitted must be a boolean/, err_uncommitted.message)
    end
  end

  def test_numeric_boundary_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "numeric_boundary"
      refute_includes default_config.generator_mutators, "alias_swap"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - numeric_boundary
        ignore:
          - path: lib/limits.rb
            method: Limits#check
            mutators:
              - numeric_boundary
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_includes enabled_config.generator_mutators, "numeric_boundary"
      assert enabled_config.ignored?(build_mutation(file_path: "lib/limits.rb", mutator: "numeric_boundary", method_scope: "Limits#check"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/limits.rb", mutator: "numeric_literal", method_scope: "Limits#check"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/limits.rb", mutator: "numeric_boundary", method_scope: "Limits#other"))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - numeric_boundary
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_includes disabled_config.disabled_mutators, "numeric_boundary"
      assert disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "numeric_boundary", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "numeric_literal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - numeric_boundary
        disabled_mutators:
          - numeric_boundary
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: numeric_boundary/, err.message)
    end
  end

  def test_visibility_removal_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      refute_includes default_config.generator_mutators, "visibility_removal"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - visibility_removal
        ignore:
          - path: lib/legacy/**/*.rb
            mutators:
              - visibility_removal
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[visibility_removal], enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/account.rb", mutator: "visibility_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/account.rb", mutator: "mixin_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/account.rb", mutator: "visibility_removal", method_scope: nil))

      # Disabling the unselected optional mutator is allowed and keeps it out of generation
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - visibility_removal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[visibility_removal], disabled_config.disabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, disabled_config.generator_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "visibility_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - visibility_removal
        disabled_mutators:
          - visibility_removal
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: visibility_removal/, err.message)
    end
  end

  def test_argument_mutators_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      refute_includes default_config.generator_mutators, "argument_removal"
      refute_includes default_config.generator_mutators, "argument_swap"

      # Each can be enabled on its own, and an ignore rule names one of them
      %w[argument_removal argument_swap].each do |name|
        other = (%w[argument_removal argument_swap] - [name]).first
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{name}
          ignore:
            - path: lib/legacy/**/*.rb
              mutators:
                - #{name}
        YAML
        enabled_config = Rbymtnts::Config.load(root: dir)
        assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + [name], enabled_config.generator_mutators
        assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/mailer.rb", mutator: name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/mailer.rb", mutator: other, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: name, method_scope: nil))
      end

      # Disabling the unselected optional mutators is allowed and keeps them out of generation
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - argument_swap
          - argument_removal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[argument_swap argument_removal], disabled_config.disabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, disabled_config.generator_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "argument_removal", method_scope: nil))
      assert disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "argument_swap", method_scope: nil))

      # Enabling one and disabling the other selects only the enabled one
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - argument_swap
        disabled_mutators:
          - argument_removal
      YAML
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[argument_swap], Rbymtnts::Config.load(root: dir).generator_mutators

      %w[argument_removal argument_swap].each do |name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{name}
          disabled_mutators:
            - #{name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{name}/, err.message)
      end
    end
  end

  def test_symbol_literal_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      refute_includes default_config.generator_mutators, "symbol_literal"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - symbol_literal
        ignore:
          - path: lib/legacy/**/*.rb
            mutators:
              - symbol_literal
          - method: Order#status
            mutators:
              - symbol_literal
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[symbol_literal], enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/order.rb", mutator: "symbol_literal", method_scope: nil))
      assert enabled_config.ignored?(build_mutation(file_path: "lib/order.rb", mutator: "symbol_literal", method_scope: "Order#status"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/order.rb", mutator: "string_literal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/order.rb", mutator: "symbol_literal", method_scope: "Order#total"))

      # Disabling the unselected optional mutator is allowed and keeps it out of generation
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - symbol_literal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[symbol_literal], disabled_config.disabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, disabled_config.generator_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "symbol_literal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - symbol_literal
        disabled_mutators:
          - symbol_literal
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: symbol_literal/, err.message)
    end
  end

  def test_rails_persistence_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      refute_includes default_config.generator_mutators, "rails_persistence"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_persistence
        ignore:
          - path: app/jobs/**/*.rb
            mutators:
              - rails_persistence
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[rails_persistence], enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "app/jobs/import_job.rb", mutator: "rails_persistence", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/jobs/import_job.rb", mutator: "method_call", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "rails_persistence", method_scope: nil))

      # Enabling all optional mutators (even mixed with default names in any order) selects them in registry order after the defaults
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_http_status
          - time_direction
          - rails_callback_option
          - rails_validation_option
          - rails_ar_query
          - rails_ar_order
          - range_boundary
          - logical_side_removal
          - rails_normalizes_removal
          - rails_association_dependent
          - symbol_literal
          - argument_swap
          - argument_removal
          - rails_persistence
          - visibility_removal
          - cardinality_swap
          - alias_swap
          - find_detect_swap
          - block_body
          - default_argument
          - method_chain_removal
          - rescue_exception_removal
          - rescue_clause_removal
      YAML
      assert_equal Rbymtnts::Mutators::NAMES, Rbymtnts::Config.load(root: dir).generator_mutators

      # Disabling the unselected optional mutator is allowed and keeps it out of generation
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_persistence
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[rails_persistence], disabled_config.disabled_mutators
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, disabled_config.generator_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/any.rb", mutator: "rails_persistence", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_persistence
        disabled_mutators:
          - rails_persistence
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: rails_persistence/, err.message)
    end
  end

  def test_rails_validation_removal_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "rails_validation_removal"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_validation_removal
        ignore:
          - path: app/models/legacy/**/*.rb
            mutators:
              - rails_validation_removal
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "app/models/legacy/user.rb", mutator: "rails_validation_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/models/legacy/user.rb", mutator: "declaration_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "rails_validation_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_validation_removal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[rails_validation_removal], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "rails_validation_removal", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "declaration_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_validation_removal
        disabled_mutators:
          - rails_validation_removal
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: rails_validation_removal/, err.message)
    end
  end

  def test_rails_callback_removal_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "rails_callback_removal"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_callback_removal
        ignore:
          - path: app/controllers/legacy/**/*.rb
            mutators:
              - rails_callback_removal
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "app/controllers/legacy/posts_controller.rb", mutator: "rails_callback_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/controllers/legacy/posts_controller.rb", mutator: "rails_validation_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/controllers/posts_controller.rb", mutator: "rails_callback_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_callback_removal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[rails_callback_removal], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "rails_callback_removal", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "rails_validation_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_callback_removal
        disabled_mutators:
          - rails_callback_removal
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: rails_callback_removal/, err.message)
    end
  end

  def test_case_branch_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "case_branch"
      refute default_config.ignored?(build_mutation(file_path: "lib/kind.rb", mutator: "case_branch", method_scope: nil))

      # Listing the default mutator in enabled_mutators changes nothing, and ignore rules name it by path or method
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - case_branch
        ignore:
          - path: lib/legacy
            mutators:
              - case_branch
          - method: Kind#label
            mutators:
              - case_branch
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/kind.rb", mutator: "case_branch", method_scope: nil))
      assert enabled_config.ignored?(build_mutation(file_path: "lib/kind.rb", mutator: "case_branch", method_scope: "Kind#label"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/kind.rb", mutator: "case_branch", method_scope: "Kind#size"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/kind.rb", mutator: "conditional", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - case_branch
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal ["case_branch"], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/kind.rb", mutator: "case_branch", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "lib/kind.rb", mutator: "conditional", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - case_branch
        disabled_mutators:
          - case_branch
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: case_branch/, err.message)
    end
  end

  def test_rescue_body_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "rescue_body"
      refute default_config.ignored?(build_mutation(file_path: "lib/store.rb", mutator: "rescue_body", method_scope: nil))

      # Listing the default mutator in enabled_mutators changes nothing, and ignore rules name it by path or method
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rescue_body
        ignore:
          - path: lib/legacy
            mutators:
              - rescue_body
          - method: Store#fetch
            mutators:
              - rescue_body
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/store.rb", mutator: "rescue_body", method_scope: nil))
      assert enabled_config.ignored?(build_mutation(file_path: "lib/store.rb", mutator: "rescue_body", method_scope: "Store#fetch"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/store.rb", mutator: "rescue_body", method_scope: "Store#parse"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/store.rb", mutator: "conditional", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rescue_body
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal ["rescue_body"], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/store.rb", mutator: "rescue_body", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "lib/store.rb", mutator: "conditional", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rescue_body
        disabled_mutators:
          - rescue_body
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: rescue_body/, err.message)
    end
  end

  def test_regexp_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "regexp"
      refute default_config.ignored?(build_mutation(file_path: "lib/format.rb", mutator: "regexp", method_scope: nil))

      # Listing the default mutator in enabled_mutators changes nothing, and ignore rules name it by path or method
      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - regexp
        ignore:
          - path: lib/legacy
            mutators:
              - regexp
          - method: Format.code
            mutators:
              - regexp
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/format.rb", mutator: "regexp", method_scope: nil))
      assert enabled_config.ignored?(build_mutation(file_path: "lib/format.rb", mutator: "regexp", method_scope: "Format.code"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/format.rb", mutator: "regexp", method_scope: "Format.name"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/format.rb", mutator: "conditional", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - regexp
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal ["regexp"], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/format.rb", mutator: "regexp", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "lib/format.rb", mutator: "conditional", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - regexp
        disabled_mutators:
          - regexp
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: regexp/, err.message)
    end
  end

  def test_collection_mutators_config_enable_disable_ignore_and_conflict
    names = %w[array_element_removal hash_element_removal collection_empty]
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      names.each { |name| assert_includes default_config.generator_mutators, name }

      # Listing default mutators in enabled_mutators changes nothing, and an ignore rule names exactly one of them
      names.each do |name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{name}
          ignore:
            - path: lib/legacy
              mutators:
                - #{name}
            - method: Catalog#codes
              mutators:
                - #{name}
        YAML
        enabled_config = Rbymtnts::Config.load(root: dir)
        assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
        assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/catalog.rb", mutator: name, method_scope: nil))
        assert enabled_config.ignored?(build_mutation(file_path: "lib/catalog.rb", mutator: name, method_scope: "Catalog#codes"))
        refute enabled_config.ignored?(build_mutation(file_path: "lib/catalog.rb", mutator: name, method_scope: "Catalog#names"))
        (names - [name]).each do |other|
          refute enabled_config.ignored?(build_mutation(file_path: "lib/legacy/catalog.rb", mutator: other, method_scope: nil))
          refute enabled_config.ignored?(build_mutation(file_path: "lib/catalog.rb", mutator: other, method_scope: "Catalog#codes"))
        end
      end

      # Disabling one leaves the other two selected
      names.each do |name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          disabled_mutators:
            - #{name}
        YAML
        disabled_config = Rbymtnts::Config.load(root: dir)
        assert_equal [name], disabled_config.disabled_mutators
        assert disabled_config.ignored?(build_mutation(file_path: "lib/catalog.rb", mutator: name, method_scope: nil))
        (names - [name]).each do |other|
          refute disabled_config.ignored?(build_mutation(file_path: "lib/catalog.rb", mutator: other, method_scope: nil))
        end
      end

      names.each do |name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{name}
          disabled_mutators:
            - #{name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{name}/, err.message)
      end
    end
  end

  def test_string_interpolation_and_heredoc_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "string_interpolation"
      assert_includes default_config.generator_mutators, "heredoc"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - string_interpolation
          - heredoc
        ignore:
          - path: lib/templates
            mutators:
              - heredoc
          - method: Mailer#subject
            mutators:
              - string_interpolation
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "lib/templates/mail.rb", mutator: "heredoc", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/templates/mail.rb", mutator: "string_interpolation", method_scope: nil))
      assert enabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: "string_interpolation", method_scope: "Mailer#subject"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: "heredoc", method_scope: "Mailer#subject"))
      refute enabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: "string_interpolation", method_scope: "Mailer#body"))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - heredoc
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[heredoc], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: "heredoc", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: "string_interpolation", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "lib/mailer.rb", mutator: "string_literal", method_scope: nil))

      %w[string_interpolation heredoc].each do |name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{name}
          disabled_mutators:
            - #{name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{name}/, err.message)
      end
    end
  end

  def test_rails_scope_removal_config_enable_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "rails_scope_removal"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_scope_removal
        ignore:
          - path: app/models/legacy/**/*.rb
            mutators:
              - rails_scope_removal
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      assert enabled_config.ignored?(build_mutation(file_path: "app/models/legacy/post.rb", mutator: "rails_scope_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/models/legacy/post.rb", mutator: "rails_callback_removal", method_scope: nil))
      refute enabled_config.ignored?(build_mutation(file_path: "app/models/post.rb", mutator: "rails_scope_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_scope_removal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal %w[rails_scope_removal], disabled_config.disabled_mutators
      assert disabled_config.ignored?(build_mutation(file_path: "app/models/post.rb", mutator: "rails_scope_removal", method_scope: nil))
      refute disabled_config.ignored?(build_mutation(file_path: "app/models/post.rb", mutator: "rails_callback_removal", method_scope: nil))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_scope_removal
        disabled_mutators:
          - rails_scope_removal
      YAML
      err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/cannot be in both enabled_mutators and disabled_mutators: rails_scope_removal/, err.message)
    end
  end

  def test_file_finder_line_range_parsing_merging_intersection_and_validation
    assert_equal ["lib/a.rb", nil], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb")
    assert_equal ["lib/a.rb", 1..1], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb:1")
    assert_equal ["lib/a.rb", 10..10], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb:10")
    assert_equal ["lib/a.rb", 8..8], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb:08")
    assert_equal ["lib/a.rb", 1..8], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb:1-08")
    assert_equal ["lib/a.rb", 10..20], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb:10-20")
    assert_equal ["lib/a.rb", 5..5], Rbymtnts::FileFinder.parse_path_entry("lib/a.rb:5-5")
    assert_equal ["lib/dir:1/a.rb", nil], Rbymtnts::FileFinder.parse_path_entry("lib/dir:1/a.rb")
    assert_equal ["lib/dir:/a.rb", nil], Rbymtnts::FileFinder.parse_path_entry("lib/dir:/a.rb")
    assert_equal ["lib/dir:1/a.rb", 3..7], Rbymtnts::FileFinder.parse_path_entry("lib/dir:1/a.rb:3-7")
    assert_equal ["lib/[[:alpha:]]*.rb", nil], Rbymtnts::FileFinder.parse_path_entry("lib/[[:alpha:]]*.rb")
    assert_equal ["lib/[[:alpha:]:]*.rb", nil], Rbymtnts::FileFinder.parse_path_entry("lib/[[:alpha:]:]*.rb")
    assert_equal ["lib/[a:b].rb", nil], Rbymtnts::FileFinder.parse_path_entry("lib/[a:b].rb")

    refute Rbymtnts::FileFinder.has_line_range_syntax?("lib/a.rb")
    refute Rbymtnts::FileFinder.has_line_range_syntax?("lib/dir:1/a.rb")
    refute Rbymtnts::FileFinder.has_line_range_syntax?("lib/dir:/a.rb")
    refute Rbymtnts::FileFinder.has_line_range_syntax?("lib/[[:alpha:]]*.rb")
    refute Rbymtnts::FileFinder.has_line_range_syntax?("lib/[a:b].rb")
    assert Rbymtnts::FileFinder.has_line_range_syntax?("lib/a.rb:10")
    assert Rbymtnts::FileFinder.has_line_range_syntax?("lib/a.rb:10-20")
    assert Rbymtnts::FileFinder.has_line_range_syntax?("lib/a.rb:[10-20]")
    assert Rbymtnts::FileFinder.has_line_range_syntax?("lib/[[:alpha:]]*.rb:10")
    assert Rbymtnts::FileFinder.has_line_range_syntax?("lib/[a:b]:10")

    invalid_specs = [
      [":10", /missing file path/],
      ["   :10", /missing file path/],
      ["lib/a.rb:", /Invalid line range in path/],
      ["lib/a.rb:abc", /Invalid line range in path/],
      ["lib/a.rb:[1-5]", /Invalid line range in path/],
      ["lib/a.rb:[10-20]", /Invalid line range in path/],
      ["lib/a.rb:1-5[x]", /Invalid line range in path/],
      ["lib/[a]b.rb:10[x]", /Invalid line range in path/],
      ["lib/a:10]b.rb", /Invalid line range in path/],
      ["lib/a.rb:10-", /Invalid line range in path/],
      ["lib/a.rb:10-abc", /Invalid line range in path/],
      ["lib/a.rb:10-20-30", /Invalid line range in path/],
      ["lib/a.rb:10:20", /Invalid line range in path/],
      ["lib/a.rb:-1", /Invalid line range in path/],
      ["lib/a.rb:-5-10", /Invalid line range in path/],
      ["lib/a.rb:1--5", /Invalid line range in path/],
      ["lib/a.rb: 10", /Invalid line range in path/],
      ["lib/a.rb:10 ", /Invalid line range in path/],
      ["lib/a.rb:10\n", /Invalid line range in path/],
      ["lib/a.rb:0", /line numbers must be >= 1/],
      ["lib/a.rb:00", /line numbers must be >= 1/],
      ["lib/a.rb:0-10", /line numbers must be >= 1/],
      ["lib/a.rb:5-0", /line numbers must be >= 1/],
      ["lib/a.rb:20-10", /start line > end line/],
      ["lib/*.rb:10", /Line ranges cannot be specified on glob patterns/],
      ["lib/**/*.rb:1-5", /Line ranges cannot be specified on glob patterns/],
      ["lib/[[:alpha:]]*.rb:10", /Line ranges cannot be specified on glob patterns/],
      ["lib/[a:b]:10", /Line ranges cannot be specified on glob patterns/],
      ["lib/a[b.rb:10", /Line ranges cannot be specified on glob patterns/]
    ]
    invalid_specs.each do |spec, pattern|
      err = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for #{spec.inspect}") do
        Rbymtnts::FileFinder.parse_path_entry(spec)
      end
      assert_match pattern, err.message
    end

    assert_equal [], Rbymtnts::FileFinder.merge_ranges([])
    assert_equal [], Rbymtnts::FileFinder.merge_ranges([0..0, 5..3, (1..), (..5), 5...5])
    assert_equal [1..2], Rbymtnts::FileFinder.merge_ranges([1..2])
    assert_equal [2..6, 8..9], Rbymtnts::FileFinder.merge_ranges([8..9, 4..6, 2..3, 3..5])
    assert_equal [2..10], Rbymtnts::FileFinder.merge_ranges([2..10, 4..6])
    assert_equal [2..4], Rbymtnts::FileFinder.merge_ranges([2...5])
    assert_predicate Rbymtnts::FileFinder.merge_ranges([1..2]), :frozen?

    assert_equal :all, Rbymtnts::FileFinder.intersect_ranges(:all, :all)
    assert_equal [2..5], Rbymtnts::FileFinder.intersect_ranges(:all, [4..5, 2..3])
    assert_equal [2..5], Rbymtnts::FileFinder.intersect_ranges([4..5, 2..3], :all)
    assert_equal [4..6, 10..10], Rbymtnts::FileFinder.intersect_ranges([2..6, 10..15], [4..10])
    assert_equal [], Rbymtnts::FileFinder.intersect_ranges([1..3], [5..8])
    [
      [:all, nil],
      [nil, :all],
      [[1..5], nil],
      [nil, [1..5]],
      [1..5, 3..7],
      [:none, [1..5]],
      [[1..5], :none]
    ].each do |left, right|
      assert_raises(ArgumentError, "Expected ArgumentError for intersect_ranges(#{left.inspect}, #{right.inspect})") do
        Rbymtnts::FileFinder.intersect_ranges(left, right)
      end
    end

    Dir.mktmpdir do |dir|
      %w[lib/a.rb lib/b.rb lib/excluded.rb lib/dir:1/c.rb].each do |rel|
        full = File.join(dir, rel)
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, "true\n")
      end
      File.symlink(File.join(dir, "lib"), File.join(dir, "lib_link"))

      union_finder = Rbymtnts::FileFinder.new(
        root: dir,
        paths: [
          "lib/a.rb:2",
          "./lib/a.rb:6-8",
          File.join(dir, "lib/a.rb:7-10"),
          "lib/dir:1/c.rb:3",
          "lib/excluded.rb:2"
        ],
        exclude: ["lib/excluded.rb"]
      )
      assert_equal(
        {"lib/a.rb" => [2..2, 6..10], "lib/dir:1/c.rb" => [3..3]},
        union_finder.find_with_ranges
      )
      assert_equal ["lib/a.rb", "lib/dir:1/c.rb"], union_finder.find

      all_after_range = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/a.rb:2", "lib/a.rb"])
      assert_equal({"lib/a.rb" => :all}, all_after_range.find_with_ranges)

      range_after_all = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/a.rb", "lib/a.rb:2"])
      assert_equal({"lib/a.rb" => :all}, range_after_all.find_with_ranges)

      dir_and_range = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/a.rb:2", "lib"])
      assert_equal({"lib/a.rb" => :all, "lib/b.rb" => :all, "lib/dir:1/c.rb" => :all, "lib/excluded.rb" => :all}, dir_and_range.find_with_ranges)

      %w[lib:10 lib/:10-20 lib_link:5].each do |dir_spec|
        err = assert_raises(Rbymtnts::ConfigError, "Expected directory range rejection for #{dir_spec}") do
          Rbymtnts::FileFinder.new(root: dir, paths: [dir_spec]).find_with_ranges
        end
        assert_match(/Line ranges cannot be specified on directories/, err.message)
        assert_includes err.message, dir_spec
      end

      abs_glob = File.join(dir, "lib/*.rb:10")
      glob_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: [abs_glob]).find_with_ranges
      end
      assert_match(/Line ranges cannot be specified on glob patterns/, glob_err.message)
      assert_includes glob_err.message, abs_glob

      missing_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["lib/missing.rb:10"]).find_with_ranges
      end
      assert_match(/Path not found: lib\/missing\.rb:10/, missing_err.message)

      outside_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["../outside.rb:10"]).find_with_ranges
      end
      assert_match(/Path is outside project root: \.\.\/outside\.rb:10/, outside_err.message)

      abs_outside = File.expand_path("../outside.rb:10", dir)
      abs_outside_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: [abs_outside]).find_with_ranges
      end
      assert_match(/Path is outside project root/, abs_outside_err.message)
      assert_includes abs_outside_err.message, abs_outside

      # Absolute path under a project root whose directory contains glob metacharacters
      bracket_root = File.join(dir, "proj[1]")
      FileUtils.mkdir_p(File.join(bracket_root, "lib"))
      File.write(File.join(bracket_root, "lib/a.rb"), "true\n")
      bracket_finder = Rbymtnts::FileFinder.new(root: bracket_root, paths: [File.join(bracket_root, "lib/a.rb:10")])
      assert_equal({"lib/a.rb" => [10..10]}, bracket_finder.find_with_ranges)

      bracket_glob_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: bracket_root, paths: [File.join(bracket_root, "lib/*.rb:10")]).find_with_ranges
      end
      assert_match(/Line ranges cannot be specified on glob patterns/, bracket_glob_err.message)
    end
  end

  def test_rejects_line_range_syntax_in_yaml_paths_and_unknown_only_ids_keys
    Dir.mktmpdir do |dir|
      %w[lib/a.rb:10 lib/a.rb:10-20 lib/a.rb:20-10 lib/a.rb:0 lib/a.rb:abc lib/a.rb:[1-5]].each do |spec|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          paths:
            - "#{spec}"
        YAML

        err = assert_raises(Rbymtnts::ConfigError, "Expected YAML paths rejection for #{spec}") do
          Rbymtnts::Config.load(root: dir)
        end
        assert_match(/Line range syntax is not supported in configuration paths/, err.message)
        assert_includes err.message, spec

        override_err = assert_raises(Rbymtnts::ConfigError) do
          Rbymtnts::Config.load(root: dir, paths: ["lib/b.rb"])
        end
        assert_match(/Line range syntax is not supported in configuration paths/, override_err.message)
      end

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        only_ids_file: ids.txt
      YAML
      unknown_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/Unknown configuration key\(s\): only_ids_file/, unknown_err.message)
    end
  end

  def test_validates_and_loads_only_ids_and_only_ids_file_including_stdin
    id1 = "a" * 64
    id2 = "0123456789abcdef" * 4

    Dir.mktmpdir do |dir|
      ids_path = File.join(dir, "ids.txt")
      File.binwrite(ids_path, "\n  # 日本語コメント\r\n#{id1}\r\n\t#{id2}  \n#{id1}\n  \n# trailing\n")

      config = Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "ids.txt")
      assert_equal [id1, id2], config.only_ids
      assert_predicate config.only_ids, :frozen?
      assert_predicate config.only_ids.first, :frozen?

      # Empty or comments-only IDs file produces [] (filter active, 0 IDs), distinct from nil
      File.write(File.join(dir, "empty.ids"), "\n# only comments\n   \n")
      empty_config = Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "empty.ids")
      assert_equal [], empty_config.only_ids

      # Stdin ('-') support
      stdin_config = Rbymtnts::Config.load(
        root: dir,
        list: true,
        only_ids_file: "-",
        stdin: StringIO.new("# from stdin\n#{id2}\n\n")
      )
      assert_equal [id2], stdin_config.only_ids

      # Empty stdin (read returns nil/empty) yields []
      eof_stdin = Object.new
      eof_stdin.define_singleton_method(:read) { nil }
      eof_config = Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "-", stdin: eof_stdin)
      assert_equal [], eof_config.only_ids

      # Stdin must NOT be read when other config validation fails (e.g. missing test_command)
      read_called = false
      bomb_stdin = Object.new
      bomb_stdin.define_singleton_method(:read) do
        read_called = true
        raise "should not read stdin"
      end
      missing_cmd_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, only_ids_file: "-", stdin: bomb_stdin)
      end
      assert_match(/test_command/, missing_cmd_err.message)
      refute read_called

      # Broken stdin raises ConfigError
      failing_stdin = Object.new
      failing_stdin.define_singleton_method(:read) { raise IOError, "closed stream" }
      stdin_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "-", stdin: failing_stdin)
      end
      assert_match(/Failed to read IDs from stdin: closed stream/, stdin_err.message)

      # Both only_ids and only_ids_file rejected
      both_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, only_ids: [id1], only_ids_file: "ids.txt")
      end
      assert_match(/Cannot specify both only_ids and only_ids_file/, both_err.message)

      # Empty/whitespace/non-string only_ids_file rejected
      ["", "   ", 123, :ids].each do |bad|
        err = assert_raises(Rbymtnts::ConfigError) do
          Rbymtnts::Config.load(root: dir, list: true, only_ids_file: bad)
        end
        assert_match(/only_ids_file must be a non-empty string/, err.message)
      end

      nil_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load_only_ids(nil, root: dir) }
      assert_match(/only_ids_file must be a non-empty string/, nil_err.message)

      # Missing file, directory, unexpandable ~user
      missing_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "missing.ids")
      end
      assert_match(/IDs file not found: missing\.ids/, missing_err.message)

      FileUtils.mkdir_p(File.join(dir, "ids_dir"))
      dir_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "ids_dir")
      end
      assert_match(/IDs file is a directory: ids_dir/, dir_err.message)

      tilde_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "~nonexistent_rbymtnts_user_xyz/ids.txt")
      end
      assert_match(/Failed to read IDs file/, tilde_err.message)

      if Process.euid != 0
        unreadable = File.join(dir, "unreadable.ids")
        File.write(unreadable, "#{id1}\n")
        File.chmod(0o000, unreadable)
        begin
          unreadable_err = assert_raises(Rbymtnts::ConfigError) do
            Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "unreadable.ids")
          end
          assert_match(/Failed to read IDs file unreadable\.ids:/, unreadable_err.message)
        ensure
          File.chmod(0o600, unreadable)
        end
      end

      # Invalid ID formats (file and stdin)
      invalid_id_lines = [
        "a" * 63,
        "a" * 65,
        "A" * 64,
        "g" * 64,
        "#{"a" * 32} #{"a" * 32}",
        "#{id1} # inline comment",
        "\xff\xfe".b
      ]
      invalid_id_lines.each do |bad_line|
        File.binwrite(File.join(dir, "bad.ids"), "# header\n".b + bad_line.b + "\n".b)
        err = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for #{bad_line.inspect}") do
          Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "bad.ids")
        end
        assert_match(/Invalid mutation ID at bad\.ids:2:/, err.message)

        stdin_bad_err = assert_raises(Rbymtnts::ConfigError) do
          Rbymtnts::Config.load(root: dir, list: true, only_ids_file: "-", stdin: StringIO.new(bad_line.b))
        end
        assert_match(/Invalid mutation ID at -:1:/, stdin_bad_err.message)
      end

      # Direct Config.new only_ids validation (normalizes ASCII-8BIT to UTF-8 and rejects UTF-16LE as ConfigError)
      raw_id = id1.dup.b
      direct = Rbymtnts::Config.new(
        test_command: "ok",
        paths: ["lib/a.rb:1-5"],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        only_ids: [raw_id, id1]
      )
      raw_id << "x"
      assert_equal [id1], direct.only_ids
      assert_equal Encoding::UTF_8, direct.only_ids.first.encoding
      assert_predicate direct.only_ids, :frozen?
      assert_predicate direct.only_ids.first, :frozen?

      non_array_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.new(test_command: "ok", paths: [], exclude: [], jobs: 1, timeout: nil, copy_exclude: [], only_ids: id1)
      end
      assert_match(/only_ids must be an array/, non_array_err.message)

      [("A" * 64), "short", "x#{id1}", "#{id1}x", id1.encode(Encoding::UTF_16LE), "\xff".dup.force_encoding(Encoding::UTF_8), 123, "\xff".b].each do |bad_id|
        bad_direct_err = assert_raises(Rbymtnts::ConfigError) do
          Rbymtnts::Config.new(test_command: "ok", paths: [], exclude: [], jobs: 1, timeout: nil, copy_exclude: [], only_ids: [bad_id])
        end
        assert_match(/Invalid mutation ID/, bad_direct_err.message)
      end

      bad_range_direct_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.new(test_command: "ok", paths: ["lib/a.rb:20-10"], exclude: [], jobs: 1, timeout: nil, copy_exclude: [])
      end
      assert_match(/start line > end line/, bad_range_direct_err.message)
    end
  end

  def test_validates_show_ignored_option_and_ignore_match_precedence
    Dir.mktmpdir do |dir|
      default_cfg = Rbymtnts::Config.load(root: dir, list: true)
      refute_predicate default_cfg, :show_ignored?
      assert_equal false, default_cfg.show_ignored

      json_cfg = Rbymtnts::Config.load(root: dir, list: true, format: "json", show_ignored: true)
      assert_predicate json_cfg, :show_ignored?
      assert_equal true, json_cfg.show_ignored

      text_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, list: true, format: "text", show_ignored: true)
      end
      assert_equal "--show-ignored is only supported with --format json", text_err.message

      default_fmt_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir, test_command: "ruby -e true", show_ignored: true)
      end
      assert_equal "--show-ignored is only supported with --format json", default_fmt_err.message

      bool_err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.new(
          test_command: "ok",
          paths: [],
          exclude: [],
          jobs: 1,
          timeout: nil,
          copy_exclude: [],
          format: "json",
          show_ignored: "true"
        )
      end
      assert_equal "show_ignored must be a boolean", bool_err.message

      File.write(File.join(dir, ".rbymtnts.yml"), "test_command: ruby -e true\nshow_ignored: true\n")
      yaml_err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_match(/Unknown configuration key\(s\): show_ignored/, yaml_err.message)
      File.delete(File.join(dir, ".rbymtnts.yml"))

      # Precedence: disabled_mutator > config_ignore (first matching rule index)
      cfg = Rbymtnts::Config.new(
        test_command: "ok",
        paths: ["lib/**/*.rb"],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        disabled_mutators: ["boolean"],
        ignore: [
          Rbymtnts::IgnoreRule.new(path: "lib/other.rb"),
          Rbymtnts::IgnoreRule.new(path: "lib/a.rb"),
          Rbymtnts::IgnoreRule.new(path: "lib/a.rb", method_scope: "Foo#bar")
        ]
      )

      bool_mut = build_mutation(file_path: "lib/a.rb", mutator: "boolean", method_scope: "Foo#bar")
      disabled_match = cfg.ignore_match(bool_mut)
      assert_equal "disabled_mutator", disabled_match.source
      assert_nil disabled_match.reason
      assert_nil disabled_match.rule_index
      assert_nil disabled_match.directive_line

      arith_mut = build_mutation(file_path: "lib/a.rb", mutator: "arithmetic", method_scope: "Foo#bar")
      rule_match = cfg.ignore_match(arith_mut)
      assert_equal "config_ignore", rule_match.source
      assert_equal 1, rule_match.rule_index
      assert_nil rule_match.reason
      assert_nil rule_match.directive_line

      unmatched = build_mutation(file_path: "lib/unmatched.rb", mutator: "arithmetic", method_scope: "Foo#bar")
      assert_nil cfg.ignore_match(unmatched)
      refute cfg.ignored?(unmatched)
    end
  end

  def test_ignored_mutation_and_result_invariants
    mutation = build_mutation(file_path: "lib/a.rb", mutator: "boolean", method_scope: "Foo#bar")

    err = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "unknown") }
    assert_equal 'Invalid ignore source: "unknown"', err.message

    [
      {reason: "nope"},
      {rule_index: 0},
      {directive_line: 1}
    ].each do |kwargs|
      e = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "disabled_mutator", **kwargs) }
      assert_equal "disabled_mutator does not accept reason, rule_index, or directive_line", e.message
    end

    [nil, -1, "0"].each do |bad_idx|
      e = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "config_ignore", rule_index: bad_idx) }
      assert_equal "Invalid ignore rule_index: #{bad_idx.inspect}", e.message
    end
    [{reason: "x"}, {directive_line: 1}].each do |kwargs|
      e = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "config_ignore", rule_index: 0, **kwargs) }
      assert_equal "config_ignore does not accept reason or directive_line", e.message
    end

    [nil, 0, "1"].each do |bad_line|
      e = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "inline_directive", directive_line: bad_line) }
      assert_equal "Invalid directive_line: #{bad_line.inspect}", e.message
    end
    e_rule = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "inline_directive", directive_line: 1, rule_index: 0) }
    assert_equal "inline_directive does not accept rule_index", e_rule.message

    ["   ", 123].each do |bad_reason|
      e = assert_raises(ArgumentError) { Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "inline_directive", directive_line: 1, reason: bad_reason) }
      assert_equal "Invalid ignore reason: #{bad_reason.inspect}", e.message
    end

    valid_inline = Rbymtnts::IgnoredMutation.new(mutation: mutation, source: "inline_directive", directive_line: 1, reason: +"equivalent")
    assert_equal "inline_directive", valid_inline.source
    assert_predicate valid_inline.source, :frozen?
    assert_equal "equivalent", valid_inline.reason
    assert_predicate valid_inline.reason, :frozen?
    assert_equal 1, valid_inline.directive_line

    # ListResult and RunResult enforce ignored_mutations size == ignored_count
    list_inferred = Rbymtnts::ListResult.new(mutations: [], ignored_mutations: [valid_inline])
    assert_equal 1, list_inferred.ignored_count
    assert_equal [valid_inline], list_inferred.ignored_mutations
    assert_predicate list_inferred.ignored_mutations, :frozen?
    assert_nil Rbymtnts::ListResult.new(mutations: []).ignored_mutations

    list_mismatch = assert_raises(ArgumentError) do
      Rbymtnts::ListResult.new(mutations: [], ignored_count: 2, ignored_mutations: [valid_inline])
    end
    assert_equal "ignored_mutations size (1) must match ignored_count (2)", list_mismatch.message

    run_inferred = Rbymtnts::RunResult.new(results: [], ignored_mutations: [valid_inline])
    assert_equal 1, run_inferred.ignored_count
    assert_equal [valid_inline], run_inferred.ignored_mutations
    assert_predicate run_inferred.ignored_mutations, :frozen?
    assert_nil Rbymtnts::RunResult.new(results: []).ignored_mutations

    run_mismatch = assert_raises(ArgumentError) do
      Rbymtnts::RunResult.new(results: [], ignored_count: 0, ignored_mutations: [valid_inline])
    end
    assert_equal "ignored_mutations size (1) must match ignored_count (0)", run_mismatch.message
  end

  def test_loads_and_validates_rails_controller_superclasses
    Dir.mktmpdir do |dir|
      default_cfg = Rbymtnts::Config.load(root: dir, list: true)
      assert_equal [], default_cfg.rails_controller_superclasses
      assert_predicate default_cfg.rails_controller_superclasses, :frozen?

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        rails_controller_superclasses:
          - Api::BaseController
          - "::Api::BaseController"
          - CustomWeb::Base
          - "::ActionController::Metal"
      YAML

      cfg = Rbymtnts::Config.load(root: dir)
      assert_equal %w[Api::BaseController CustomWeb::Base ActionController::Metal], cfg.rails_controller_superclasses
      assert_predicate cfg.rails_controller_superclasses, :frozen?
      cfg.rails_controller_superclasses.each { |item| assert_predicate item, :frozen? }

      [
        "rails_controller_superclasses: Api::Base\n",
        "rails_controller_superclasses: 123\n",
        "rails_controller_superclasses:\n  - ''\n",
        "rails_controller_superclasses:\n  - '   '\n",
        "rails_controller_superclasses:\n  - 42\n"
      ].each do |bad_yaml|
        File.write(File.join(dir, ".rbymtnts.yml"), "test_command: ruby -e true\n#{bad_yaml}")
        err = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for #{bad_yaml.inspect}") do
          Rbymtnts::Config.load(root: dir)
        end
        assert_equal "rails_controller_superclasses must be an array of non-empty strings", err.message
      end

      %w[foo Api::base :: ::::Api::Base Api:: self::Base (Api::Base) Api\ ::\ Base BEGIN].each do |bad_const|
        File.write(
          File.join(dir, ".rbymtnts.yml"),
          "test_command: ruby -e true\nrails_controller_superclasses:\n  - #{bad_const.inspect}\n"
        )
        err = assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for #{bad_const.inspect}") do
          Rbymtnts::Config.load(root: dir)
        end
        assert_equal "Invalid constant path in rails_controller_superclasses: #{bad_const.inspect}", err.message
      end
    end

    direct_cfg = Rbymtnts::Config.new(
      test_command: "ruby -e true",
      paths: ["lib/**/*.rb"],
      exclude: [],
      jobs: 1,
      timeout: nil,
      copy_exclude: [],
      rails_controller_superclasses: ["::CustomBase", "CustomBase"]
    )
    assert_equal ["CustomBase"], direct_cfg.rails_controller_superclasses
    assert_predicate direct_cfg.rails_controller_superclasses, :frozen?

    invalid_utf8 = (+"A\xFF").force_encoding("UTF-8")
    [nil, "CustomBase", [nil], [""], ["  "], [invalid_utf8]].each do |bad_arg|
      err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.new(
          test_command: "ruby -e true",
          paths: ["lib/**/*.rb"],
          exclude: [],
          jobs: 1,
          timeout: nil,
          copy_exclude: [],
          rails_controller_superclasses: bad_arg
        )
      end
      assert_equal "rails_controller_superclasses must be an array of non-empty strings", err.message
    end

    bad_binary = "A\xFF".b
    err_bin = assert_raises(Rbymtnts::ConfigError) do
      Rbymtnts::Config.new(
        test_command: "ruby -e true",
        paths: ["lib/**/*.rb"],
        exclude: [],
        jobs: 1,
        timeout: nil,
        copy_exclude: [],
        rails_controller_superclasses: [bad_binary]
      )
    end
    assert_match(/\AInvalid constant path in rails_controller_superclasses: /, err_bin.message)
  end

  def test_rails_model_declaration_mutators_config_default_optional_disable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      refute_includes default_config.generator_mutators, "rails_association_dependent"
      assert_includes default_config.generator_mutators, "rails_normalizes_removal"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_normalizes_removal
          - rails_association_dependent
        ignore:
          - path: app/models/legacy/**/*.rb
            mutators:
              - rails_association_dependent
              - rails_normalizes_removal
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal(
        Rbymtnts::Mutators::DEFAULT_NAMES + %w[rails_association_dependent],
        enabled_config.generator_mutators
      )
      %w[rails_association_dependent rails_normalizes_removal].each do |mutator_name|
        assert enabled_config.ignored?(build_mutation(file_path: "app/models/legacy/user.rb", mutator: mutator_name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: mutator_name, method_scope: nil))
      end

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_normalizes_removal
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert disabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: "rails_normalizes_removal", method_scope: nil))

      %w[rails_association_dependent rails_normalizes_removal].each do |mutator_name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{mutator_name}
          disabled_mutators:
            - #{mutator_name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{mutator_name}/, err.message)
      end
    end
  end

  def test_logical_side_removal_and_range_boundary_default_mutators_config_disable_enable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "logical_side_removal"
      assert_includes default_config.generator_mutators, "range_boundary"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - range_boundary
          - logical_side_removal
        ignore:
          - path: lib/legacy/**/*.rb
            mutators:
              - logical_side_removal
              - range_boundary
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      %w[logical_side_removal range_boundary].each do |mutator_name|
        assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/filter.rb", mutator: mutator_name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "lib/filter.rb", mutator: mutator_name, method_scope: nil))
      end

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - logical_side_removal
          - range_boundary
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      %w[logical_side_removal range_boundary].each do |mutator_name|
        assert disabled_config.ignored?(build_mutation(file_path: "lib/filter.rb", mutator: mutator_name, method_scope: nil))
      end

      %w[logical_side_removal range_boundary].each do |mutator_name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{mutator_name}
          disabled_mutators:
            - #{mutator_name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{mutator_name}/, err.message)
      end
    end
  end

  def test_rails_ar_order_and_rails_ar_query_default_mutators_config_disable_enable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "rails_ar_order"
      assert_includes default_config.generator_mutators, "rails_ar_query"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_ar_query
          - rails_ar_order
        ignore:
          - path: app/queries/legacy/**/*.rb
            mutators:
              - rails_ar_order
              - rails_ar_query
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      %w[rails_ar_order rails_ar_query].each do |mutator_name|
        assert enabled_config.ignored?(build_mutation(file_path: "app/queries/legacy/feed.rb", mutator: mutator_name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "app/queries/feed.rb", mutator: mutator_name, method_scope: nil))
      end

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_ar_order
          - rails_ar_query
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      %w[rails_ar_order rails_ar_query].each do |mutator_name|
        assert disabled_config.ignored?(build_mutation(file_path: "app/queries/feed.rb", mutator: mutator_name, method_scope: nil))
      end

      %w[rails_ar_order rails_ar_query].each do |mutator_name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{mutator_name}
          disabled_mutators:
            - #{mutator_name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{mutator_name}/, err.message)
      end
    end
  end

  def test_rails_validation_option_and_rails_callback_option_default_mutators_config_disable_enable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "rails_validation_option"
      assert_includes default_config.generator_mutators, "rails_callback_option"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_callback_option
          - rails_validation_option
        ignore:
          - path: app/legacy/**/*.rb
            mutators:
              - rails_validation_option
              - rails_callback_option
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      %w[rails_validation_option rails_callback_option].each do |mutator_name|
        assert enabled_config.ignored?(build_mutation(file_path: "app/legacy/user.rb", mutator: mutator_name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: mutator_name, method_scope: nil))
      end

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - rails_validation_option
          - rails_callback_option
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      %w[rails_validation_option rails_callback_option].each do |mutator_name|
        assert disabled_config.ignored?(build_mutation(file_path: "app/models/user.rb", mutator: mutator_name, method_scope: nil))
      end

      %w[rails_validation_option rails_callback_option].each do |mutator_name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{mutator_name}
          disabled_mutators:
            - #{mutator_name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{mutator_name}/, err.message)
      end
    end
  end

  def test_time_direction_and_rails_http_status_default_mutators_config_disable_enable_ignore_and_conflict
    Dir.mktmpdir do |dir|
      default_config = Rbymtnts::Config.load(root: dir, list: true)
      assert_includes default_config.generator_mutators, "time_direction"
      assert_includes default_config.generator_mutators, "rails_http_status"

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - rails_http_status
          - time_direction
        ignore:
          - path: app/legacy/**/*.rb
            mutators:
              - time_direction
              - rails_http_status
          - method: Api::TokensController#revoke
            mutators:
              - rails_http_status
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, enabled_config.generator_mutators
      %w[time_direction rails_http_status].each do |mutator_name|
        assert enabled_config.ignored?(build_mutation(file_path: "app/legacy/tokens_controller.rb", mutator: mutator_name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "app/controllers/tokens_controller.rb", mutator: mutator_name, method_scope: nil))
      end
      assert enabled_config.ignored?(build_mutation(file_path: "app/controllers/api/tokens_controller.rb", mutator: "rails_http_status", method_scope: "Api::TokensController#revoke"))
      refute enabled_config.ignored?(build_mutation(file_path: "app/controllers/api/tokens_controller.rb", mutator: "rails_http_status", method_scope: "Api::TokensController#create"))

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - time_direction
          - rails_http_status
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      %w[time_direction rails_http_status].each do |mutator_name|
        assert disabled_config.ignored?(build_mutation(file_path: "app/controllers/tokens_controller.rb", mutator: mutator_name, method_scope: nil))
      end

      %w[time_direction rails_http_status].each do |mutator_name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{mutator_name}
          disabled_mutators:
            - #{mutator_name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{mutator_name}/, err.message)
      end
    end
  end

  def test_second_wave_mutators_config_default_optional_disable_ignore_and_conflict
    promoted_defaults = %w[block_body default_argument rescue_exception_removal rescue_clause_removal]
    retained_optionals = %w[find_detect_swap method_chain_removal]

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, ".rbymtnts.yml"), "test_command: ruby -e true\n")
      default_config = Rbymtnts::Config.load(root: dir)
      promoted_defaults.each { |name| assert_includes default_config.generator_mutators, name }
      retained_optionals.each { |name| refute_includes default_config.generator_mutators, name }

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        enabled_mutators:
          - block_body
          - default_argument
          - rescue_exception_removal
          - rescue_clause_removal
          - method_chain_removal
          - find_detect_swap
        ignore:
          - path: lib/legacy/**/*.rb
            mutators:
              - block_body
              - default_argument
              - rescue_exception_removal
              - rescue_clause_removal
              - method_chain_removal
              - find_detect_swap
      YAML
      enabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES + %w[find_detect_swap method_chain_removal],
        enabled_config.generator_mutators
      (promoted_defaults + retained_optionals).each do |name|
        assert enabled_config.ignored?(build_mutation(file_path: "lib/legacy/worker.rb", mutator: name, method_scope: nil))
        refute enabled_config.ignored?(build_mutation(file_path: "lib/worker.rb", mutator: name, method_scope: nil))
      end

      File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
        test_command: ruby -e true
        disabled_mutators:
          - block_body
          - default_argument
          - rescue_exception_removal
          - rescue_clause_removal
          - method_chain_removal
          - find_detect_swap
      YAML
      disabled_config = Rbymtnts::Config.load(root: dir)
      assert_equal Rbymtnts::Mutators::DEFAULT_NAMES, disabled_config.generator_mutators
      (promoted_defaults + retained_optionals).each do |name|
        assert disabled_config.ignored?(build_mutation(file_path: "lib/worker.rb", mutator: name, method_scope: nil))
      end

      (promoted_defaults + retained_optionals).each do |name|
        File.write(File.join(dir, ".rbymtnts.yml"), <<~YAML)
          test_command: ruby -e true
          enabled_mutators:
            - #{name}
          disabled_mutators:
            - #{name}
        YAML
        err = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
        assert_match(/cannot be in both enabled_mutators and disabled_mutators: #{name}/, err.message)
      end
    end
  end

  def test_test_commands_uses_first_applicable_rule_then_falls_back_to_test_command
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec"))
      File.write(File.join(dir, "spec/user_spec.rb"), "")
      rules = <<~YAML
        test_commands:
          - path: app/*.rb
            test_file: spec/%{name}_spec.rb
            test_command: rspec %{test_file}
          - path: app/user.rb
            test_command: never reached
          - path: app/admin.rb
            test_command: rspec admin
      YAML
      File.write(File.join(dir, ".rbymtnts.yml"), "test_command: rspec\n#{rules}")
      config = Rbymtnts::Config.load(root: dir)
      assert_equal "rspec spec/user_spec.rb", config.test_command_for("app/user.rb", root: dir)
      assert_equal "rspec admin", config.test_command_for("app/admin.rb", root: dir)
      assert_equal "rspec", config.test_command_for("app/post.rb", root: dir)
      assert_predicate config.test_commands, :frozen?

      overridden = Rbymtnts::Config.load(root: dir, test_command: "rake")
      assert_equal [], overridden.test_commands
      assert_equal "rake", overridden.test_command_for("app/user.rb", root: dir)

      File.write(File.join(dir, ".rbymtnts.yml"), rules)
      without_fallback = Rbymtnts::Config.load(root: dir)
      assert_nil without_fallback.test_command
      assert_nil without_fallback.test_command_for("app/post.rb", root: dir)
    end
  end

  def test_test_commands_rejects_invalid_values_even_when_overridden
    Dir.mktmpdir do |dir|
      {
        "test_commands: rspec" => "test_commands must be an array of rules",
        "test_commands: [rspec]" => "test_commands[0] must be a mapping"
      }.each do |yaml, message|
        File.write(File.join(dir, ".rbymtnts.yml"), yaml)
        error = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir, test_command: "rake") }
        assert_equal message, error.message
      end

      File.write(File.join(dir, ".rbymtnts.yml"), "test_commands: []")
      error = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::Config.load(root: dir) }
      assert_equal "test_command is required (configure test_command in .rbymtnts.yml or pass --test-command)", error.message
    end
  end

  private

  def build_mutation(file_path:, mutator:, method_scope:)
    Rbymtnts::Mutation.new(
      file_path: file_path,
      mutator: mutator,
      start_offset: 0,
      end_offset: 4,
      start_line: 1,
      end_line: 1,
      original: "true",
      replacement: "false",
      before_lines: ["true"],
      after_lines: ["false"],
      method_scope: method_scope
    )
  end
end
