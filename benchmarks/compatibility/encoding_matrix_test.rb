# frozen_string_literal: true

require "minitest/autorun"
require_relative "encoding_matrix"

class EncodingMatrixTest < Minitest::Test
  def test_byte_and_completion_changes_fail_even_when_exit_codes_match
    ref = { exit: 0, complete: true, hex: "e9" }
    assert_equal %i[complete hex], EncodingMatrix.differences(ref, ref.merge(complete: false, hex: "c3a9"))
    assert_empty EncodingMatrix.differences(ref, ref.merge(stderr: "different paths"))
  end

  def test_writer_must_preserve_data_even_if_reference_rewrites_it
    source = EncodingMatrix::CASES.fetch(:data_crlf)
    bytes = source.gsub("\r\n", "\n")
    ref = { exit: 0, files: [["sample.rb", []]], hex: bytes.unpack1("H*") }
    expected = EncodingMatrix.expected_result(:data_crlf, "-A", ref)
    assert_equal [:hex], EncodingMatrix.differences(expected, ref)
    assert_equal [:changed_data], EncodingMatrix.risks(source, "-A", ref, ref, bytes)
    assert_empty EncodingMatrix.risks(source, "-A", ref, expected, [expected[:hex]].pack("H*"))
  end

  def test_latin1_corrections_must_keep_the_declared_encoding
    source = EncodingMatrix::CASES.fetch(:latin1)
    fixed = source.sub(",2]  ", ", 2]")
    utf8 = fixed.dup.force_encoding("ISO-8859-1").encode("UTF-8")
    ref = { exit: 0, hex: utf8.unpack1("H*") }
    %w[-a -A].each do |flag|
      expected = EncodingMatrix.expected_result(:latin1, flag, ref)
      assert_equal fixed, [expected.fetch(:hex)].pack("H*")
      assert_equal [:hex], EncodingMatrix.differences(expected, ref)
    end
  end

  def test_incompatible_file_must_appear_in_an_incomplete_report
    ref = { exit: 2, complete: true, files: [] }
    expected = EncodingMatrix.expected_result(:incompatible, nil, ref)
    assert_equal false, expected.fetch(:complete)
    assert_equal "EncodingError", expected.dig(:files, 0, 1, 0, "cop_name")
    assert_equal %i[complete files], EncodingMatrix.differences(expected, ref)
  end

  def test_read_errors_cannot_turn_into_clean_or_partial_writes
    ref = { exit: 2, files: [], hex: "ab" }
    result = { exit: 0, files: [] }
    assert_equal %i[false_clean unreported write_on_check write_on_reference_error unexpected_write],
                 EncodingMatrix.risks("\xAB".b, nil, ref, result, "")
  end
end
