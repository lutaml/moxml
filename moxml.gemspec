# frozen_string_literal: true

require_relative "lib/moxml/version"

Gem::Specification.new do |spec|
  spec.name = "moxml"
  spec.version = Moxml::VERSION
  spec.authors = ["Ribose Inc."]
  spec.email = ["open.source@ribose.com"]

  spec.summary = "Unified XML manipulation library"
  spec.description = <<~DESCRIPTION
    Moxml is a unified XML manipulation library that provides a common API
    for XML node navigation, manipulation, building and XPath querying
    interface covering multiple parser implementations including Leptris,
    Nokogiri, Oga, REXML, Ox, HeadedOx and LibXML.
  DESCRIPTION

  spec.homepage = "https://github.com/moxml/moxml-ruby"
  spec.license = "BSD-2-Clause"

  spec.bindir = "exe"
  spec.require_paths = ["lib"]
  spec.required_ruby_version = Gem::Requirement.new(">= 3.0.0")

  # The XSD layer reads schema units with REXML (poison-immune reads,
  # moxml#522) through lazy requires, so the dependency is not visible
  # at load time. Ruby 4 no longer bundles rexml, and under Bundler a
  # lazy require of an undeclared gem raises LoadError even when the
  # gem is installed system-wide (moxml#669).
  spec.add_dependency "rexml"

  # Specify which files should be added to the gem when it is released.
  # The `git ls-files -z` loads the files in the
  # RubyGem that have been added into git.
  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    `git ls-files -z`.split("\x0").reject do |f|
      f.match(%r{^(test|features|vendor/)})
    end
  end
  spec.executables = spec.files.grep(%r{^exe/}) { |f| File.basename(f) }

  spec.metadata["rubygems_mfa_required"] = "true"
end
