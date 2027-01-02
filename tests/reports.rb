# frozen_string_literal: true

class FuzCliTest
  def read_output(path)
    File.binread(File.join(@dir, path)).force_encoding("UTF-8")
  end

  TIMING = /\AFinished in \d+\.\d{4} seconds\n\z/

  def test_display_time_preserves_corrected_stdin_bytes
    args = %w[check --stdin edit.rb --fix --only Layout/TrailingWhitespace]
    ["puts 1  \n", "puts 1\n", "puts 1", "", "# coding: ISO-8859-1\nputs 'caf\xE9'  \n".b].each do |source|
      plain, diagnostics = invoke(0, *args, input: source)
      assert_equal source.b.sub(/  \n\z/, "\n"), plain.b
      [[], ["--stderr"]].each do |flags|
        out, err = invoke(0, *args, *flags, "--display-time", input: source)
        assert_equal plain.b, out.b
        assert_match TIMING, err.delete_prefix(diagnostics)
      end
    end
  end

  def test_display_time_keeps_empty_payloads_empty
    write(".rubocop.yml", "AllCops:\n  Exclude:\n    - ignored.rb\n")
    args = %w[check --stdin ignored.rb --fix --force-exclusion --only Layout/TrailingWhitespace]
    out, err = invoke(0, *args, "--display-time", input: "puts 1  \n")
    assert_empty out
    assert_match TIMING, err
    out, err = invoke(0, "check", "--diff", "--only", "Layout/TrailingWhitespace", "edit.rb", "--display-time")
    assert_empty out
    assert_match TIMING, err
    [%w[--stdin edit.rb --fix], %w[--diff], %w[-f junit], %w[-f sarif]].each do |flags|
      out, err = invoke(2, "check", *flags, "--only", "Unknown/MatrixCop", "--display-time")
      assert_empty out
      assert_includes err, "Unknown/MatrixCop"
      assert_match TIMING, err.lines.last
    end
  end

  def test_display_time_keeps_configuration_previews_intact
    [%w[check --init --dry-run], ["check", "--auto-gen-config", "--dry-run", "--only", COP, "edit.rb"],
     ["rule", COP]].each do |args|
      plain, = invoke(0, *args)
      out, err = invoke(0, *args, "--display-time")
      assert_equal plain, out
      assert_match TIMING, err
    end
  end

  def test_display_time_preserves_structured_reports_and_diffs
    write("edit.rb", "puts 1  \n")
    args = %w[check --only Layout/TrailingWhitespace edit.rb]
    [%w[-f json], %w[-f json-lines], %w[-f junit], %w[-f sarif], %w[--diff]].each do |flags|
      plain, = invoke(1, *args, *flags)
      [[], ["--stderr"]].each do |redirect|
        streams = invoke(1, *args, *flags, *redirect, "--display-time")
        payload, timing = redirect.empty? ? streams : streams.reverse
        assert_match TIMING, timing
        assert_equal plain, payload
        case flags.last
        when "junit" then assert_equal "testsuites", REXML::Document.new(payload).root.name
        when "json-lines"
          refute_empty payload
          payload.each_line { |line| JSON.parse(line) }
        when "--diff" then assert_includes payload, "diff --git"
        else JSON.parse(payload)
        end
      end
    end
  end

  def test_display_time_preserves_direct_json_responses
    project_config
    out, err = invoke(0, "rubocop", "-L", "-fj", "--display-time", "edit.rb")
    assert_equal ["edit.rb"], JSON.parse(out)
    assert_match TIMING, err
    out, err = invoke(2, "rubocop", "-fj", "--only", "Unknown/MatrixCop", "--display-time", "edit.rb")
    assert_empty JSON.parse(out).fetch("files")
    assert_match TIMING, err.delete_prefix("Unrecognized cop or department: Unknown/MatrixCop.\n")
  end

  def test_display_time_respects_report_destinations
    args = ["check", "--only", COP, "edit.rb", "--display-time"]
    out, err = invoke(1, *args, "-f", "json", "-o", "report.json")
    assert_match TIMING, out
    assert_empty err
    JSON.parse(read_output("report.json"))
    out, err = invoke(1, *args, "-f", "json", "-o", "-", "-f", "simple", "-o", "report.txt")
    JSON.parse(out)
    assert_match TIMING, err
    out, err = invoke(1, *args)
    assert_includes out, COP
    assert_match TIMING, out.lines.last
    assert_empty err

    out, err = invoke(2, "check", "--only", COP, "--stdin", "edit.rb", "--fix", "--stderr",
                      "-f", "json", "-f", "human", "--display-time", input: SAMPLE)
    assert_empty out
    assert_includes err, "--out FILE"
    out, err = invoke(0, "check", "--only", "Layout/TrailingWhitespace", "--stdin", "edit.rb", "--fix",
                      "--stderr", "-f", "json", "--out", "fixed.json", "-f", "human", "--display-time",
                      input: "puts 1  \n")
    assert_equal "puts 1\n", out
    assert_match TIMING, err
    JSON.parse(read_output("fixed.json"))
  end

  def test_simultaneous_report_formats_and_aliases
    project_config
    formats = %w[a c e fi fu g h j ju m o pa p q sa s t w]
    reports = formats.flat_map { |format| ["-f#{format}", "-oreport.#{format}"] }
    out, err = invoke(1, "rubocop", *reports, "-fj", "edit.rb")
    assert_empty err
    assert_equal JSON.parse(out), JSON.parse(read_output("report.j"))
    assert_equal COP, JSON.parse(out).dig("files", 0, "offenses", 0, "cop_name")
    assert_equal COP, JSON.parse(read_output("report.sa")).dig("runs", 0, "results", 0, "ruleId")
    assert_equal ["edit.rb"], YAML.safe_load(read_output("report.a")).dig(COP, "Exclude")
    assert_equal "#{File.realpath(File.join(@dir, 'edit.rb'))}\n", read_output("report.fi")
    assert_equal "testsuites", REXML::Document.new(read_output("report.ju")).root.name
    assert_includes read_output("report.o"), "1  #{COP}"
    assert_includes read_output("report.w"), "1  edit.rb"
    assert_includes read_output("report.t"), "not ok 1 - edit.rb"
    assert_includes read_output("report.h"), "<!doctype html>"
    assert_includes read_output("report.m"), "### edit.rb"
    assert_includes read_output("report.fu"), "Progress: |"
    assert_includes read_output("report.pa"), "Eating 1 file"
    %w[c e g p q s].each { |key| assert_includes read_output("report.#{key}"), COP }
    assert_equal SAMPLE, read_output("edit.rb")
    refute File.exist?(File.join(@dir, ".rubocop_todo.yml"))
  end

  def test_preflight_protects_every_report_path_before_applying_a_correction
    project_config
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    File.symlink("lib", File.join(@dir, "linked"))
    write("lib/a.rb", "n = 2  \n")
    write("one.txt", "existing report\n")
    File.symlink("one.txt", File.join(@dir, "untrusted"))
    config = read_output(".rubocop.yml")
    args = %w[--only Layout/TrailingWhitespace -a -fj -o one.txt -ft -o]
    %w[one.txt ./one.txt .rubocop.yml lib/a.rb linked/a.rb lib missing/report untrusted].each do |path|
      invoke(2, *args, path, "lib/a.rb")
      assert_equal "n = 2  \n", read_output("lib/a.rb")
      assert_equal "existing report\n", read_output("one.txt")
      assert_equal config, read_output(".rubocop.yml")
    end
    invoke(1, "-o", "default.txt", "-fj", "-o", "one.txt", "edit.rb")
    refute File.exist?(File.join(@dir, "default.txt"))
    assert_equal 1, JSON.parse(read_output("one.txt")).dig("summary", "offense_count")
    invoke(1, "-fp", "-o", "default.txt", "-fj", "-o", "one.txt", "edit.rb")
    assert_includes read_output("default.txt"), "Inspecting 1 file"
  end

  def test_replacing_a_report_keeps_its_permissions
    project_config
    path = File.join(@dir, "report.json")
    previous = File.umask
    [0o000, 0o022, 0o077].each do |mask|
      File.umask(mask)
      FileUtils.rm_f(path)
      invoke(1, "-fj", "-o", "report.json", "edit.rb")
      assert_equal 0o644 & ~mask, File.stat(path).mode & 0o7777, "new report, umask #{mask.to_s(8)}"
      [0o600, 0o640, 0o644, 0o660, 0o666].each do |mode|
        write("report.json", "old report\n")
        File.chmod(mode, path)
        File.open(path) do |reader|
          invoke(1, "-fj", "-o", "report.json", "edit.rb")
          assert_equal "old report\n", reader.read, "Report was rewritten in place"
        end
        assert_equal 1, JSON.parse(read_output("report.json")).dig("summary", "offense_count")
        assert_equal mode, File.stat(path).mode & 0o7777, "mode #{mode.to_s(8)}, umask #{mask.to_s(8)}"
      end
    end
    assert_empty Dir.glob("**/.*blood-tmp*", base: @dir)
  ensure
    File.umask(previous) if previous
  end

  def test_read_only_report_destinations_are_refused_before_corrections
    project_config
    source = "n = 2  \n"
    write("a.rb", source)
    args = %w[--only Layout/TrailingWhitespace -a -fj -o first.json -fs -o]
    [0o400, 0o444, 0o555].each do |mode|
      write("locked.txt", "existing report\n")
      File.chmod(mode, File.join(@dir, "locked.txt"))
      out, err = invoke(2, *args, "locked.txt", "a.rb")
      assert_includes out + err, "cannot write report"
      assert_equal source, read_output("a.rb")
      assert_equal "existing report\n", read_output("locked.txt")
      assert_equal mode, File.stat(File.join(@dir, "locked.txt")).mode & 0o7777
      refute File.exist?(File.join(@dir, "first.json"))
      File.unlink(File.join(@dir, "locked.txt"))
    end
    assert_empty Dir.glob("**/.*blood-tmp*", base: @dir)
  end

  def test_read_only_report_directories_are_refused_before_corrections
    skip "root ignores directory permissions" if Process.uid.zero?
    project_config
    source = "n = 2  \n"
    write("a.rb", source)
    reports = File.join(@dir, "reports")
    FileUtils.mkdir(reports)
    write("reports/old.txt", "existing report\n")
    File.chmod(0o555, reports)
    %w[reports/old.txt reports/new.txt].each do |path|
      out, err = invoke(2, "--only", "Layout/TrailingWhitespace", "-a", "-fj", "-o", "first.json", "-fs", "-o", path, "a.rb")
      assert_includes out + err, "cannot write report"
      assert_equal source, read_output("a.rb")
      refute File.exist?(File.join(@dir, "first.json"))
    end
    assert_equal "existing report\n", read_output("reports/old.txt")
    refute File.exist?(File.join(reports, "new.txt"))
  ensure
    File.chmod(0o755, reports) if reports && File.directory?(reports)
  end

  def test_repeated_output_path_cannot_keep_part_of_a_longer_report
    project_config
    expected = invoke(1, "rubocop", "-fe", "edit.rb").first
    invoke(1, "rubocop", "-f", "json", "-o", "combined.txt", "-fe", "-o", "combined.txt", "edit.rb")
    assert_equal expected, read_output("combined.txt")
  end

  def test_combined_console_reports_follow_file_order_and_share_annotation_settings
    project_config
    write("other.rb", SAMPLE)
    text, = invoke(1, "rubocop", "-fs", "-f", "files", "edit.rb", "other.rb")
    first = File.realpath(File.join(@dir, "edit.rb"))
    second = File.realpath(File.join(@dir, "other.rb"))
    assert_match(/== edit.rb ==.*#{Regexp.escape(first)}\n== other.rb ==.*#{Regexp.escape(second)}\n\n2 files inspected/m, text)
    json, = invoke(1, "rubocop", "-fs", "-o", "simple", "-f", "json", "edit.rb")
    refute_includes read_output("simple"), COP
    refute JSON.parse(json).dig("files", 0, "offenses", 0, "message").start_with?("#{COP}: ")
    plain, = invoke(1, "rubocop", "-f", "json", "-o", "report", "-fs", "edit.rb")
    assert_includes plain, COP
    assert JSON.parse(read_output("report")).dig("files", 0, "offenses", 0, "message").start_with?("#{COP}: ")
  end

  def test_suppressed_findings_include_justification_and_never_apply
    project_config
    write("edit.rb", "# rubocop:disable Layout/TrailingWhitespace -- generated file\nx = 1  \n")
    common = ["--cache-root", "cache", "--only", "Layout/TrailingWhitespace", "-fj"]
    plain = JSON.parse(invoke(0, *common, "edit.rb").first)
    assert_empty plain.dig("files", 0, "offenses")
    2.times do
      doc = JSON.parse(invoke(0, *common, "--display-suppressed", "edit.rb").first)
      row = doc.dig("files", 0, "offenses", 0)
      assert_equal true, row["suppressed"]
      assert_equal "generated file", row["justification"]
      assert_equal false, row["correctable"]
      refute row.key?("correction")
    end
    out = invoke(0, "-a", "-fs", "--only", "Layout/TrailingWhitespace", "--display-suppressed", "edit.rb").first
    assert_includes out, "[Suppressed] Layout/TrailingWhitespace"
    assert_includes read_output("edit.rb"), "1  \n"
    assert_empty JSON.parse(invoke(0, *common, "edit.rb").first).dig("files", 0, "offenses")
    doc = JSON.parse(invoke(1, *common, "--ignore-disable-comments", "edit.rb").first)
    refute doc.dig("files", 0, "offenses", 0).key?("suppressed")
    write("edit.rb", "#{SAMPLE.chomp} # rubocop:todo #{COP}\n")
    row = JSON.parse(invoke(0, "-fj", "--only", COP, "--display-suppressed", "edit.rb").first).dig("files", 0, "offenses", 0)
    assert row.key?("justification")
    assert_nil row["justification"]
  end

  def test_empty_native_runs_warn_without_changing_report_payloads
    Dir.mkdir(File.join(@dir, "empty"))
    write(".rubocop.yml", "AllCops:\n  Exclude:\n    - ignored/**/*.rb\n")
    Dir.mkdir(File.join(@dir, "ignored"))
    write("ignored/edit.rb", SAMPLE)
    [%w[check empty], %w[fmt --check ignored]].each do |args|
      out, err = invoke(0, *args)
      assert_empty out
      assert_includes err, "no files matched"
      assert_includes invoke(1, *args, "--fail-on-empty").last, "no files matched"
    end
    out, err = invoke(0, "check", "-f", "json", "empty")
    assert_equal [], JSON.parse(out).fetch("files")
    assert_includes err, "no files matched"
    assert_equal ["", out], invoke(0, "check", "-f", "json", "--stderr", "empty")
  end

  def test_missing_path_explains_omitted_results_and_marks_sarif_incomplete
    project_config
    out, err = invoke(2, "check", "edit.rb", "missing.rb")
    assert_empty out
    assert_includes err, "missing.rb"
    assert_includes err, "results for other paths were not reported"
    %w[check rubocop].each do |command|
      sarif = JSON.parse(invoke(2, command, "-f", "sarif", "edit.rb", "missing.rb").first)
      assert_equal false, sarif.dig("runs", 0, "invocations", 0, "executionSuccessful")
    end
  end

  def test_rubocop_junit_only_reports_failure_for_an_unreadable_file
    project_config
    write("bad.rb", SAMPLE)
    path = File.join(@dir, "bad.rb")
    File.chmod(0, path)
    skip "process can still read mode 000" if File.readable?(path)
    out, = invoke(2, "rubocop", "--only", COP, "-f", "junit", "bad.rb")
    suite = REXML::Document.new(out).root.elements["testsuite"]
    assert_equal "1", suite.attributes["tests"]
    assert_equal "1", suite.attributes["failures"]
    assert_equal ["IOError"], suite.get_elements("testcase").map { |c| c.attributes["name"] }
    assert_equal "IOError", suite.elements["testcase/failure"].attributes["type"]
  end

  def test_native_junit_reports_syntax_errors_with_failed_only_display
    write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    write("edit.rb", "x = /[[:bogus:]]/  \n")
    args = ["check", "-f", "junit", "--only", "Lint/Syntax,Layout/TrailingWhitespace"]
    [[], ["--display-only-failed"]].each do |flags|
      xml = REXML::Document.new(invoke(2, *args, *flags, "edit.rb").first)
      assert_equal "1", xml.root.elements["testsuite"].attributes["failures"]
      assert_equal 1, REXML::XPath.match(xml, "//failure").size
      failure = REXML::XPath.first(xml, "//testcase[@classname='edit'][@name='SyntaxError']/failure")
      refute_nil failure
      assert_equal "SyntaxError", failure.attributes["type"]
      assert_equal "SyntaxError: invalid POSIX bracket type: /[[:bogus:]]/", failure.attributes["message"]
      assert_equal "#{File.realpath(@dir)}/edit.rb:1:7", failure.text.strip
      assert_equal 1, REXML::XPath.match(xml, "//testcase").size unless flags.empty?
    end
  end

  def test_native_junit_keeps_encoding_errors_local_to_the_failed_file
    project_config
    write("clean.rb", "x = 1\n")
    write("bad.rb", "\xff".b)
    out, = invoke(2, "check", "-f", "junit", "--only", COP, "clean.rb", "bad.rb", "edit.rb")
    xml = REXML::Document.new(out)
    assert_equal "2", xml.root.elements["testsuite"].attributes["failures"]
    assert_equal [COP, "EncodingError"].sort, REXML::XPath.match(xml, "//failure").map { |f| f.attributes["type"] }.sort
    assert REXML::XPath.first(xml, "//testcase[@classname='clean'][@name='#{COP}']")
    assert REXML::XPath.first(xml, "//testcase[@classname='edit'][@name='#{COP}']/failure")
    cases = REXML::XPath.match(xml, "//testcase[@name='EncodingError']")
    assert_equal ["bad"], cases.map { |c| c.attributes["classname"] }
    assert_equal "#{File.realpath(@dir)}/bad.rb:1:1", cases.first.elements["failure"].text.strip
  end

  def test_display_filters_and_run_wide_limits
    project_config
    write("clean.rb", "x = 1\n")
    write("extra.rb", SAMPLE + SAMPLE)
    args = ["--only", COP, "-fj", "edit.rb", "extra.rb"]
    out, err = invoke(1, *args, "--max-offenses-per-cop", "1")
    assert_includes err, "2 more offenses"
    assert_includes err, COP
    doc = JSON.parse(out)
    assert_equal 1, doc.dig("summary", "offense_count")
    assert_equal "edit.rb", doc.dig("files", 0, "path")
    assert_empty doc.dig("files", 1, "offenses")
    assert_equal 3, JSON.parse(invoke(1, *args).first).dig("summary", "offense_count")
    %w[0 -1 01 x].each { |bad| invoke(2, *args, "--max-offenses-per-cop=#{bad}") }
    %w[--display-only-correctable --display-only-safe-correctable].each do |flag|
      assert_equal 0, JSON.parse(invoke(0, *args, flag).first).dig("summary", "offense_count")
      invoke(2, *args, flag, "-a")
    end
    filtered = invoke(0, *args, "--fail-level=error", "--display-only-fail-level-offenses").first
    assert_equal 0, JSON.parse(filtered).dig("summary", "offense_count")
    invoke(1, *args, "--fail-level=autocorrect")
    invoke(2, *args, "--display-only-failed")
    xml = invoke(1, "-fju", "--display-only-failed", "--only", COP, "edit.rb", "clean.rb").first
    assert_equal 1, REXML::XPath.match(REXML::Document.new(xml), "//testcase").size
    assert_includes xml, "edit"
    refute_includes xml, "clean"
    write("edit.rb", "x = {\n")
    assert_equal false, JSON.parse(invoke(2, *args, "--display-only-correctable").first).fetch("complete")
  end

  def test_multiple_stdin_reports_print_corrected_source_once
    project_config
    args = ["--only", "Layout/TrailingWhitespace", "-a", "--stdin", "buffer.rb"]
    source = "x = 1  \n"
    out, err = invoke(0, *args, "-fs", "-o", "report", "-fq", "--stderr", input: source)
    assert_equal "x = 1\n", out
    assert_includes err, "====================\n"
    assert_includes read_output("report"), "[Corrected] Layout/TrailingWhitespace"
    assert_equal 1, invoke(0, *args, "-fs", input: source).first.scan("====================\n").size
    doc = JSON.parse(invoke(0, *args, "-fj", input: source).first)
    assert_equal true, doc.dig("files", 0, "offenses", 0, "corrected")
    assert_equal "x = 1\n", invoke(0, "check", *args, input: source).first
    refute File.exist?(File.join(@dir, "buffer.rb"))
  end

  def test_explanations_and_enabled_cops_are_configuration_aware
    project_config
    assert_equal "#{COP}\nLint/Syntax\n", invoke(0, "--list-enabled-cops-for", "lib/future.rb").first
    assert_equal "https://docs.rubocop.org/rubocop\n\n", invoke(0, "--show-docs-url").first
    url = "https://docs.rubocop.org/rubocop/cops_lint.html#lintduplicatehashkey"
    assert_equal "#{url}\n\n", invoke(0, "--show-docs-url", COP).first
    description = invoke(0, "--explain=#{COP}").first
    assert_includes description, "Autocorrect: not supported"
    assert_includes description, "Enabled:     true"
    assert_includes description, "Example"
    assert_includes description, url
    out, err = invoke(2, "--explain", "#{COP},Lint/DuplicatHashKey")
    assert_includes err, "Unrecognized cop"
    assert_includes out, "Properties"
    write(".rubocop.yml", "#{COP}:\n  Enabled: false\n")
    assert_includes invoke(0, "--explain", COP).first, "Enabled:     false"
    invoke(0, "--show-cops", COP, "-o", "rules.yml")
    assert_equal false, YAML.safe_load(read_output("rules.yml")).dig(COP, "Enabled")
    invoke(2, "--show-cops", COP, "-o", ".rubocop.yml")
  end
end
