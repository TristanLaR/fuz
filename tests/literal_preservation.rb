# frozen_string_literal: true

# Formatting and safe corrections must not change the value of a literal.
# Every snippet is authored here and evaluated before and after correction
# through the CLI, the MCP server and both language servers.
require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "timeout"
require "tmpdir"

class FuzLiteralPreservationTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  TRAILING = "Layout/TrailingWhitespace"
  HEREDOC = "Layout/HeredocIndentation"
  EMPTY_LINES = "Layout/EmptyLines"
  # Ruby 3.4 can also run the parser of earlier versions.
  PARSERS = RUBY_VERSION >= "3.4" ? [[], ["--parser=parse.y"]] : [[]]

  def setup
    @dir = File.realpath(Dir.mktmpdir("fuz-literals-"))
    @path = File.join(@dir, "sample.rb")
    File.write(File.join(@dir, ".rubocop.yml"),
               "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n  SuggestExtensions: false\n")
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def value(source)
    PARSERS.map do |flags|
      out, err, status = Open3.capture3(RbConfig.ruby, "--disable=gems", "-W0", *flags, "-", chdir: @dir,
                                        stdin_data: source)
      assert status.success?, "Ruby failed on:\n#{source}\n#{err}"
      out
    end
  end

  def correct(source, *args)
    File.binwrite(@path, source)
    out, err, status = Open3.capture3(BINARY, *args, "--no-cache", "sample.rb", chdir: @dir)
    assert_includes [0, 1], status.exitstatus, "#{out}\n#{err}"
    File.binread(@path).force_encoding(Encoding::UTF_8)
  end

  def assert_stable(source, *args)
    fixed = correct(source, *args)
    assert_equal value(source), value(fixed), "#{args.join(' ')} changed a value:\n#{fixed}"
    assert_equal fixed, correct(fixed, *args), "A second pass must change nothing"
    fixed
  end

  # Values are compared before text, so a failure shows the damage first.
  def assert_correction(source, expected, cop: TRAILING)
    [%w[check --fix], %w[rubocop -a], %w[fmt]].each do |command|
      assert_equal expected, assert_stable(source, *command, "--only", cop)
    end
    # Other layout rules may move the surrounding code.
    assert_stable(source, "fmt")
  end

  def test_numeric_literal_prefix_preserves_values
    source = "p [0XDEAD, 0X1e2, -0XDE_AD, 0d010, +0D008, -0d000, 0D0_0, 0d0_01_2, 0D123, 0B101, 012]\n"
    expected = "p [0xDEAD, 0x1e2, -0xDE_AD, 10, +8, -0, 0, 1_2, 123, 0b101, 0o12]\n"
    [%w[check --fix], %w[rubocop -A]].each do |command|
      assert_equal expected, assert_stable(source, *command, "--only", "Style/NumericLiteralPrefix")
      fixed = assert_stable(source, *command)
      assert_includes fixed, "0xDEAD"
    end
  end

  def test_numeric_literal_prefix_before_keywords
    source = "p((0d0or 1), (0d00or 2))\nwhile 0d0do break end\n"
    expected = "p((0 or 1), (0 or 2))\nwhile 0 do break end\n"
    assert_equal expected, assert_stable(source, "check", "--fix", "--only", "Style/NumericLiteralPrefix")
  end

  def test_numeric_literal_prefix_quick_fixes
    text = +"p [0XDEAD, 0X1e2, -0d010, (0d00or 1)]\n"
    document = { uri: "file://#{@path}" }
    range = { start: { line: 0, character: 0 }, end: { line: 1, character: 0 } }
    replies = language_server("server",
                              ["textDocument/didOpen", { textDocument: document.merge(version: 1, languageId: "ruby", text: text) }],
                              ["textDocument/codeAction", { textDocument: document, range: range,
                                                            context: { only: ["quickfix"], diagnostics: [] } }, 2],
                              cop: "Style/NumericLiteralPrefix")
    actions = replies.find { |reply| reply["id"] == 2 }.fetch("result")
    edits = actions.flat_map { |action| action.dig("edit", "changes", document[:uri]) }
    assert_equal 4, edits.size
    edits.sort_by { |edit| edit.dig("range", "start", "character") }.reverse_each do |edit|
      first = edit.dig("range", "start", "character")
      last = edit.dig("range", "end", "character")
      text[first...last] = edit.fetch("newText")
    end
    assert_equal "p [0xDEAD, 0x1e2, -10, (0 or 1)]\n", text
  end

  def assert_untouched(source, cop: TRAILING)
    assert_correction(source, source, cop: cop)
  end

  {
    double_quoted: "p \"a  \n  \n\tb\t\n\"\n",
    single_quoted: "p 'a  \n  \nb'\n",
    percent_q: "p %q(a  \n  \nb), %Q[a  \n  \nb], %(  \na)\n",
    regexp: "p(/a  \n  \nb/, %r{a  \n  \nb})\n",
    extended_regexp: "p(/a  \n  \nb/x)\n",
    symbol: "p :\"a  \n  \nb\", %s(a  \nb)\n",
    quoted_label: "p({ \"a  \nb\": 1 })\n",
    command: "p `printf '%s' 'a  \n  \nb'`\n",
    adjacent_interpolation: "x = 1\np \"\#{x}  \n  \n\#{x}\"\n",
    static_heredoc: "p <<'TEXT'\na  \n  \nb\nTEXT\n",
    indented_static_heredoc: "p <<-'TEXT'\n    a\n  \n    b\n    TEXT\n",
    blank_delimiter: "x = % a \np x\n",
    escaped_word: "p %w[a\\ \nb]\n",
    unicode_word: "p %w[a　\nb  \nc]\n",
    unicode_name: "a　 = 1\np a　\n",
    escape_before_blanks: "p <<TEXT\na\\  \nTEXT\n",
    control_escape: "p <<TEXT\na\\C- \nTEXT\n",
    data_marker_lookalike: "def __END__ = 1\n__END__  \np 1\n"
  }.each do |name, source|
    define_method(:"test_keeps_significant_blanks_in_#{name}") { assert_untouched(source) }
  end

  def test_removes_blanks_outside_literals
    assert_correction("x = 'a'  \n  \n# note  \np x\t\n", "x = 'a'\n\n# note\np x\n")
  end

  def test_removes_blanks_between_words
    assert_correction("p %w[a  \n  \n b], %i[a\t\n b]\n", "p %w[a\n\n b], %i[a\n b]\n")
  end

  def test_removes_blanks_in_interpolated_code
    assert_correction("p \"a  \n\#{[1,  \n  \n 'b  \n']  \n}  \n\"\n", "p \"a  \n\#{[1,\n\n 'b  \n']\n}  \n\"\n")
    assert_correction("p <<~TEXT\n  a\#{[1,  \n  \n    2]}\nTEXT\n", "p <<~TEXT\n  a\#{[1,\n\n    2]}\nTEXT\n")
  end

  def test_ordinary_heredoc_wraps_blanks
    assert_correction("p <<TEXT\na  \n  \nb\nTEXT\n", "p <<TEXT\na\#{'  '}\n\#{'  '}\nb\nTEXT\n")
    assert_correction("p <<-TEXT\n    a\n  \n      \n    TEXT\n",
                      "p <<-TEXT\n    a\n\#{'  '}\n    \#{'  '}\n    TEXT\n")
  end

  def test_multibyte_blanks_in_an_indented_heredoc
    assert_stable("p <<TEXT\n  a\n　   \n  b\nTEXT\n", "check", "--fix", "--only", TRAILING)
  end

  def test_ordinary_heredoc_opened_inside_a_string
    assert_correction("p \"\#{<<TEXT}  \na  \n  \nTEXT\nb  \n\"\n",
                      "p \"\#{<<TEXT}  \na\#{'  '}\n\#{'  '}\nTEXT\nb  \n\"\n")
  end

  def test_squiggly_heredoc_removes_only_indentation
    assert_correction("p <<~TEXT\n    a  \n  \n    \n      \n    b\nTEXT\n",
                      "p <<~TEXT\n    a\#{'  '}\n\n\n    \#{'  '}\n    b\nTEXT\n")
    assert_correction("p <<~'TEXT'\n    a  \n  \n      \n    b\nTEXT\n",
                      "p <<~'TEXT'\n    a  \n\n      \n    b\nTEXT\n")
  end

  # A tab is eight columns wide and is never split.
  def test_squiggly_heredoc_measures_tabs_as_ruby_does
    assert_untouched("p <<~TEXT\n  a\n\t\n  b\nTEXT\n")
    assert_correction("p <<~TEXT\n\ta\n    \n\tb\nTEXT\n", "p <<~TEXT\n\ta\n\n\tb\nTEXT\n")
  end

  # Interpolated code and nested literals do not set the margin.
  def test_squiggly_heredoc_margin_ignores_interpolated_lines
    assert_correction("p <<~TEXT\n    a\#{[\n1\n]}\n      \nTEXT\n",
                      "p <<~TEXT\n    a\#{[\n1\n]}\n    \#{'  '}\nTEXT\n")
  end

  # Corrected files use LF, which Ruby also reads from a CRLF literal.
  def test_crlf_literals
    assert_correction("x = 1  \r\np \"a  \r\n  \r\n\", <<TEXT\r\na  \r\n  \r\nTEXT\r\n",
                      "x = 1\np \"a  \n  \n\", <<TEXT\na\#{'  '}\n\#{'  '}\nTEXT\n")
  end

  def test_escaped_crlf_in_a_word_array
    assert_stable("p %w[  a b\r\n  \\\r\n\\\t c]\r\n", "fmt")
    assert_stable("p(1,\r\n   [\r\n%i[   \\\r\na\r\n b]\r\n])\r\n", "fmt")
  end

  def test_unsafe_corrections_still_include_literals
    assert_equal "p 'a\n\nb'\n", correct("p 'a  \n  \nb'\n", "check", "-A", "--only", TRAILING)
  end

  def test_blank_lines_in_literals
    assert_untouched("p \"a\n\n\n\nb\", 'a\n\n\n\nb', %q(a\n\n\n\nb), /a\n\n\n\nb/\n", cop: EMPTY_LINES)
    assert_untouched("p \"\#{<<TEXT}\na\n\n\n\nb\nTEXT\n\"\n", cop: EMPTY_LINES)
    assert_correction("p 1\n\n\n\np %w[a\n\n\n\nb]\np 2\n", "p 1\n\np %w[a\n\nb]\np 2\n", cop: EMPTY_LINES)
  end

  def test_heredoc_indentation_moves_text_without_changing_it
    assert_correction("p <<TEXT\na\n  \n  b\nTEXT\n", "p <<~TEXT\n  a\n    \n    b\nTEXT\n", cop: HEREDOC)
    assert_correction("p <<~TEXT\n      a\n        b\nTEXT\n", "p <<~TEXT\n  a\n    b\nTEXT\n", cop: HEREDOC)
    assert_correction("p <<~OUT\n\#{<<~IN}\na\nIN\nOUT\n", "p <<~OUT\n  \#{<<~IN}\n    a\n  IN\nOUT\n", cop: HEREDOC)
  end

  def test_heredoc_indentation_withholds_changes_to_a_value
    # Three blanks vanish at a margin of six but not at a margin of two.
    assert_untouched("p <<~TEXT\n      a\n   \n      b\nTEXT\n", cop: HEREDOC)
    assert_untouched("p <<~TEXT\na\#{'b\nc'}\nTEXT\n", cop: HEREDOC)
    assert_untouched("p <<~OUT\na\#{<<IN}\nb\nIN\nOUT\n", cop: HEREDOC)
    # The code at column zero does not stop <<~ from stripping the text.
    assert_untouched("p <<TEXT\n  a\#{[\n1\n]}\nTEXT\n", cop: HEREDOC)
  end

  SOURCE = "x = 1  \np \"a  \n  \nb\", %q(a  \n), /a  \n/, <<TEXT, <<'RAW'\na  \n  \nTEXT\na  \n  \nRAW\np x\t\n"
  FIXED = SOURCE.sub("1  ", "1").sub("RAW'\na  \n  \nTEXT", "RAW'\na\#{'  '}\n\#{'  '}\nTEXT").sub("x\t", "x")

  def test_mcp_autocorrection
    call = lambda do |**arguments|
      request = { jsonrpc: "2.0", id: 1, method: "tools/call",
                  params: { name: "rubocop_autocorrection",
                            arguments: { safety: true, only: [TRAILING] }.merge(arguments) } }
      out, err, status = Open3.capture3(BINARY, "--mcp", chdir: @dir, stdin_data: "#{request.to_json}\n")
      assert status.success?, err
      result = JSON.parse(out).fetch("result")
      refute result.fetch("isError"), out
      result.fetch("content").first.fetch("text")
    end
    assert_equal FIXED, call.call(source_code: SOURCE)
    assert_equal FIXED, call.call(source_code: FIXED)
    File.binwrite(@path, SOURCE)
    2.times do
      call.call(path: "sample.rb", apply: true)
      assert_equal FIXED, File.binread(@path)
    end
    assert_equal value(SOURCE), value(FIXED)
  end

  # Replies to one batch of messages. Both servers exit after the last one.
  def language_server(command, *messages, cop: TRAILING)
    messages = [["initialize", { capabilities: {} }, 1], *messages, ["shutdown", nil, 99], ["exit", nil]]
    input = messages.map do |method, params, id|
      body = { jsonrpc: "2.0", method: method, params: params, id: id }.compact.to_json
      "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
    end.join
    out, err, status = Timeout.timeout(30) do
      Open3.capture3(BINARY, command, "--only", cop, chdir: @dir, stdin_data: input)
    end
    assert status.success?, err
    out.scan(/\{"jsonrpc".*?(?=Content-Length:|\z)/m).map { |body| JSON.parse(body) }
  end

  def format_buffer(command, text)
    document = { uri: "file://#{@path}" }
    replies = language_server(command,
                              ["textDocument/didOpen", { textDocument: document.merge(version: 1, languageId: "ruby", text: text) }],
                              ["textDocument/formatting", { textDocument: document, options: {} }, 2])
    edits = replies.find { |reply| reply["id"] == 2 }.fetch("result")
    edits.empty? ? text : edits.first.fetch("newText")
  end

  def test_language_server_formatting
    %w[server --lsp].each do |command|
      assert_equal FIXED, format_buffer(command, SOURCE)
      assert_equal FIXED, format_buffer(command, FIXED)
    end
  end

  def test_rubocop_server_keeps_quick_fixes_out_of_literal_text
    doc = { uri: "file://#{@path}", version: 1, languageId: "ruby", text: "p 'a  \n'  \n" }
    replies = language_server("--lsp", ["textDocument/didOpen", { textDocument: doc }])
    findings = replies.find { |reply| reply["method"] == "textDocument/publishDiagnostics" }.dig("params", "diagnostics")
    assert_equal 2, findings.size
    assert_empty findings.first.dig("data", "code_actions")
    assert findings.last.dig("data", "correctable")
    query = { textDocument: { uri: doc[:uri] }, range: findings.first.fetch("range"), context: { diagnostics: findings } }
    replies = language_server("--lsp", ["textDocument/didOpen", { textDocument: doc }], ["textDocument/codeAction", query, 2])
    assert_equal findings.last.dig("data", "code_actions"), replies.find { |reply| reply["id"] == 2 }.fetch("result")
  end

  def test_rubocop_server_can_trim_word_separators_but_cannot_insert_comments
    doc = { uri: "file://#{@path}", version: 1, languageId: "ruby", text: "p %w[a  \nb]\n" }
    replies = language_server("--lsp", ["textDocument/didOpen", { textDocument: doc }])
    findings = replies.find { |reply| reply["method"] == "textDocument/publishDiagnostics" }.dig("params", "diagnostics")
    assert_equal ["Autocorrect #{TRAILING}"], findings.first.dig("data", "code_actions").map { |action| action.fetch("title") }
  end

  def test_language_server_offers_no_quick_fix_for_literal_blanks
    document = { uri: "file://#{@path}" }
    range = { start: { line: 0, character: 0 }, end: { line: 2, character: 0 } }
    replies = language_server("server",
                              ["textDocument/didOpen", { textDocument: document.merge(version: 1, languageId: "ruby", text: "p 'a  \n'  \n") }],
                              ["textDocument/codeAction", { textDocument: document, range: range,
                                                            context: { only: ["quickfix"], diagnostics: [] } }, 2])
    edits = replies.find { |reply| reply["id"] == 2 }.fetch("result")
    assert_equal [1], edits.map { |action| action.dig("edit", "changes").values.first.first.dig("range", "start", "line") }
  end
end
