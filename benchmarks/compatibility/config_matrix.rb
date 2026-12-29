# frozen_string_literal: true

# From the repository root with SWEEP_BIN exported and benchmark gems installed:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/config_matrix.rb) > results.json
# Only fixed local fixtures are accepted. Never evaluate user-supplied YAML or ERB.
require "json"
require "open3"
require "tmpdir"
require "fileutils"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: config_matrix.rb" unless ARGV.empty?
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
COP = "Layout/TrailingWhitespace"
BASE = "AllCops:\n  NewCops: disable\n  DisabledByDefault: true\n  SuggestExtensions: false\n  UseCache: false\n"
CONFIG = BASE + "#{COP}:\n  Enabled: true\n"
SOURCE = "puts 1  \n"
DEFAULT = %w[main.rb lib/app.rb lib/skip.rb spec/app.rb]
CASES = []

def scenario(name, paths: DEFAULT, config: CONFIG, extra: {}, args: [], cwd: ".", lint: false)
  files = paths.to_h { |path| [path, SOURCE] }.merge(".rubocop.yml" => config).merge(extra)
  flags = lint ? %w[--format json] : %w[--list-target-files]
  CASES << { name:, cwd:, args: flags + args, files: }
end

extensions = %w[rb arb axlsx builder gemfile gemspec jb jbuilder mspec opal pluginspec podspec rabl rake rbw ru ruby schema spec thor erb rbs haml txt]
scenario("extensions", paths: extensions.map { |ext| "lib/sample.#{ext}" })
scenario("basenames", paths: %w[Gemfile Rakefile .irbrc .pryrc .simplecov tools/Fastfile tools/MyFastfile
                                config.ru Brewfile Podfile Thorfile Vagrantfile Steepfile Makefile Dockerfile])
scenario("hidden", paths: %w[main.rb .foo.rb .github/work.rb .cache/sub/a.rb lib/.hidden.rb .git/hooks/test.rb])
scenario("hidden-explicit", paths: %w[.dir/a.rb .dir/.b.rb], args: [".dir"])
scenario("default-excludes", paths: %w[main.rb vendor/a.rb tmp/a.rb node_modules/a.rb db/schema.rb bin/a.rb log/a.rb])
scripts = { "bin/run" => "#!/usr/bin/env ruby\n", "bin/job" => "#!/usr/bin/jruby\n", "bin/sh" => "#!/bin/sh\n" }
scenario("shebang", extra: scripts)
scenario("custom-interpreter", config: BASE + "  RubyInterpreters: [custom]\n",
         extra: scripts.merge("bin/task" => "#!/usr/bin/env custom\n"))
excluded = BASE + "  Exclude: ['lib/**/**', 'other.txt']\n"
%w[none recognized force both].each do |mode|
  flags = []
  flags << "--only-recognized-file-types" if %w[recognized both].include?(mode)
  flags << "--force-exclusion" if %w[force both].include?(mode)
  paths = %w[main.rb lib/app.rb other.txt plain.txt]
  scenario("explicit-#{mode}", config: excluded, paths:, extra: scripts, args: flags + paths + scripts.keys)
end
scenario("brace-glob", config: BASE + "  Exclude: ['{lib,spec}/[as]*.rb']\n")
scenario("include", paths: DEFAULT + %w[lib/a.foo spec/b.foo], config: BASE + "  Include: ['lib/**/*.foo']\n")
scenario("include-override", paths: DEFAULT + %w[lib/a.foo],
         config: "inherit_mode:\n  override: [Include]\n" + BASE + "  Include: ['lib/**/*.foo']\n")
scenario("absolute-pattern", config: BASE + "  Exclude: ['$PROJECT/lib/**/*.rb']\n")
scenario("overlapping-targets", args: %w[lib/app.rb lib . main.rb])
nested = { "lib/.rubocop.yml" => BASE + "  Exclude: ['skip.rb']\n" }
parent = BASE + "  Exclude: ['lib/app.rb']\n"
scenario("nested", config: parent, extra: nested)
scenario("nested-ignore-parent", config: parent, extra: nested, args: ["--ignore-parent-exclusion"])
scenario("nested-cwd", config: parent, extra: nested, cwd: "lib")
scenario("nested-options", extra: { "lib/.rubocop" => "--force-exclusion\n" }, config: parent,
         cwd: "lib", args: ["app.rb"])
