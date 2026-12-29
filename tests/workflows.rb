# frozen_string_literal: true

class SweepCliTest
  def test_init_dry_run_and_exclusive_create
    path = File.join(@dir, ".rubocop.yml")
    template = invoke(0, "--init", "--dry-run").first
    refute File.exist?(path)
    assert_includes template, "https://docs.rubocop.org"
    invoke(0, "--init")
    assert_equal template, read_output(".rubocop.yml")
    project_config
    authored = File.read(path)
    assert_includes invoke(2, "--init").last, "already exists"
    assert_equal authored, File.read(path)
  end

  def test_todo_regeneration_replays_options_and_protects_hand_edits
    project_config
    todo = ".rubocop_todo.yml"
    invoke(0, "--regenerate-todo", "--no-auto-gen-timestamp", "--no-exclude-limit",
           "--no-offense-counts", "--auto-gen-only-exclude")
    original = read_output(todo)
    assert_equal ["edit.rb"], YAML.safe_load(original).fetch(COP).fetch("Exclude")
    assert_includes original.lines[1], "--no-exclude-limit"
    assert_includes original.lines[1], "--auto-gen-only-exclude"
    assert_includes original.lines[1], "--no-auto-gen-timestamp"
    invoke(0, "edit.rb")
    write("extra.rb", SAMPLE)
    preview = invoke(0, "--regenerate-todo", "--dry-run").first
    assert_equal original, read_output(todo)
    assert_equal original.lines[1], preview.lines[1]
    assert_equal %w[edit.rb extra.rb], YAML.safe_load(preview).dig(COP, "Exclude")
    invoke(0, "--regenerate-todo")
    assert_equal preview, read_output(todo)
    assert_equal 1, read_output(".rubocop.yml").scan(todo).length
    write(todo, preview + "# retain this manual edit\n")
    assert_includes invoke(2, "--regenerate-todo").last, "modified"
    assert_equal preview + "# retain this manual edit\n", read_output(todo)
    write(todo, "Style/Documentation:\n  Enabled: false\n")
    invoke(2, "--regenerate-todo")
    assert_equal "Style/Documentation:\n  Enabled: false\n", read_output(todo)
  end

  def test_unused_todo_entries_match_globs_and_recheck_excluded_files
    project_config("inherit_from: .rubocop_todo.yml\n")
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/active.rb", SAMPLE)
    write("lib/clean.rb", "x = 2\n")
    write(".rubocop_todo.yml", <<~YAML)
      #{COP}:
        Exclude:
          - 'edit.rb'
          - 'lib/*.rb'
          - 'deleted.rb'
    YAML
    flag = "--report-unused-todo-entries"
    err = invoke(1, flag).last
    assert_includes err, "1 unused todo entry"
    assert_includes err, "#{COP}: deleted.rb"
    refute_includes err, "edit.rb"
    refute_includes err, "lib/*.rb"
    write("edit.rb", "x = 5\n")
    write("lib/active.rb", "x = 3\n")
    err = invoke(1, flag).last
    assert_includes err, "3 unused todo entries"
    assert_includes err, "#{COP}: lib/*.rb"
    write(".rubocop_todo.yml", "#{COP}:\n  Exclude:\n    - 'edit.rb'\n")
    write("edit.rb", SAMPLE)
    assert_empty invoke(0, flag).last
  end

  def test_parent_config_exclusion_and_explicit_targets
    write(".rubocop.yml", "AllCops:\n  Exclude:\n    - 'lib/excluded.rb'\n")
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/.rubocop.yml", "AllCops:\n  NewCops: disable\n")
    write("lib/excluded.rb", SAMPLE)
    write("lib/kept.rb", SAMPLE)
    write("lib/notes.txt", SAMPLE)
    assert_equal ["lib/kept.rb"], invoke(0, "-L", "lib").first.lines(chomp: true)
    assert_equal %w[lib/excluded.rb lib/kept.rb], invoke(0, "-L", "--ignore-parent-exclusion", "lib").first.lines(chomp: true)
    explicit = %w[lib/excluded.rb lib/notes.txt]
    assert_equal explicit, invoke(0, "-L", *explicit).first.lines(chomp: true)
    assert_equal "lib/excluded.rb\n", invoke(0, "-L", "--only-recognized-file-types", *explicit).first
    assert_empty invoke(0, "-L", "--force-exclusion", *explicit).first
    assert_equal "lib/kept.rb\n", invoke(0, "-L", "lib/{kept,other}*.rb").first
  end

  def test_fail_fast_uses_most_recent_file_first
    project_config
    write("latest.rb", SAMPLE)
    File.utime(100, 100, File.join(@dir, "edit.rb"))
    out = JSON.parse(invoke(1, "-F", "-fjson", ".").first)
    assert_equal ["latest.rb"], out.fetch("files").map { |file| file.fetch("path") }
    assert_equal 1, out.dig("summary", "inspected_file_count")
    out = JSON.parse(invoke(1, "-fjson", ".").first)
    assert_equal %w[edit.rb latest.rb], out.fetch("files").map { |file| file.fetch("path") }
  end

  def test_mcp_stdio_inspection_preview_and_explicit_correction
    project_config
    file = File.join(@dir, "fix.rb")
    source = "# rubocop:enable #{COP}\n"
    write("fix.rb", source)
    correct = { path: "fix.rb", safety: true, only: [UNUSED.sub("Disable", "Enable")] }
    make_call = lambda do |id, tool, args|
      { jsonrpc: "2.0", id: id, method: "tools/call", params: { name: "rubocop_#{tool}", arguments: args } }
    end
    messages = [
      { jsonrpc: "2.0", method: "notifications/initialized" },
      make_call.call(1, "inspection", source_code: SAMPLE, only: [COP]),
      make_call.call(2, "autocorrection", correct),
      make_call.call(3, "inspection", path: "../outside.rb"),
      make_call.call(4, "explain", cop_names: [COP])
    ]
    out, err = invoke(0, "--mcp", input: messages.map(&:to_json).join("\n") + "\n")
    assert_empty err
    replies = out.lines.map { |line| JSON.parse(line) }
    assert_equal [1, 2, 3, 4], replies.map { |reply| reply.fetch("id") }
    assert_includes replies[0].dig("result", "content", 0, "text"), COP
    assert_includes replies[1].to_json, "diff"
    assert replies[2].key?("error") || replies[2].dig("result", "isError")
    assert_includes replies[3].to_json, "Properties"
    assert_equal source, File.read(file)
    apply = make_call.call(5, "autocorrection", correct.merge(apply: true))
    reply = JSON.parse(invoke(0, "--mcp", input: apply.to_json + "\n").first)
    assert_includes reply.to_json, "corrected_file_count"
    refute_includes File.read(file), "rubocop:enable"
    assert_equal SAMPLE, read_output("edit.rb")
  end
