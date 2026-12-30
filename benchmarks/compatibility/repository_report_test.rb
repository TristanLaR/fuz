# frozen_string_literal: true

require "minitest/autorun"
require_relative "repository_report"

class RepositoryReportTest < Minitest::Test
  def setup
    @report = read("repositories")
    @control = @report.fetch("control")
    @default = @control.fetch("default")
    @projects = @report.fetch("repositories")
  end

  def read(name)
    JSON.parse(File.read(File.join(__dir__, "../results/2026-12-30-#{name}.json")))
  end

  def table
    RepositoryReport.new(@report).table
  end

  def reject_report(message)
    error = assert_raises(RuntimeError) { table }
    assert_match message, error.message
  end

  def test_control_repeats_the_same_project_and_findings_without_bundler
    original = read("resources")
    scope = original.fetch("scope")
    %w[machine cpu logical_cpus ruby fuz fuz_sha256].each do |key|
      assert_equal original.fetch(key), @report.fetch(key)
    end
    %w[files lines source_sha256].each { |key| assert_equal scope.fetch(key), @control.fetch(key) }
    assert_equal scope.dig("rules", "config_sha256"), Digest::SHA256.hexdigest(@report.fetch("config"))
    assert_equal scope.fetch("findings"), @default.fetch("matched")
    %w[fuz rubocop].each do |tool|
      assert_equal scope.fetch("diagnostic_sha256"), @default.fetch("diagnostic_sha256").fetch(tool)
      refute_includes @default.fetch("commands").fetch(tool), "bundle"
    end
  end

  def test_prints_every_policy_and_withholds_unmatched_times
    rows = table.lines
    assert_equal 3 + 2 * RepositorySources::PINS.size, rows.size
    assert_includes rows[2], "| control | default | 1010 | 4350 | 0 | 0 |"
    assert_match(/4 \| 4 \| — \| — \| —/, rows.find { |line| line.include?("mastodon | default") })
    assert_match(/×/, rows.find { |line| line.include?("mastodon | lint") })
  end

  def test_rejects_a_speedup_when_total_counts_hide_differences
    mismatch = @projects.fetch("mastodon").fetch("policies").fetch("default")
    assert_equal mismatch.fetch("rubocop"), mismatch.fetch("fuz")
    mismatch["timing"] = @default.fetch("timing")
    reject_report(/unequal/)
  end

  def test_rejects_a_changed_digest_or_missing_project
    @default["diagnostic_sha256"]["fuz"] = "0" * 64
    reject_report(/diagnostics/)
    @projects.delete("fizzy")
    reject_report(/project list/)
  end

  def test_rejects_changed_inputs_and_policies
    @projects["rails"]["source_sha256"] = "0" * 64
    reject_report(/sources/)
    @default["commands"]["rubocop"].unshift("bundle", "exec")
    reject_report(/commands/)
    @report["config"] += "  DisabledByDefault: true\n"
    reject_report(/configuration/)
  end

  def test_rejects_unbalanced_samples_and_inconsistent_statistics
    @default["memory"]["rubocop"][0]["max_processes"] = 1
    reject_report(/process samples/)
    @default["timing"]["fuz"]["median_ms"] += 5
    reject_report(/median/)
    @default["timing"]["fuz"]["samples_ms"].pop
    reject_report(/samples/)
    @default["result_cache_files"]["rubocop"] -= 1
    reject_report(/cache/)
    @report["order"][0] = @report["order"][1]
    reject_report(/balanced/)
  end

  def test_can_report_timings_without_macos_memory_data
    @report["memory_runs"] = 0
    @default.delete("memory")
    @projects.each_value { |p| p["policies"].each_value { |result| result.delete("memory") } }
    assert_match(/× \| — \| — \|/, table.lines[2])
  end
end
