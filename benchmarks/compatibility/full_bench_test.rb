# frozen_string_literal: true

require "json"
require "minitest/autorun"
require_relative "full_diagnostics"

# The timer can record a sample only if every tool did the expected work.
class FullDiagnosticsTest < Minitest::Test
  PATHS = %w[clean.rb unicode.rb].freeze
  COP = "Lint/DuplicateHashKey"
  MESSAGE = "Duplicated key in hash literal."

  def report
    offense = { "cop_name" => COP, "message" => MESSAGE, "severity" => "warning",
                "corrected" => false, "correctable" => false,
                "location" => { "start_line" => 2, "start_column" => 10,
                                "last_line" => 2, "last_column" => 11, "length" => 2 } }
    { "files" => [{ "path" => "./unicode.rb", "offenses" => [offense] },
                  { "path" => "./clean.rb", "offenses" => [] }],
      "summary" => { "inspected_file_count" => 2, "offense_count" => 1 } }
  end

  def native
    { "metadata" => { "files_inspected" => 2, "offense_count" => 1 },
      "skipped" => { "total" => 0 },
      "offenses" => [{ "path" => "unicode.rb", "line" => 2, "column" => 9, "severity" => "W",
                       "cop_name" => COP, "message" => MESSAGE, "corrected" => false }] }
  end

  def validate(tool, input, code = 1)
    FullDiagnostics.validate(tool, JSON.generate(input), code, PATHS)
  end

  def compare(tool, candidate)
    FullDiagnostics.compare(validate(:rubocop, report), validate(tool, candidate), tool)
  end

  def test_normalizes_only_optional_name_and_path_prefixes_and_zero_based_columns
    sweep = report
    sweep["files"].first["offenses"].first["message"] = "#{COP}: #{MESSAGE}"
    assert compare(:sweep, sweep)[:match]
    assert compare(:nitrocop, native)[:match]
    shifted = native
    shifted["offenses"].first["column"] += 1
    refute compare(:nitrocop, shifted)[:match]
    wrong_message = native
    wrong_message["offenses"].first["message"] += "!"
    refute compare(:nitrocop, wrong_message)[:match]
  end

  def test_rejects_changed_end_range_severity_and_correctability
    %w[last_line last_column length].each do |field|
      candidate = report
      candidate["files"].first["offenses"].first["location"][field] += 1
      refute compare(:sweep, candidate)[:match], field
    end
    { "severity" => "weak", "correctable" => true }.each do |field, value|
      candidate = report
      candidate["files"].first["offenses"].first[field] = value
      refute compare(:sweep, candidate)[:match], field
    end
  end

  def test_preserves_multiplicity
    candidate = native
    candidate["offenses"] *= 3
    candidate["metadata"]["offense_count"] = 3
    diff = compare(:nitrocop, candidate)
    refute diff[:match]
    assert_equal({ COP => 2 }, diff.dig(:extra, :by_rule))
    assert_equal 0, diff.dig(:missing, :count)
  end

  def test_rejects_skips_incomplete_scans_inconsistent_manifests_and_statuses
    assert_raises(RuntimeError) { validate(:sweep, report.merge("complete" => false)) }
    assert_raises(RuntimeError) { validate(:sweep, report, 0) }
    assert_raises(RuntimeError) { validate(:sweep, report, 2) }
    bad_file = report
    bad_file["files"].last["path"] = "other.rb"
    assert_raises(RuntimeError) { validate(:sweep, bad_file) }
    bad_count = report
    bad_count["summary"]["offense_count"] = 0
    assert_raises(RuntimeError) { validate(:rubocop, bad_count) }
    assert_raises(RuntimeError) { validate(:nitrocop, native.merge("skipped" => { "total" => 2 })) }
    assert_raises(KeyError) { validate(:nitrocop, native.except("skipped")) }
    unknown = native
    unknown["offenses"].first["path"] = "unknown.rb"
    assert_raises(RuntimeError) { validate(:nitrocop, unknown) }
  end
end

require "tmpdir"
require_relative "measurement"

class MeasurementTest < Minitest::Test
  def test_full_sweep_comparison_includes_bytes_ignored_by_the_rubocop_schema
    outputs = {}
    Measurement.check_output!(outputs, 0, "pré")
    Measurement.check_output!(outputs, 0, "pré")
    assert_equal 4, outputs.fetch(0)[:bytes]
    Measurement.check_output!(outputs, 1, "prè")
    assert_raises(RuntimeError) { Measurement.check_output!(outputs, 0, "prè") }
    assert_raises(RuntimeError) { Measurement.check_output!(outputs, 1, "pré") }
    assert_equal [0, 1], outputs.keys
  end

  def test_every_order_runs_once_in_a_six_round_comparison
    names = %i[rubocop sweep nitrocop]
    assert_equal names.permutation.to_a, (1..6).map { |round| Measurement.order(names, round) }
    assert_equal names, Measurement.order(names, 0)
    assert_equal names, Measurement.order(names, 7)
  end

  def test_warm_result_identity_detects_atomic_replacement_even_at_the_same_size
    Dir.mktmpdir do |dir|
      a, b, tmp = %w[a b tmp].map { |name| File.join(dir, name) }
      File.write(a, "a")
      before = Measurement.fingerprints([a])
      assert_equal 0, Measurement.replacements(before, Measurement.fingerprints([a]))
      File.write(tmp, "b")
      File.rename(tmp, a)
      assert_equal 1, Measurement.replacements(before, Measurement.fingerprints([a]))
      File.write(b, "c")
      assert_equal 2, Measurement.replacements(before, Measurement.fingerprints([a, b]))
      assert_raises(RuntimeError) { Measurement.replacements(before, Measurement.fingerprints([b])) }
    end
  end
end
