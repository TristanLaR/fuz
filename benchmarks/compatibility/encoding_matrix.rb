# frozen_string_literal: true

# Source benchmarks/duplicate_hash_key/_env.sh with HERE set to its directory.
# FUZ_BIN=/absolute/path/fuz bundle exec ruby benchmarks/compatibility/encoding_matrix.rb > report.json
# --guard exits 0 when every remaining mismatch is listed in KNOWN. The report still includes them.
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
  WRITES = %w[-a -A].freeze
  # Exact values of every differing field, by case.
  KNOWN = {
    # RuboCop raises and omits the file. Fuz reports it as incomplete.
    incompatible: {
      modes: ["check", *WRITES], ref: { complete: true, files: [] },
      fuz: { complete: false, files: [["sample.rb", [{
        "severity" => "error", "message" => "Unsupported Ruby source encoding: UTF-16LE.",
        "cop_name" => "EncodingError", "corrected" => false, "correctable" => false,
        "location" => { "start_line" => 1, "start_column" => 1, "last_line" => 1, "last_column" => 1,
                        "length" => 0, "line" => 1, "column" => 1 }
      }]]] }
    },
    # RuboCop writes UTF-8 despite the declaration. Fuz keeps the declared encoding.
    latin1: { modes: WRITES, ref: { hex: "# coding: ISO-8859-1\np ['caf\u00E9', 2]\n".unpack1("H*") },
              fuz: { hex: "# coding: ISO-8859-1\np ['caf\xE9', 2]\n".unpack1("H*") } },
    # RuboCop rewrites line endings after __END__. Fuz keeps those bytes.
    data_crlf: { modes: WRITES, ref: { hex: "p [1, 2]\n__END__\nraw  \n\n".unpack1("H*") },
                 fuz: { hex: "p [1, 2]\n__END__\r\nraw  \r\n\r\n".unpack1("H*") } }
  }.freeze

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

  def compare(name, flag)
    source = CASES.fetch(name)
    ref, expected = run(REFERENCE, source, flag)
    fuz, actual = run(FUZ, source, flag)
    differences = (ref.keys | fuz.keys).reject { |key| key == :stderr || ref[key] == fuz[key] }
    risks = []
    risks << :process_failure if [fuz, ref].any? { |r| r[:signal] || ![0, 1, 2].include?(r[:exit]) }
    risks << :false_clean if fuz[:exit] == 0 && ref[:exit] != 0
    risks << :unreported if !fuz[:files] || fuz[:files].size != 1
    if actual != source
      risks << :write_on_check unless flag
      risks << :write_on_reference_error if ![0, 1].include?(ref[:exit])
      risks << :lost_bom if source.start_with?(BOM.b) && !actual.start_with?(BOM.b)
      data = source[/^__END__\r?\n.*/m]
      risks << :changed_data if data && !actual.end_with?(data)
      risks << :unexpected_write if expected == source
    end
    { name:, mode: flag || "check", differences:, risks:, input_hex: source.unpack1("H*"), ref:, fuz: }
  end

  def known?(row)
    known = KNOWN[row[:name]]
    return false unless known && row[:risks].empty? && known[:modes].include?(row[:mode])

    code = row[:name] == :incompatible ? 2 : 0
    %i[ref fuz].all? do |tool|
      row[tool][:signal].nil? && row[tool][:exit] == code && row[tool].slice(*row[:differences]) == known[tool]
    end
  end

  def guard(failures)
    known, unexpected = failures.partition { |row| known?(row) }
    warn JSON.generate(guard: { known: known.size, unexpected: unexpected.map { |row| row.slice(:name, :mode, :differences, :risks) } })
    unexpected.empty?
  end
end

if $PROGRAM_NAME == __FILE__
  guard = ARGV.delete("--guard")
  abort "Usage: encoding_matrix.rb [--guard]" unless ARGV.empty?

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
  failures = rows.reject { |row| row[:differences].empty? && row[:risks].empty? }
  puts JSON.generate(total: rows.size, failures: failures.size, cops: EncodingMatrix::COPS, rows:)
  exit(guard ? EncodingMatrix.guard(failures) : failures.empty?)
end
