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

  def test_rejects_invalid_runs_and_duplicate_builds_before_timing
    bins = { before: RbConfig.ruby, after: RbConfig.ruby }
    [["unknown", [1], 1], ["branch", [0], 1], ["mixed", [1, 1], 1],
     ["mixed", [1], 0], ["mixed", [1], 1]].each do |shape, sizes, runs|
      assert_raises(RuntimeError) { InstructionScaling.run(bins, [shape], sizes, runs, "") }
    end
  end

  def test_rejects_partial_output_or_wrong_file_list
    [clean.merge(complete: false), clean.merge(skipped: { total: 1 }), clean.merge(files: [])].each do |doc|
      assert_raises(RuntimeError) { InstructionScaling.inspect_files(:sweep, probe(doc), Dir.pwd, ["sample.rb"]) }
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
