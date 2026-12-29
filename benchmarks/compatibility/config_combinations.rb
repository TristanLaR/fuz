# frozen_string_literal: true

# Run with the benchmark bundle and SWEEP_BIN set. Only trusted local fixtures.
require "fileutils"
require "json"
require "open3"
require "rubocop"
require "tmpdir"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: config_combinations.rb" unless ARGV.empty?
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
SPACE = "Layout/TrailingWhitespace"
SEMI = "Style/Semicolon"
DUP = "Lint/DuplicateHashKey"
BASE = "AllCops:\n  DisabledByDefault: true\n  NewCops: disable\n  SuggestExtensions: false\n  UseCache: false\n"
DIRTY = "puts 1; puts 2  \n"
FILES = { "lib/api.rb" => DIRTY, "lib/v2/api.rb" => DIRTY, "spec/api_spec.rb" => DIRTY,
          "lib/clean.rb" => "puts 1\n" }.freeze
CASES = {}

def rule(cop, options = {})
  "#{cop}:\n" + { Enabled: true }.merge(options).map { |k, v| "  #{k}: #{v.to_json}\n" }.join
end

def add(name, rules, all: "", prefix: "", extra: {}, files: FILES, args: [])
  raise name if CASES.key?(name)
  CASES[name] = [files.merge(".rubocop.yml" => prefix + BASE + all + rules).merge(extra), args]
end

# Keep the second cop active so filtering a cop cannot silently drop the file.
{
  "root-only" => ["lib/*.rb"], "recursive" => ["**/api.rb"], "two-roots" => ["lib/*.rb", "spec/*.rb"],
  "brace" => ["{lib/v2,spec}/**/*.rb"], "basename" => ["api.rb"], "relative" => ["./lib/**/*.rb"],
  "class" => ["lib/v[1-3]/*.rb"], "absolute" => ["$PROJECT/lib/v2/*.rb"]
}.each do |name, paths|
  add("split-#{name}", rule(SPACE, Include: paths) + rule(SEMI, Exclude: paths))
end
add("global-and-local", rule(SPACE, Include: ["lib/**/*.rb"]) + rule(SEMI, Exclude: ["lib/*.rb"]),
    all: "  Exclude: ['lib/v2/**/**']\n")
add("custom-template", rule(SPACE, Include: ["**/*.rake"]) + rule(SEMI, Include: ["**/*.task"]),
    all: "  Include: ['tasks/**/*.task']\n", files: FILES.merge("tasks/a.task" => DIRTY, "tasks/b.rake" => DIRTY))
add("spaces-and-hash", rule(SPACE, Exclude: ["lib/jobs #1/*.rb"]) + rule(SEMI),
    files: FILES.merge("lib/jobs #1/run.rb" => DIRTY))
add("clean-filtered", rule(SPACE, Include: ["**/clean.rb"]) + rule(SEMI, Exclude: ["**/*.rb"]))
add("clean-only", rule(SPACE, Severity: "error") + rule(SEMI), files: { "app.rb" => "puts 1\n" })

%w[info refactor convention warning error fatal].each do |level|
  add("threshold-#{level}", rule(SPACE, Severity: level, Include: ["lib/*.rb"]) + rule(SEMI, Severity: "info"),
      args: %w[--fail-level error])
end
%w[Layout Style Lint].each do |department|
  files = { "app.rb" => "puts({ a: 1, a: 2 }); puts 2  \n", "clean.rb" => "puts 1\n" }
  cop = [SPACE, SEMI, DUP].find { |key| key.start_with?("#{department}/") }
  add("enable-#{department}", rule(department), files:)
  add("except-#{department}", rule(department) + rule(cop, Enabled: false), files:)
  add("inherited-disable-#{department}", rule(department, Enabled: false), files:,
      prefix: "inherit_from: team.yml\n", extra: { "team.yml" => rule(cop) })
end

%w[merge override].each do |mode|
  parent = rule(SPACE, Include: ["lib/*.rb"], Severity: "warning") + rule(SEMI, Exclude: ["lib/*.rb"])
  child = rule(SPACE, Include: ["spec/*.rb"]) + rule(SEMI, Exclude: ["spec/*.rb"])
  prefix = "inherit_from: team.yml\ninherit_mode:\n  #{mode}: [Include, Exclude]\n"
  add("both-arrays-#{mode}", child, prefix:, extra: { "team.yml" => parent })
  opposite = mode == "merge" ? "override" : "merge"
  add("local-precedence-#{mode}", child + "  inherit_mode:\n    #{opposite}: [Exclude]\n",
      prefix:, extra: { "team.yml" => parent })
  add("three-layers-#{mode}", child, prefix:, extra: {
    "team.yml" => "inherit_from: base.yml\n" + parent,
    "base.yml" => rule(SPACE, Include: ["lib/v2/*.rb"]) + rule(SEMI, Exclude: ["lib/v2/*.rb"])
  })
