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
      assert_equal Rbymtnts::Config::DEFAULT_COPY_EXCLUDE + ["coverage"], config.copy_exclude
      refute_predicate config, :list?
    end
  end

  def test_defaults_when_config_file_is_absent
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "lib"))

      config = Rbymtnts::Config.load(root: dir, test_command: "ruby -e true")

      assert_equal "ruby -e true", config.test_command
      assert_equal ["lib/**/*.rb"], config.paths
      assert_equal [], config.exclude
      assert_equal 1, config.jobs
      assert_nil config.timeout
      assert_equal Rbymtnts::Config::DEFAULT_COPY_EXCLUDE, config.copy_exclude
    end
  end

  def test_default_paths_includes_only_existing_lib_and_app
    Dir.mktmpdir do |dir|
      assert_equal [], Rbymtnts::Config.default_paths(dir)

      FileUtils.mkdir_p(File.join(dir, "app"))
      assert_equal ["app/**/*.rb"], Rbymtnts::Config.default_paths(dir)

      FileUtils.mkdir_p(File.join(dir, "lib"))
      assert_equal ["lib/**/*.rb", "app/**/*.rb"], Rbymtnts::Config.default_paths(dir)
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
        timeout: 10
      YAML

      config = Rbymtnts::Config.load(
        root: dir,
        test_command: "override cmd",
        paths: ["lib/b.rb"],
        timeout: 2.5
      )

      assert_equal "override cmd", config.test_command
      assert_equal ["lib/b.rb"], config.paths
      assert_equal 2.5, config.timeout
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
      YAML

      error = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::Config.load(root: dir)
      end

      assert_match(/bogus_option/, error.message)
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

    assert_raises(Rbymtnts::ConfigError) do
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

    config = Rbymtnts::Config.new(
      test_command: +"ruby -e true",
      paths: [+"lib/**/*.rb"],
      exclude: [],
      jobs: 1,
      timeout: 5,
      copy_exclude: [+".git"]
    )
    refute_predicate config, :list?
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
        "test_command: '   '\n",
        "test_command: 123\n",
        "test_command: ok\njobs: 0\n",
        "test_command: ok\njobs: -1\n",
        "test_command: ok\njobs: 1.5\n",
        "test_command: ok\ntimeout: 0\n",
        "test_command: ok\ntimeout: -5\n",
        "test_command: ok\ntimeout: '10'\n",
        "test_command: ok\npaths: lib/a.rb\n",
        "test_command: ok\nexclude: ['']\n",
        "test_command: ok\ncopy_exclude: [123]\n"
      ]

      invalid_configs.each do |yaml|
        File.write(File.join(dir, ".rbymtnts.yml"), yaml)
        assert_raises(Rbymtnts::ConfigError, "Expected ConfigError for:\n#{yaml}") do
          Rbymtnts::Config.load(root: dir)
        end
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

      # Glob skips symlinks so internal link isn't duplicated and external link isn't mutated
      glob_finder = Rbymtnts::FileFinder.new(root: dir, paths: ["lib/**/*.rb"])
      assert_equal ["lib/real.rb"], glob_finder.find

      # Explicit literal symlink pointing outside root is rejected
      err = assert_raises(Rbymtnts::ConfigError) do
        Rbymtnts::FileFinder.new(root: dir, paths: ["lib/outside_link.rb"]).find
      end
      assert_match(/outside project root/, err.message)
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
    end
  end
end
