# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "shellwords"

class TestTestCommandRule < Minitest::Test
  def test_resolves_file_and_name_relative_to_the_glob_free_part_of_the_pattern
    [
      ["app/**/*.rb", "app/models/user.rb", "models/user"],
      ["./app/**/*.rb", "app/models/user.rb", "models/user"],
      ["app/**/*.erb", "app/views/users/show.html.erb", "views/users/show.html"],
      ["app/models/*.rb", "app/models/user.rb", "user"],
      ["app/models", "app/models/admin/user.rb", "admin/user"],
      ["app/models/", "app/models/user.rb", "user"],
      ["app/models/user.rb", "app/models/user.rb", "user"],
      ["engines/shop/app/**", "engines/shop/app/models/cart.rb", "models/cart"],
      ["{app,lib}/**/*.rb", "lib/parser.rb", "lib/parser"],
      ["**/*.rb", "parser.rb", "parser"],
      ["app/[mn]odels/*", "app/models/v1.2.rb", "models/v1.2"],
      ["app/model?/*", "app/models/user.rb", "models/user"],
      ["app/v[1]/user.rb", "app/v[1]/user.rb", "user"],
      ["app/v[1]", "app/v[1]/user.rb", "user"],
      ["app/v[1]/", "app/v[1]/user.rb", "user"],
      ["app/v[1]/**", "app/v[1]/user.rb", "user"],
      ["app/v\\[1\\]/*.rb", "app/v[1]/user.rb", "user"],
      ["app/v\\[1\\]/user.rb", "app/v[1]/user.rb", "user"],
      ["Rakefile", "Rakefile", "Rakefile"]
    ].each do |pattern, file_path, name|
      rule = build_rule(path: pattern, test_command: "run %{file} %{name} %{name}")
      assert_equal "run #{Shellwords.escape(file_path)} #{name} #{name}", rule.resolve(file_path, root: "/nonexistent"), pattern
    end
  end

  def test_returns_nil_for_files_outside_the_pattern
    rule = build_rule(path: "app/models/*.rb", test_command: "run")

    assert_nil rule.resolve("app/services/user.rb", root: "/nonexistent")
    assert_equal "run", rule.resolve("app/models/user.rb", root: "/nonexistent")
  end

  def test_applies_only_when_the_test_file_exists
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "spec/models"))
      File.write(File.join(dir, "spec/models/user_spec.rb"), "")
      rule = build_rule(path: "app/**/*.rb", test_command: "rspec %{test_file}", test_file: "spec/%{name}_spec.rb")

      assert_equal "rspec spec/models/user_spec.rb", rule.resolve("app/models/user.rb", root: dir)
      assert_nil rule.resolve("app/models/post.rb", root: dir)
    end
  end

  def test_leaves_shell_variable_syntax_untouched
    rule = build_rule(path: "lib", test_command: "echo ${file} {file} $(date +%s) %{name}")

    assert_equal "echo ${file} {file} $(date +%s) a", rule.resolve("lib/a.rb", root: "/nonexistent")
  end

  def test_escapes_substituted_paths_for_the_shell
    [
      "lib/two words.rb",
      "lib/it's $(touch pwned) `id` \"x\" ;&.rb",
      "lib/line\nbreak.rb",
      "lib/日本語.rb",
      "lib/invalid\xFF.rb"
    ].each do |file_path|
      rule = build_rule(path: "lib/**", test_command: "printf '%s' %{file}")
      stdout, status = Open3.capture2(rule.resolve(file_path, root: "/nonexistent"), binmode: true)

      assert_predicate status, :success?
      assert_equal file_path.b, stdout.b
    end
  end

  def test_keeps_non_ascii_names_readable_in_the_command
    rule = build_rule(path: "lib/**", test_command: "run %{file} %{name}")

    assert_equal "run lib/\\é.rb \\é", rule.resolve("lib/é.rb", root: "/nonexistent")
  end

  def test_does_not_expand_placeholders_that_come_from_the_file_path
    rule = build_rule(path: "lib/**", test_command: "run %{file}")

    assert_equal "run lib/\\%\\{name\\}.rb", rule.resolve("lib/%{name}.rb", root: "/nonexistent")
  end

  def test_from_hash_rejects_invalid_rules_with_their_position
    valid = {"path" => "lib/**/*.rb", "test_command" => "run"}
    {
      "run" => "test_commands[2] must be a mapping",
      valid.merge("tests" => 1, :b => 2) => "Unknown key(s) in test_commands[2]: b, tests",
      valid.except("path") => "test_commands[2].path must be a non-empty string",
      valid.merge("path" => "../lib") => "test_commands[2].path must be a relative path pattern within the project root",
      valid.except("test_command") => "test_commands[2].test_command must be a non-empty string",
      valid.merge("test_command" => " ") => "test_commands[2].test_command must be a non-empty string",
      valid.merge("test_file" => "/spec/a.rb") => "test_commands[2].test_file must be a relative path pattern within the project root",
      valid.merge("test_file" => "spec/%{test_file}") =>
        "Unknown placeholder(s) in test_commands[2].test_file: %{test_file} (valid: %{file}, %{name})",
      valid.merge("test_command" => "run %{test_file} %{path} %{path}") =>
        "Unknown placeholder(s) in test_commands[2].test_command: %{test_file}, %{path} (valid: %{file}, %{name})",
      valid.merge("test_file" => "spec/a.rb", "test_command" => "run %{}") =>
        "Unknown placeholder(s) in test_commands[2].test_command: %{} (valid: %{file}, %{name}, %{test_file})"
    }.each do |raw, message|
      error = assert_raises(Rbymtnts::ConfigError) { Rbymtnts::TestCommandRule.from_hash(raw, index: 2) }
      assert_equal message, error.message
    end
  end

  private

  def build_rule(**options)
    Rbymtnts::TestCommandRule.from_hash(options.transform_keys(&:to_s), index: 0)
  end
end
