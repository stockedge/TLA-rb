require_relative "lib/tla_rb/version"

Gem::Specification.new do |spec|
  spec.name = "tla-rb"
  spec.version = TlaRb::VERSION
  spec.summary = "Finite-state checking for a supported subset of Ruby"
  spec.description = "Checks finite Ruby state machines with Ruby and TLC engines."
  spec.authors = ["tla-rb contributors"]
  spec.files = Dir["lib/**/*.rb", "exe/*", "README.md", "docs/*.md", "examples/**/*", "schema/*.json"]
  spec.bindir = "exe"
  spec.executables = ["tla-rb"]
  spec.required_ruby_version = ">= 3.4", "< 3.5"
  spec.add_dependency "prism", "~> 1.5"
  spec.add_development_dependency "minitest", ">= 5.20"
  spec.add_development_dependency "rake", ">= 13.0"
end
