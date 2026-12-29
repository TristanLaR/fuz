# frozen_string_literal: true

# Reproduce the independent review's three samples without copying external
# sources into this repository. Only Ruby text, never project config or hooks,
# crosses the temporary directory boundary.
require_relative "corpus"

module ReviewCorpus
  module_function

  GEMS = %w[
    bindata-2.5.1 concurrent-ruby-1.3.8 elftools-1.3.1 patchelf-1.6.2
    plist-3.7.2 ruby-macho-6.0.0 sorbet-runtime-0.6.13412
  ].freeze

  CONFIG = <<~YAML
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      SuggestExtensions: false
  YAML

  METRICS = %w[
    AbcSize BlockLength ClassLength ModuleLength MethodLength CyclomaticComplexity PerceivedComplexity
  ].freeze
  ZERO_LIMITS = (CONFIG + "  DisabledByDefault: true\n" + METRICS.map do |name|
    "Metrics/#{name}: {Enabled: true, Max: 0}\n"
  end.join).freeze

  # The original review selected top-level files and two directories. For
  # an independent follow-up, use the other nested library and spec files.
  # Keep third-party vendored code and test support data out of the sample.
  def holdout_groups(homebrew)
    globs = Dir.children(homebrew).sort.filter_map do |name|
      next if name.start_with?(".") || %w[test vendor].include?(name)
      next unless File.lstat(File.join(homebrew, name)).directory?

      %w[cask dev-cmd].include?(name) ? "#{name}/*/**/*.rb" : "#{name}/**/*.rb"
    end
    { nested_library: [homebrew, globs, 729],
      nested_specs: [File.join(homebrew, "test"), ["*/**/*_spec.rb"], 530] }
  end

  def groups(homebrew)
    gems = File.join(homebrew, "vendor/bundle/ruby/4.0.0/gems")
    {
      dependencies: [gems, GEMS.map { |gem| "#{gem}/**/*.rb" }, 296],
      library: [homebrew, %w[*.rb cask/*.rb dev-cmd/*.rb], 246],
      specs: [File.join(homebrew, "test"), ["*_spec.rb"], 120]
    }
  end

  def install(source, patterns, size, dir, config = CONFIG)
    paths = Dir.glob(patterns, base: source).sort
    raise "Expected #{size} files, found #{paths.size} in #{source}" unless paths.size == size

    digest = Digest::SHA256.new
    paths.each do |path|
      input = File.join(source, path)
      raise "Expected a regular file: #{path}" unless File.lstat(input).file?

      out = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(out))
      FileUtils.cp(input, out, preserve: true)
      digest.update(JSON.generate([path, Digest::SHA256.file(out).hexdigest, File.stat(out).mode & 0o111]))
    end
    File.write(File.join(dir, ".rubocop.yml"), config)
    [paths, digest.hexdigest]
  end

  def compare(dir, paths, gold, bin)
    failures = []
    rows = RealCorpus.run!(dir, [bin, "rubocop", "--cache", "false", "--format", "json", "."],
                           paths, failures: failures)
    diff = RealCorpus.compare(gold, rows, 0)
    matched = gold.group_by { |row| row[1] }
    actual = rows.group_by { |row| row[1] }
    changed = paths.count { |path| matched[path].to_a.tally != actual[path].to_a.tally }
    diff[:by_cop].delete_if { |_, v| v[:reference] == v[:matched] && v[:sweep] == v[:matched] }
    diff.slice(:matched, :missing, :extra, :sweep, :by_cop).merge(
      differing_files: changed, incomplete_runs: failures.size, errors: failures.flat_map { |x| x[:errors] }
    )
  end

  def run(homebrew, binaries, holdout: false, metrics: false)
    config = metrics ? ZERO_LIMITS : CONFIG
    selected = holdout ? holdout_groups(homebrew) : groups(homebrew)
    identity = -> { binaries.transform_values { |path| Digest::SHA256.file(path).hexdigest } }
    result = {
      target_ruby: "3.4", selection: metrics ? "metrics_zero" : "default",
      sample: holdout ? "nested" : "review", rubocop: Gem.loaded_specs.fetch("rubocop").version.to_s,
      binaries: identity.call, runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
      config_sha256: Digest::SHA256.hexdigest(config), groups: {}
    }
    selected.each do |name, (src, patterns, size)|
      warn "Comparing #{size} #{name} files"
      result[:groups][name] = Dir.mktmpdir("sweep-review-") do |dir|
        dir = File.realpath(dir)
        paths, manifest = install(src, patterns, size, dir, config)
        gold = RealCorpus.run!(dir, %w[bundle exec rubocop --no-server --cache false --format json .], paths)
        scans = binaries.transform_values { |bin| compare(dir, paths, gold, bin) }
        { files: paths.size, source_sha256: manifest, reference: gold.size, scans: scans }
      end
    end
    raise "Binaries changed during review" unless identity.call == result.fetch(:binaries)
    result[:totals] = binaries.keys.to_h do |key|
      sums = %i[files reference matched missing extra sweep differing_files incomplete_runs].to_h do |field|
        [field, result[:groups].values.sum { |g| g[field] || g[:scans].fetch(key).fetch(field) }]
      end
      [key, sums]
    end
    result
  end
end

if $PROGRAM_NAME == __FILE__
  holdout = ARGV.delete("--holdout")
  metrics = ARGV.delete("--metrics")
  abort "Usage: review_corpus.rb [--holdout] [--metrics] /path/to/Library/Homebrew" unless ARGV.size == 1 && defined?(SWEEP)
  bins = {}
  bins[:base] = File.realpath(ENV["BASE_SWEEP_BIN"]) if ENV["BASE_SWEEP_BIN"]
  bins[:candidate] = SWEEP
  report = ReviewCorpus.run(File.realpath(ARGV.first), bins, holdout: holdout, metrics: metrics)
  puts JSON.pretty_generate(report)
  scan = report.dig(:totals, :candidate)
  exit 2 if scan[:incomplete_runs].positive?
  exit 1 if scan[:differing_files].positive?
end
