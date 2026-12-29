# frozen_string_literal: true

# Export SWEEP_BIN, then run from the repository root:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/output_matrix.rb)
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
reference = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"]
sweep = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"]
CONFIG = <<~YAML
  AllCops:
    NewCops: disable
    DisabledByDefault: true
    UseCache: false
    SuggestExtensions: false
  Lint/DuplicateHashKey:
    Enabled: true
  Layout/TrailingWhitespace:
    Enabled: true
YAML
DIRTY = "puts({ a: 1, a: 2 })  \n"
FILES = {
  ".rubocop.yml" => CONFIG, "bad.rb" => DIRTY, "two words.rb" => DIRTY,
  "clean.rb" => "puts 1\n", "first.txt" => "old first\n", "second.txt" => "old second\n"
}.freeze

def report(bytes)
  # A console stream can have a file list followed by a machine report.
  # Keep any prefix byte for byte and ignore only the runtime metadata.
  start = bytes.index('{"metadata":')
  return bytes unless start

  parsed = JSON.parse(bytes.byteslice(start..))
  parsed.key?("files") ? [bytes.byteslice(0, start), parsed.except("metadata")] : bytes
rescue JSON::ParserError
  bytes
end

def run(command, args)
  Dir.mkdir("project")
  Dir.chdir("project") do
    Dir.mkdir("output reports")
    FILES.each { |path, bytes| File.binwrite(path, bytes) }
    out, err, status = Open3.capture3(*command, *args, stdin_data: DIRTY)
    result = { exit: status.exitstatus || "signal #{status.termsig}", stdout: report(out), stderr: report(err) }
    # Include unexpected writes, missing files and empty reports. Reuse the same
    # absolute project path so even absolute file names compare byte for byte.
    (FILES.keys | Dir.glob("**/*", File::FNM_DOTMATCH)).sort.each do |path|
      next if File.directory?(path)

      bytes = File.file?(path) ? File.binread(path) : nil
      next if bytes == FILES[path]
      result[path] = bytes && report(bytes)
    end
    result
  end
ensure
  FileUtils.remove_entry("project")
end

cases = {
  "default-repeat" => %w[--out first.txt -o second.txt bad.rb],
  "default-before-format" => %w[-o first.txt -f files bad.rb],
  "default-before-two" => %w[-o first.txt -f simple -o second.txt -f emacs bad.rb],
  "explicit-repeat" => %w[-f simple -o first.txt --out=second.txt bad.rb],
  "repeat-between-formats" => %w[-f files --out first.txt -o second.txt -f simple bad.rb],
  "repeat-last" => %w[-f emacs -f files -o first.txt -o second.txt bad.rb],
  "same-format" => %w[-f simple -o first.txt -f simple -o second.txt -f simple bad.rb],
  "shared-destination" => %w[-f files -o first.txt -f emacs -o first.txt bad.rb],
  "mixed-short-json" => %w[-fs -o first.txt -fj bad.rb],
  "json-first" => %w[-f json -o first.txt -f simple bad.rb],
  "forced-names" => %w[-D -f files -f json bad.rb],
  "suppressed-names" => %w[--no-display-cop-names -f json -o first.txt -f simple bad.rb],
  "many-files" => ["-f", "simple", "-f", "files", "-f", "emacs", "bad.rb", "two words.rb", "clean.rb"],
  "many-progress" => ["-f", "progress", "-f", "simple", "-f", "files", "bad.rb", "two words.rb"],
  "many-reversed" => ["-f", "files", "-f", "progress", "-f", "clang", "bad.rb", "two words.rb"],
  "two-summaries" => %w[-fs -fq bad.rb clean.rb],
  "empty-summaries" => %w[-fs -fq -fp clean.rb],
  "shared-json" => %w[-f json -o first.txt -f emacs -o first.txt bad.rb],
  "console-order" => %w[-f files -f emacs bad.rb clean.rb],
  "reverse-order" => %w[-f emacs -f files bad.rb clean.rb],
  "interleaved" => %w[-f files bad.rb -f simple -o first.txt clean.rb -f emacs],
  "spaces" => ["--format=json", "--out=output reports/lint data.json", "two words.rb",
               "-f", "files", "-o", "output reports/file list.txt", "-f", "emacs"],
  "json-console" => %w[-f simple -o first.txt -f json bad.rb],
  "summary-first" => %w[-f simple -f files bad.rb clean.rb],
  "summary-last" => %w[-f files -f simple bad.rb clean.rb],
  "stderr-console" => %w[--stderr -f simple -f files bad.rb],
  "stderr-split" => %w[-f files -o first.txt --stderr -f emacs bad.rb],
  "stderr-files-only" => %w[--stderr -f simple -o first.txt -f files -o second.txt bad.rb],
  "quiet-clean" => %w[-f quiet -f files -o first.txt clean.rb],
  "quiet-failing" => %w[--lint -f quiet -o first.txt -f emacs bad.rb],
  "lint-threshold" => %w[--lint --fail-level error -f files -f quiet -o second.txt bad.rb],
  "stdin-split" => %w[-f files -o first.txt --stdin clean.rb -f simple],
  "stdin-stderr" => %w[--stderr -f emacs -f json -o data.json --stdin virtual.rb],
  "stdin-correct" => %w[-a --stderr -f simple -o first.txt -f files --stdin clean.rb],
  "invalid-option" => %w[-f files -o first.txt -f simple -o second.txt --unknown-option bad.rb],
  "missing-output" => %w[-f simple -o first.txt bad.rb -f files --out],
  "missing-format" => %w[-f files -o first.txt bad.rb --format],
  "invalid-level" => %w[-f files -o first.txt --fail-level bogus bad.rb]
}
failures = []
Dir.mktmpdir("sweep-output-") do |dir|
  Dir.chdir(dir) do
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME TMPDIR].each { |key| ENV[key] = Dir.pwd }
    ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
    cases.each do |name, args|
      ref = run(reference, args)
      actual = run(sweep, args)
      next if ref == actual && [0, 1, 2].include?(ref[:exit])

      keys = (ref.keys | actual.keys).select { |key| key == :exit || ref.slice(key) != actual.slice(key) }
      failures << { name: name, args: args, rubocop: ref.slice(*keys), sweep: actual.slice(*keys) }
    end
  end
end
puts JSON.generate(total: cases.size, matched: cases.size - failures.size, differed: failures.size, failures: failures)
exit 1 unless failures.empty?
