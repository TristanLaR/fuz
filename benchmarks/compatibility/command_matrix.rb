# frozen_string_literal: true

# From the repository root with SWEEP_BIN exported:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/command_matrix.rb)
# Exit 1 on differences. Each failure includes both exits and just the differing channels.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
SPACE = "Layout/TrailingWhitespace"
KEY = "Lint/DuplicateHashKey"
BOTH = "#{SPACE},#{KEY}"
CONFIG = <<~YAML
  AllCops:
    NewCops: disable
    DisabledByDefault: true
    UseCache: false
    SuggestExtensions: false
  #{KEY}:
    Enabled: true
  #{SPACE}:
    Enabled: true
YAML
FILES = {
  ".rubocop.yml" => CONFIG,
  "strict.yml" => CONFIG + "  Severity: error\n  Details: Remove spaces before the newline.\n  Exclude: ['lib/skip.rb']\n",
  "mixed.rb" => "puts({ a: 1, a: 2 })  \n",
  "clean.rb" => "puts 1\n",
  "lib/skip.rb" => "puts 2  \n",
  "lib/two words.rb" => "puts 3  \n",
  "lib/key.rb" => "puts({ b: 1, b: 2 })\n",
  "report.txt" => "old report\n"
}.freeze
BUFFER = "puts({ c: 3, c: 4 })   \n"

def run(command, args, input)
  Dir.mkdir("project")
  Dir.chdir("project") do
    Dir.mkdir("lib")
    FILES.each { |name, bytes| File.binwrite(name, bytes) }
    out, err, status = Open3.capture3(*command, *args, stdin_data: input)
    # Both processes reuse the same absolute path. Compare raw bytes, including
    # whitespace, report ordering and final newlines. No normalization needed.
    result = { exit: status.exitstatus || "signal #{status.termsig}", stdout: out, stderr: err }
    (FILES.keys | Dir.glob("**/*", File::FNM_DOTMATCH)).sort.each do |path|
      next if File.directory?(path)

      bytes = File.file?(path) ? File.binread(path) : nil
      result[path] = bytes unless FILES[path] == bytes
    end
    result
  end
ensure
  FileUtils.remove_entry("project")
end

