# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"
require "minitest/autorun"
require_relative "extension_coverage"

class ExtensionProjectsTest < Minitest::Test
  def project_cases
    JSON.parse(File.read(File.expand_path("../../tests/rule_cases.json", __dir__))).select { |row| row["project"] }
  end

  if ARGV.delete("--replay")
    def test_reduced_cases_with_all_plugins_enabled
      Dir.mktmpdir("extension-cases-") do |dir|
        Dir.mkdir(File.join(dir, "spec"))
        expected_fixes = []
        expected_missing = {}
        project_cases.each_with_index do |row, index|
          path = "spec/#{row.fetch("project")}_#{index}_spec.rb"
          File.write(File.join(dir, path), row.fetch("source"))
          ref, actual = row.fetch_values("rubocop", "fuz")
          expected_fixes << path if ref["corrected"] != actual["corrected"]
          next if ref.fetch("findings") == actual.fetch("findings")

          expected_missing[path] = [row.fetch("rule")]
        end
        runner = File.join(__dir__, "extension_projects.rb")
        out, err, status = Open3.capture3({ "SHARDS" => nil, "FIX_OUTPUT" => nil }, RbConfig.ruby, runner, dir)
        assert status.success?, err
        report = JSON.parse(out)
        assert_empty report.fetch("errors")
        assert_equal expected_fixes.sort, report.fetch("different_fixes").sort
        missing = report.fetch("mismatches").transform_values do |delta|
          assert_empty delta.fetch("extra")
          delta.fetch("missing").map(&:first)
        end
        assert_equal expected_missing, missing
      end
    end
  end

  def test_each_file_must_appear_exactly_once_in_either_order
    paths = %w[app.rb spec/app_spec.rb]
    app, spec = paths.map { |path| { "path" => path } }
    ExtensionCoverage.verify!(paths, [spec, app], "analysis")
    { "missing" => [app], "unexpected" => [app, spec, { "path" => "extra.rb" }],
      "duplicates" => [app, spec, spec] }.each do |reason, files|
      _, err = capture_io do
        assert_raises(SystemExit) { ExtensionCoverage.verify!(paths, files, "fuz -a") }
      end
      assert_includes err, "fuz -a"
      assert_includes err, %Q(#{reason} [")
    end
  end

  def test_reviewed_differences_have_reduced_cases
    inventory = JSON.parse(File.read(File.expand_path("../results/2027-01-01-extension-differences.json", __dir__)))
    cases = project_cases
    corrections, diagnostics = inventory.partition { |_, entry| entry.include?("bytes") }
    assert_equal({ "discourse" => 17, "gitlab" => 11 }, corrections.map { |path, _| path.split("/").first }.tally)
    assert_equal ["rails/actionview/lib/action_view/template/handlers/erb.rb"], diagnostics.map(&:first)
    groups = inventory.map { |path, entry| [path.split("/").first, (entry - ["bytes"]).sort] }.uniq
    groups.each do |project, rules|
      examples = cases.select do |row|
        row["project"] == project && row.fetch("rule").split(",").sort == rules && !row["why"].to_s.strip.empty? &&
          row.fetch("fuz") != row.fetch("rubocop")
      end
      minimum = rules == ["RSpec/ScatteredSetup"] ? 3 : 1
      assert_operator examples.map { |row| row.fetch("source") }.uniq.size, :>=, minimum, rules.inspect
    end
  end
end
