# frozen_string_literal: true

# Offline reader. Keep lint-equivalence checks separate from syntax coverage.
require "json"

class ResourceReport
  NAMES = { "fuz" => "Fuz", "rubocop" => "RuboCop",
            "prism" => "Prism.parse_file", "ruby_wc" => "ruby -wc" }.freeze
  MIB = 1024.0**2

  def initialize(data)
    @data = data
  end

  def table
    verify_scope
    orders = @data.fetch("order")
    permutations = NAMES.keys.permutation.to_a
    unless @data.fetch("warmups") == 1 && orders.size == @data.fetch("runs") &&
           orders.size.positive? && orders.each_slice(permutations.size).all? { |cycle| cycle.sort == permutations.sort }
      raise "Expected complete, balanced timing rounds"
    end

    rows = ["| Tool | Median (ms) | p95 (ms) | Peak process RSS (MiB) | Sampled peak group footprint (MiB) |",
            "| --- | ---: | ---: | ---: | ---: |"]
    NAMES.each do |tool, label|
      ms, p95 = timing(tool)
      rss, footprint = memory(tool)
      rows << format("| %s | %.2f | %.2f | %.2f | %.2f |", label, ms, p95, rss / MIB, footprint / MIB)
    end
    rows.join("\n")
  end

  private

  def verify_scope
    scope = @data.fetch("scope")
    pass = scope.fetch("passes").first
    comparison = pass.dig("versus_rubocop", "fuz")
    unless scope.fetch("findings").positive? && scope.fetch("match") && comparison.fetch("match") &&
           %w[missing extra].all? { |key| comparison.dig(key, "count") == 0 } &&
           %w[fuz rubocop].all? { |tool| pass.dig("counts", tool) == scope.fetch("findings") }
      raise "Lint reports do not match"
    end
    files = scope.fetch("files")
    unless files.positive? && @data.dig("checks", "prism", "parsed") == files &&
           @data.dig("checks", "ruby_wc", "syntax_ok") == files
      raise "Incomplete parser or syntax check"
    end
    unless @data.dig("rubocop_parallel_validation", "cached", "parallel") &&
           %w[fuz rubocop].all? { |tool| @data.dig("fresh_cache_files", tool).to_i.positive? }
      raise "Expected parallel RuboCop with fresh caches"
    end
  end

  def median(values)
    sorted = values.sort
    (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0
  end

  def timing(tool)
    stats = @data.fetch("timing").fetch(tool)
    samples = stats.fetch("samples_ms")
    raise "Invalid times for #{tool}" unless samples.size == @data.fetch("runs") && samples.all?(&:positive?)

    ms = median(samples).round(3)
    p95 = samples.sort[(0.95 * samples.size).ceil - 1]
    raise "Timing mismatch for #{tool}" unless ms == stats.fetch("median_ms") && p95 == stats.fetch("p95_ms")

    [ms, p95]
  end

  def memory(tool)
    stats = @data.fetch("memory").fetch(tool)
    runs = stats.fetch("samples")
    parallel = %w[rubocop ruby_wc].include?(tool)
    complete = runs.all? do |run|
      processes = run.fetch("max_processes")
      run.fetch("samples").positive? && (parallel ? processes >= 3 : processes == 1)
    end
    unless runs.size == @data.fetch("memory_runs") && runs.size >= 4 && complete
      raise "Missing process samples for #{tool}"
    end

    %w[peak_process_rss_bytes peak_group_footprint_bytes].map do |field|
      values = runs.map { |r| r.fetch(field) }
      peak = median(values)
      raise "Invalid #{tool} #{field}" unless values.all?(&:positive?) && peak == stats.dig("median", field)

      peak
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby resource_report.rb REPORT.json" unless ARGV.size == 1
  puts ResourceReport.new(JSON.parse(File.read(ARGV.first))).table
end
