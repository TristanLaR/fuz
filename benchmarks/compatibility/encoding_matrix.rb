# frozen_string_literal: true

# Source benchmarks/duplicate_hash_key/_env.sh with HERE set to its directory.
# FUZ_BIN=/absolute/path/fuz bundle exec ruby benchmarks/compatibility/encoding_matrix.rb > report.json
# Compare exact RuboCop output and independently check safe default writes.
require "json"
require "open3"
require "tmpdir"

module EncodingMatrix
  COPS = "Lint/Syntax,Layout/SpaceAfterComma,Layout/TrailingWhitespace,Layout/TrailingEmptyLines"
  BOM = "\uFEFF"
  TEXT = "p ['café東京🦊e\u0301',2]  \n"
  LINE = "p [1,2]  \n"
  CASES = {
    control: "p [1, 2]\n", unicode: TEXT, bom: BOM + LINE, bom_unicode: BOM + TEXT,
    bom_magic: BOM + "# encoding: UTF-8\r\n" + TEXT.chomp + "\r\n",
    magic: "# -*- coding: utf-8 -*-\n" + TEXT,
    shebang: "#!/usr/bin/env ruby\n# coding=utf-8\n" + TEXT,
    unknown_clean: "# encoding: bogus\np 1\n", unknown: "# encoding: bogus\n" + LINE,
    late: "# comment\n# encoding: bogus\n" + LINE,
    incompatible: "# encoding: UTF-16LE\n" + LINE,
    ascii: "# encoding: US-ASCII\n" + TEXT,
    latin1: "# coding: ISO-8859-1\np ['caf\xE9',2]  \n",
    binary: "# encoding: ASCII-8BIT\np ['\xFF',2]\n",
    invalid: "p '\xFF'\n", truncated: "# encoding: UTF-8\np [1,2]\n# \xE2\x82",
    crlf: LINE.chomp + "\r\n" + TEXT.chomp + "\r\n",
    mixed: "p [1,2]\r\np [3,4]\np [5,6]\r\n",
    bare_cr: "p [1,2]\rp [3,4]\r", missing: TEXT.chomp,
    extra: "p 1\r\n\r\n", empty: "", bom_only: BOM,
    data: LINE + "__END__\np [3,4]  \nraw  ",
    data_crlf: "p [1,2]\r\n__END__\r\nraw  \r\n\r\n",
    data_binary: LINE + "__END__\n\xFF\x00  \n"
  }.transform_values(&:b).freeze
  module_function

  def run(command, source, flag)
    File.binwrite("sample.rb", source)
    out, err, status = Open3.capture3(*command, "--config", ".rubocop.yml", "--format", "json",
                                      "--only", COPS, *flag, "sample.rb", binmode: true)
    bytes = File.binread("sample.rb")
    result = { exit: status.exitstatus, signal: status.termsig, hex: bytes.unpack1("H*") }
    begin
      report = JSON.parse(out)
      result[:complete] = report.fetch("complete", true)
      result[:files] = report.fetch("files").map do |file|
        [file.fetch("path"), file.fetch("offenses").map { |o| o.except("correction") }]
      end
    rescue JSON::ParserError
      result[:stdout_hex] = out.unpack1("H*")
    end
    result[:stderr] = err.force_encoding("UTF-8").scrub.lines.first(3).join unless err.empty?
    [result, bytes]
  end

  def differences(ref, actual)
    (ref.keys | actual.keys).reject { |key| key == :stderr || ref[key] == actual[key] }
  end

  def risks(source, flag, ref, result, bytes)
    problems = []
    problems << :process_failure if [ref, result].any? { |r| r[:signal] || ![0, 1, 2].include?(r[:exit]) }
    problems << :false_clean if result[:exit] == 0 && ref[:exit] != 0
    problems << :unreported unless result[:files]&.size == 1
    return problems if bytes == source

    problems << :write_on_check unless flag
    problems << :write_on_reference_error unless [0, 1].include?(ref[:exit])
    problems << :lost_bom if source.start_with?(BOM.b) && !bytes.start_with?(BOM.b)
    data = source[/^__END__\r?\n.*/m]
    problems << :changed_data if data && !bytes.end_with?(data)
    problems << :unexpected_write if ref[:hex] == source.unpack1("H*")
    problems
  end

  # The default writer must retain the original encoding and DATA bytes.
  # Assert those bytes directly even if both executables change together.
  def default_result(name, flag, ref)
    case name
    when :incompatible
      error = { "severity" => "error", "message" => "Unsupported Ruby source encoding: UTF-16LE.",
                "cop_name" => "EncodingError", "corrected" => false, "correctable" => false,
                "location" => { "start_line" => 1, "start_column" => 1, "last_line" => 1, "last_column" => 1,
                                "length" => 0, "line" => 1, "column" => 1 } }
      ref.merge(exit: 2, complete: false, files: [["sample.rb", [error]]])
    when :latin1
      flag ? ref.merge(hex: "# coding: ISO-8859-1\np ['caf\xE9', 2]\n".unpack1("H*")) : ref
    when :data_crlf
      flag ? ref.merge(hex: "p [1, 2]\n__END__\r\nraw  \r\n\r\n".unpack1("H*")) : ref
    else
      ref
    end
  end

  def compare(name, flag)
    source = CASES.fetch(name)
    ref, = run(REFERENCE, source, flag)
    fuz, = run([*FUZ, "--rubocop-encoding"], source, flag)
    safe, bytes = run(FUZ, source, flag)
    { name:, mode: flag || "check", differences: differences(ref, fuz),
      default_differences: differences(default_result(name, flag, ref), safe),
      risks: risks(source, flag, ref, safe, bytes), input_hex: source.unpack1("H*"), ref:, fuz:, safe: }
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: encoding_matrix.rb" unless ARGV.empty?

  require "rubocop"
  abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"

  module EncodingMatrix
    FUZ = [File.realpath(ENV.fetch("FUZ_BIN")), "rubocop", "--no-cache"].freeze
    REFERENCE = [RbConfig.ruby, Gem.bin_path("rubocop", "rubocop", "1.93.0"),
                 "--no-server", "--no-parallel", "--cache", "false"].freeze
  end

  ENV.delete("RUBOCOP_OPTS")
  rows = Dir.mktmpdir("fuz-encoding-") do |dir|
    Dir.chdir(dir) do
      # RuboCop 1.93.0 has no --isolated. Give both tools the same standalone config.
      File.write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
      EncodingMatrix::CASES.keys.product([nil, "-a", "-A"]).map { |name, flag| EncodingMatrix.compare(name, flag) }
    end
  end
  failures = rows.reject { |row| row[:differences].empty? && row[:default_differences].empty? && row[:risks].empty? }
  puts JSON.generate(total: rows.size, failures: failures.size, cops: EncodingMatrix::COPS, rows:)
  exit failures.empty?
end
