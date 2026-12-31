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
    == A lightning-fast Ruby linter and formatter.

    Fuz brings linting, autofixes and formatting together in one native binary.
    Run it on the files you’ve touched, then check the whole project in CI.

    * 💎 <b>1,037 built-in rules</b> covering Ruby, Rails, RSpec and more.
    * ⚙️ <b>Keep your RuboCop setup</b> with support for +.rubocop.yml+ and inline directives.
    * ⌨️ <b>Use the RuboCop flags you know</b>, including +--only+, +--except+ and <tt>--format json</tt>.
    * 🎯 <b>Check your changes</b> with +--changed+, including untracked files.
    * 🛠️ <b>Review fixes</b> with +--diff+ before applying them with +--fix+.
    * 📦 <b>Reuse cached results</b> for files whose contents and settings haven’t changed.

    == Benchmarks

    We benchmarked Fuz on two popular open-source Ruby projects, GitLab and
    Mastodon, and a test set of 1,000 Ruby files from the RuboCop and Rack gems.

    Fuz matched <b>all 52,503 findings</b> RuboCop reported across the three samples.

    Median lint time

      Sample       Files      Fuz   RuboCop   Speedup
      GitLab       6,882   3.43 s   77.66 s     22.6×
      Mastodon     1,301   456 ms    9.70 s     21.3×
      Libraries    1,000   606 ms   12.74 s     21.0×

    Median peak memory, including all workers

      Sample          Fuz      RuboCop   Reduction
      GitLab      161 MiB    1,143 MiB         86%
      Mastodon     40 MiB      634 MiB         94%
      Libraries    38 MiB      714 MiB         95%

    Fuz 0.5.0 and RuboCop 1.93.0 ran with the same core defaults and empty
    result caches. Each figure is the median of four runs.
    {See charts and methodology}[https://github.com/TristanLaR/fuz#benchmarks].

    == Getting started

      gem install fuz
      fuz check .

    Fuz is in alpha. Commit your changes or keep a backup before applying fixes
    or formatting files. Prebuilt gems support Apple Silicon Macs running macOS
    15 or later and x86-64 Linux with glibc 2.36 or later.

    == Usage

      fuz check --changed
      fuz check --diff
      fuz check --fix
      fuz fmt --check
      fuz fmt lib
      fuz check --format json .

    == Why it’s fast

    Written in {Blood}[https://blood-lang.org/], Fuz checks files in parallel
    in one native process. Rules share the parser’s indexes of method calls,
    definitions and source locations. Repeat runs skip unchanged files.

    == Coming from RuboCop

    Replace +rubocop+ with +fuz+ in your CI command.

      fuz --only Lint,Layout --format json lib

    Fuz currently includes 613 core rules and 424 rules from nine extensions.
    It can’t run arbitrary Ruby plugins or executable configuration. Some fixes
    are more conservative, so compare results on your project before switching CI.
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
