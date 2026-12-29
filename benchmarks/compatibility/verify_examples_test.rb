# frozen_string_literal: true

require "minitest/autorun"
require_relative "verify_examples"

class VerifyExamplesTest < Minitest::Test
  def report
    row = { "cop" => "Lint/DuplicateHashKey", "fixture" => "key", "bucket" => "match" }
    { "schema" => 1, "config_mode" => "generated", "oracle" => { "filtered" => false },
      "selection" => { "only" => [], "dept" => [] },
      "results" => [row], "fix_results" => [row.dup],
      "summary" => { "fixtures" => 1, "buckets" => { "match" => 1, "rejected" => 0 } },
      "fixes" => { "summary" => { "applicable_fixtures" => 1, "buckets" => { "match" => 1 } } } }
  end

  def test_totals_treat_bad_sweep_output_and_unsupported_as_comparable
    document = report
    row = document["results"].first
    document["results"] += [
      row.merge("bucket" => "invalid", "reason" => "invalid Sweep report"),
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
