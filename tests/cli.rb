# frozen_string_literal: true

# Black-box tests of the shipped file. Ruby is used by the test driver only.
require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class FuzCliTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  FUZ_VERSION = Gem::Specification.load(File.expand_path("../fuz.gemspec", __dir__)).version.to_s
  COP = "Lint/DuplicateHashKey"
  SAMPLE = "{ timeout: 5, timeout: 30 }\n"
  CORPUS = File.expand_path("../benchmarks/duplicate_hash_key", __dir__)

  def setup
    @dir = Dir.mktmpdir("fuz-standalone-")
    @exe = File.join(@dir, "fuz")
    FileUtils.cp(BINARY, @exe)
    write("edit.rb", SAMPLE)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def write(name, source)
    File.binwrite(File.join(@dir, name), source)
  end

  def invoke(expected, *args, input: "")
    out, err, status = Open3.capture3({ "PATH" => "" }, @exe, *args,
                                      chdir: @dir, unsetenv_others: true, stdin_data: input)
    assert_equal expected, status.exitstatus, "fuz #{args.inspect} (#{status.inspect})\n#{out}\n#{err}"
    [out, err]
  end

  def check_json(expected, *args)
    args.unshift("--only", COP) unless args.any? { |arg| arg.start_with?("--only") }
    out, err = invoke(expected, "check", "--format", "json", *args)
    assert_empty err
    doc = JSON.parse(out)
    assert_equal expected != 2, doc.fetch("complete")
    assert_kind_of Array, doc.fetch("diagnostics")
    doc
  end

  def test_help_and_version
    help = invoke(0, "--help").first
    assert_includes help, "Fuz — native Ruby linter and formatter"
    assert_includes help, "Usage: fuz check"
    assert_equal "fuz #{FUZ_VERSION}\n", invoke(0, "--version").first
    assert_match(/\Afuz #{Regexp.escape(FUZ_VERSION)} \(native Blood,/, invoke(0, "--verbose-version").first)
  end

  def test_safe_navigation_consults_configuration_even_when_chain_lint_is_filtered
    config = "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n"
    write(".rubocop.yml", config)
    source = "digest && digest.hexdigest.byteslice(0,32)\n"
    write("chain.rb", source)
    style = "Style/SafeNavigation"
    chain = "Lint/SafeNavigationChain"
    [["--except", chain], ["--only", style]].each do |flags|
      out, = invoke(1, "rubocop", "--format", "json", *flags, "chain.rb")
      findings = JSON.parse(out).fetch("files").first.fetch("offenses")
      matches = findings.select { |d| d["cop_name"] == style }
      assert_equal 1, matches.size
      location = matches.first.fetch("location")
      assert_equal [1, 1, 1, 42], location.values_at("start_line", "start_column", "last_line", "last_column")
    end

    write(".rubocop.yml", config + "Lint/SafeNavigationChain:\n  Enabled: false\n")
    assert_empty check_json(0, "--only", style, "chain.rb").fetch("diagnostics")
    write(".rubocop.yml", config)
    invoke(1, "rubocop", "--only", style, "-a", "chain.rb")
    assert_equal source, File.read(File.join(@dir, "chain.rb"))
    invoke(0, "rubocop", "--only", style, "-A", "chain.rb")
    assert_equal "digest&.hexdigest&.byteslice(0,32)\n", File.read(File.join(@dir, "chain.rb"))
  end

  def test_safe_navigation_distinguishes_only_from_disabled_by_default
    write("calls.rb", <<~RUBY)
      items && items.map { |x| x }.each { |y| y.show }
      print(item ? item.name : nil)
      value = item ? item.name : nil
    RUBY
    # RuboCop 1.93.0 still consults the configured chain cop under --only.
    { false => [1, 2, 3], true => [3] }.each do |disabled, expected|
      write(".rubocop.yml", <<~YAML)
        AllCops:
          DisabledByDefault: #{disabled}
        Style/SafeNavigation:
          Enabled: true
      YAML
      out, = invoke(1, "rubocop", "--only", "Style/SafeNavigation", "--format", "json", "calls.rb")
      offenses = JSON.parse(out).fetch("files").first.fetch("offenses")
      assert_equal expected, offenses.map { |d| d.fetch("location").fetch("start_line") }
    end
  end

  def test_human_output
    out, err = invoke(1, "check", "--only", COP, "edit.rb")
    assert_empty err
    assert_includes out, "edit.rb:1:15"
    assert_includes out, COP
    assert_includes out, "Duplicated key in hash literal."
  end

  def test_else_alignment_protects_interpolated_text_in_both_commands
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    text = <<~'RUBY'
      x = %{#{if ready
          run
        else
          wait
        end}}
    RUBY
    write("string.rb", text)
    %w[check rubocop].each do |command|
      out, err = invoke(1, command, "--only", "Layout/ElseAlignment", "-A", "--format", "json", ".")
      assert_empty err
      report = JSON.parse(out)
      assert_equal 1, report.fetch("summary").fetch("offense_count")
      offense = report.fetch("files").find { |file| file["path"] == "string.rb" }.fetch("offenses").first
      assert_equal ["Layout/ElseAlignment", false, false], offense.values_at("cop_name", "corrected", "correctable")
      assert_equal [3, 3, 6], offense.fetch("location").values_at("start_line", "start_column", "last_column")
      assert_equal text, File.binread(File.join(@dir, "string.rb"))
    end
  end

  def test_json_and_option_order
    doc = check_json(1, "--only", COP, "edit.rb")
    assert_equal "edit.rb", doc.fetch("file")
    assert_equal 1, doc.fetch("diagnostics").size
    finding = doc.fetch("diagnostics").first
    assert_equal COP, finding.fetch("code")
    assert_equal "warning", finding.fetch("severity")
    assert_equal "Duplicated key in hash literal.", finding.fetch("message")
    assert_equal({ "line" => 1, "column" => 15 }, finding.fetch("start"))
    assert_equal({ "line" => 1, "column" => 22 }, finding.fetch("end"))
    out, err = invoke(1, "check", "edit.rb", "--only", COP, "--format", "json")
    assert_empty err
    assert_equal doc, JSON.parse(out)
  end

  def test_escaping_and_unicode_character_columns
    path = "résumé \"back\\slash\t.rb"
    line = %q({ "👧é" => "🐞", café: 1, café: 2 })
    write(path, "# 前\r\n#{line}\r\n")
    doc = check_json(1, path)
    assert_equal path, doc.fetch("file")
    assert_equal 1, doc.fetch("diagnostics").length
    finding = doc.fetch("diagnostics").first
    column = line.rindex("café") + 1
    assert_equal({ "line" => 2, "column" => column }, finding.fetch("start"))
    assert_equal({ "line" => 2, "column" => column + 4 }, finding.fetch("end"))
  end

  def test_clean_and_suppressed_files
    ["", "# #{SAMPLE}", %q({ :timeout => 1, "timeout" => 2 }), "#{SAMPLE.chomp} # rubocop:disable #{COP}\n"].each do |source|
      write("edit.rb", source)
      assert_empty check_json(0, "edit.rb").fetch("diagnostics")
    end
  end

  def test_bom_counts_as_one_column_on_the_first_line
    write("edit.rb", "\uFEFF{ x: 1, x: 2 }\n")
    finding = check_json(1, "edit.rb").fetch("diagnostics").first
    assert_equal({ "line" => 1, "column" => 10 }, finding.fetch("start"))
    assert_equal({ "line" => 1, "column" => 11 }, finding.fetch("end"))
  end

  # This is the same compact expectation file checked against the pinned
  # RuboCop by the development benchmark. No reference gems are needed here.
  def test_pinned_rubocop_ranges
    reference = JSON.parse(File.read(File.join(CORPUS, "reference.json")))
    fixtures = reference.fetch("fixtures")
    assert_equal Dir.glob("*.rb", base: File.join(CORPUS, "fixtures")).sort, fixtures.keys.sort
    fixtures.each do |file, expectation|
      write(file, File.binread(File.join(CORPUS, "fixtures", file)))
      if expectation.key?("syntax_ranges")
        report = check_json(2, file)
        assert_equal file, report.fetch("file")
        error = report.fetch("diagnostics").first
        assert_equal "error", error.fetch("severity"), file
        assert_equal "SyntaxError", error.fetch("code"), file
        # For an unterminated string, point directly at its opening quote.
        range = file == "malformed_unclosed_string.rb" ? [1, 13, 1, 14] : expectation.fetch("syntax_ranges").first
        assert_equal range, error.fetch("start").values_at("line", "column") +
                            error.fetch("end").values_at("line", "column"), file
        next
      end
      ranges = expectation.fetch("ranges")
      report = check_json(ranges.empty? ? 0 : 1, "--only", COP, file)
      assert_equal file, report.fetch("file")
      expected = ranges.map do |line, column, end_line, end_column|
        {
          "code" => reference.fetch("rule"), "severity" => reference.fetch("severity"),
          "message" => reference.fetch("message"),
          "start" => { "line" => line, "column" => column },
          "end" => { "line" => end_line, "column" => end_column }
        }
      end
      assert_equal expected, report.fetch("diagnostics"), file
    end
  end

  def test_malformed_or_unsupported_input_cannot_pass
    ["{ foo: 1,", "a = ", "{ 1 => }", "{ foo: 3 bar: 4 }", "{ a: 1 ]", "{ 'unclosed",
     "def incomplete\n", "(a) = value\n", "x = <<~RUBY\n", "x = /unfinished", "a = @", "\xff".b,
     "# coding: unknown\n{}", "# rubocop:disable all\n{ key: 1,", "[1, " * 400].each do |source|
      write("edit.rb", source)
      doc = check_json(2, "edit.rb")
      assert_equal "edit.rb", doc.fetch("file")
      assert_equal "error", doc.fetch("diagnostics").first.fetch("severity"), source.inspect
    end
  end

  def test_invalid_forwarding_and_patterns_prevent_correction
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    [
      "def f(*); foo { |*| g(*) }; end",
      "def f(**); foo { |**| g(**) }; end",
      "def f(&); foo { |&| g(&) }; end",
      "x = /(?<=a+)b/", "x = /(?<!a*)b/",
      "x = /[[:bogus:]]/", "x = /é[[:^bogus:]]/",
    ].each do |expression|
      source = "#{expression}  \n"
      write("edit.rb", source)
      [[], ["-a"], ["-A"]].each do |flags|
        doc = check_json(2, *flags, "--only", "Lint/Syntax,Layout/TrailingWhitespace", "edit.rb")
        assert_equal "SyntaxError", doc.dig("diagnostics", 0, "code")
        assert_equal source.b, File.binread(File.join(@dir, "edit.rb"))
      end
    end
  end

  def test_invalid_static_regexps_block_batch_corrections_and_report_syntax
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    good = "p [1,2]\n"
    write("good.rb", good)
    ['/(a)\k<2>/', '%r{(a)\k<-2>}', '/*abc/', '%r{a|+b}'].each do |literal|
      source = "pattern = #{literal}\np [1,2]\n"
      write("edit.rb", source)
      assert_equal "SyntaxError", check_json(2, "edit.rb").dig("diagnostics", 0, "code")
      invoke(2, "check", "-a", "--only", "Layout/SpaceAfterComma", "good.rb", "edit.rb")
      assert_equal good, File.binread(File.join(@dir, "good.rb"))
      assert_equal source, File.binread(File.join(@dir, "edit.rb"))
      report = JSON.parse(invoke(1, "rubocop", "--only", "Lint/Syntax", "-fj", "edit.rb").first)
      assert_equal "Lint/Syntax", report.dig("files", 0, "offenses", 0, "cop_name")
    end
  end

  def test_unicode_global_option_does_not_split_a_codepoint
    write("edit.rb", "p $-あ\n")
    assert_empty check_json(0, "--only", "Lint/Syntax", "edit.rb").fetch("diagnostics")
  end

  def test_rubocop_alias_reports_known_syntax_errors_without_changing_native_checks
    source = "def build; CONFIG = {}; end\n"
    write("edit.rb", source)
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.2\n  NewCops: disable\n")
    [[], ["rubocop"], ["rubocop", "--only", "Lint/Syntax"], ["rubocop", "-A"]].each do |prefix|
      report = JSON.parse(invoke(1, *prefix, "--format", "json", "edit.rb").first)
      rows = report.fetch("files").first.fetch("offenses")
      assert_equal [12, 25], rows.map { |row| row.dig("location", "column") }
      assert_equal [6, 3], rows.map { |row| row.dig("location", "length") }
      assert_equal ["dynamic constant assignment", "unexpected token kEND"], rows.map { |row| row["message"].lines.first.strip }
      assert rows.all? { |row| row["cop_name"] == "Lint/Syntax" && row["severity"] == "fatal" && !row["corrected"] }
      assert_equal source, File.binread(File.join(@dir, "edit.rb"))
      assert_equal "SyntaxError", check_json(2, "edit.rb").dig("diagnostics", 0, "code")
    end
    write("edit.rb", 's = "#{list.map { |x| x +  }}"' + "\n")
    row = JSON.parse(invoke(1, "rubocop", "-f", "json", "edit.rb").first).dig("files", 0, "offenses", 0)
    assert_equal "unexpected token tRCURLY", row.fetch("message").lines.first.strip
    assert_equal 28, row.dig("location", "column")
    write("edit.rb", "行 => {名前:, 年齢:}\n")
    assert_equal "SyntaxError", check_json(2, "edit.rb").dig("diagnostics", 0, "code")
    check_json(0, "--target-ruby-version=3.4", "edit.rb")
  end

  def test_fix_preserves_ruby_data_bytes_even_after_crlf_source_edits
    data = "__END__\r\n  data  \r\n\t\r\n".b
    [%w[check --fix], %w[rubocop -a], %w[rubocop -A]].each do |prefix|
      write("edit.rb", "puts DATA.read  \r\n" + data)
      invoke(0, *prefix, "--only", "Layout/TrailingWhitespace,Layout/TrailingEmptyLines", "edit.rb")
      assert_equal "puts DATA.read\n" + data, File.binread(File.join(@dir, "edit.rb"))
    end
  end

  def test_source_encoding_round_trips_disk_stdin_and_data
    only = %w[--only Layout/SpaceAfterComma,Layout/TrailingWhitespace]
    { "ISO-8859-1" => "\xE9", "Windows-1252" => "\x80", "binary" => "\xFF" }.each do |name, byte|
      source = "#!/usr/bin/ruby\n# -*- coding: #{name} -*-\np ['#{byte}',2]  \n__END__\n#{byte}\x00\r\n".b
      fixed = source.sub(",2]  ", ", 2]")
      write("edit.rb", source)
      report = JSON.parse(invoke(1, "rubocop", *only, "-fj", "edit.rb").first)
      assert_equal [[3, 7], [3, 10]], report.dig("files", 0, "offenses").map { |d| d["location"].values_at("line", "column") }
      assert_equal source, File.binread(File.join(@dir, "edit.rb"))
      assert_equal fixed, invoke(0, "check", "--fix", *only, "-", input: source).first.b
      assert_equal fixed, invoke(0, "check", "--fix", *only, "-", input: fixed).first.b
      invoke(0, "rubocop", "-A", *only, "edit.rb")
      assert_equal fixed, File.binread(File.join(@dir, "edit.rb"))
      invoke(0, "rubocop", "-a", *only, "edit.rb")
      assert_equal fixed, File.binread(File.join(@dir, "edit.rb"))
    end
  end

  def test_corrections_preserve_both_latin1_and_crlf_data
    source = "# coding: ISO-8859-1\np ['caf\xE9',2]\n__END__\r\nraw\r\n".b
    %w[-a -A].each do |mode|
      write("edit.rb", source)
      invoke(0, "rubocop", mode, "--only", "Layout/SpaceAfterComma", "edit.rb")
      assert_equal source.sub(",2", ", 2"), File.binread(File.join(@dir, "edit.rb"))
    end
  end

  def test_incompatible_encoding_is_reported_and_aborts_the_entire_batch
    source = "# coding: UTF-16LE\np 1\n"
    write("edit.rb", source)
    write("good.rb", "p [1,2]\n")
    args = %w[rubocop --only Layout/SpaceAfterComma -fj]
    [[], ["-a"], ["-A"]].each do |flags|
      report = JSON.parse(invoke(2, *args, *flags, "edit.rb").first)
      assert_equal false, report.fetch("complete")
      assert_equal 1, report.dig("summary", "inspected_file_count")
      assert_equal "edit.rb", report.dig("files", 0, "path")
      assert_equal "EncodingError", report.dig("files", 0, "offenses", 0, "cop_name")
      assert_equal source, File.binread(File.join(@dir, "edit.rb"))
      invoke(2, *args, *flags, "good.rb", "edit.rb")
      assert_equal "p [1,2]\n", File.binread(File.join(@dir, "good.rb"))
    end
  end

  def test_source_encoding_errors_prevent_partial_corrections
    only = %w[--only Layout/TrailingWhitespace]
    good = "puts 1  \n"
    write("good.rb", good)
    { "# encoding: bogus\np 1\n" => "Unknown encoding name - bogus.",
      "# coding: ASCII\np 'é'\n" => '"\xc3" on us-ascii.',
      "p 1\n__END__\n\xff".b => "Invalid byte sequence in utf-8." }.each do |source, message|
      write("edit.rb", source)
      error = JSON.parse(invoke(1, "rubocop", "-a", *only, "--format", "json", "edit.rb").first).dig("files", 0, "offenses", 0)
      assert_equal ["Lint/Syntax", "fatal", message, false], error.values_at("cop_name", "severity", "message", "correctable")
      assert_equal [1, 1, 0], error.fetch("location").values_at("line", "column", "length")
      assert_equal "EncodingError", check_json(2, *only, "edit.rb").dig("diagnostics", 0, "code")
      invoke(2, "rubocop", "-A", "-P", *only, "good.rb", "edit.rb")
      assert_equal good, File.binread(File.join(@dir, "good.rb"))
      assert_equal source.b, File.binread(File.join(@dir, "edit.rb"))
    end
    write("edit.rb", "# coding: UTF-16LE\np 1\n")
    assert_equal "EncodingError", check_json(2, *only, "edit.rb").dig("diagnostics", 0, "code")
  end

  def test_invalid_invocations
    [["check", "edit.rb", "other.rb"], ["check", "--only", "Lint/NoSuchCop", "edit.rb"],
     ["check", "--format", "xml", "edit.rb"], ["check", "--oops", "edit.rb"],
     ["check", "--stdin", "in.rb", "edit.rb"], ["unknown"]].each do |args|
      assert_match(/\S/, invoke(2, *args).join)
    end
    doc = check_json(2, "missing.rb")
    assert_equal "missing.rb", doc.fetch("file")
    assert_equal "error", doc.fetch("diagnostics").first.fetch("severity")
    assert_equal "UnsupportedRule", check_json(2, "--only=Lint/NoSuchCop", "edit.rb").dig("diagnostics", 0, "code")
    assert_equal "UsageError", check_json(2, "--unknown", "edit.rb").dig("diagnostics", 0, "code")
  end

  def test_redundant_self_requires_unsafe_mode_for_changed_method_dispatch
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    cop = "Style/RedundantSelf"
    path = File.join(@dir, "edit.rb")
    cases = {
      "foo = 17\ncase input\nin ^foo, *bar\n  self.foo + self.bar\nend\n" => "self.foo",
      "case input\nin Integer => bar\n  self.bar\nin Float => baz\n  self.bar + baz\nend\n" => "self.bar + baz"
    }
    cases.each do |source, receiver|
      write("edit.rb", source)
      rows = check_json(1, "--fix", "--only", cop, "edit.rb").fetch("diagnostics")
      assert_equal [cop], rows.map { |row| row.fetch("code") }
      assert_equal source, File.binread(path)
      invoke(1, "rubocop", "-a", "--only", cop, "edit.rb")
      assert_equal source, File.binread(path)
      invoke(0, "rubocop", "-A", "--only", cop, "edit.rb")
      assert_equal source.sub(receiver, receiver.delete_prefix("self.")), File.binread(path)
    end

    invalid_if_rewritten = "0.times { |n| self.it }\n"
    write("edit.rb", invalid_if_rewritten)
    invoke(1, "rubocop", "-A", "--only", cop, "edit.rb")
    assert_equal invalid_if_rewritten, File.binread(path)
  end

  def test_never_modifies_or_executes_the_input
    source = "File.write('touched', 'bad')\n#{SAMPLE}"
    write("edit.rb", source)
    invoke(1, "check", "--only", COP, "edit.rb")
    invoke(1, "check", "--fix", "--only", COP, "edit.rb")
    invoke(1, "check", "edit.rb", "--only", COP, "--fix")
    assert_equal COP, check_json(1, "--fix", "edit.rb").dig("diagnostics", 0, "code")
    invoke(2, "fmt", "--unknown", "edit.rb")
    assert_equal false, JSON.parse(invoke(2, "fmt", "--format=json", "--unknown", "edit.rb").first).fetch("complete")
    assert_equal source, File.binread(File.join(@dir, "edit.rb"))
    assert_equal %w[edit.rb fuz], Dir.children(@dir).sort
  end
end

require_relative "project"
require_relative "editor"
require_relative "compatibility"
require_relative "reports"
require_relative "workflows"
require_relative "changed"
require_relative "parallel"
