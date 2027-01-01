# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class FuzMultibyteTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  COP = "Lint/DuplicateHashKey"
  LAYOUT = %w[--only Layout/SpaceAfterComma,Layout/TrailingWhitespace].freeze

  def setup
    @dir = Dir.mktmpdir("fuz-multibyte-")
    @exe = File.join(@dir, "fuz")
    FileUtils.cp(BINARY, @exe)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def invoke(expected, *args, input: "")
    out, err, status = Open3.capture3({ "PATH" => "" }, @exe, *args, chdir: @dir,
                                      unsetenv_others: true, stdin_data: input, binmode: true)
    assert_equal expected, status.exitstatus, "fuz #{args.inspect}\n#{out}\n#{err}"
    out
  end

  # 表 ends in 0x5c, 丂 uses JIS X 0212, and 😀 requires four GB18030 bytes.
  { "Shift_JIS" => "表", "Windows-31J" => "①表", "EUC-JP" => "日丂",
    "GBK" => "中文", "GB18030" => "😀", "Big5" => "中文",
    "EUC-KR" => "한", "CP949" => "힣" }.each do |name, text|
    header = "#!/usr/bin/ruby\n# -*- coding: #{name} -*-\n"
    define_method("test_columns_#{name}") do
      prefix = "{ '#{text}' => 1, timeout: 5, "
      source = "#{header}#{prefix}timeout: 30 }\n".encode(name)
      assert_equal text, text.encode(name).encode("UTF-8")
      File.binwrite(File.join(@dir, "edit.rb"), source)
      doc = JSON.parse(invoke(1, "check", "--only", COP, "-f", "json", "edit.rb"))
      assert doc.fetch("complete")
      assert_equal [COP], doc.fetch("diagnostics").map { |d| d.fetch("code") }
      finding = doc["diagnostics"].first
      assert_equal [3, prefix.size + 1], finding.fetch("start").values_at("line", "column")
      assert_equal [3, prefix.size + 8], finding.fetch("end").values_at("line", "column")
    end

    define_method("test_fix_#{name}") do
      source = "#{header}p ['#{text}',2]  \n__END__\n#{text}  \x00\r\n".encode(name).b
      fixed = source.sub(",2]  ", ", 2]")
      path = File.join(@dir, "edit.rb")
      File.binwrite(path, source)
      assert_equal fixed, invoke(0, "check", "-a", *LAYOUT, "--stdin", "edit.rb", input: source)
      assert_equal source, File.binread(path)
      invoke(0, "check", "-a", *LAYOUT, "edit.rb")
      assert_equal fixed, File.binread(path)
      invoke(0, "check", *LAYOUT, "edit.rb")
    end
  end

  { "Shift_JIS" => "\x95", "EUC-JP" => "\x8f\xb0", "GB18030" => "\x94\x39\xfc",
    "Windows-31J" => "\x87\x90" }.each do |name, tail|
    define_method("test_reject_#{name}") do
      bytes = tail.b.force_encoding(name)
      if name == "Windows-31J"
        assert_equal "\x81\xe0".b, bytes.encode("UTF-8").encode(name).b
      else
        refute bytes.valid_encoding?
      end
      bad = "# coding: #{name}\np 1  \n__END__\n".b + tail.b
      files = { "good.rb" => "puts 1  \n", "bad.rb" => bad }
      files.each { |path, data| File.binwrite(File.join(@dir, path), data) }
      doc = JSON.parse(invoke(2, "check", *LAYOUT, "-f", "json", "bad.rb"))
      refute doc.fetch("complete")
      assert_equal "EncodingError", doc.dig("diagnostics", 0, "code")
      invoke(2, "rubocop", "-A", "-P", *LAYOUT, *files.keys)
      assert_equal bad, File.binread(File.join(@dir, "bad.rb"))
      assert_equal "puts 1\n", File.binread(File.join(@dir, "good.rb"))
    end
  end
end
