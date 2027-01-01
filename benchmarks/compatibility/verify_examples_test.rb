# frozen_string_literal: true

require "minitest/autorun"
require_relative "verify_examples"
require_relative "probes/lib/compare"

class VerifyExamplesTest < Minitest::Test
  def report
    row = { "cop" => "Lint/DuplicateHashKey", "fixture" => "key", "bucket" => "match" }
    { "schema" => 1, "config_mode" => "generated", "oracle" => { "filtered" => false },
      "selection" => { "only" => [], "dept" => [] },
      "results" => [row], "fix_results" => [row.dup],
      "summary" => { "fixtures" => 1, "buckets" => { "match" => 1, "rejected" => 0 } },
      "fixes" => { "summary" => { "applicable_fixtures" => 1, "buckets" => { "match" => 1 } } } }
  end

  def test_totals_treat_bad_fuz_output_and_unsupported_as_comparable
    document = report
    row = document["results"].first
    document["results"] += [
      row.merge("bucket" => "invalid", "reason" => "invalid Fuz report"),
      row.merge("bucket" => "invalid", "reason" => "oracle fixture invalid (parser failed)"),
      row.merge("bucket" => "rejected"), row.merge("bucket" => "unsupported")
    ]
    document["summary"] = { "fixtures" => 5, "buckets" => document["results"].map { |r| r["bucket"] }.tally }
    document["fix_results"].first.merge!("bucket" => "invalid", "reason" => "oracle fix expectation unavailable: error")
    document["fixes"]["summary"]["buckets"] = { "invalid" => 1 }
    runs = VerifyExamples::RUNS.transform_values { VerifyExamples.summarize(report) }
    runs["core_specs"] = VerifyExamples.summarize(document)
    totals = VerifyExamples.aggregate(runs)
    assert_equal 6, totals["diagnostics"]["comparable"]
    assert_equal 4, totals["diagnostics"]["match"]
    assert_equal 1, totals["diagnostics"]["invalid"]
    assert_equal 1, totals["diagnostics"]["invalid_reference"]
    assert_equal 1, totals["diagnostics"]["rejected"]
    assert_equal 3, totals["corrections"]["comparable"]
    assert_equal 1, totals["corrections"]["invalid_reference"]
    assert_equal 5, runs["core_specs"]["exceptions"].size
  end

  def test_an_opt_in_correction_cannot_turn_a_safe_mismatch_into_a_match
    document = report
    document["fix_results"].first.merge!("bucket" => "mismatch", "fix_flag" => "--fix",
                                         "source_preserved" => true, "unsafe_recheck" => "match")
    document["fixes"]["summary"]["buckets"] = { "mismatch" => 1 }
    summary = VerifyExamples.summarize(document)
    assert_equal 1, summary.dig("corrections", "mismatch")
    assert_equal 0, summary.dig("corrections", "match")
    row = summary.fetch("exceptions").first
    assert_equal "mismatch", row.fetch("bucket")
    assert row.fetch("source_preserved")
    assert_equal "match", row.fetch("unsafe_recheck")
  end

  def test_partial_or_inconsistent_runs_cannot_publish_totals
    assert_raises(RuntimeError) { VerifyExamples.aggregate({}) }
    assert_raises(RuntimeError) { VerifyExamples.summarize(report.merge("results" => [])) }
    assert_raises(RuntimeError) { VerifyExamples.summarize(report.merge("fix_results" => [])) }
    assert_raises(RuntimeError) { VerifyExamples.summarize(report.merge("selection" => { "only" => ["Lint"] })) }
    assert_raises(RuntimeError) { VerifyExamples.summarize(report.merge("oracle" => { "filtered" => true })) }
    document = report
    document["results"].first["bucket"] = "mismatch"
    assert_raises(RuntimeError) { VerifyExamples.summarize(document) }
    document["summary"]["buckets"] = { "mismatch" => 1 }
    assert_equal "mismatch", VerifyExamples.summarize(document).fetch("exceptions").first.fetch("bucket")
  end
end

