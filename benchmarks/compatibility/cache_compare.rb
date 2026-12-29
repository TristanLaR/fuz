# frozen_string_literal: true

# From benchmarks/ with the frozen benchmark bundle and both binary paths set:
# bundle exec ruby compatibility/cache_compare.rb > comparison.json
ENV["RUNS"] ||= "20"
require_relative "../run"
require_relative "measurement"

abort "Set BASE_SWEEP_BIN and SWEEP_BIN" unless ENV["BASE_SWEEP_BIN"] && defined?(SWEEP)
BINARIES = { base: File.realpath(ENV.fetch("BASE_SWEEP_BIN")), candidate: SWEEP }.freeze
BASELINE = JSON.parse(File.binread(File.expand_path("../baseline.json", __dir__)))
EXPECTED = BASELINE.fetch("scenarios").fetch("empty_cache")
abort "Different rule list" unless RULES == BASELINE.fetch("rules")
abort "Different bundle" unless Digest::SHA256.file("#{GEMFILE}.lock").hexdigest == BASELINE.fetch("lock_sha256")

def footprint(cache)
  sizes = Dir.glob("**/*", File::FNM_DOTMATCH, base: cache).filter_map do |path|
    stat = File.lstat(File.join(cache, path))
    stat.size if stat.file?
  end
  { files: sizes.size, bytes: sizes.sum }
end

def checked_pair(project, paths, caches, kind, revision, round)
  reference = nil
  BINARIES.keys.rotate(round).to_h do |name|
    cache = caches.fetch(name)
    if kind == :empty_cache
      FileUtils.remove_entry(cache)
      Dir.mkdir(cache)
    end
    env = { "XDG_CACHE_HOME" => cache, "RUBOCOP_CACHE_ROOT" => nil, "RUBOCOP_OPTS" => nil }
    cmd = [BINARIES.fetch(name), "check", "--format", "json", "--only", RULES.join(",")]
    cmd << "--no-cache" if kind == :disabled_cache
    GC.start
    ms, raw, status = measure(env, project, cmd + ["."])
    rows = validate(raw, status, paths, revision)
    label = "#{kind} / #{name} / revision #{revision}"
    unless Digest::SHA256.hexdigest(JSON.generate(rows)) == EXPECTED.fetch("finding_digest")
      raise "#{label}: findings changed"
    end
    report = JSON.parse(raw)
    raise "#{label}: incomplete scan" if report["complete"] == false
    payload = report.fetch("files").sort_by { |file| file.fetch("path") }
    reference ||= payload
    raise "#{label}: detailed diagnostics differ" unless reference == payload

    usage = footprint(cache)
    valid = kind == :disabled_cache ? usage[:files].zero? : usage[:bytes].positive?
    raise "#{label}: unexpected cache usage #{usage}" unless valid
    [name, [ms, usage]]
  end
end

def compare(root, project, paths, kind, runs)
  caches = BINARIES.keys.to_h do |name|
    cache = File.join(root, "#{kind}-#{name}-#{runs}")
    Dir.mkdir(cache)
    [name, cache]
  end
  edit_probe(project, 0)
  if %i[unchanged edit_one].include?(kind)
    checked_pair(project, paths, caches, :prepare, 0, 1)
  end
  results = BINARIES.keys.to_h { |name| [name, []] }
  (0..runs).each do |round|
    revision = kind == :edit_one ? round + 1 : 0
    edit_probe(project, revision) if revision.positive?
    pair = checked_pair(project, paths, caches, kind, revision, round)
    pair.each { |name, sample| results.fetch(name) << sample } if round.positive?
  end
  return if runs.zero?

  results.transform_values do |samples|
    summarize(samples.map(&:first)).merge(cache_samples: samples.map(&:last))
  end
end

report = {
  started_utc: Time.now.utc.iso8601, runs: REPS, warmups: 1, rules: RULES,
  measurement_sha256: Digest::SHA256.file(File.join(__dir__, "measurement.rb")).hexdigest,
  load_averages: { before: Measurement.load_averages },
  ruby: RUBY_DESCRIPTION, machine: Etc.uname.slice(:sysname, :release, :machine), logical_cpus: Etc.nprocessors,
  binaries: BINARIES.transform_values { |path| { sha256: Digest::SHA256.file(path).hexdigest } },
  corpus_runner_sha256: Digest::SHA256.file(File.expand_path("../run.rb", __dir__)).hexdigest,
  baseline_sha256: Digest::SHA256.file(File.expand_path("../baseline.json", __dir__)).hexdigest,
  lock_sha256: BASELINE.fetch("lock_sha256"), runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
  **EXPECTED.slice("files", "findings", "finding_digest")
}
Bundler.with_unbundled_env do
  Dir.mktmpdir("sweep-compare-") do |tmp|
    root = File.realpath(tmp)
    project = File.join(root, "project")
    Dir.mkdir(project)
    install_corpus(project, single: false)
    edit_probe(project, 0)
    paths = Dir.glob("**/*.rb", base: project).sort
    abort "Different corpus size" unless paths.size == 1010 && paths.size == EXPECTED.fetch("files")
    files = paths.map { |path| [path, Digest::SHA256.file(File.join(project, path)).hexdigest] }
    report[:source_sha256] = Digest::SHA256.hexdigest(JSON.generate(files.sort_by { |row| JSON.generate(row) }))

    kinds = %i[empty_cache unchanged edit_one disabled_cache]
    # Verify every mode before collecting samples, with separate disposable caches.
    kinds.each { |kind| compare(root, project, paths, kind, 0) }
    report[:scenarios] = kinds.to_h do |kind|
      warn "Measuring base and candidate #{kind}"
      [kind, compare(root, project, paths, kind, REPS)]
    end
  end
end
BINARIES.each do |name, path|
  abort "Binary changed: #{name}" unless report.dig(:binaries, name, :sha256) == Digest::SHA256.file(path).hexdigest
end
report[:load_averages][:after] = Measurement.load_averages
puts JSON.pretty_generate(report.merge(finished_utc: Time.now.utc.iso8601))
