# frozen_string_literal: true

require_relative "lib/rbymtnts/version"

Gem::Specification.new do |spec|
  spec.name = "rbymtnts"
  spec.version = Rbymtnts::VERSION
  spec.authors = ["gin0606"]
  spec.email = ["795891+gin0606@users.noreply.github.com"]

  spec.summary = "Mutation testing for Ruby."
  spec.homepage = "https://github.com/gin0606/rbymtnts"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).select do |f|
      f.start_with?("lib/", "sig/", "exe/") || %w[README.md LICENSE.txt CHANGELOG.md].include?(f)
    end
  end
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  spec.add_dependency "prism", "~> 2.0"
end
