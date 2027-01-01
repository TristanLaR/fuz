# frozen_string_literal: true

require "minitest/autorun"
require_relative "repository_report"
require_relative "fixtures/reports/samples"

class RepositoryReportTest < Minitest::Test
  include ReportSamples

  def setup
    @report = repository_data("repositories")
    @control = @report.fetch("control")
    @default = @control.fetch("default")
    @projects = @report.fetch("repositories")
  end

  def repository_data(name)
    data = read(name)
    if name == "repositories"
      data.update("runs" => 4, "warmups" => 1, "order" => [%w[fuz rubocop], %w[rubocop fuz]] * 2)
    end
    add_samples(data.fetch("control").fetch("default"), data.fetch("memory_runs"))
    data.fetch("repositories").each_value do |project|
      project.fetch("policies").each_value do |result|
        add_samples(result, data.fetch("repository_memory_runs", data.fetch("memory_runs"))) if result.fetch("match")
      end
    end
    data
  end

  def add_samples(result, memory_runs)
    result["timing"] = %w[fuz rubocop].to_h do |tool|
      scale = tool == "fuz" ? 1 : 10
      [tool, { "samples_ms" => [2, 1, 4, 3].map { |n| n * scale }, "median_ms" => 2.5 * scale }]
    end
    result["memory"] = %w[fuz rubocop].to_h { |tool| [tool, memory_samples(tool)] } if memory_runs.positive?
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

  def test_large_suite_uses_the_pinned_sample_and_complete_application_trees
    @report = repository_data("large-projects")
    rows = table.lines
    assert_equal 5, rows.size
    assert_includes rows[2], "| libraries | default | 1000 |"
    assert_includes rows[3], "| mastodon | default | 1301 | 6086 | 0 | 0 |"
    assert_includes rows[4], "| gitlab | default | 6882 | 42099 | 0 | 0 |"
    rows.drop(2).each { |row| assert_includes row, "×" }
    @report.fetch("control")["files"] -= 1
    reject_report(/large benchmark inputs/)
  end

  def test_large_suite_rejects_replaced_sources_and_missing_diagnostics
    @report = repository_data("large-projects")
    @report.fetch("control")["source_sha256"] = "0" * 64
    reject_report(/large benchmark inputs/)
    @report = repository_data("large-projects")
    @report.dig("repositories", "gitlab", "policies", "default", "diagnostic_sha256")["fuz"] = "0" * 64
    reject_report(/diagnostics/)
  end

  def test_large_suite_checks_application_memory_when_sampled
    @report = repository_data("large-projects")
    @report["repository_memory_runs"] = 4
    @report.fetch("repositories").each_value do |project|
      project.dig("policies", "default")["memory"] = %w[fuz rubocop].to_h { |tool| [tool, memory_samples(tool)] }
    end

    assert_match(/× \| \d+\.\d+ \| \d+\.\d+ \|/, table.lines[3])
    @report.dig("repositories", "mastodon", "policies", "default", "memory", "fuz").pop
    reject_report(/process samples/)
  end

  def test_large_suite_rejects_inconsistent_memory_run_counts
    @report = repository_data("large-projects")
    @report["repository_memory_runs"] = 1
    reject_report(/large benchmark inputs/)
  end

  def test_linux_and_macos_compare_the_same_work_and_findings
    mac = repository_data("large-projects")
    linux = repository_data("large-projects-linux")
    assert_equal "Darwin", mac.dig("machine", "sysname")
    assert_equal "Linux", linux.dig("machine", "sysname")
    [mac, linux].each { |report| RepositoryReport.new(report).table }
    %w[sources_sha256 versions config runs warmups order library_sample].each do |key|
      assert_equal mac.fetch(key), linux.fetch(key), key
    end
    # The Mac control additionally sampled memory. Compare inputs and full
    # diagnostic fingerprints independently of resource measurements.
    workloads = [mac, linux].map do |report|
      projects = report.fetch("repositories").merge("libraries" => report.fetch("control"))
      projects.transform_values do |project|
        result = project.fetch("policies", project).fetch("default")
        assert result.fetch("match")
        [project.except("policies", "default"), result.except("timing", "memory")]
      end
    end
    assert_equal workloads.first, workloads.last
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

  # Set FUZ_REPOSITORY_ARCHIVES to the output of repository_sources.rb to
  # replay both policies against the original nine RuboCop fingerprints.
  # No timing runs, network access or second installation of RuboCop needed.
  if ENV.key?("FUZ_REPOSITORY_ARCHIVES")
    require "open3"
    require "tmpdir"
    require_relative "full_diagnostics"

    def test_release_matches_pinned_rubocop_findings_on_every_project
      binary = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../../fuz", __dir__)))
      archives = File.realpath(ENV.fetch("FUZ_REPOSITORY_ARCHIVES"))
      table # Validate the archived source pins, settings and commands.
      @projects.each do |name, project|
        Dir.mktmpdir("fuz-replay-") do |root|
          dir = File.join(root, "project")
          Dir.mkdir(dir)
          paths = RepositorySources.install(archives, name, dir)
          File.write(File.join(dir, ".rubocop.yml"), @report.fetch("config"))
          project.fetch("policies").each do |policy, reference|
            args = reference.fetch("commands").fetch("fuz").drop(1)
            env = { "PATH" => "", "XDG_CACHE_HOME" => File.join(root, policy) }
            out, err, status = Open3.capture3(env, binary, *args, chdir: dir, unsetenv_others: true)
            assert_empty err, "#{name} #{policy}"
            rows = FullDiagnostics.validate(:fuz, out, status.exitstatus, paths)
            assert_equal reference.fetch("rubocop"), rows.length, "#{name} #{policy}"
            digest = Digest::SHA256.hexdigest(JSON.generate(rows.sort_by { |row| JSON.generate(row) }))
            assert_equal reference.fetch("diagnostic_sha256").fetch("rubocop"), digest, "#{name} #{policy}"
          end
        end
      end
    end
  end
end
