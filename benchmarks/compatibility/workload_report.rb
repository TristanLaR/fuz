# frozen_string_literal: true

require_relative "workloads"

module WorkloadReport
  module_function

  def median(values)
    sorted = values.sort
    (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0
  end

  def stats(values, count)
    unless values.size == count && values.all? { |v| v.is_a?(Numeric) && v.finite? && v.positive? }
      raise "Invalid samples"
    end

    center = median(values)
    [center, median(values.map { |v| (v - center).abs })]
  end

  def render(data)
    runs = data.fetch("runs")
    expected = (1..runs).map { |r| Measurement.order(%w[base head], r) }
    unless runs >= 20 && runs.even? && data.fetch("order") == expected &&
           data.fetch("memory_runs") == Workload::MEMORY_RUNS &&
           data.fetch("config") == RepositorySources::CONFIG && data.fetch("args") == Workload::ARGS
      raise "Unexpected comparison settings"
    end

    lines = ["| Project | Files | Bytes | Cache | Findings | Base ms | Head ms | Change | Base MiB | Head MiB |",
             "|---|---:|---:|---|---:|---:|---:|---:|---:|---:|"]
    RepositorySources::WORKLOADS.each do |name, pin|
      project = data.fetch("projects").fetch(name)
      raise "Unexpected sources" unless project.slice(*pin.keys) == pin
      raise "Missing verification" unless /\A\h{64}\z/.match?(project.fetch("output").fetch("sha256"))

      %w[cold warm].each do |state|
        row = project.fetch(state)
        times = %w[base head].map { |tool| stats(row.fetch("ms").fetch(tool), runs) }
        memory = %w[base head].map do |tool|
          bytes = row.fetch("memory").fetch(tool).map { |s| s.fetch("peak_group_footprint_bytes") }
          stats(bytes, Workload::MEMORY_RUNS).map { |value| value / 2**20 }
        end
        change = 100 * (times.last.first / times.first.first - 1)
        cells = times.map { |pair| format("%.2f ± %.2f", *pair) } + [format("%+.1f%%", change)] +
                memory.map { |pair| format("%.1f ± %.1f", *pair) }
        lines << "| #{name} | #{project.fetch('files')} | #{project.fetch('bytes')} | #{state} | #{project.fetch('findings')} | #{cells.join(' | ')} |"
      end
    end
    lines.join("\n")
  end
end

puts WorkloadReport.render(JSON.parse(File.read(ARGV.fetch(0)))) if $PROGRAM_NAME == __FILE__
