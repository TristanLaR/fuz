# frozen_string_literal: true

# HERE="$PWD/benchmarks/duplicate_hash_key"; . "$HERE/_env.sh"
# bundle exec ruby benchmarks/compatibility/multibyte_matrix.rb
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected Ruby 3.4.3 and RuboCop 1.93.0" unless RUBY_VERSION == "3.4.3" && RuboCop::Version::STRING == "1.93.0"
ENV.delete("RUBOCOP_OPTS")
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN", "./sweep")), "rubocop", "--no-cache"]
REFERENCE = [RbConfig.ruby, Gem.bin_path("rubocop", "rubocop", "1.93.0"),
             "--no-server", "--no-parallel", "--cache", "false"]
COPS = "Lint/Syntax,Lint/DuplicateHashKey,Layout/TrailingWhitespace"
GROUPS = {
  "表東京" => %w[Shift_JIS Windows-31J CP932 SJIS SJIS-DoCoMo SJIS-KDDI SJIS-SoftBank],
  "東京" => %w[eucJP-ms CP51932 EUC-JIS-2004],
  "丂東京" => %w[EUC-JP eucJP],
  "汉字" => %w[GB2312 GBK CP936],
  "😀汉字" => %w[GB18030],
  "漢字" => %w[Big5 Big5-HKSCS Big5-UAO CP950 CP951 GB12345],
  "서울" => %w[EUC-KR CP949]
}

def run(command, paths, flag = nil)
  out, err, status = Open3.capture3(*command, "--config", ".rubocop.yml", "--format", "json",
                                    "--only", COPS, *flag, *paths, binmode: true)
  report = JSON.parse(out)
  files = report.fetch("files").to_h do |file|
    [File.basename(file.fetch("path")), file.fetch("offenses").map { |o| o.except("correction") }]
  end
  [status.exitstatus, files]
rescue JSON::ParserError, KeyError => e
  abort "#{command.first} failed (#{status.inspect}): #{e.message.b.byteslice(0, 160)} #{err.byteslice(0, 300)}"
end

valid = {}
invalid = {}
with_data = {}
GROUPS.each do |word, names|
  names.each do |name|
    encoded = word.encode(name)
    raise "Cannot round-trip #{name}" unless encoded.encode("UTF-8") == word
    raise "Missing trail byte" if name == "Shift_JIS" && encoded.getbyte(1) != 0x5c
    header = "# encoding: #{name}\n".b
    valid["#{name}.rb"] = header + "p [{ text: '#{word}', key: 1, key: 2 }]  \n".encode(name).b
    invalid["#{name}_invalid.rb"] = header + "p '\xFF'  \n".b
    lead = encoded.b.byteslice(0, 1)
    invalid["#{name}_truncated.rb"] = header + "p 1  \n# ".b + lead
    invalid["#{name}_continuation.rb"] = header + "p 1  \n# ".b + lead + " ".b
    invalid["#{name}_data.rb"] = header + "p 1  \n__END__\n\xFF\x00  \n".b
    with_data["data_#{name}.rb"] = valid.fetch("#{name}.rb") + "__END__\n".b + encoded.b + "\x00  \r\n".b
  end
end
invalid["gb_incomplete.rb"] = "# encoding: GB18030\n# \x94\x39\xfc".b
invalid["gb_hole.rb"] = "# encoding: GB18030\n# \x84\x31\xa5\x30".b
invalid["euc_incomplete.rb"] = "# encoding: EUC-JP\n# \x8f\xb0".b
diffs = []
batches = {}
Dir.mktmpdir("sweep-multibyte-") do |dir|
  Dir.chdir(dir) do
    File.write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    { valid:, malformed: invalid }.each do |group, sources|
      sources.each { |path, bytes| File.binwrite(path, bytes) }
      ref_exit, ref = run(REFERENCE, sources.keys)
      sweep_exit, actual = run(SWEEP, sources.keys)
      batches[group] = { files: sources.size, reference_exit: ref_exit, sweep_exit: sweep_exit,
                         reference_cops: ref.values.flatten.map { |o| o["cop_name"] }.tally }
      if ref_exit != sweep_exit || ![0, 1].include?(ref_exit)
        diffs << { group:, mode: "exit", ref_exit:, sweep_exit: }
      end
      sources.each do |path, bytes|
        unless ref[path] && ref[path] == actual[path]
          diffs << { path:, mode: "diagnostics", reference: ref[path], sweep: actual[path] }
        end
        diffs << { path:, mode: "check_write" } unless File.binread(path) == bytes
      end
    end

    # Sweep validates the entire input before committing any file in a
    # correction batch. Even a bad byte in DATA must block the whole write.
    inputs = valid.merge(with_data)
    %w[-a -A].each do |flag|
      mixed = inputs.merge(invalid)
      mixed.each { |path, bytes| File.binwrite(path, bytes) }
      blocked_exit, reports = run(SWEEP, mixed.keys, flag)
      diffs << { mode: flag, blocked_exit: } unless blocked_exit == 2
      mixed.each do |path, bytes|
        diffs << { path:, mode: flag, issue: "partial_write" } unless File.binread(path) == bytes
        diffs << { path:, mode: flag, issue: "missing_report" } unless reports[path]
      end
      batches[flag] = { valid: inputs.size, withheld: mixed.size, blocked_exit: }

      # A valid batch should lose exactly two ASCII spaces per file.
      # Checking it twice also guards against re-encoding already-fixed files.
      inputs.each { |path, bytes| File.binwrite(path, bytes) }
      previous = {}
      2.times do |pass|
        code, files = run(SWEEP, inputs.keys, flag)
        diffs << { mode: flag, pass:, exit: code } unless code == 1
        inputs.each do |path, bytes|
          expected = bytes.sub(/  \n/, "\n")
          actual = File.binread(path)
          issues = []
          issues << "missing_report" unless files[path]
          issues << "unexpected_bytes" unless actual == expected
          issues << "not_idempotent" if pass == 1 && previous[path] != actual
          previous[path] = actual
          next if issues.empty?

          diffs << { path:, mode: flag, pass:, issues:, expected: expected.unpack1("H*"), actual: actual.unpack1("H*") }
        end
      end
    end
  end
end
puts JSON.generate(batches:, differences: diffs.size, cases: diffs)
exit(diffs.empty? ? 0 : 1)
