# frozen_string_literal: true

# Isolate cache population from analysis after the eight-rule comparison.
# This is a Sweep-only follow-up, not a replacement for the cross-tool run.
require_relative "../run"

abort "Set SWEEP_BIN to the release executable" unless defined?(SWEEP)
abort "Use at least 20 rounds for p95" unless REPS >= 20
baseline = JSON.parse(File.binread(File.expand_path("../baseline.json", __dir__)))
abort "Different rule list" unless baseline.fetch("rules") == RULES
expected = baseline.fetch("scenarios").fetch("empty_cache")
samples = { "empty_cache" => [], "disabled_cache" => [] }
records = []
started = Time.now.utc.iso8601
Dir.mktmpdir("sweep-cache-probe-") do |tmp|
  root = File.realpath(tmp)
  project = File.join(root, "project")
  Dir.mkdir(project)
  install_corpus(project, single: false)
  edit_probe(project, 0)
  paths = Dir.glob("**/*.rb", base: project).sort
  abort "Different corpus size" unless paths.size == expected.fetch("files")
  (0..REPS).each do |round|
    samples.keys.rotate(round).each do |kind|
      cache = File.join(root, "#{kind}-#{round}")
      Dir.mkdir(cache)
      env = { "XDG_CACHE_HOME" => cache, "RUBOCOP_CACHE_ROOT" => nil, "RUBOCOP_OPTS" => nil }
      command = [SWEEP, "check", "--format", "json", "--only", RULES.join(",")]
      command << "--no-cache" if kind == "disabled_cache"
      ms, raw, status = measure(env, project, command + ["."])
      rows = validate(raw, status, paths, 0)
      abort "Findings changed" unless Digest::SHA256.hexdigest(JSON.generate(rows)) == expected.fetch("finding_digest")

      count = Dir.glob("**/results-*.json", base: cache).size
      abort "Unexpected cache activity for #{kind}" unless count.positive? == (kind == "empty_cache")
      next if round.zero?

      samples.fetch(kind) << ms
      records << count if count.positive?
    end
    warn "Verified #{round}/#{REPS} pairs" if (round % 5).zero?
  end
end
puts JSON.pretty_generate(
  started_utc: started, finished_utc: Time.now.utc.iso8601, runs: REPS, warmups: 1,
  sweep_sha256: Digest::SHA256.file(SWEEP).hexdigest, runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
  files: expected.fetch("files"), findings: expected.fetch("findings"),
  finding_digest: expected.fetch("finding_digest"), cache_records: records,
  scenarios: samples.transform_values { |values| summarize(values) }
)