end
add("child-reenable", rule(SPACE) + rule(SEMI, Enabled: false), prefix: "inherit_from: shared.yml\n",
    extra: { "shared.yml" => rule(SPACE, Enabled: false, Severity: "error") + rule(SEMI) })
add("nested-reset", rule(SPACE, Severity: "error"), extra: { "lib/.rubocop.yml" => BASE + rule(SEMI) })
add("nested-rebase", rule(SPACE, Exclude: ["lib/v2/*.rb"]) + rule(SEMI),
    extra: { "lib/.rubocop.yml" => "inherit_from: ../.rubocop.yml\n" + rule(SEMI, Include: ["v2/*.rb"]) })
add("nested-todo", rule(SEMI), extra: { "lib/.rubocop.yml" => "inherit_from: .rubocop_todo.yml\n" + BASE + rule(SPACE),
                                       "lib/.rubocop_todo.yml" => "#{SPACE}:\n  Exclude: ['v2/*.rb']\n" })
add("alias-list", "#{SPACE}:\n  Enabled: true\n  Include: &apps ['lib/**/*.rb']\n#{SEMI}:\n  Enabled: true\n  Exclude: *apps\n")
add("alias-map", "#{SPACE}: &strict\n  Enabled: true\n  Severity: error\n#{SEMI}: *strict\n")
add("alias-merge", "#{SPACE}: &strict\n  Enabled: true\n  Severity: error\n#{SEMI}:\n  <<: *strict\n  Severity: warning\n")
add("alias-scalar", "#{SPACE}:\n  Enabled: true\n  Severity: &level warning\n#{SEMI}:\n  Enabled: true\n  Severity: *level\n")

{ "3.0" => "def call(x); foo(x:); end", "3.1" => "def call(*); foo(*); end",
  "3.2" => "def call(*); foo(*); end", "3.3" => "def call(x); foo(x:); end",
  "3.4" => "items.map { it }" }.each do |version, source|
  add("target-#{version}", rule(SPACE, Severity: "warning") + rule("Lint/Syntax"),
      all: "  TargetRubyVersion: #{version}\n", files: { "feature.rb" => "#{source}  \n", "clean.rb" => "puts 1\n" })
end

def run(command, args, project)
  out, err, status = Open3.capture3(*command, "--format", "json", *args, chdir: project)
  result = { exit: status.exitstatus, signal: status.termsig, stderr: err.gsub(project, "$PROJECT") }
  report = JSON.parse(out)
  files = report.fetch("files")
  grouped = files.group_by { |file| file.fetch("path") }
  result.merge(files: grouped.transform_values { |rows| rows.map { |row| row.fetch("offenses") } },
               summary: report.fetch("summary"))
rescue JSON::ParserError, KeyError, TypeError
  result.merge(invalid_output: out.gsub(project, "$PROJECT"))
end

# Retain repeated file entries and offense order. Show only changed fields.
def differences(left, right, path = [])
  return [] if left == right
  if left.is_a?(Hash) && right.is_a?(Hash)
    return (left.keys | right.keys).flat_map do |key|
      differences(left.fetch(key, { missing: true }), right.fetch(key, { missing: true }), path + [key])
    end
  end
  if left.is_a?(Array) && right.is_a?(Array) && left.size == right.size
    return left.each_index.flat_map { |i| differences(left[i], right[i], path + [i]) }
  end
  [{ path:, reference: left, sweep: right }]
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
failures = {}
CASES.each do |name, (files, args)|
  Dir.mktmpdir("sweep-combinations-") do |tmp|
    root = File.realpath(tmp)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = root }
    project = File.join(root, "project")
    files.each do |path, contents|
      file = File.join(project, path)
      FileUtils.mkdir_p(File.dirname(file))
      File.binwrite(file, contents.gsub("$PROJECT", project))
    end
    reference = run(REFERENCE, args, project)
    sweep = run(SWEEP, args, project)
    diff = differences(reference, sweep)
    if reference.key?(:invalid_output) || ![0, 1].include?(reference[:exit])
      diff << { invalid_reference: reference }
    end
    failures[name] = diff unless diff.empty?
  end
end
summary = { total: CASES.size, passed: CASES.size - failures.size, failed: failures.size }
warn summary.inspect
puts JSON.generate(rubocop: RuboCop::Version::STRING, summary:, failures:)
exit 1 unless failures.empty?
