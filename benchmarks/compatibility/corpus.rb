# frozen_string_literal: true

# A real-project check for false negatives AND false positives. Unlike the
# isolated documentation probes, this runs all selected cops together.
require "optparse"
require "rbconfig"
require_relative "../run"

module RealCorpus
  extend self

  # A separate project from the original benchmark. These transitive gems
  # exercise different Ruby syntax without depending on external checkouts.
  EXTRA_GEMS = %w[
    rubocop-ast ast lint_roller parallel rainbow regexp_parser ruby-progressbar
    unicode-display_width language_server-protocol
  ].freeze

  def install_extra(path)
    EXTRA_GEMS.each do |name|
      source = Gem.loaded_specs.fetch(name).full_gem_path
      files = Dir.glob("lib/**/*.rb", base: source).sort
      raise "No Ruby library sources for #{name}" if files.empty?

      files.each do |file|
        dest = File.join(path, name, file)
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.cp(File.join(source, file), dest)
      end
    end
  end

  def install_stdlib(path, source = RbConfig::CONFIG.fetch("rubylibdir"))
    source = File.realpath(source)
    Dir.glob("**/*.rb", base: source).each do |file|
      src = File.join(source, file)
      next unless File.lstat(src).file?

      dest = File.join(path, "lib", file)
      FileUtils.mkdir_p(File.dirname(dest))
      FileUtils.cp(src, dest, preserve: true)
    end
    raise "No Ruby standard library sources in #{source}" unless File.directory?(File.join(path, "lib"))
  end

  # Homebrew can install Ruby sources as 0444. Give the owner write
  # access on the temporary baseline before cloning it for both tools.
  # Keep all other bits intact so changes to modes remain observable.
  def prepare_corrections(dir, paths)
    paths.count do |relative|
      path = File.join(dir, relative)
      stat = File.lstat(path)
      raise "Expected a regular corpus file: #{relative}" unless stat.file?
      next false if (stat.mode & 0o200).positive?

      File.chmod((stat.mode & 0o7777) | 0o200, path)
      true
    end
  end

  CONFIG = <<~YAML
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      UseProjectIndex: false
      SuggestExtensions: false
      DisplayCopNames: false
      UseCache: false
  YAML

  def run!(dir, argv, expected, correcting: false, failures: nil)
    out, err, status = Open3.capture3(*argv, chdir: dir)
    unless [0, 1].include?(status.exitstatus) || (failures && status.exitstatus == 2)
      raise RuntimeError, "#{File.basename(argv.first)} failed (#{status}): #{err[0, 500]} #{out[0, 300]}"
    end
    doc = JSON.parse(out)
    incomplete = doc["complete"] == false || doc.dig("skipped", "total").to_i.positive?
    raise RuntimeError, "Incomplete scan" if incomplete && !failures
    files = doc.fetch("files")
    paths = files.map { |f| f.fetch("path").delete_prefix("./") }.sort
    unless expected == paths
      missing = expected - paths
      extra = paths - expected
      repeated = paths.tally.select { |_, count| count > 1 }.keys
      details = { missing:, extra:, repeated: }.filter_map do |label, items|
        "#{items.size} #{label} #{items.first(5).inspect}" if items.any?
      end
      tool = File.basename(argv.first)
      raise RuntimeError, "Corpus paths differ for #{tool} in #{File.basename(dir)} (#{status.exitstatus}). " \
                          "Expected #{expected.size}, received #{paths.size}. #{details.join(', ')} #{err[0, 240]}".strip
    end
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
    if incomplete || status.exitstatus == 2
      errors = rows.select { |row| %w[error fatal].include?(row[7]) }
      failures << { command: argv, status: status.exitstatus, stderr: err[0, 500],
                    errors: errors.group_by { |row| [row.first, row[8]] }.map do |(cop, message), group|
                      { cop: cop, message: message, count: group.size, paths: group.first(10).map { |row| row[1] } }
                    end }
    elsif status.exitstatus != (remaining.empty? ? 0 : 1)
      raise RuntimeError, "Inconsistent exit status"
    end
    rows
  end

  # A multiset retains duplicate offenses at the same location.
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

  def source(dir, path)
    file = File.join(dir, path)
    [File.binread(file), File.stat(file).mode & 0o7777]
  end

  def difference(path, left, right)
    example = { path: path, modes: [left.last, right.last].map { |mode| "%04o" % mode } }
    return example if left.first == right.first

    lines = [left, right].map { |bytes, _| bytes.lines }
    index = 0
    index += 1 while lines.first[index] == lines.last[index]
    start = [index - 2, 0].max
    context = lines.map do |side|
      side[start..index + 2].map { |line| line.force_encoding("UTF-8").scrub }
    end
    example.merge(first_line: index + 1, context_start: start + 1, reference: context.first, sweep: context.last)
  end

  def compare_sources(base, reference, native, paths, samples)
    counts = { reference_changed: 0, sweep_changed: 0, different: 0, bytes: 0, modes: 0 }
    examples = []
    paths.each do |path|
      original, left, right = [base, reference, native].map { |dir| source(dir, path) }
      counts[:reference_changed] += 1 unless original == left
      counts[:sweep_changed] += 1 unless original == right
      next if left == right

      counts[:different] += 1
      counts[:bytes] += 1 unless left.first == right.first
      counts[:modes] += 1 unless left.last == right.last
      examples << difference(path, left, right) if examples.size < samples
    end
    counts.merge(equal: counts[:different].zero?, examples: examples)
  end

  # Development-only. Each command edits its own copy, never the installed sources.
  def autocorrect(base, paths, commands, flag, samples, save)
    dirs = %w[reference sweep].map do |name|
      dir = File.join(File.dirname(base), name)
      FileUtils.cp_r(base, dir, preserve: true)
      dir
    end
    failures = []
    pairs = dirs.zip(commands)
    runs = pairs.map { |dir, cmd| run!(dir, [*cmd, flag, "."], paths, correcting: true, failures: failures) }
    sources = compare_sources(base, *dirs, paths, samples)
    rechecks = pairs.map { |dir, cmd| run!(dir, [*cmd, "."], paths, failures: failures) }
    report = compare(*runs, samples)
    report[:mode] = flag
    report[:corrected] = compare(*runs.map { |rows| rows.select(&:last) }, samples)
    report[:sources] = sources
    report[:recheck] = compare(*rechecks, samples)
    report[:failures] = failures
    report[:equal] &&= failures.empty? && sources[:equal] && report[:recheck][:equal]
    if save
      Dir.mkdir(save, 0o700)
      dirs.each { |dir| FileUtils.cp_r(dir, save, preserve: true) }
    end
    report
  end

  def main(argv)
    sweep = ENV.fetch("SWEEP_BIN", File.expand_path("../../sweep", __dir__))
    only = nil
    samples = 10
    eight = false
    pending = preview = false
    extra = false
    stdlib = false
    flags = []
    save = nil
    options = OptionParser.new do |parser|
      parser.banner = "Usage: benchmarks/compatibility/corpus [--sweep-bin PATH] [--extra | --stdlib] [--eight | [--enable-pending-cops] [--preview] [--only COP,...]]"
      parser.on("--sweep-bin PATH") { |v| sweep = v }
      parser.on("--only COPS", "Full cop names, comma-separated") { |v| only = v }
      parser.on("--extra", "Use nine additional libraries from the pinned bundle") { extra = true }
      parser.on("--stdlib", "Use the running Ruby's standard library") { stdlib = true }
      parser.on("--enable-pending-cops", "Enable pending cops in both tools") { pending = true }
      parser.on("--preview", "Enable the preview rules in both tools") { preview = true }
      parser.on("--eight", "Use the original eight-rule benchmark configuration") { eight = true }
      parser.on("--autocorrect", "Compare safe corrections and recheck both trees") { flags << "--autocorrect" }
      parser.on("--autocorrect-all", "Include unsafe corrections") { flags << "--autocorrect-all" }
      parser.on("--save-results PATH", "Copy corrected trees to a new directory") { |v| save = v }
      parser.on("--samples N", Integer) { |v| samples = v }
    end
    options.parse!(argv)
    raise RuntimeError, options.to_s unless argv.empty? && samples >= 0
    raise RuntimeError, options.to_s if eight && (only || pending || preview)
    raise RuntimeError, options.to_s if extra && stdlib
    raise RuntimeError, options.to_s if flags.size > 1 || (save && flags.empty?)
    raise RuntimeError, "Results path already exists" if save && (File.exist?(save) || File.symlink?(save))
    sweep = File.realpath(sweep)
    only = RULES.join(",") if eight
    selection = only ? ["--only", only] : []
    Dir.mktmpdir("sweep-comparison-") do |root|
      path = File.join(File.realpath(root), "baseline")
      Dir.mkdir(path)
      if extra || stdlib
        stdlib ? install_stdlib(path) : install_extra(path)
        install_corpus(path, single: true) if eight
      else
        install_corpus(path, single: false)
        edit_probe(path, 0)
      end
      File.write(File.join(path, ".rubocop.yml"), CONFIG) unless eight
      paths = Dir.glob("**/*.rb", base: path).sort
      common = ["--format", "json", "--cache", "false", *selection]
      common << "--enable-pending-cops" if pending
      common << "--preview" if preview
      commands = [%w[bundle exec rubocop --no-server --no-parallel] + common, [sweep, "rubocop", *common]]
      result = if flags.empty?
                 compare(*commands.map { |cmd| run!(path, [*cmd, "."], paths) }, samples)
               else
                 prepared = prepare_corrections(path, paths)
                 autocorrect(path, paths, commands, flags.first, samples, save).merge(prepared_writable: prepared)
               end
      corpus, gems = if stdlib
                       ["stdlib", %w[rubocop]]
                     elsif extra
                       ["extra", ["rubocop", *EXTRA_GEMS]]
                     else
                       ["original", %w[rubocop rack]]
                     end
      versions = gems.to_h { |name| [name, Gem.loaded_specs.fetch(name).version.to_s] }
      versions["ruby"] = RUBY_VERSION if stdlib
      result.merge!(files: paths.size, ruby_target: "3.4", selection: eight ? RULES : only || "default",
                    corpus: corpus, versions: versions)
      result[:enable_pending_cops] = true if pending
      result[:preview] = true if preview
      puts JSON.pretty_generate(result)
      return 2 if result[:failures]&.any?
      return result[:equal] ? 0 : 1
    end
  rescue RuntimeError, JSON::ParserError, KeyError, SystemCallError, OptionParser::ParseError => e
    warn e.message
    2
  end
end

exit RealCorpus.main(ARGV) if $PROGRAM_NAME == __FILE__
