# frozen_string_literal: true

# Run with the locked plugins bundle, FUZ_BIN and one or more source roots.
# Only copy Ruby source. Never load application configs or execute their code.
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "plugins/probes/lib/manifest"

ENV["BUNDLE_GEMFILE"] = File.expand_path("plugins/Gemfile", __dir__)
ENV["BUNDLE_FROZEN"] = "true"
ENV["BUNDLE_IGNORE_CONFIG"] = "true"
BINARY = File.realpath(ENV.fetch("FUZ_BIN"))
CONFIG = { "plugins" => PluginProbes::Manifest::PLUGINS.values,
           "AllCops" => { "TargetRubyVersion" => 3.4, "TargetRailsVersion" => 8.0,
                          "NewCops" => "disable", "SuggestExtensions" => false,
                          "UseProjectIndex" => false, "UseCache" => false } }.to_yaml
COMMANDS = { "rubocop" => [RbConfig.ruby, "-rbundler/setup", "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"],
             "fuz" => [BINARY, "rubocop"] }.freeze

def inspect_files(dir, command, fix, errors)
  args = ["--format", "json", "--except", "Bundler,Gemspec,Layout,Lint,Metrics,Migration,Naming,Security,Style"]
  args << "-a" if fix
  out, err, status = Open3.capture3(*command, *args, ".", chdir: dir)
  warn err unless err.empty?
  err.each_line do |line|
    next unless line.include?("An error occurred while") || line.include?("invalid Ruby")
    errors << { correction: fix, detail: line.strip.gsub("#{dir}/", "") }
  end
  abort "#{command.first} failed (#{status}) #{out[0, 500]}" unless [0, 1].include?(status.exitstatus)
  JSON.parse(out).fetch("files").to_h do |f|
    [f.fetch("path"), f.fetch("offenses").map do |o|
      [o.fetch("cop_name"), *o.fetch("location").fetch_values("start_line", "start_column", "last_line", "last_column"), o.fetch("message")]
    end.sort]
  end
end

def difference(a, b)
  counts = b.tally
  a.reject { |row| (counts[row] = counts.fetch(row, 0) - 1) >= 0 }
end

abort "Pass a project source directory" if ARGV.empty?
ARGV.each do |root|
  paths = Dir.glob("**/*.rb", base: root).select { |p| File.lstat(File.join(root, p)).file? }
  if ENV["SHARDS"]
    n = Integer(ENV.fetch("SHARDS"))
    shard = Integer(ENV.fetch("SHARD"))
    abort "SHARD must be in 0...SHARDS" unless (0...n).cover?(shard)
    paths = paths.each_slice(n).filter_map { |group| group[shard] }
  end
  abort "No Ruby sources in #{root}" if paths.empty?
  Dir.mktmpdir("extension-project-") do |tmp|
    errors = []
    reports = COMMANDS.map do |name, command|
      dir = File.join(tmp, name)
      paths.each do |path|
        dest = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.cp(File.join(root, path), dest)
      end
      File.write(File.join(dir, ".rubocop.yml"), CONFIG)
      warn "#{root} #{name} (#{paths.size} files)"
      rows = inspect_files(dir, command, false, errors)
      inspect_files(dir, command, true, errors)
      rows
    end
    ref, actual = reports
    reports.each do |rows|
      next if paths.sort == rows.keys.sort

      abort "Unexpected file selection: missing #{(paths - rows.keys).first(5)}, unexpected #{(rows.keys - paths).first(5)}"
    end
    mismatches = {}
    changed = []
    ref.each do |path, expected|
      got = actual.fetch(path)
      mismatches[path] = { missing: difference(expected, got), extra: difference(got, expected) } unless expected == got
      next if FileUtils.compare_file(File.join(tmp, "rubocop", path), File.join(tmp, "fuz", path))

      changed << path
      if ENV["FIX_OUTPUT"]
        COMMANDS.each_key do |tool|
          dest = File.join(ENV.fetch("FIX_OUTPUT"), File.basename(root), tool, path)
          FileUtils.mkdir_p(File.dirname(dest))
          FileUtils.cp(File.join(tmp, tool, path), dest)
        end
      end
    end
    puts JSON.generate(project: File.basename(root), files: ref.size,
                       counts: reports.map { |r| r.values.flatten(1).map(&:first).tally.sort.to_h },
                       errors: errors, mismatches: mismatches, different_fixes: changed)
    STDOUT.flush
  end
end
