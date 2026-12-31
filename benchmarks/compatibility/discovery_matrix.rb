# frozen_string_literal: true

# Run via the benchmark bundle with FUZ_BIN set. Globs reach both CLIs literally.
require "fileutils"
require "json"
require "open3"
require "rubocop"
require "tmpdir"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: discovery_matrix.rb" unless ARGV.empty?
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
FUZ = [File.realpath(ENV.fetch("FUZ_BIN")), "rubocop"].freeze
FILES = %w[main.rb lib/app.rb lib/generated/model.rb lib/jobs/run.rb lib/jobs/build.task
           lib/app.task spec/app_spec.rb vendor/cache/gem.rb Rakefile scripts/setup].to_h do |path|
  [path, (path == "scripts/setup" ? "#!/usr/bin/env ruby\n" : "") + "puts 1  \n"]
end.freeze

def config(options = {}, prefix: "", severity: "convention")
  all = { DisabledByDefault: true, NewCops: "disable", SuggestExtensions: false, UseCache: false }
  prefix + "AllCops:\n" + all.merge(options).map { |k, v| "  #{k}: #{v.to_json}\n" }.join +
    "Layout/TrailingWhitespace:\n  Enabled: true\n  Severity: #{severity}\n"
end

CASES = {}
def group(label, targets, root: config, extra: {}, cwd: ".", report: false)
  targets.each do |name, args|
    id = "#{label}-#{name}"
    raise id if CASES.key?(id)
    flags = report ? %w[--format simple --no-color] : %w[--list-target-files]
    CASES[id] = [FILES.merge(".rubocop.yml" => root).merge(extra), cwd, flags + args]
  end
end

scripts = {
  "scripts/tool" => "#!/usr/bin/ruby3.3",
  "scripts/hyphen" => "#!/usr/bin/ruby-3.3.0",
  "scripts/dev" => "#!/usr/bin/ruby3.3-dev",
  "scripts/wrapper" => "#!/usr/bin/env -S bundle exec ruby",
  "scripts/shell" => "#!/bin/bash",
  "sub/scripts/job" => "#!/usr/bin/env customvm",
  "sub/scripts/task" => "#!/usr/bin/env ruby",
  "vendor/scripts/ignored" => "#!/usr/bin/env ruby"
}.transform_values { |line| "#{line}\nputs 1  \n" }
scripts["sub/.rubocop.yml"] = config({ RubyInterpreters: %w[customvm] })
group("scripts", {
  root: %w[.], pinned: %w[--config .rubocop.yml .],
  recognized: %w[--only-recognized-file-types sub/scripts/job sub/scripts/task]
}, extra: scripts)
group("scripts-report", { nested: %w[scripts sub], pinned: %w[--config .rubocop.yml scripts sub] },
      extra: scripts, report: true)

hidden = %w[.tools/check.rb lib/.local.rb lib/.cache/data.rb].to_h { |path| [path, "puts 1  \n"] }
group("walk", {
  default: [], hidden: %w[.tools lib/.cache], dotfiles: %w[lib/.local.rb lib/.cache/data.rb],
  vendor: %w[vendor], forced_vendor: %w[--force-exclusion vendor/cache/gem.rb],
  overlap: %w[lib lib/jobs ./lib/app.rb lib/**/*.rb], shebang: %w[scripts],
  brace: %w[{lib,spec}/**/*.rb], absolute: %w[$ROOT/lib/**/*.rb $ROOT/main.rb],
  extension: %w[lib/*.task lib/jobs/build.task]
}, extra: hidden)
group("cwd", {
  default: [], parent: %w[..], siblings: %w[../spec ../main.rb jobs],
  overlap: %w[./app.rb ../lib/app.rb $ROOT/lib/app.rb], glob: %w[../**/*.rb]
}, cwd: "lib", extra: hidden)

exclude = config({ Exclude: %w[lib/generated/**/* lib/jobs/run.rb] })
nested = { "lib/.rubocop.yml" => config({ Include: %w[**/*.task **/*.rb], Exclude: %w[app.rb] },
                                       severity: "warning") }
group("nested", {
  root: [], dir: %w[lib], glob: %w[lib/**/*.rb], forced_glob: %w[--force-exclusion lib/**/*.rb],
  explicit: %w[lib/app.rb lib/jobs/run.rb], forced: %w[--force-exclusion lib/app.rb lib/jobs/run.rb],
  pinned: %w[--config .rubocop.yml lib], ignore_parent: %w[--ignore-parent-exclusion lib]
}, root: exclude, extra: nested)
group("nested-cwd", {
  default: [], parent: %w[..], ignore_parent: %w[--ignore-parent-exclusion],
  forced: %w[--force-exclusion generated/model.rb jobs/run.rb app.rb],
  pinned: %w[--config ../.rubocop.yml .]
}, root: exclude, extra: nested, cwd: "lib")
group("report", { default: [], explicit: %w[lib/app.rb main.rb lib/jobs/build.task],
                  forced: %w[--force-exclusion lib/app.rb main.rb lib/jobs/build.task] },
      root: exclude, extra: nested, report: true)

