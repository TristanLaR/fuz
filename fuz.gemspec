# frozen_string_literal: true

# script/package_alpha.rb stages just these files and sets the platform
# from the actual executable (which may differ from the build host).
Gem::Specification.new do |spec|
  spec.name = "fuz"
  spec.version = "0.1.0.alpha.3"
  spec.date = "2026-12-30"
  spec.platform = Gem::Platform::CURRENT
  spec.required_ruby_version = ">= 2.6"
  spec.authors = ["Tristan La Rusic"]
  spec.summary = "A native Ruby linter and formatter"
  spec.description = "Fuz checks and formats Ruby code using your RuboCop configuration. " \
                     "The gem includes a native executable for the command line, editors and CI."
  spec.homepage = "https://github.com/TristanLaR/fuz"
  spec.license = "MIT"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/RELEASE_NOTES.md"

  # RubyGems and Bundler always have a conventional executable to load.
  # The optional installer hook can bypass it for unambiguous installs.
  spec.bindir = "exe"
  spec.executables = ["fuz"]
  spec.metadata["fuz_native"] = "libexec/fuz"
  spec.files = %w[
    exe/fuz lib/rubygems_plugin.rb libexec/fuz
    LICENSE ALPHA.md RELEASE_NOTES.md
    RUBOCOP-LICENSE.txt RUBOCOP-PLUGIN-LICENSES.txt
    licenses/README.md
    licenses/blood/LICENSE licenses/blood/THIRD-PARTY-NOTICES.md licenses/blood/UNICODE-LICENSE.txt
    licenses/ruby/BSDL licenses/ruby/COPYING licenses/ruby/LEGAL
  ]
  spec.post_install_message = "Try `fuz check .` or `bundle exec fuz check .`. Keep RuboCop in CI while comparing results."
end
