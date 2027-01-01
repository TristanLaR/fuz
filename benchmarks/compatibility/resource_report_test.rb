# frozen_string_literal: true

require "minitest/autorun"
require_relative "resource_report"
require_relative "fixtures/reports/samples"

class ResourceReportTest < Minitest::Test
  include ReportSamples

  def data
    tools = %w[fuz rubocop prism ruby_wc]
    report = read("resources")
    report.update("runs" => 24, "warmups" => 1, "memory_runs" => 4, "order" => tools.permutation.to_a)
    report["timing"] = tools.to_h do |tool|
      [tool, { "samples_ms" => (1..24).to_a.reverse, "median_ms" => 12.5, "p95_ms" => 23 }]
    end
    report["memory"] = tools.to_h do |tool|
      median = { "peak_process_rss_bytes" => 2.5 * 1024**2, "peak_group_footprint_bytes" => 5 * 1024**2 }
      [tool, { "samples" => memory_samples(tool), "median" => median }]
    end
    report
  end

  def reject_change(message)
    changed = data
    yield changed
    error = assert_raises(RuntimeError) { ResourceReport.new(changed).table }
    assert_match message, error.message
  end

  def test_displays_lint_and_parse_workloads_separately
    table = ResourceReport.new(data).table
    assert_equal 6, table.lines.size
    %w[Fuz RuboCop Prism.parse_file].each { |name| assert_includes table, "| #{name} |" }
    assert_includes table, "| ruby -wc |"
  end

  def test_rejects_incomplete_work_or_unbalanced_orders
    reject_change(/Lint reports/) { |r| r["scope"]["passes"][0]["counts"]["fuz"] -= 1 }
    reject_change(/Lint reports/) { |r| r["scope"]["passes"][0]["versus_rubocop"]["fuz"]["extra"]["count"] += 1 }
    reject_change(/Incomplete/) { |r| r["checks"]["prism"]["parsed"] -= 1 }
    reject_change(/Incomplete/) { |r| r["checks"]["ruby_wc"]["syntax_ok"] -= 1 }
    reject_change(/fresh caches/) { |r| r["fresh_cache_files"]["rubocop"] = 0 }
    reject_change(/balanced/) { |r| r["order"][0] = r["order"][1] }
  end

  def test_recalculates_statistics
    reject_change(/Invalid times/) { |r| r["timing"]["prism"]["samples_ms"].pop }
    reject_change(/Timing mismatch/) { |r| r["timing"]["fuz"]["median_ms"] += 1 }
    reject_change(/Timing mismatch/) { |r| r["timing"]["ruby_wc"]["p95_ms"] += 1 }
    reject_change(/Invalid/) { |r| r["memory"]["rubocop"]["median"]["peak_group_footprint_bytes"] *= 2 }
    reject_change(/Invalid/) { |r| r["memory"]["prism"]["median"]["peak_process_rss_bytes"] += 1 }
    reject_change(/process samples/) { |r| r["memory"]["fuz"]["samples"].pop }
    reject_change(/process samples/) { |r| r["memory"]["ruby_wc"]["samples"][0]["max_processes"] = 1 }
  end
end
