# frozen_string_literal: true

# Exercise the compiled reader and writer independently of the table generator.
# Compare the source-encoded --diff additions and the restored disk bytes.
require "open3"
require "tmpdir"

abort "Expected Ruby 3.4.3" unless RUBY_VERSION == "3.4.3"
BINARY = File.realpath(ENV.fetch("FUZ_BIN", "./fuz"))
ENCODINGS = %w[
  Windows-31J Shift_JIS EUC-JP eucJP-ms CP51932 EUC-JIS-2004
  GB2312 GBK GB18030 Big5 Big5-HKSCS CP950 CP951 Big5-UAO
  EUC-KR CP949 GB12345 SJIS-DoCoMo SJIS-KDDI SJIS-SoftBank
].freeze

def candidates(encoding)
  (128..255).each { |byte| yield byte.chr }
  (0x8000..0xffff).each { |pair| yield [pair].pack("n") }
  return unless %w[EUC-JP eucJP-ms EUC-JIS-2004].include?(encoding.name)

  (161..254).each do |a|
    (161..254).each { |b| yield [143, a, b].pack("C3") }
  end
end

def repertoire(encoding)
  # GB18030 encodes every Unicode scalar, including the supplementary planes.
  return [*(128...0xd800), *(0xe000..0x10ffff)].pack("U*") if encoding == Encoding::GB18030

  result = +""
  candidates(encoding) do |source|
    source.force_encoding(encoding)
    next unless source.valid_encoding? && source.length == 1

    decoded = source.encode("UTF-8")
    next if decoded.size != 1 || decoded.ascii_only? || decoded.encode(encoding) != source

    result << decoded
  rescue EncodingError
    next
  end
  result
end

def invoke(mode)
  out, err, status = Open3.capture3({ "PATH" => "" }, BINARY, "check", mode, "--only",
                                    "Layout/TrailingWhitespace", "code.rb", binmode: true,
                                    unsetenv_others: true)
  abort "#{mode}: #{status.inspect} #{err.byteslice(0, 300)} #{out.byteslice(0, 250)}" unless status.exitstatus == (mode == "--diff" ? 1 : 0)
  out
end

$stdout.sync = true
counts = {}
Dir.mktmpdir("fuz-repertoire-") do |directory|
  Dir.chdir(directory) do
    ENCODINGS.each do |name|
      encoding = Encoding.find(name)
      text = repertoire(encoding)
      abort "Empty repertoire for #{name}" if text.empty?

      # Every line is a comment. The sentinel keeps an encoded whitespace
      # scalar at the end of a chunk distinct from the intentional offense.
      header = "# coding: #{name}\n"
      text.each_codepoint.each_slice(65_536) do |chunk|
        lines = chunk.each_slice(512).map { |cps| "# #{cps.pack('U*')}!" }
        original = (header + lines.join("  \n") + "  \n").encode(encoding).b
        expected = (header + lines.join("\n") + "\n").encode(encoding).b
        File.binwrite("code.rb", original)
        additions = invoke("--diff").lines.grep(/\A\+# /n).map { |line| line.byteslice(1..).chomp }
        abort "Patch bytes differ for #{name} near #{chunk.first}" unless additions == lines.map { |line| line.encode(encoding).b }
        abort "Preview wrote to #{name}" unless File.binread("code.rb") == original
        invoke("--fix")
        abort "Encoded bytes differ for #{name} near #{chunk.first}" unless File.binread("code.rb") == expected
      end
      counts[name] = text.length
      puts "#{name} #{text.length}"
    end
  end
end
puts "#{counts.size} encodings, #{counts.values.sum} reversible non-ASCII mappings"
