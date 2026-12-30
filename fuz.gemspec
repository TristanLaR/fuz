# frozen_string_literal: true

# script/package_alpha.rb stages just these files and sets the platform
# from the actual executable (which may differ from the build host).
Gem::Specification.new do |spec|
  spec.name = "fuz"
  spec.version = "0.1.0.alpha.2"
  spec.date = "2026-12-30"
  spec.platform = Gem::Platform::CURRENT
  spec.required_ruby_version = ">= 2.6"
  spec.authors = ["Tristan La Rusic"]
  spec.summary = "A native Ruby linter and formatter"
  spec.description = "Private evaluation build of Fuz with a native executable and RuboCop-compatible checks."
  spec.homepage = "https://github.com/TristanLaR/fuz"
  spec.license = "LicenseRef-LICENSE"

  # This alpha is for offline use only. Restrict accidental registry pushes.
  spec.metadata["allowed_push_host"] = "https://private.invalid"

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
  spec.post_install_message = "Fuz private alpha. Run `fuz check .` or `bundle exec fuz check .`."
end