class ExampleGateTest < Minitest::Test
  def snapshot(failing: "one", bytes: "original", bucket: "mismatch", second: "two")
    doc = VerifyExamplesTest.new("report").report
    doc["reference_ruby"] = RUBY_DESCRIPTION
    doc["plugin_manifest"] = { "RSpec" => { "version" => "3.11.0" } }
    doc["results"].first["expected_sha256"] = Digest::SHA256.hexdigest("offenses")
    doc["oracle"].merge!("corpus_sha256" => Digest::SHA256.hexdigest("corpus"),
                         "fixture_set_sha256" => Digest::SHA256.hexdigest("fixtures"))
    doc["results"] = ["one", second].map do |id|
      doc["results"].first.merge("fixture" => id, "bucket" => id == failing ? bucket : "match")
    end
    doc["summary"] = { "fixtures" => 2, "buckets" => doc["results"].map { |r| r["bucket"] }.tally }
    doc["fix_results"].first.merge!("fix_flag" => "-A", "actual_sha256" => Digest::SHA256.hexdigest(bytes),
                                    "expected_sha256" => Digest::SHA256.hexdigest("expected"), "bucket" => "mismatch")
    doc["fixes"]["summary"]["buckets"] = { "mismatch" => 1 }
    runs = VerifyExamples::RUNS.transform_values { VerifyExamples.summarize(doc) }
    { "runs" => runs, "fuz_sha256" => Digest::SHA256.hexdigest("binary"),
      "rubocop_version" => "1.93.0", "target_ruby" => "3.4", "config_mode" => "generated" }
  end

  def test_equal_totals_do_not_hide_replaced_failure
    gate = ExampleGate.compare(snapshot, snapshot(failing: "two"))
    refute gate["passed"]
    assert_equal "two", gate["changes"].first.dig("after", "fixture")
    assert_equal "one", gate["resolved"].first.dig("before", "fixture")
  end

  def test_known_and_resolved_exceptions_pass
    assert ExampleGate.compare(snapshot, snapshot)["passed"]
    assert ExampleGate.compare(snapshot, snapshot(failing: nil))["passed"]
  end

  def test_bytes_reference_and_inventory_changes_fail
    [snapshot(bytes: "changed"), snapshot(bucket: "rejected"), snapshot(second: "replacement"),
     snapshot.merge("target_ruby" => "3.5")].each do |current|
      refute ExampleGate.compare(snapshot, current)["passed"]
    end
    assert_nil ExampleGate.compare(snapshot, snapshot(second: "replacement"))["changes"].first["after"]
  end

  def test_input_drift_names_the_run_and_preserves_both_digests
    current = snapshot
    run = current.fetch("runs").fetch("plugin_specs")
    run["corpus_sha256"] = Digest::SHA256.hexdigest("changed")
    gate = ExampleGate.compare(snapshot, current)
    refute gate["passed"]
    assert_equal [Digest::SHA256.hexdigest("corpus"), run["corpus_sha256"]],
                 gate.fetch("input_changes").fetch("plugin_specs.corpus_sha256")
  end

  def test_reference_crashes_are_independent_of_checkout_length
    record = { "cop" => "Style/Next", "id" => "example", "path" => "sample.rb", "valid" => false }
    rows = ["/short", "/" + "long" * 60].map do |root|
      error = "An error occurred while Style/Next cop was inspecting #{root}/sample.rb:1:0."
      Probes::Compare.classify(record.merge("error" => error), {})
    end
    assert_equal rows.first, rows.last
    assert VerifyExamples.invalid_reference?(rows.first)
  end

  def test_reference_changes_are_not_resolutions
    current = snapshot(failing: nil)
    refute ExampleGate.compare(snapshot(bucket: "rejected"), current)["passed"]
    current["runs"]["core_specs"]["cases"].first["expected_sha256"] = Digest::SHA256.hexdigest("changed")
    refute ExampleGate.compare(snapshot, current)["passed"]
    current = snapshot
    current["runs"]["plugin_specs"]["plugin_manifest"] = { "RSpec" => {} }
    current["runs"]["core_specs"]["reference_ruby"] = "changed"
    assert_equal %w[core_specs.reference_ruby plugin_specs.plugin_manifest],
                 ExampleGate.compare(snapshot, current)["input_changes"].keys.sort
  end

  def test_missing_corrected_file_is_an_actionable_mismatch
    current = snapshot
    current["runs"]["core_examples"]["cases"].last["actual_sha256"] = nil
    gate = ExampleGate.compare(snapshot, current)
    refute gate["passed"]
    assert_equal "key", gate["changes"].first.dig("after", "fixture")
  end

  def test_cli_distinguishes_strict_gate_and_harness_failures
    Dir.mktmpdir("example-gate-test-") do |dir|
      path = File.join(dir, "baseline.json")
      args = ["--core-specs", __FILE__, "--plugin-specs", dir, "--fuz-bin", RbConfig.ruby]
      File.write(path, JSON.generate(snapshot))
      capture_io do
        VerifyExamples.stub(:compare, ->(*) { snapshot.merge("all_matched" => false) }) do
          assert_equal 1, VerifyExamples.main(args.dup)
          assert_equal 0, VerifyExamples.main(args + ["--baseline", path])
        end
        VerifyExamples.stub(:compare, ->(*) { snapshot(failing: "two") }) do
          assert_equal 1, VerifyExamples.main(args + ["--baseline", path])
        end
        File.write(path, "{}")
        assert_equal 2, VerifyExamples.main(args + ["--baseline", path])
      end
    end
  end

  def test_bad_inventory_is_a_harness_error
    assert_raises(RuntimeError) { ExampleGate.compare(snapshot, snapshot(second: "one")) }
    assert_raises(KeyError) { ExampleGate.compare({}, snapshot) }
  end
end

class KnownDifferencesTest < Minitest::Test
  def result(*rows, cases: 3)
    exceptions = rows.map do |fixture, digest|
      { "kind" => "corrections", "cop" => "Style/Not", "fixture" => fixture, "bucket" => "mismatch",
        "actual_sha256" => digest, "reason" => "not recorded" }
    end
    { "runs" => { "core_specs" => { "exceptions" => exceptions, "cases" => Array.new(cases) } } }
  end

  def known(...)
    JSON.parse(KnownDifferences.dump(result(...)))
  end

  def test_only_the_listed_differences_pass
    listed = known(%w[one aa], %w[two bb])
    assert KnownDifferences.compare(listed, result(%w[two bb], %w[one aa]))["passed"]
    added = KnownDifferences.compare(listed, result(%w[one aa], %w[two bb], %w[three cc]))
    refute added["passed"]
    assert_equal ["three"], added["added"].map { |row| row["fixture"] }
    fixed = KnownDifferences.compare(listed, result(%w[one aa]))
    refute fixed["passed"]
    assert_equal ["two"], fixed["missing"].map { |row| row["fixture"] }
  end

  def test_changed_output_and_missing_cases_fail
    refute KnownDifferences.compare(known(%w[one aa]), result(%w[one ab]))["passed"]
    refute KnownDifferences.compare(known(%w[one aa]), result(%w[one aa], cases: 2))["passed"]
  end

  def test_reference_failures_are_not_differences
    current = result(%w[one aa])
    current.dig("runs", "core_specs", "exceptions").first["bucket"] = "invalid_reference"
    assert KnownDifferences.compare(known, current)["passed"]
  end

  def test_an_empty_list_is_valid
    assert KnownDifferences.compare(known, result)["passed"]
  end
end