scenario("root-options", extra: { ".rubocop" => "--force-exclusion\n" }, config: parent, args: ["lib/app.rb"])
scenario("nested-options-from-root", extra: { "lib/.rubocop" => "--only Lint/Syntax\n" }, lint: true)
%w[config/team.yml ../shared/team.yml lib/.rubocop.yml].each do |path|
  scenario("config-#{path}", extra: { path => BASE + "  Exclude: ['app.rb', 'spec/**/**']\n" },
           args: ["--config", path, "."])
end
scenario("relative-from-child", cwd: "lib", args: %w[-c ../.rubocop.yml .], config: parent)
imports = { "config/base.yml" => "AllCops:\n  Exclude: ['lib/app.rb']\n",
            "config/team.yml" => "inherit_from: base.yml\nAllCops:\n  Exclude: ['spec/app.rb']\n" }
scenario("recursive-import", extra: imports, config: "inherit_from: config/team.yml\n" + BASE)
scenario("glob-import", extra: imports, config: "inherit_from: 'config/*.yml'\n" + BASE)
%w[merge override].each do |mode|
  scenario("inherit-#{mode}", extra: imports,
           config: "inherit_from: config/base.yml\ninherit_mode:\n  #{mode}: [Exclude]\n" + BASE + "  Exclude: ['main.rb']\n")
  scenario("cop-#{mode}", lint: true, extra: { ".rubocop_todo.yml" => "#{COP}:\n  Exclude: ['lib/**/*.rb']\n" },
           config: "inherit_from: .rubocop_todo.yml\n#{CONFIG}  inherit_mode:\n    #{mode}: [Exclude]\n  Exclude: ['main.rb']\n")
end
scenario("external-import", extra: { "../shared/base.yml" => "inherit_from: rules.yml\n",
                                    "../shared/rules.yml" => "#{COP}:\n  Severity: error\n" },
         config: "inherit_from: ../shared/base.yml\n" + CONFIG, lint: true)
scenario("nested-severity", extra: { "lib/.rubocop.yml" => CONFIG + "  Severity: warning\n" }, lint: true)
scenario("severity-threshold", config: CONFIG + "  Severity: info\n", args: %w[--fail-level warning], lint: true)
scenario("cop-paths", config: CONFIG + "  Include: ['lib/**/*.rb']\n  Exclude: ['**/skip.rb']\n", lint: true)
scenario("department", config: BASE + "Layout:\n  Enabled: false\n#{COP}:\n  Enabled: true\n", lint: true)
scenario("disabled", config: BASE, lint: true)
scenario("yaml-alias", config: BASE + "  Exclude: &ignored ['spec/**/*.rb']\n#{COP}:\n  Enabled: true\n  Exclude: *ignored\n", lint: true)
[true, false].each do |value|
  scenario("conditional-#{value}", config: BASE + "#{COP}:\n  Enabled: <%= #{value} ? true : false %>\n", lint: true)
end

layers = { "config/a.yml" => "#{COP}:\n  Severity: error\n",
           "config/b.yml" => "#{COP}:\n  Severity: warning\n" }
{
  "ordered-import" => "[config/b.yml, config/a.yml]",
  "sorted-import" => "'config/[ab].yml'",
  "recursive-glob-import" => "'config/**/*.yml'",
  "brace-order-import" => "'config/{b,a}.yml'",
  "empty-glob-import" => "'config/missing/*.yml'"
}.each do |name, refs|
  scenario(name, extra: layers, config: "inherit_from: #{refs}\n" + CONFIG, lint: true)