end

class SweepCliTest
  def test_custom_inverse_method_yaml_symbol_settings
    invert = "Style/InvertibleUnlessCondition"
    negative = "Style/InverseMethods"
    configured = lambda do |key, value|
      project_config([invert, negative].map do |code|
        "#{code}:\n  Enabled: true\n  InverseMethods:\n    #{key}: #{value}\n"
      end.join)
    end
    configured.call(":include?", ":exclude?")
    write("edit.rb", "go unless list.include?(x)\n")
    invoke(0, "--only", invert, "-A", "edit.rb")
    assert_equal "go if list.exclude?(x)\n", read_output("edit.rb")
    write("edit.rb", "!list.include?(x)\n!list.exclude?(y)\n")
    invoke(0, "--only", negative, "-A", "edit.rb")
    assert_equal "list.exclude?(x)\nlist.include?(y)\n", read_output("edit.rb")
    settings = YAML.safe_load(invoke(0, "--show-cops", negative).first, permitted_classes: [Symbol])
    assert_equal :exclude?, settings.dig(negative, "InverseMethods", :include?)
    configured.call('"include?"', '"exclude?"')
    write("edit.rb", "!list.include?(x)\ngo unless list.include?(y)\n")
    invoke(0, "--only", "#{negative},#{invert}", "edit.rb")
  end

  def test_nested_flagged_term_configuration_retains_defaults_and_null_removes
    cop = "Naming/InclusiveLanguage"
    write("edit.rb", "# working on replacing whitelist and blacklist\n")
    project_config("#{cop}:\n  Enabled: true\n  FlaggedTerms: {}\n")
    original = check_json(1, "--only", cop, "edit.rb").fetch("diagnostics")
    assert_equal 2, original.size
    project_config("#{cop}:\n  Enabled: true\n  FlaggedTerms:\n    blacklist: {}\n    whitelist:\n")
    updated = check_json(1, "--only", cop, "edit.rb").fetch("diagnostics")
    assert_equal [original.last], updated
  end
end

class SweepCliTest
  def test_disable_uncorrectable_preserves_comments_and_corrects_once_per_line
    project_config("Security/Eval:\n  Enabled: true\nLayout/TrailingWhitespace:\n  Enabled: true\n")
    flags = %w[rubocop -a --disable-uncorrectable -fj edit.rb]
    write("edit.rb", SAMPLE + "eval(x); eval(y) # note\n" + "eval(z)  \n")
    report = JSON.parse(invoke(0, *flags).first)
    offenses = report.fetch("files").first.fetch("offenses")
    assert_equal [COP, "Security/Eval", "Security/Eval", "Security/Eval", "Layout/TrailingWhitespace"], offenses.map { |r| r["cop_name"] }
    assert offenses.all? { |o| o["corrected"] }
    expected = <<~RUBY
      { timeout: 5, timeout: 30 } # rubocop:todo Lint/DuplicateHashKey
      eval(x); eval(y) # note # rubocop:todo Security/Eval
      eval(z) # rubocop:todo Security/Eval
    RUBY
    assert_equal expected, read_output("edit.rb")
    assert_equal 0, JSON.parse(invoke(0, *flags).first).dig("summary", "offense_count")
    assert_equal expected, read_output("edit.rb")
    assert_includes invoke(2, "--disable-uncorrectable", "edit.rb").join, "--autocorrect"
    assert_includes invoke(2, "--disable-uncorrectable", "-a", "--ignore-disable-comments", "edit.rb").join, "directive"
  end

  def test_disable_uncorrectable_never_writes_invalid_or_previewed_sources
    project_config
    out, = invoke(0, "check", "--disable-uncorrectable", "-A", "--stdin", "edit.rb", input: SAMPLE)
    assert_equal "#{SAMPLE.chomp} # rubocop:todo #{COP}\n", out
    invoke(1, "check", "--disable-uncorrectable", "-a", "--dry-run", "edit.rb")
    assert_equal SAMPLE, read_output("edit.rb")
    write("broken.rb", "x = [\n")
    invoke(2, "check", "--disable-uncorrectable", "-A", ".")
    assert_equal SAMPLE, read_output("edit.rb")
  end
end
