# frozen_string_literal: true

require "minitest/autorun"
require_relative "instruction_scaling"

class InstructionScalingTest < Minitest::Test
  def probe(doc)
    [RbConfig.ruby, "-e", "print ARGV.shift", JSON.generate(doc)]
  end

  def clean
    { files: [{ path: "sample.rb", offenses: [] }], summary: { inspected_file_count: 1, offense_count: 0 } }
  end

  def test_budget_checks_each_median_and_accepts_the_exact_limit
    report = lambda do |path, before, after|
      samples = { before: before, after: after }.transform_values do |counts|
        counts.map { |count| { instructions: count } }
      end
      { path: path, samples: samples }
    end
    rows = [report.call("at_limit.rb", [90, 110], [102, 108]),
            report.call("regression.rb", [100, 101, 99], [500, 106, 104]),
            report.call("faster.rb", [200], [100])]
    failures = InstructionScaling.regressions(rows, 5)
    assert_equal ["regression.rb increased retired instructions by 6.00% (budget 5%)"], failures
    assert_empty InstructionScaling.regressions(rows, 6)
  end

  def test_rejects_invalid_runs_and_duplicate_builds_before_timing
    bins = { before: RbConfig.ruby, after: RbConfig.ruby }
    [["unknown", [1], 1], ["branch", [0], 1], ["mixed", [1, 1], 1],
     ["mixed", [1], 0], ["mixed", [1], 1]].each do |shape, sizes, runs|
      assert_raises(RuntimeError) { InstructionScaling.run(bins, [shape], sizes, runs, "") }
    end
  end

  def test_rejects_partial_output_or_wrong_file_list
    [clean.merge(complete: false), clean.merge(skipped: { total: 1 }), clean.merge(files: [])].each do |doc|
      assert_raises(RuntimeError) { InstructionScaling.inspect_files(:fuz, probe(doc), Dir.pwd, ["sample.rb"]) }
    end
  end

  def test_requires_reference_findings_and_identical_output_before_measurement
    commands = { before: probe(clean), after: probe(clean.merge(extra: "changed")) }
    error = assert_raises(RuntimeError) { InstructionScaling.compare(commands, Dir.pwd, "sample.rb", [["missing"]], 1) }
    assert_match(/differs from RuboCop/, error.message)
    error = assert_raises(RuntimeError) { InstructionScaling.compare(commands, Dir.pwd, "sample.rb", [], 1) }
    assert_match(/reports differ/, error.message)
  end
end
