# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "optparse"
require "tmpdir"
require_relative "probes/lib/manifest"
require_relative "corrections"

module PluginCorpus
  extend self

  PLUGINS = PluginProbes::Manifest::PLUGINS.values.freeze
  Paths = PluginProbes::Paths

  def pinned(name)
    spec = Gem.loaded_specs.fetch(name)
    root = name == "rubocop" ? Paths::CORE_GEMS_ROOT : Paths::PLUGIN_GEMS_ROOT
    version = name == "rubocop" ? Paths::RUBOCOP_VERSION : PluginProbes::Manifest.locked_version(name)
    expected = File.join(root, "gems", "#{name}-#{version}")
    raise "Unexpected installation for #{name}" unless File.realpath(spec.full_gem_path) == expected

    expected
  end

  def install(dir)
    PLUGINS.flat_map do |name|
      source = pinned(name)
      files = Dir.glob("lib/**/*.rb", base: source)
      raise "No library sources for #{name}" if files.empty?

      files.map do |file|
        path = File.join(name, file)
        dest = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.cp(File.join(source, file), dest, preserve: true)
        path
      end
    end.sort
  end

  CONFIG = <<~YAML
    plugins:
    #{PLUGINS.map { |name| "  - #{name}" }.join("\n")}
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      UseProjectIndex: false
      SuggestExtensions: false
      DisplayCopNames: false
      UseCache: false
  YAML

  def scan(dir, argv, paths, correcting: false, failures: nil)
    out, err, status = Open3.capture3(*argv, chdir: dir)
    unless [0, 1].include?(status.exitstatus) || (failures && status.exitstatus == 2)
      raise "#{argv.first} failed (#{status}): #{err[0, 1000]} #{out[0, 300]}"
    end
    rows(JSON.parse(out), paths, status.exitstatus, correcting: correcting, failures: failures,
         argv: argv, err: err)
  end

  def rows(doc, expected, status, correcting: false, failures: nil, argv: [], err: "")
    incomplete = doc["complete"] == false || doc.dig("skipped", "total").to_i.positive? || err.include?("An error occurred")
    raise "Incomplete scan" if incomplete && !failures
    files = doc.fetch("files")
    paths = files.map { |f| f.fetch("path").delete_prefix("./") }.sort
    raise RuntimeError, "Corpus paths differ" unless expected == paths
    summary = doc.fetch("summary")
    raise RuntimeError, "Incorrect file count" unless summary.fetch("inspected_file_count") == expected.length
    rows = files.flat_map do |file|
      path = file.fetch("path").delete_prefix("./")
      file.fetch("offenses").map do |offense|
        cop = offense.fetch("cop_name")
        loc = offense.fetch("location")
        row = [cop, path, *loc.fetch_values("start_line", "start_column", "last_line", "last_column", "length"),
               offense.fetch("severity"), offense.fetch("message").delete_prefix("#{cop}: "), offense.fetch("correctable")]
        row << offense.fetch("corrected") if correcting
        row
      end
    end
    raise RuntimeError, "Inconsistent offense count" unless rows.size == summary.fetch("offense_count")
    remaining = correcting ? rows.reject(&:last) : rows
    if failures && (incomplete || status == 2)
      errors = rows.select { |row| %w[error fatal].include?(row[7]) }
      failures << { command: argv, status: status, stderr: err[0, 500],
                    errors: errors.group_by { |row| [row.first, row[8]] }.map do |(cop, message), group|
                      { cop: cop, message: message, count: group.size, paths: group.first(10).map { |row| row[1] } }
                    end }
    elsif status != (remaining.empty? ? 0 : 1)
      raise RuntimeError, "Inconsistent exit status"
    end
    rows
  end

  # Match the core corpus report without loading its unrelated benchmark gems.
  def compare(gold, actual, samples)
    expected = gold.tally
    observed = actual.tally
    matched = expected.sum { |key, n| [n, observed.fetch(key, 0)].min }
    counts = Hash.new { |h, k| h[k] = { reference: 0, sweep: 0, matched: 0 } }
    missing = []
    extra = []
    (expected.keys | observed.keys).each do |key|
      n = expected.fetch(key, 0)
      seen = observed.fetch(key, 0)
      row = counts[key.first]
      row[:reference] += n
      row[:sweep] += seen
      row[:matched] += [n, seen].min
      missing << key if n > seen && missing.length < samples
      extra << key if seen > n && extra.length < samples
    end
    {
      equal: expected == observed, reference: gold.size, sweep: actual.size, matched: matched,
      missing: gold.size - matched, extra: actual.size - matched,
      by_cop: counts.sort.to_h, missing_examples: missing, extra_examples: extra
    }
  end

  def main(argv)
    sweep = ENV.fetch("SWEEP_BIN", File.join(Paths::REPO_ROOT, "sweep"))
    flags = []
    save = nil
    only = nil
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: benchmarks/compatibility/plugins/corpus [--sweep-bin PATH] [--only COP,...]"
      opts.on("--sweep-bin PATH") { |v| sweep = v }
      opts.on("--autocorrect", "Compare safe corrections and recheck both trees") { flags << "--autocorrect" }
      opts.on("--autocorrect-all", "Include unsafe corrections") { flags << "--autocorrect-all" }
      opts.on("--save-results PATH", "Copy corrected trees to a new directory") { |v| save = v }
      opts.on("--only COPS") { |v| only = v }
    end
    parser.parse!(argv)
    raise parser.to_s unless argv.empty? && (!only || only.match?(%r{\A[\w/]+(?:,[\w/]+)*\z}))

    raise RuntimeError, parser.to_s if flags.size > 1 || (save && flags.empty?)
    raise RuntimeError, "Results path already exists" if save && (File.exist?(save) || File.symlink?(save))
    if save && File.realpath(File.dirname(save)).start_with?("#{File.realpath(Paths::VENDOR_DIR)}/")
      raise "Refusing to save results inside vendored gems"
    end
    require "bundler/setup"
    sweep = File.realpath(sweep)
    rubocop = File.join(pinned("rubocop"), "exe/rubocop")
    common = ["--format", "json", "--cache", "false"]
    common.push("--only", only) if only
    Dir.mktmpdir("sweep-plugins-") do |tmp|
      dir = File.join(File.realpath(tmp), "baseline")
      Dir.mkdir(dir)
      paths = install(dir)
      File.write(File.join(dir, ".rubocop.yml"), CONFIG)
      commands = [[RbConfig.ruby, "-rbundler/setup", rubocop, "--no-server", "--no-parallel", *common],
                  [sweep, "rubocop", *common]]
      report = if flags.empty?
                 compare(*commands.map { |cmd| scan(dir, [*cmd, "."], paths) }, 10)
               else
                 autocorrect(dir, paths, commands, flags.first, 10, save)
               end
      versions = ["rubocop", *PLUGINS].to_h { |name| [name, Gem.loaded_specs.fetch(name).version.to_s] }
      puts JSON.pretty_generate(report.merge(files: paths.size, ruby_target: "3.4", selection: only || "default",
                                             corpus: "plugins", versions: versions))
      return 2 if report[:failures]&.any?
      return report[:equal] ? 0 : 1
    end
  rescue StandardError, LoadError => e
    puts JSON.pretty_generate(equal: false, error: e.message)
    2
  end
end

exit PluginCorpus.main(ARGV) if $PROGRAM_NAME == __FILE__
