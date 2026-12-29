#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "cases"

module DuplicateHashKey
  # Move the key and change the values every round. A stale diagnostic
  # cannot satisfy this expectation, even if the rule and count match.
  def self.edit(revision)
    prefix = "  { timeout: #{revision + 5}, "
    source = "# frozen_string_literal: true\n" + ("\n" * revision) +
             "def demo\n#{prefix}timeout: #{revision + 30} }\nend\n"
    line = revision + 3
    column = prefix.size + 1
    [source, { "ranges" => [[line, column, line, column + "timeout".size]] }]
  end

  def self.summarize(samples)
    ordered = samples.sort
    length = ordered.length
    median = (ordered[(length - 1) / 2] + ordered[length / 2]) / 2.0
    {
      "median_ms" => median.round(3),
      "p95_ms" => ordered[(0.95 * length).ceil - 1],
      "samples_ms" => samples
    }
  end

  def self.measure(file, sweep, rounds)
    project(file, sweep, rounds.first.first) do |path, tools, run|
      samples = tools.to_h { |name| [name, []] }
      rounds.each_with_index do |(source, expected), round|
        File.binwrite(path, source) if round.positive? && source != rounds[round - 1].first
        tools.rotate(round).each do |name|
          _, ms = run.call(name, expected)
          samples.fetch(name) << ms if round.positive? # Discard the conditioning round.
        end
      end
      samples.transform_values { |values| summarize(values) }
    end
  end

  def self.benchmark(sweep, runs, cases, edit_probe)
    started = Time.now.utc.iso8601
    warn "Checking all reference fixtures before timing"
    checks = parity(sweep)
    excluded = checks.filter_map { |file, check| [file, check["excluded"]] if check["excluded"] }.to_h
    eligible = checks.keys - excluded.keys
    cases ||= eligible
    abort "Cannot time #{(cases - eligible).join(', ')}" unless (cases - eligible).empty?

    scenarios = cases.to_h do |file|
      source = File.binread(File.join(CORPUS, file))
      [file, Array.new(runs + 1, [source, FIXTURES.fetch(file)])]
    end
    if edit_probe
      warn "Checking #{runs + 1} changed versions in fresh projects"
      scenarios["edit_probe.rb"] = (0..runs).map do |revision|
        source, expected = edit(revision)
        check("edit_probe.rb", sweep, source, expected)
        [source, expected]
      end
    end
    abort "No cases to measure" if scenarios.empty?

    report = metadata(sweep).merge(
      "started_utc" => started,
      "machine" => RUBY_PLATFORM.include?("darwin") ? IO.popen(%w[sysctl -n machdep.cpu.brand_string], &:read).strip : RUBY_PLATFORM,
      "runs" => runs, "warmups" => 1,
      "parity" => { "fixtures" => checks.size, "eligible" => eligible, "excluded" => excluded,
                    "edit_revisions" => edit_probe ? runs + 1 : 0 },
      "scenarios" => {}
    )
    scenarios.each do |file, rounds|
      warn "Timing #{file} (#{runs} rounds)"
      report["scenarios"][file] = {
        "files" => 1, "findings" => rounds.first.last.fetch("ranges").size,
        "source_sha256" => Digest::SHA256.hexdigest(rounds.map(&:first).uniq.join("\0")),
        "tools" => measure(file, sweep, rounds)
      }
    end
    report["finished_utc"] = Time.now.utc.iso8601
    report
  end
end

options = { edit_probe: true, cases: %w[second_timeout.rb clean.rb], runs: Integer(ENV.fetch("RUNS", "20")) }
OptionParser.new do |opts|
  opts.banner = "Usage: bench [--runs N] [--cases FILES] [--no-edit-probe] [--output NEW_FILE]"
  opts.on("--sweep-bin PATH", "Executable (defaults to SWEEP_BIN or ./sweep)") { |s| options[:sweep_bin] = s }
  opts.on("--cases LIST", "Comma-separated fixture names or all") { |list| options[:cases] = list == "all" ? nil : list.split(",") }
  opts.on("--no-edit-probe", "Omit changed-file rounds") { options[:edit_probe] = false }
  opts.on("--runs N", Integer, "Timed rounds per scenario") { |n| options[:runs] = n }
  opts.on("--output NEW_FILE", "Save the report without overwriting an existing file") { |p| options[:output] = p }
end.parse!
abort "Unexpected arguments #{ARGV.inspect}" unless ARGV.empty?
abort "RUNS must be positive" unless options[:runs].positive?
output = options[:output]
abort "Refusing to overwrite #{output}" if output && (File.exist?(output) || File.symlink?(output))

sweep = DuplicateHashKey.binary(options)
report = DuplicateHashKey.benchmark(sweep, options[:runs], options[:cases], options[:edit_probe])
json = JSON.pretty_generate(report)
if output
  File.open(output, File::WRONLY | File::CREAT | File::EXCL, 0o644) { |f| f.puts json }
else
  puts json
end
