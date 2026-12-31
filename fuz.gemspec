# frozen_string_literal: true

# script/package_alpha.rb stages just these files and sets the platform
# from the actual executable (which may differ from the build host).
Gem::Specification.new do |spec|
  spec.name = "fuz"
  spec.version = "0.5.5"
  spec.date = "2026-12-31"
  spec.required_ruby_version = ">= 2.6"
  spec.authors = ["TristanLaR"]
  spec.summary = "A lightning-fast Ruby linter and formatter with RuboCop compatibility"
  spec.description = <<~RDOC
    Fuz brings linting, autofixes and formatting together in one native binary.
    Check the files you’ve touched before a commit or scan your whole project in CI.

    == Coming from RuboCop

    Replace +rubocop+ with +fuz+ in your existing command. Keep your
    .rubocop.yml, inline directives and familiar flags like +--only+ and +--except+.
    Fuz includes 1,037 rules covering Ruby, Rails, RSpec and more. It currently
    supports nine bundled extensions and can’t run arbitrary Ruby plugins.

    == Getting started

      fuz check .
      fuz check --changed
      fuz check --diff
      fuz check --fix
      fuz fmt --check

    Fuz is in alpha. Commit your changes or keep a backup before applying fixes
    or formatting files.

    == Performance

    Fuz checks files in parallel and caches results for unchanged files.
    With empty result caches, Fuz 0.5.0 checked 6,882 Ruby files in GitLab’s
    app directory in 3.43 seconds. RuboCop 1.93.0 took 77.66 seconds.
    Both reported the same 42,099 findings.

    See the {benchmarks}[https://github.com/TristanLaR/fuz#benchmarks] for
    timings, memory usage and test conditions.

    == Supported platforms

    Apple Silicon Macs running macOS 15 or later and x86-64 Linux systems
    with glibc 2.36 or later.
  RDOC
  spec.homepage = "https://github.com/TristanLaR/fuz"
  spec.license = "MIT"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["documentation_uri"] = "#{spec.homepage}/blob/main/docs/cli.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["changelog_uri"] = "#{spec.homepage}/releases"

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
  spec.post_install_message = <<~MESSAGE
    Welcome to Fuz! Run `fuz check .` to lint your project.
    Preview fixes with `fuz check --diff` before applying them.
    Getting started → #{spec.homepage}#getting-started
    Issues → #{spec.metadata["bug_tracker_uri"]}
  MESSAGE
end
