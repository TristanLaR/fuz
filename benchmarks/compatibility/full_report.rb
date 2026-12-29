# frozen_string_literal: true

# Recreate a full-rule timing table from the saved samples. This is an
# offline consistency check. The benchmark itself compares the actual JSON.
require "json"

class FullReport
  SCENARIOS = { "empty_cache" => "Empty cache", "unchanged" => "Unchanged",
                "edit_one" => "One file edited", "disabled_cache" => "Cache disabled" }.freeze
  LABELS = { "sweep" => "Sweep", "sweep_before" => "Earlier Sweep", "rubocop" => "RuboCop" }.freeze

  def initialize(report)
    @data = report
    @scope = report.fetch("scope")
    @runs = report.fetch("runs")
    @tools = LABELS.keys
    @tools.delete("sweep_before") unless report.key?("base_sweep_sha256")
  end

  def table
    raise "Need at least 20 rounds for p95" unless @runs.is_a?(Integer) && @runs >= 20
    raise "Expected one warmup" unless @data.fetch("warmups") == 1

    verify_diagnostics
    verify_cache
    scenarios = @data.fetch("scenarios")
    raise "Unexpected scenarios" unless scenarios.keys.sort == SCENARIOS.keys.sort

    rows = [["#{@runs} rounds", *LABELS.values_at(*@tools)], ["---", *Array.new(@tools.size, "---:")]]
    SCENARIOS.each do |key, label|
      values = scenarios.fetch(key)
      raise "Different tools in #{key}" unless values.keys.sort == @tools.sort

      rows << [label, *@tools.map { |name| timing(values.fetch(name), "#{key} / #{name}") }]
    end
    rows.map { |row| "| #{row.join(' | ')} |" }.join("\n")
  end

  private

  def verify_diagnostics
    passes = @scope.fetch("passes")
    raise "Expected one matched comparison" unless @scope.fetch("match") == true && passes.size == 1

    pass = passes.first
    raise "Different finding counts" unless pass.fetch("counts") == @tools.to_h { |t| [t, @scope.fetch("findings")] }

    (@tools - ["rubocop"]).each do |tool|
      diff = pass.fetch("versus_rubocop").fetch(tool)
      matched = diff.fetch("match") == true && %w[missing extra].all? { |key| diff.dig(key, "count") == 0 }
      raise "Diagnostics differ for #{tool}" unless matched
    end
    verify_revisions
  end

  def verify_revisions
    revisions = @data.fetch("edit_reference")
    expected = (1..(@runs + 1)).to_a
    raise "Incomplete edit references" unless revisions.map { |r| r.fetch("revision") } == expected

    digests = revisions.map { |r| r.fetch("diagnostic_sha256") }
    raise "Stale reference after edit" if digests.each_cons(2).any? { |a, b| a == b }
    return unless @tools.include?("sweep_before") || @data.key?("sweep_outputs")

    outputs = @data.fetch("sweep_outputs")
    hashes = [0, *expected].map { |revision| outputs.fetch(revision.to_s).fetch("sha256") }
    raise "Repeated Sweep output across revisions" unless hashes.uniq.size == hashes.size
  end

  def verify_cache
    files = @scope.fetch("files")
    traces = ["sweep_cache_validation"]
    traces << "base_sweep_cache_validation" if @tools.include?("sweep_before")
    traces.each do |trace|
      { "cold" => files, "unchanged" => 0, "edit_one" => 1 }.each do |name, misses|
        actual = @data.fetch(trace).fetch(name)
        hits = files - misses
        raise "Unexpected #{name} cache trace" unless actual.values_at("hits", "misses") == [hits, misses]
      end
    end
    { "unchanged" => 0, "edit_one" => 1 }.each do |name, count|
      @tools.each do |tool|
        actual = @data.fetch("result_cache_writes").fetch(name).fetch(tool)
        raise "Unexpected #{name} cache writes for #{tool}" unless actual == Array.new(@runs, count)
      end
    end
  end

  def timing(entry, label)
    samples = entry.fetch("samples_ms")
    valid = samples.size == @runs && samples.all? { |v| v.is_a?(Numeric) && v.finite? && v.positive? }
    raise "Invalid sample set for #{label}" unless valid

    sorted = samples.sort
    median = ((sorted[(@runs - 1) / 2] + sorted[@runs / 2]) / 2.0).round(3)
    p95 = sorted.fetch((@runs * 95).fdiv(100).ceil - 1)
    raise "Inconsistent summary for #{label}" unless entry.values_at("median_ms", "p95_ms") == [median, p95]

    [median, p95].map { |ms| format("%.2f", ms.round(2)).gsub(/(?<=\d)(?=(?:\d{3})+\.)/, ",") }.join(" / ")
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby full_report.rb REPORT.json" unless ARGV.size == 1
  begin
    puts FullReport.new(JSON.parse(File.read(ARGV.first))).table
  rescue JSON::ParserError, KeyError, TypeError, RuntimeError, SystemCallError => e
    abort "#{ARGV.first} — #{e.message}"
  end
end
