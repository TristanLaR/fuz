# frozen_string_literal: true

# Recreate a full-rule timing table from the saved samples. This is an
# offline consistency check. The benchmark itself compares the actual JSON.
require "json"

class FullReport
  SCENARIOS = { "empty_cache" => "Empty cache", "unchanged" => "Unchanged",
                "edit_one" => "One file edited", "disabled_cache" => "Cache disabled" }.freeze
  def initialize(report)
    @data = report
    @scope = report.fetch("scope")
    @runs = report.fetch("runs")
    # Read archived runs using their original schema. A report must use
    # the same tool identifiers for counts, timings, digests and cache data.
    @native = report.key?("sweep_cache_validation") ? "sweep" : "fuz"
    @before = "#{@native}_before"
    @labels = { @native => "Fuz" }
    @labels[@before] = "Earlier Fuz" if report.key?("base_#{@native}_sha256")
    @labels["rubocop"] = "RuboCop"
    @tools = @labels.keys
  end

  def table
    raise "Need at least 20 rounds for p95" unless @runs.is_a?(Integer) && @runs >= 20
    raise "Expected one warmup" unless @data.fetch("warmups") == 1

    verify_diagnostics
    verify_parallelism
    verify_cache
    scenarios = @data.fetch("scenarios")
    raise "Unexpected scenarios" unless scenarios.keys.sort == SCENARIOS.keys.sort

    rows = [["#{@runs} rounds", *@labels.values], ["---", *Array.new(@tools.size, "---:")]]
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
    verify_digests(digests, "Stale reference after edit")
    return unless @tools.include?(@before) || @data.key?("#{@native}_outputs")

    outputs = @data.fetch("#{@native}_outputs")
    hashes = [0, *expected].map { |revision| outputs.fetch(revision.to_s).fetch("sha256") }
    verify_digests(hashes, "Repeated Fuz output across revisions")
  end

  def verify_digests(hashes, message)
    valid = hashes.all? { |hash| hash.is_a?(String) && hash.match?(/\A[0-9a-f]{64}\z/) }
    raise "Invalid revision digest" unless valid
    raise message unless hashes.uniq.size == hashes.size
  end

  def verify_parallelism
    # The driver's untimed --debug probe uses at most two paths.
    targets = [@scope.fetch("files"), 2].min
    probe = @data.fetch("rubocop_parallel_validation")
    { "cached" => targets > 1, "disabled_cache" => false }.each do |mode, parallel|
      next if probe.fetch(mode).values_at("targets", "parallel") == [targets, parallel]

      raise "Unexpected RuboCop parallel mode for #{mode}"
    end
  end

  def verify_cache
    files = @scope.fetch("files")
    expected = { "rubocop" => files }
    traces = { @native => "#{@native}_cache_validation" }
    traces[@before] = "base_#{@native}_cache_validation" if @tools.include?(@before)
    traces.each do |tool, trace|
      count = @data.fetch(trace).fetch("cold").fetch("cache_files")
      raise "Missing cache files for #{tool}" unless count.is_a?(Integer) && count.between?(1, files)

      expected[tool] = count
      { "cold" => files, "unchanged" => 0, "edit_one" => 1 }.each do |name, misses|
        actual = @data.fetch(trace).fetch(name)
        hits = files - misses
        raise "Unexpected #{name} cache trace" unless actual.values_at("hits", "misses") == [hits, misses]
        raise "Unexpected #{name} cache files" unless actual.fetch("cache_files") == expected.fetch(tool)
      end
    end
    # RuboCop adds one result per revision, including the warmup. Fuz
    # replaces a file in place. Neither should write when caching is off.
    counts = @data.fetch("result_cache_files")
    { "empty_cache" => expected, "unchanged" => expected,
      "edit_one" => expected.merge("rubocop" => files + @runs + 1),
      "disabled_cache" => expected.transform_values { 0 } }.each do |name, wanted|
      raise "Unexpected #{name} cache files" unless counts.fetch(name) == wanted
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
