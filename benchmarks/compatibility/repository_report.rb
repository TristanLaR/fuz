# frozen_string_literal: true

# Read a saved run offline. Keep unmatched cases visible and untimed.
require_relative "repository_sources"

class RepositoryReport
  TOOLS = %w[fuz rubocop].freeze
  CONFIG = <<~YAML
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      SuggestExtensions: false
      UseProjectIndex: false
  YAML

  def initialize(data)
    @data = data
    @runs = data.fetch("runs")
    @memory_runs = data.fetch("memory_runs")
  end

  def table
    order = @data.fetch("order")
    unless @runs.positive? && @runs.even? && @data.fetch("warmups") == 1 && order.size == @runs &&
           order.each_slice(2).all? { |first, second| first == TOOLS && second == TOOLS.reverse }
      raise "Expected alternating, balanced rounds"
    end
    unless @data.fetch("config") == CONFIG && @data.dig("versions", "rubocop") == "1.93.0"
      raise "Unexpected reference configuration"
    end
    projects = @data.fetch("repositories")
    large = @data["suite"] == "large"
    pins = large ? RepositorySources::LARGE : RepositorySources::PINS
    raise "Incomplete project list" unless projects.keys.sort == pins.keys.sort

    rows = ["| Project | Rules | Files | Matched | Missing | Extra | Fuz ms | RuboCop ms | Speedup | Fuz MiB | RuboCop MiB |",
            "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    control = @data.fetch("control")
    # Earlier large runs sampled just the libraries on macOS.
    repository_memory_runs = large ? @data.fetch("repository_memory_runs") : @memory_runs
    if large && (control.fetch("files") != RepositorySources::SAMPLE_SIZE ||
                 control.fetch("source_sha256") != RepositorySources::SAMPLE_SHA256 ||
                 ![0, @memory_runs].include?(repository_memory_runs))
      raise "Unexpected large benchmark inputs"
    end
    rows << row(large ? "libraries" : "control", "default", control.fetch("files"), control.fetch("default"))
    policies = large ? %w[default] : %w[default lint]
    pins.each do |name, pin|
      project = projects.fetch(name)
      raise "Wrong sources for #{name}" unless project.slice(*pin.keys) == pin
      raise "Wrong policies for #{name}" unless project.fetch("policies").keys.sort == policies

      policies.each do |policy|
        result = project.fetch("policies").fetch(policy)
        rows << row(name, policy, pin.fetch("files"), result, memory_runs: repository_memory_runs)
      end
    end
    rows.join("\n")
  end

  private

  def row(name, policy, files, report, memory_runs: @memory_runs)
    args = (policy == "lint" ? ["--lint"] : []) + %w[--format json .]
    expected = { "fuz" => ["fuz", *args], "rubocop" => ["rubocop", "--no-server", *args] }
    raise "Unexpected commands" unless report.fetch("commands") == expected

    caches = report.fetch("result_cache_files")
    raise "Incomplete cache evidence" unless caches.fetch("fuz").positive? && caches.fetch("rubocop") == files

    matched = report.fetch("matched")
    missing, extra = %w[missing extra].map do |side|
      diff = report.fetch(side)
      counts = diff.fetch("by_rule").values
      raise "Inconsistent rule counts" unless counts.all?(&:positive?) && counts.sum == diff.fetch("count")

      counts.sum
    end
    digests = TOOLS.map { |key| report.fetch("diagnostic_sha256").fetch(key) }
    same = missing.zero? && extra.zero?
    unless matched >= 0 && matched + missing == report.fetch("rubocop") && matched + extra == report.fetch("fuz") &&
           report.fetch("match") == same && digests.all? { |d| d.match?(/\A[\da-f]{64}\z/) } &&
           same == (digests.first == digests.last)
      raise "Inconsistent diagnostics"
    end

    prefix = "| #{name} | #{policy} | #{files} | #{matched} | #{missing} | #{extra} |"
    unless same
      raise "Performance recorded for unequal reports" if report.key?("timing") || report.key?("memory")

      return "#{prefix} — | — | — | — | — |"
    end
    fuz, rubocop = TOOLS.map { |tool| timing(report.fetch("timing").fetch(tool)) }
    footprints = TOOLS.map { |tool| footprint(report, tool, memory_runs) }
    format("%s %.2f | %.2f | %.1f× | %s | %s |", prefix, fuz, rubocop, rubocop / fuz, *footprints)
  end

  def median(values)
    sorted = values.sort
    (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0
  end

  def timing(stats)
    times = stats.fetch("samples_ms")
    raise "Invalid samples" unless times.size == @runs && times.all?(&:positive?)

    ms = median(times).round(3)
    raise "Incorrect median" unless stats.fetch("median_ms") == ms
    if @runs >= 20 && stats.fetch("p95_ms") != times.sort[(times.size * 0.95).ceil - 1]
      raise "Incorrect p95"
    end
    ms
  end

  def footprint(report, tool, count)
    return "—" if count.zero? && !report.key?("memory")

    runs = report.fetch("memory").fetch(tool)
    complete = runs.all? do |r|
      processes = r.fetch("max_processes")
      r.fetch("samples").positive? && r.fetch("peak_group_footprint_bytes").positive? &&
        r.fetch("peak_process_rss_bytes").positive? && (tool == "fuz" ? processes == 1 : processes >= 3)
    end
    raise "Incomplete process samples" unless count == 4 && runs.size == count && complete

    format("%.2f", median(runs.map { |r| r.fetch("peak_group_footprint_bytes") }) / 1024**2)
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby repository_report.rb REPORT.json" unless ARGV.size == 1
  puts RepositoryReport.new(JSON.parse(File.read(ARGV.first))).table
end
