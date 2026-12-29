# frozen_string_literal: true

# Source benchmarks/duplicate_hash_key/_env.sh and export SWEEP_BIN before
# running bundle exec ruby benchmarks/compatibility/supplemental_matrix.rb.
require "json"
require "open3"
require "rubocop"
require "tmpdir"
require_relative "interpolation_cases"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: supplemental_matrix.rb" unless ARGV.empty?
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze

MANIFESTS = %w[Gemfile Gemfile.lock gems.rb gems.locked other.rb].to_h { |path| [path, ""] }.freeze
ALIGNMENT = {
  "line.rb" => "memo ||= begin\n  read\nend\n",
  "keyword.rb" => "memo ||= begin\n  read\n         end\n",
  "rescue.rb" => "begin\n  fetch\nrescue\n  retry\n  end\n",
  "inline.rb" => "value = begin 42 end\n"
}.freeze
ASSIGNMENTS = {
  "operators.rb" => "amount =- delta\n@total =+ fee\nparts =* tokens\nready =! busy\n",
  "targets.rb" => "box.size =- count\nbox&.open =! closed\nslots[2] =+ step\n",
  "clean.rb" => "amount -= delta\nparts = *tokens\nready = !busy\ncount = +step\n"
}.freeze
SYNTAX = {
  "valid.rb" => "def label\n  :ok\nend\n",
  "endless.rb" => "def label = :ok\n",
  "missing.rb" => "if active\n  run\n",
  "unexpected.rb" => "puts )\n",
  "string.rb" => "title = 'unfinished\n"
}.freeze
COLLECTIONS = {
  "below.rb" => "p [1, 2], { a: 1, b: 2 }, Set[1, 2]\n",
  "array.rb" => "items = [1,\n         2,\n         3]\n",
  "hash.rb" => "p({ a: 1, b: 2, c: 3, d: 4 })\n",
  "sets.rb" => "Set[1, 2, 3]\n::Set[1, 2, 3]\n",
  "index.rb" => "cache[1, 2, 3]\nLocal::Set[1, 2, 3]\n"
}.freeze
BOUNDARY = [249, 250, 251].to_h { |n| ["size#{n}.rb", "p [#{(1..n).to_a.join(', ')}]\n"] }.freeze

def run(command, dir, sources, args)
  sources.each { |path, bytes| File.binwrite(File.join(dir, path), bytes) }
  out, err, status = Open3.capture3(*command, "--format", "json", "--cache", "false",
                                    "--no-parallel", *args, *sources.keys.sort, chdir: dir)
  result = { exit: status.exitstatus, signal: status.termsig, stderr: err }
  if args.include?("-a") || args.include?("-A")
    result[:bytes] = sources.keys.to_h { |path| [path, File.binread(File.join(dir, path))] }
  end
  report = JSON.parse(out)
  result.merge(files: report.fetch("files"), summary: report.fetch("summary"))
rescue JSON::ParserError, KeyError, TypeError
  result.merge(invalid_output: out)
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
cases = {}
failures = {}
groups = [
  ["gemfile", "Bundler/GemFilename", MANIFESTS, nil],
  ["gems", "Bundler/GemFilename", MANIFESTS, "EnforcedStyle: gems.rb"],
  ["line", "Layout/BeginEndAlignment", ALIGNMENT, nil],
  ["keyword", "Layout/BeginEndAlignment", ALIGNMENT, "EnforcedStyleAlignWith: begin"],
  ["assignment", "Lint/AmbiguousAssignment", ASSIGNMENTS, nil],
  ["severity", "Lint/AmbiguousAssignment", ASSIGNMENTS, "Severity: error"],
  ["modern", "Lint/Syntax", SYNTAX, nil],
  ["legacy", "Lint/Syntax", SYNTAX, nil, "2.7"],
  ["default-max", "Metrics/CollectionLiteralLength", BOUNDARY, nil],
  ["small-max", "Metrics/CollectionLiteralLength", COLLECTIONS, "Max: 3"]
]
{ "Array" => "align_brackets", "Hash" => "align_braces" }.each do |kind, alignment|
  sources = interpolated_collections(kind)
  ["special_inside_parentheses", "consistent", alignment].each do |style|
    groups << ["#{kind}-#{style}", "Layout/First#{kind}ElementIndentation", sources, "EnforcedStyle: #{style}"]
  end
end

groups.each do |name, cop, sources, setting, version|
  Dir.mktmpdir("sweep-supplemental-") do |tmp|
    dir = File.realpath(tmp)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = dir }
    config = "AllCops:\n  NewCops: enable\n  TargetRubyVersion: #{version || '3.4'}\n"
    config << "#{cop}:\n  #{setting}\n" if setting
    File.write(File.join(dir, ".rubocop.yml"), config)
    modes = case cop
            when "Layout/BeginEndAlignment" then [nil, "-a", "-A"]
            when "Layout/FirstArrayElementIndentation", "Layout/FirstHashElementIndentation" then [nil, "-a"]
            else [nil]
            end
    modes.each do |mode|
      key = "#{name}#{mode}"
      args = ["--only", cop, mode].compact
      reference = run(REFERENCE, dir, sources, args)
      sweep = run(SWEEP, dir, sources, args)
      cases[key] = [reference[:exit], sweep[:exit], reference.dig(:summary, "offense_count")]
      diff = (reference.keys | sweep.keys).reject { |field| reference[field] == sweep[field] }
      valid = [0, 1].include?(reference[:exit]) && reference[:files]&.size == sources.size
      if valid && cop != "Lint/Syntax"
        findings = reference.fetch(:files).flat_map { |file| file.fetch("offenses") }
        valid = findings.all? { |offense| offense.fetch("cop_name") == cop }
      end
      diff << :invalid_reference unless valid
      failures[key] = { diff:, reference:, sweep: } unless diff.empty?
    end
  end
end
summary = { total: cases.size, passed: cases.size - failures.size, failed: failures.size }
warn summary.inspect
puts JSON.generate(rubocop: RuboCop::Version::STRING, summary:, cases:, failures:)
exit 1 unless failures.empty?
