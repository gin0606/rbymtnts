# frozen_string_literal: true

require "bundler/gem_tasks"
require "minitest/test_task"
require "standard/rake"

Minitest::TestTask.create

desc "Type check with Steep"
task :steep do
  sh "bundle exec rbs collection install --frozen"
  sh "bundle exec steep check"
end

task default: %i[test standard steep]