ignores = { ".gitignore" => "vendor/\nlib/**/*.rb\n!lib/app.rb\n", "lib/.gitignore" => "jobs/\n" }
group("gitignore", { root: [], dir: %w[lib], forced: %w[--force-exclusion lib/jobs/run.rb] }, extra: ignores)
options = ignores.merge(".rubocop" => "--force-exclusion\n")
group("options", { file: %w[lib/jobs/run.rb], glob: %w[lib/**/*.rb], dir: %w[lib] },
      root: exclude, extra: options)
group("options-cwd", { file: %w[jobs/run.rb], glob: %w[**/*.rb] },
      root: exclude, extra: options, cwd: "lib")
group("options-local", { file: %w[jobs/run.rb], dir: %w[.] }, cwd: "lib", root: exclude,
      extra: options.merge("lib/.rubocop" => "--ignore-parent-exclusion\n"))

%w[merge override].each do |mode|
  base = { "team.yml" => config({ Include: %w[**/*.task], Exclude: %w[lib/generated/**/*] }) }
  root = config({ Include: %w[lib/**/*.rb], Exclude: %w[lib/jobs/**/*] },
                prefix: "inherit_from: team.yml\ninherit_mode:\n  #{mode}: [Include, Exclude]\n")
  group(mode, { default: [], dir: %w[lib], forced: %w[--force-exclusion lib/**/*.rb lib/**/*.task],
                explicit: %w[lib/generated/model.rb lib/jobs/build.task] }, root:, extra: base)
  group("#{mode}-cwd", { default: [], parent: %w[..] }, root:, extra: base, cwd: "lib")
end

# Explicit policies named .rubocop* use their own directory. Other names
# follow the invocation directory, including when placed in a sibling folder.
%w[policy.yml .rubocop-team.yml].each do |name|
  policy = "config/#{name}"
  files = { policy => config({ Include: %w[lib/**/*.rb], Exclude: %w[lib/generated/**/*] }) +
                      "  Include: [\"lib/**/*.rb\"]\n  Exclude: [\"lib/jobs/**/*\"]\n",
            "config/lib/sample.rb" => "puts 2  \n" }
  group(name, { walk: ["--config", policy], forced: ["--config", policy, "--force-exclusion", "lib/generated/model.rb"] },
        extra: files)
  group("#{name}-reports", { explicit: ["--config", policy, "lib/app.rb", "lib/jobs/run.rb", "config/lib/sample.rb"] },
        extra: files, report: true)
  group("#{name}-nested", { report: ["--config", "../#{policy}", "app.rb", "../config/lib/sample.rb"] },
        extra: files, cwd: "lib", report: true)
end

# Built-in cop filters must still see Gemfiles outside the policy folder.
bundler = config + "Bundler/InsecureProtocolSource:\n  Enabled: true\n"
group("default-cop-filter", {
  named: %w[--config ../config/policy.yml Gemfile],
  dotfile: %w[--config ../config/.rubocop-team.yml Gemfile]
}, extra: { "config/policy.yml" => bundler, "config/.rubocop-team.yml" => bundler,
            "app/Gemfile" => "source :rubygems\n" }, cwd: "app", report: true)
group("hidden-invocation", { custom: %w[--config ../config/policy.yml Gemfile] },
      extra: { "config/policy.yml" => bundler, ".work/Gemfile" => "source :rubygems\n" },
      cwd: ".work", report: true)

def run(command, args, cwd, root)
  out, err, status = Open3.capture3(*command, *args, chdir: cwd)
  { exit: status.exitstatus, signal: status.termsig, stdout: out.gsub(root, "$ROOT"),
    stderr: err.gsub(root, "$ROOT") }
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
failures = {}
CASES.each do |name, (files, cwd, flags)|
  Dir.mktmpdir("fuz-discovery-") do |tmp|
    home = File.realpath(tmp)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = home }
    root = File.join(home, "project")
    files.each do |path, contents|
      file = File.join(root, path)
      FileUtils.mkdir_p(File.dirname(file))
      File.binwrite(file, contents)
    end
    args = flags.map { |arg| arg.gsub("$ROOT", root) }
    reference, fuz = [REFERENCE, FUZ].map { |cmd| run(cmd, args, File.join(root, cwd), root) }
    valid = flags.include?("--list-target-files") ? [0] : [0, 1]
    next if reference == fuz && valid.include?(reference[:exit])

    failures[name] = { cwd:, flags:, reference:, fuz: }
  end
end
summary = { total: CASES.size, passed: CASES.size - failures.size, failed: failures.size }
warn summary.inspect
puts JSON.generate(rubocop: RuboCop::Version::STRING, summary:, failures:)
exit 1 unless failures.empty?