# -E means --extra-details in 1.93.0. Thresholds use --fail-level.
cases = {
  "buffer-over-clean" => %w[--stdin clean.rb],
  "clean-over-dirty" => %w[-s mixed.rb],
  "buffer-path-space" => ["--stdin", "lib/two words.rb", "--only", SPACE],
  "buffer-virtual" => %W[--stdin=lib/new.rb --except #{KEY}],
  "buffer-excluded" => %w[-c strict.yml --stdin lib/skip.rb],
  "buffer-forced" => %w[--force-exclusion -c strict.yml -s lib/skip.rb],
  "buffer-after-target" => %w[mixed.rb --stdin clean.rb],
  "buffer-repeated" => %w[-s clean.rb --stdin mixed.rb],
  "buffer-safe" => %w[-a -s clean.rb],
  "buffer-all" => %w[--stdin mixed.rb -A],
  "buffer-report" => %w[-o report.txt -a --stdin clean.rb],
  "buffer-syntax" => %w[--stdin broken.rb --fail-level fatal],
  "only-trailing-comma" => %W[--only=#{SPACE}, mixed.rb],
  "except-trailing-comma" => %w[--except Layout, mixed.rb],
  "only-before-layout" => %w[--only Lint -x --diff mixed.rb],
  "layout-before-only" => %w[-x --only Lint --diff mixed.rb],
  "disable-uncorrectable-diff" => %w[--disable-uncorrectable --diff mixed.rb],
  "signed-limit" => %w[--max-offenses-per-cop +1 mixed.rb],
  "parallel-without-cache" => %w[-P mixed.rb],
  "abbreviated-format" => %w[--form simple mixed.rb],
  "underscore-threshold" => %w[--fail_level warning lib/skip.rb],
  "only-repeat" => %W[--only #{SPACE} --only #{KEY} mixed.rb],
  "except-repeat" => %W[--except #{KEY} --except #{SPACE} mixed.rb],
  "except-list" => %W[--except=#{BOTH} mixed.rb],
  "only-departments" => %w[--only Layout,Lint mixed.rb],
  "only-except-disjoint" => %W[--only #{SPACE} --except #{KEY} mixed.rb],
  "except-before-only" => %W[--except Layout --only #{KEY} mixed.rb],
  "only-short-list" => %w[--only DuplicateHashKey,TrailingWhitespace mixed.rb],
  "correct-except" => %W[-a --except #{KEY} mixed.rb],
  "correct-all-files" => %W[-A --only #{BOTH} lib mixed.rb],
  "warning-filter" => %w[--fail-level warning --display-only-fail-level-offenses mixed.rb],
  "error-mixed" => %w[--fail-level error mixed.rb],
  "fatal-filter" => %w[--fail-level=fatal --display-only-fail-level-offenses mixed.rb],
  "repeat-threshold" => %w[--fail-level error mixed.rb --fail-level warning],
  "correct-threshold" => %w[-a --fail-level error mixed.rb],
  "only-correctable" => %w[--display-only-correctable mixed.rb],
  "strict-details" => %w[-E -c strict.yml mixed.rb],
  "strict-long-details" => %w[--config=strict.yml --extra-details mixed.rb],
  "strict-filter" => %w[-c strict.yml --fail-level error --display-only-fail-level-offenses mixed.rb],
  "strict-directory" => %w[lib --config strict.yml -a],
  "strict-explicit" => %W[--only #{SPACE} lib/skip.rb -c strict.yml],
  "strict-override" => %w[-c strict.yml -c .rubocop.yml mixed.rb],
  "between-targets" => %W[lib/key.rb --only #{SPACE} mixed.rb],
  "end-options" => %W[--only #{BOTH} -- mixed.rb clean.rb],
  "space-target" => ["lib/two words.rb", "clean.rb", "lib/key.rb"],
  "glob-target" => %w[lib/*.rb mixed.rb],
  "list-glob" => %w[--list-target-files lib/*.rb clean.rb],
  "list-buffer" => %w[--list-target-files --stdin lib/new.rb],
  "list-strict" => %w[-L -c strict.yml lib mixed.rb],
  "list-output" => %w[-L -o report.txt lib],
  "missing-among-files" => %w[clean.rb missing.rb mixed.rb],
  "report-short-equals" => %w[-o=out mixed.rb],
  "report-leading-dash" => %w[-o -report mixed.rb],
  "overwrite" => %w[--out report.txt mixed.rb],
  "clean-report" => %w[-o report.txt clean.rb],
  "report-and-console" => %w[-o report.txt -f emacs mixed.rb],
  "console-and-report" => %w[-f files --out report.txt mixed.rb clean.rb],
  "two-reports" => %w[-o report.txt -f emacs -o second.txt lib],
  "correct-and-report" => %w[-a mixed.rb -o report.txt -f files],
  "report-space" => ["--out", "lint report.txt", "lib"],
  "report-after-target" => %w[mixed.rb --format emacs --out=report.txt]
}
inputs = { "clean-over-dirty" => "puts 42\n", "buffer-syntax" => "def broken(\n" }
failures = []
Dir.mktmpdir("sweep-command-") do |dir|
  Dir.chdir(dir) do
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME TMPDIR].each { |key| ENV[key] = Dir.pwd }
    ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
    cases.each do |name, flags|
      args = flags.intersect?(%w[-L --list-target-files --form]) ? flags : ["-f", "simple", *flags]
      input = inputs.fetch(name, BUFFER)
      ref = run(REFERENCE, args, input)
      actual = run(SWEEP, args, input)
      next if ref == actual && [0, 1, 2].include?(ref[:exit])

      keys = (ref.keys | actual.keys).select { |key| key == :exit || ref.slice(key) != actual.slice(key) }
      failures << { name: name, args: args, rubocop: ref.slice(*keys), sweep: actual.slice(*keys) }
    end
  end
end
puts JSON.generate(total: cases.size, matched: cases.size - failures.size, differed: failures.size, failures: failures)
exit 1 unless failures.empty?
