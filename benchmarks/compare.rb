# frozen_string_literal: true

# Compare two runs of the same benchmark on the same machine.
require "json"

abort "Usage: ruby compare.rb BEFORE.json AFTER.json [tool]" unless (2..3).cover?(ARGV.length)
before, after = ARGV.first(2).map { |file| JSON.parse(File.read(file)) }
tool = ARGV[2] || "fuz_native"
fields = %w[ruby logical_cpus machine rules target_ruby lock_sha256 runner_sha256 runs warmups]
changed = fields.select { |field| before.fetch(field) != after.fetch(field) }
abort "Non-comparable runs. Changed: #{changed.join(', ')}" unless changed.empty?

a, b = [before, after].map { |report| report.fetch("scenarios") }
abort "Different scenario lists" unless a.keys.sort == b.keys.sort && a.any?
regressions = []
a.each_key do |scenario|
  old_case, new_case = [a, b].map { |cases| cases.fetch(scenario) }
  %w[files findings finding_digest].each do |key|
    abort "#{scenario} changed #{key}. Check compatibility first." if old_case.fetch(key) != new_case.fetch(key)
  end
  stats = [old_case, new_case].map do |entry|
    tools = entry.fetch("tools")
    key = !ARGV[2] && !tools.key?(tool) ? "sweep_native" : tool
    tools[key]
  end
  next if stats.none? && tool == "rubocop_server" && scenario == "empty_cache"
  abort "#{tool} missing for #{scenario}. Compare the same tool in both runs." unless stats.all?

  old_ms, new_ms = stats.map do |row|
    samples = row.fetch("samples_ms").sort
    abort "Invalid samples" unless samples.size == before.fetch("runs") &&
                                   samples.any? && samples.all? { |s| s.is_a?(Numeric) && s.positive? }
    i = samples.size / 2
    ((samples[i] + samples[(samples.size - 1) / 2]) / 2.0).round(3)
  end
  delta = new_ms - old_ms
  percent = 100.0 * delta / old_ms
  puts format("%-14s %8.2f ms -> %8.2f ms  %+.1f%%", scenario, old_ms, new_ms, percent)
  regressions << scenario if delta > 2 && percent > 10
end
unless regressions.empty?
  warn "Re-run to confirm potential regressions in #{regressions.join(', ')}."
  exit 2
end
