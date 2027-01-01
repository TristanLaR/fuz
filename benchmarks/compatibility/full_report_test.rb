# frozen_string_literal: true

require "minitest/autorun"
require_relative "full_report"
require_relative "fixtures/reports/samples"

class FullReportTest < Minitest::Test
  include ReportSamples

  def report(name = "core-single-positions")
    data = read(name)
    runs = data.fetch("runs")
    data["edit_reference"] = (1..runs + 1).map { |i| { "revision" => i, "diagnostic_sha256" => format("%064x", i) } }
    if data.key?("base_sweep_sha256")
      data["sweep_outputs"] = (0..runs + 1).to_h { |i| [i.to_s, { "sha256" => format("%064x", i) }] }
    end
    tools = data.fetch("scenarios").fetch("unchanged").keys
    data["result_cache_writes"] = { "unchanged" => 0, "edit_one" => 1 }.transform_values do |writes|
      tools.to_h { |tool| [tool, Array.new(runs, writes)] }
    end
    data.fetch("scenarios").each_value do |scenario|
      scenario.transform_values! do |median, p95|
        # For both 20 and 30 rounds, p95 excludes exactly one outlier.
        samples = [p95 + 1, p95] + Array.new(runs / 2, median - 0.001) + Array.new(runs / 2 - 2, median + 0.001)
        { "samples_ms" => samples, "median_ms" => median, "p95_ms" => p95 }
      end
    end
    data
  end

  def test_reproduces_paired_and_unpaired_measurements
    assert_includes FullReport.new(report).table, "| Unchanged | 8.50 / 10.41 | 8.92 / 10.96 | 969.91 / 983.46 |"
    table = FullReport.new(report("core-full")).table
    assert_includes table, "| 20 rounds | Fuz | RuboCop |"
    assert_includes table, "| Empty cache | 2,043.58 / 2,658.74 | 17,777.04 / 23,705.81 |"
  end

  def test_current_and_archived_reports_are_checked_the_same_way
    archived = report
    current = JSON.parse(JSON.generate(archived).gsub("sweep", "fuz"))
    assert_equal FullReport.new(archived).table, FullReport.new(current).table
    current["scenarios"]["empty_cache"]["sweep"] = current["scenarios"]["empty_cache"].delete("fuz")
    assert_raises(RuntimeError) { FullReport.new(current).table }
  end

  def test_checks_revision_hashes_even_without_a_second_release
    data = report("core-full")
    data["sweep_outputs"] = (0..data["runs"] + 1).to_h { |i| [i.to_s, { "sha256" => format("%064x", i) }] }
    assert_includes FullReport.new(data).table, "20 rounds"
    data["sweep_outputs"]["1"] = data["sweep_outputs"]["0"]
    error = assert_raises(RuntimeError) { FullReport.new(data).table }
    assert_match(/Repeated/, error.message)
  end

  def reject_change(expected)
    data = report
    yield data
    error = assert_raises(RuntimeError) { FullReport.new(data).table }
    assert_match expected, error.message
  end

  def test_rejects_an_incomplete_or_mismatched_run
    reject_change(/20 rounds/) { |d| d["runs"] = 0 }
    reject_change(/comparison/) { |d| d["scope"]["match"] = false }
    reject_change(/counts/) { |d| d["scope"]["passes"].first["counts"]["rubocop"] += 1 }
    reject_change(/differ/) { |d| d["scope"]["passes"].first["versus_rubocop"]["sweep_before"]["extra"]["count"] += 1 }
    reject_change(/tools/) { |d| d["scenarios"]["edit_one"].delete("sweep") }
  end

  def test_rejects_stale_results_and_unexpected_writes
    reject_change(/references/) { |d| d["edit_reference"].pop }
    reject_change(/Stale/) { |d| d["edit_reference"][1]["diagnostic_sha256"] = d["edit_reference"][0]["diagnostic_sha256"] }
    reject_change(/Stale/) { |d| d["edit_reference"].last["diagnostic_sha256"] = d["edit_reference"].first["diagnostic_sha256"] }
    reject_change(/digest/) { |d| d["edit_reference"][0]["diagnostic_sha256"] = nil }
    reject_change(/digest/) { |d| d["sweep_outputs"]["0"]["sha256"] = "missing" }
    reject_change(/Repeated/) { |d| d["sweep_outputs"]["1"] = d["sweep_outputs"]["0"] }
    reject_change(/cache trace/) { |d| d["base_sweep_cache_validation"]["edit_one"]["hits"] += 1 }
    reject_change(/cache writes/) { |d| d["result_cache_writes"]["unchanged"]["sweep"][4] = 1 }
  end

  def test_rejects_the_wrong_rubocop_execution_mode
    reject_change(/parallel/) { |d| d["rubocop_parallel_validation"]["cached"]["targets"] = 2 }
    reject_change(/parallel/) { |d| d["rubocop_parallel_validation"]["disabled_cache"]["parallel"] = true }
    data = report("core-full")
    data["rubocop_parallel_validation"]["cached"]["parallel"] = false
    error = assert_raises(RuntimeError) { FullReport.new(data).table }
    assert_match(/parallel/, error.message)
  end

  def test_checks_that_the_timed_runs_stored_the_expected_results
    reject_change(/cache files/) { |d| d["sweep_cache_validation"]["cold"]["cache_files"] = 0 }
    reject_change(/cache files/) { |d| d["sweep_cache_validation"]["edit_one"]["cache_files"] += 1 }
    reject_change(/cache files/) { |d| d["result_cache_files"]["empty_cache"]["sweep"] = 0 }
    reject_change(/cache files/) { |d| d["result_cache_files"]["unchanged"]["sweep_before"] += 1 }
    reject_change(/cache files/) { |d| d["result_cache_files"]["edit_one"]["rubocop"] -= 1 }
    reject_change(/cache files/) { |d| d["result_cache_files"]["disabled_cache"]["rubocop"] = 1 }
  end

  def test_recomputes_both_statistics_from_every_sample
    reject_change(/sample set/) { |d| d["scenarios"]["disabled_cache"]["sweep"]["samples_ms"].pop }
    reject_change(/sample set/) { |d| d["scenarios"]["empty_cache"]["rubocop"]["samples_ms"][0] = -1 }
    %w[median_ms p95_ms].each do |key|
      reject_change(/summary/) { |d| d["scenarios"]["edit_one"]["sweep_before"][key] += 0.01 }
    end
  end
end