end
scenario("nested-relative-import", extra: layers.merge("lib/.rubocop.yml" => "inherit_from: ../config/a.yml\n" + CONFIG), lint: true)
scenario("nested-cop-exclude", extra: { "lib/.rubocop.yml" => CONFIG + "  Exclude: ['app.rb']\n" }, lint: true)
scenario("nested-include", paths: DEFAULT + %w[lib/a.foo spec/a.foo],
         extra: { "lib/.rubocop.yml" => BASE + "  Include: ['*.foo']\n" })
scenario("child-parent-path", cwd: "lib", args: %w[../spec .], config: parent)
scenario("explicit-relative", args: %w[--force-exclusion ./lib/../lib/app.rb ./main.rb], config: parent)
scenario("empty-excludes", paths: DEFAULT + %w[tmp/x.rb vendor/y.rb], config: BASE + "  Exclude: []\n")
scenario("empty-cop-excludes", extra: { "base.yml" => "#{COP}:\n  Exclude: ['main.rb']\n" },
         config: "inherit_from: base.yml\n" + CONFIG + "  Exclude: []\n", lint: true)
scenario("block-array", config: BASE + "  Exclude:\n    - lib/skip.rb\n    - spec/app.rb\n")
scenario("negated-class", config: BASE + "  Exclude: ['lib/[!s]*.rb']\n")
scenario("nested-braces", config: BASE + "  Exclude: ['{lib/{skip,other},spec/app}.rb']\n")
scenario("unicode-question", paths: %w[lib/é.rb lib/ab.rb lib/a.rb], config: BASE + "  Exclude: ['lib/?.rb']\n")
scenario("unicode-class", paths: %w[lib/é.rb lib/ü.rb lib/a.rb], config: BASE + "  Exclude: ['lib/[éa].rb']\n")
scenario("case-sensitive", paths: %w[lib/a.RB lib/a.Rb lib/a.rb GemFile rakefile Rakefile])
scenario("nested-default-excludes", paths: %w[tmp/a.rb lib/tmp/a.rb vendor/a.rb lib/vendor/a.rb])
scenario("explicit-unrecognized", args: %w[--only-recognized-file-types lib/app.rb lib/run.foo lib/run.txt],
         paths: %w[lib/app.rb lib/run.foo lib/run.txt], config: BASE + "  Include: ['lib/*.foo']\n")

def run(command, spec, root)
  out, err, status = Open3.capture3(*command, *spec[:args], chdir: File.join(root, "project", spec[:cwd]))
  report = out.gsub(root, "<tmp>")
  if spec[:args].first == "--list-target-files"
    report = report.lines(chomp: true).sort
  else
    begin
      report = JSON.parse(report).except("metadata")
      report.fetch("files").sort_by! { |file| file.fetch("path") }
    rescue JSON::ParserError
      # Preserve non-JSON command errors.
    end
  end
  { exit: status.exitstatus, signal: status.termsig, stdout: report, stderr: err.gsub(root, "<tmp>") }
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
results = CASES.map do |spec|
  Dir.mktmpdir("sweep-config-") do |tmp|
    root = File.realpath(tmp)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = root }
    project = File.join(root, "project")
    spec[:files].each do |path, contents|
      file = File.join(project, path)
      FileUtils.mkdir_p(File.dirname(file))
      File.binwrite(file, contents.gsub("$PROJECT", project))
    end
    reference = run(REFERENCE, spec, root)
    sweep = run(SWEEP, spec, root)
    diff = reference.keys.select { |key| reference[key] != sweep[key] }
    diff << :invalid_reference unless [0, 1].include?(reference[:exit])
    warn "#{spec[:name]}  #{diff.join(', ')}" unless diff.empty?
    spec.merge(reference:, sweep:, diff:)
  end
end
failures = results.reject { |row| row[:diff].empty? }.map { |row| row[:name] }
summary = { total: results.size, passed: results.size - failures.size, failed: failures.size }
warn summary.inspect
puts JSON.pretty_generate(rubocop: RuboCop::Version::STRING, summary:, failures:, cases: results)
exit 1 unless failures.empty?
