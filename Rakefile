# frozen_string_literal: true

require "bundler/gem_tasks"
require "minitest/test_task"
begin
  require "standard/rake"
rescue LoadError => e
  # standard is omitted in test-only Prism matrix Gemfiles.
  raise unless e.path == "standard/rake"
end

Minitest::TestTask.create

desc "Type check with Steep"
task :steep do
  sh "bundle exec rbs collection install --frozen"
  sh "bundle exec steep check"
end

task default: %i[test standard steep]
