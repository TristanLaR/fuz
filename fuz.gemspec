# frozen_string_literal: true

require "yaml"

listing = YAML.safe_load(File.read(File.join(__dir__, "script/gem-listing.yml")))

# script/package_alpha.rb stages just these files and sets the platform
# from the actual executable (which may differ from the build host).
Gem::Specification.new do |spec|
  spec.name = "fuz"
  spec.version = "0.6.1"
  spec.date = "2027-01-01"
  spec.required_ruby_version = ">= 2.6"
  spec.authors = [listing.fetch("author")]
  spec.summary = listing.fetch("summary")
  spec.description = listing.fetch("description")
  spec.post_install_message = listing.fetch("post_install_message")
  spec.homepage = "https://github.com/TristanLaR/fuz"
  spec.license = "MIT"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = spec.homepage
  %w[documentation_uri bug_tracker_uri changelog_uri].each do |key|
    spec.metadata[key] = listing.fetch(key)
  end

  # RubyGems and Bundler always have a conventional executable to load.
  # The optional installer hook can bypass it for unambiguous installs.
  spec.bindir = "exe"
  spec.executables = ["fuz"]
  spec.metadata["fuz_native"] = "libexec/fuz"
  spec.files = %w[
    exe/fuz lib/rubygems_plugin.rb libexec/fuz
    LICENSE docs/install.md RELEASE_NOTES.md
    RUBOCOP-LICENSE.txt RUBOCOP-PLUGIN-LICENSES.txt
    licenses/README.md
    licenses/blood/LICENSE licenses/blood/THIRD-PARTY-NOTICES.md licenses/blood/UNICODE-LICENSE.txt
    licenses/ruby/BSDL licenses/ruby/COPYING licenses/ruby/LEGAL
  ]
end
