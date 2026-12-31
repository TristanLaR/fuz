# frozen_string_literal: true

require "minitest/autorun"
require_relative "encoding_matrix"

class EncodingMatrixTest < Minitest::Test
  def test_byte_and_completion_changes_fail_even_when_exit_codes_match
    ref = { exit: 0, complete: true, hex: "e9" }
    assert_equal %i[complete hex], EncodingMatrix.differences(ref, ref.merge(complete: false, hex: "c3a9"))
    assert_empty EncodingMatrix.differences(ref, ref.merge(stderr: "different paths"))
  end

  def test_default_writer_must_preserve_data_even_if_reference_rewrites_it
    source = EncodingMatrix::CASES.fetch(:data_crlf)
    bytes = source.gsub("\r\n", "\n")
    ref = { exit: 0, files: [["sample.rb", []]], hex: bytes.unpack1("H*") }
    expected = EncodingMatrix.default_result(:data_crlf, "-A", ref)
    assert_equal [:hex], EncodingMatrix.differences(expected, ref)
    assert_equal [:changed_data], EncodingMatrix.risks(source, "-A", ref, ref, bytes)
    assert_empty EncodingMatrix.risks(source, "-A", ref, expected, [expected[:hex]].pack("H*"))
  end

  def test_read_errors_cannot_turn_into_clean_or_partial_writes
    ref = { exit: 2, files: [], hex: "ab" }
    result = { exit: 0, files: [] }
    assert_equal %i[false_clean unreported write_on_check write_on_reference_error unexpected_write],
                 EncodingMatrix.risks("\xAB".b, nil, ref, result, "")
  end
end
