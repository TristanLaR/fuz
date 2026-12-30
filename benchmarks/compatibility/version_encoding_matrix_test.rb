# frozen_string_literal: true

require "minitest/autorun"
require_relative "version_matrix"
require_relative "encoding_matrix"

class VersionEncodingMatrixTest < Minitest::Test
  def guard(matrix, input)
    result = nil
    capture_io { result = matrix.guard(input) }
    result
  end

  def version_row(source, version)
    modes = %i[syntax lint rubocop_syntax rubocop_lint check]
    results = modes.to_h { |mode| [VersionMatrix::ROW_KEYS.fetch(mode, mode), VersionMatrix.offenses(source, version, mode)] }
    { version:, name: "case", source:, reference: [], failures: [],
      differences: modes.to_h { |mode| [mode, ["false_rejection"]] } }.merge(results)
  end

  def test_version_guard_accepts_known_and_resolved_mismatches
    rows = VersionMatrix::KNOWN.keys.product(VersionMatrix::KNOWN_VERSIONS).map { |args| version_row(*args) }
    assert guard(VersionMatrix, rows)
    partial = rows.first
    partial[:differences].delete(:lint)
    partial[:lint_syntax] = []
    assert guard(VersionMatrix, [partial])
    assert guard(VersionMatrix, [])
  end

  def test_version_guard_rejects_everything_else
    row = version_row("retry\n", "3.2")
    offense = row[:fuz].first
    changes = [{ version: "3.3" }, { source: "retry" }, { failures: ["syntax_exit"] },
               { reference: row[:fuz] }, { fuz: [] }, { check: nil }, { fuz: [offense, offense] },
               { differences: { syntax: ["false_clean"] } },
               { rubocop_lint: [offense.merge("location" => offense["location"].merge("column" => 2))] }]
    changes.each { |change| refute guard(VersionMatrix, [row.merge(change)]), change.inspect }
  end

  def encoding_rows
    EncodingMatrix::KNOWN.flat_map do |name, known|
      known[:modes].map do |mode|
        code = name == :incompatible ? 2 : 0
        { name:, mode:, differences: known[:ref].keys, risks: [],
          ref: known[:ref].merge(exit: code), fuz: known[:fuz].merge(exit: code) }
      end
    end
  end

  def test_encoding_guard_accepts_known_and_resolved_mismatches
    assert_equal 7, encoding_rows.size
    assert guard(EncodingMatrix, encoding_rows)
    assert guard(EncodingMatrix, [])
  end

  def test_encoding_guard_rejects_everything_else
    encoding_rows.each do |row|
      key = row[:differences].last
      changes = [{ name: :unicode }, { mode: "other" }, { risks: [:false_clean] }, { risks: [:changed_data] },
                 { differences: row[:differences] + [:exit] }, { differences: [] },
                 { ref: row[:ref].merge(exit: nil), fuz: row[:fuz].merge(exit: nil) },
                 { ref: row[:ref].merge(key => "changed") }, { fuz: row[:fuz].merge(key => "changed") }]
      changes.each { |change| refute guard(EncodingMatrix, [row.merge(change)]), change.inspect }
    end
  end
end
