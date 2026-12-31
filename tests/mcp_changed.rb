# frozen_string_literal: true

require_relative "cli"

class FuzCliTest
  def tool_text(tool, error: false, **args)
    request = { jsonrpc: "2.0", id: 1, method: "tools/call",
                params: { name: "rubocop_#{tool}", arguments: args } }
    out, err = invoke(0, "--mcp", input: request.to_json + "\n")
    assert_empty err
    result = JSON.parse(out).fetch("result")
    assert_equal error, result.fetch("isError"), out
    result.fetch("content").first.fetch("text")
  end

  def changed_call(tool, error: false, **args)
    text = tool_text(tool, error: error, **args)
    error ? text : JSON.parse(text)
  end

  def assert_mcp_selection(path, candidates, expected, changed: false)
    cop = "Layout/TrailingWhitespace"
    args = { path: path, only: [cop], changed: changed }
    before = candidates.to_h { |name| [name, read_output(name)] }
    flags = changed ? ["--changed=HEAD"] : []
    out, = invoke(1, "rubocop", "--format", "json", "--only", cop, *flags, path)
    cli = JSON.parse(out).fetch("files").map { |file| file.fetch("path") }.sort
    assert_equal expected.sort, cli
    inspect = changed_call("inspection", **args)
    preview = changed_call("autocorrection", **args, safety: true, dry_run: true, apply: true)
    [inspect, preview].each do |result|
      assert_equal cli, result.fetch("files").map { |file| file.fetch("path") }.sort
      assert_equal cli.size, result.dig("summary", "target_file_count")
    end
    preview.fetch("files").each { |file| assert_includes file.fetch("diff"), "-run  " }
    before.each { |name, source| assert_equal source, read_output(name), name }
    applied = changed_call("autocorrection", **args, safety: true, apply: true)
    assert_equal cli, applied.fetch("files").map { |file| file.fetch("path") }.sort
    assert_equal cli.size, applied.dig("summary", "corrected_file_count")
    before.each do |name, source|
      assert_equal(cli.include?(name) ? "run\n" : source, read_output(name), name)
    end
  end

  def test_mcp_nested_relative_parents_match_cli_selection_and_preview
    FileUtils.mkdir_p(File.join(@dir, "config"))
    write(".rubocop.yml", "inherit_from: [first.yml, config/team.yml]\n")
    write("first.yml", "AllCops:\n  Exclude: ['edit.rb']\n")
    write("config/team.yml", "inherit_from: ../.rubocop_todo.yml\n")
    write(".rubocop_todo.yml", "AllCops:\n  Exclude: ['skip.rb']\n")
    files = %w[edit.rb skip.rb]
    files.each { |file| write(file, "run  \n") }
    args = { path: "edit.rb", only: ["Layout/TrailingWhitespace"] }
    cli = JSON.parse(invoke(1, "rubocop", "-f", "json", "--only", args[:only].first, "edit.rb").first)
    mcp = changed_call("inspection", **args)
    assert_equal cli.dig("files", 0, "offenses", 0, "location"), mcp.dig("files", 0, "offenses", 0, "location")
    preview = changed_call("autocorrection", **args, safety: true, dry_run: true)
    patch = invoke(1, "check", "--diff", "--only", args[:only].first, "edit.rb").first
    assert_includes patch, preview.dig("files", 0, "diff")
    assert_mcp_selection(".", files, ["edit.rb"])
  end

  def test_mcp_failed_inheritance_never_applies
    write("edit.rb", "run  \n")
    write(".rubocop.yml", "inherit_from: parent.yml\n")
    File.symlink(".rubocop.yml", File.join(@dir, "link.yml"))
    File.symlink("..", File.join(@dir, "escape"))
    ["inherit_from: .rubocop.yml", "inherit_from: ../outside.yml", "inherit_from: link.yml",
     "inherit_from: escape/outside.yml", "inherit_from: missing.yml", "inherit_from: '*.yml'",
     "inherit_from: https://example.org/base.yml", "inherit_gem:\n  example: base.yml"].each do |config|
      write("parent.yml", config + "\n")
      error = changed_call("autocorrection", path: "edit.rb", only: ["Layout/TrailingWhitespace"],
                           safety: true, apply: true, error: true)
      refute_empty error
      assert_equal "run  \n", read_output("edit.rb")
    end
  end

  def indexed_workspace
    write(".rubocop.yml", <<~YAML)
      AllCops:
        UseProjectIndex: true
        DisabledByDefault: true
      Lint/ArgumentMismatch:
        Enabled: true
      Layout/TrailingWhitespace:
        Enabled: true
    YAML
    write("api.rb", "class API; def self.read(x); end; end\n")
    write("edit.rb", "API.read()\n")
  end

  def test_mcp_request_index_matches_cli_and_replaces_unsaved_source
    indexed_workspace
    Open3.popen3(@exe, "--mcp", chdir: @dir) do |stdin, stdout, _stderr, wait|
      [1, 0].each do |status|
        write("api.rb", "class API; def self.read; end; end\n") if status.zero?
        cli = JSON.parse(invoke(status, "check", "-f", "json", "edit.rb").first)
        stdin.puts JSON.generate(jsonrpc: "2.0", id: status + 1, method: "tools/call",
                                 params: { name: "rubocop_inspection", arguments: { path: "edit.rb" } })
        result = JSON.parse(stdout.readline).fetch("result")
        refute result.fetch("isError")
        files = JSON.parse(result.dig("content", 0, "text")).fetch("files")
        assert_equal cli.fetch("diagnostics").map { |d| d.fetch("code") },
                     files.flat_map { |f| f.fetch("offenses").map { |o| o.fetch("cop_name") } }
      end
      stdin.close
      assert wait.value.success?
    end
    pending = "class API; def self.read(x, y); end; end\nAPI.read(1)\n"
    cli = JSON.parse(invoke(1, "check", "-f", "json", "--stdin", "api.rb", input: pending).first)
    report = changed_call("inspection", path: "api.rb", source_code: pending)
    offense = report.dig("files", 0, "offenses", 0)
    assert_equal cli.dig("diagnostics", 0, "code"), offense.fetch("cop_name")
    assert_includes offense.fetch("message"), cli.dig("diagnostics", 0, "message")
    assert_includes offense.fetch("message"), "expected 2"
  end

  def test_mcp_all_indexed_checks_match_cli
    indexed_workspace
    cops = %w[Lint/ArgumentMismatch Lint/DeprecatedReference Lint/NameTypo Lint/SuperArgumentMismatch]
    config = read_output(".rubocop.yml")
    cops.drop(1).each { |cop| config += "#{cop}:\n  Enabled: true\n" }
    write(".rubocop.yml", config)
    write("api.rb", <<~RUBY)
      class API
        # @deprecated Use load
        def self.read(path, binary: false); end
        def render(arg); end
        TOTAL = 42
      end
    RUBY
    write("edit.rb", <<~RUBY)
      API.read()
      API::TOTLA
      class Child < API
        def render(arg)
          super()
        end
      end
    RUBY
    cli = JSON.parse(invoke(1, "check", "-f", "json", "edit.rb").first)
    report = changed_call("inspection", path: "edit.rb")
    expected = cli.fetch("diagnostics").map { |d| [d.fetch("code"), d.dig("start", "line")] }
    assert_equal cops, expected.map(&:first).sort
    actual = report.dig("files", 0, "offenses").map { |o| [o.fetch("cop_name"), o.dig("location", "start_line")] }
    assert_equal expected.sort, actual.sort
  end

  def test_mcp_index_infers_workspace_ruby_version
    indexed_workspace
    write(".ruby-version", "3.4.0\n")
    write("modern.rb", "def current_version = 3\n")
    cli = JSON.parse(invoke(1, "check", "-f", "json", "edit.rb").first)
    report = changed_call("inspection", path: "edit.rb")
    assert_equal "Lint/ArgumentMismatch", cli.dig("diagnostics", 0, "code")
    assert_equal cli.dig("diagnostics", 0, "code"), report.dig("files", 0, "offenses", 0, "cop_name")
  end

  def test_mcp_index_reports_invalid_overlay_as_syntax
    indexed_workspace
    args = { path: "edit.rb", source_code: "def broken(\n" }
    report = changed_call("inspection", **args)
    offense = report.dig("files", 0, "offenses", 0)
    assert_equal "Lint/Syntax", offense.fetch("cop_name")
    assert_operator offense.dig("location", "start_line"), :>=, 1
    error = tool_text("autocorrection", **args, safety: true, error: true)
    assert_match(/\Aedit\.rb: /, error)
    assert_equal "API.read()\n", read_output("edit.rb")
  end

  def test_mcp_index_rejects_linked_directory_before_writing
    indexed_workspace
    write("edit.rb", "API.read()  \n")
    Dir.mktmpdir do |outside|
      File.write(File.join(outside, "shared.rb"), "class Shared; end\n")
      File.symlink(outside, File.join(@dir, "lib"))
      error = changed_call("autocorrection", path: "edit.rb", safety: true, apply: true, error: true)
      assert_includes error, "cannot index symbolic link"
      assert_includes error, "/lib"
      assert_equal "API.read()  \n", read_output("edit.rb")
    end
  end

  def test_mcp_incomplete_index_withholds_corrections
    indexed_workspace
    write("edit.rb", "API.read()  \n")
    write("bad.rb", "def broken(\n")
    ["bad.rb", "outside.rb"].each do |name|
      if name == "outside.rb"
        File.unlink(File.join(@dir, "bad.rb"))
        File.symlink("../missing.rb", File.join(@dir, name))
      end
      error = changed_call("autocorrection", path: "edit.rb", safety: true, apply: true, error: true)
      assert_includes error, "Incomplete project index"
      assert_includes error, name
      assert_equal "API.read()  \n", read_output("edit.rb")
    end
  end

  def test_mcp_directory_selection_and_explicit_hidden_root
    FileUtils.mkdir_p(File.join(@dir, "lib/.cache"))
    files = %w[edit.rb lib/main.rb lib/.cache/file.rb lib/main.foo]
    files.each { |name| write(name, "run  \n") }
    assert_mcp_selection(".", files, %w[edit.rb lib/main.rb])
    assert_mcp_selection("lib/.cache", files, ["lib/.cache/file.rb"])
  end

  def test_mcp_replacement_and_merged_includes_before_changed
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    files = %w[edit.rb lib/main.rb lib/main.foo lib/control.foo]
    files.each { |name| write(name, "run  \n") }
    config = "AllCops:\n  Include: ['lib/**/*.foo']\n"
    write(".rubocop.yml", config)
    assert_mcp_selection(".", files, %w[lib/main.foo lib/control.foo])
    write(".rubocop.yml", "inherit_mode:\n  merge: [Include]\n" + config)
    fixture_git("init", "-q")
    fixture_git("add", "edit.rb")
    git_save
    write("lib/main.foo", "run  \n")
    write("lib/control.foo", "run  \n")
    assert_mcp_selection(".", files, %w[lib/main.rb lib/main.foo lib/control.foo], changed: true)
  end

  def test_mcp_nested_directory_inherits_workspace_exclusions
    FileUtils.mkdir_p(File.join(@dir, "lib/generated"))
    write(".rubocop.yml", "AllCops:\n  Exclude: ['lib/generated/**/*']\n")
    write("lib/.rubocop.yml", "AllCops:\n  NewCops: disable\n")
    files = %w[lib/generated/skip.rb lib/main.rb]
    files.each { |name| write(name, "run  \n") }
    assert_mcp_selection("lib", files, ["lib/main.rb"])
  end

  def test_mcp_workspace_config_under_dot_config
    FileUtils.mkdir_p(File.join(@dir, ".config/rubocop"))
    write(".config/rubocop/config.yml", "AllCops:\n  Exclude: ['../../skip.rb']\n")
    files = %w[edit.rb skip.rb .hidden.rb]
    files.each { |name| write(name, "run  \n") }
    assert_mcp_selection(".", files, ["edit.rb"])
  end

  def test_mcp_directory_apply_confines_custom_includes
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/.rubocop.yml", "AllCops:\n  Include: ['**/*.foo']\n")
    write("lib/main.foo", "run  \n")
    write("hidden.foo", "run  \n")
    File.symlink("../hidden.foo", File.join(@dir, "lib/link.foo"))
    args = { path: "lib", only: ["Layout/TrailingWhitespace"], safety: true, apply: true }
    result = changed_call("autocorrection", **args)
    assert_equal ["lib/main.foo"], result.fetch("files").map { |file| file.fetch("path") }
    assert_equal "run\n", read_output("lib/main.foo")
    assert_equal "run  \n", read_output("hidden.foo")
    write("lib/main.foo", "run  \n")
    File.rename(File.join(@dir, "lib/.rubocop.yml"), File.join(@dir, "config.yml"))
    File.symlink("../config.yml", File.join(@dir, "lib/.rubocop.yml"))
    assert_includes changed_call("autocorrection", **args, error: true), "Unsafe configuration path"
    assert_equal "run  \n", read_output("lib/main.foo")
  end

  def test_mcp_script_permission_is_disk_only_and_report_only
    path = File.join(@dir, "script.rb")
    source = "#!/usr/bin/env ruby\nrun\n"
    cop = "Lint/ScriptPermission"
    args = { path: "script.rb", only: [cop] }
    [[source, 0o644, 1], [source, 0o755, 0], ["run\n", 0o644, 0]].each do |text, mode, count|
      write("script.rb", text)
      File.chmod(mode, path)
      cli = check_json(count, "--only", cop, "script.rb").fetch("diagnostics")
      assert_equal [cop] * count, cli.map { |d| d.fetch("code") }
      assert_empty changed_call("inspection", **args, source_code: text).fetch("files")
      [{}, { dry_run: true, apply: true }, { apply: true }].each do |flags|
        result = if flags.empty?
                   changed_call("inspection", **args)
                 else
                   changed_call("autocorrection", **args, safety: false, **flags)
                 end
        assert_equal 0, result.dig("summary", "corrected_file_count") unless flags.empty?
        offenses = result.fetch("files").flat_map { |file| file.fetch("offenses") }
        assert_equal [cop] * count, offenses.map { |d| d.fetch("cop_name") }
        offenses.each { |d| refute d.fetch("correctable") }
        assert_equal text, File.binread(path)
        assert_equal mode, File.stat(path).mode & 0o777
      end
    end
    write("script.rb", source.sub("run", "run  "))
    mixed = changed_call("autocorrection", path: "script.rb", apply: true, safety: false,
                         only: [cop, "Layout/TrailingWhitespace"])
    assert_equal 1, mixed.dig("summary", "corrected_file_count")
    assert_equal [cop], mixed.fetch("files").first.fetch("offenses").map { |d| d.fetch("cop_name") }
    assert_equal source, File.binread(path)
    assert_equal 0o644, File.stat(path).mode & 0o777
    File.symlink("script.rb", File.join(@dir, "link.rb"))
    error = changed_call("autocorrection", **args, path: "link.rb", safety: false, apply: true, error: true)
    assert_includes error, "Unsafe file path"
    assert_equal 0o644, File.stat(path).mode & 0o777
  end

  def test_mcp_changed_inspection
    git_project
    git_save
    write("lib/hello.rb", SAMPLE)
    fixture_git("add", "lib/hello.rb")
    git_save("Second")
    write("lib/café.rb", SAMPLE)
    write(".gitignore", "ignored.rb\n")
    write("ignored.rb", SAMPLE)
    write("new.rb", SAMPLE)
    inspect_paths = lambda do |changed, path = "."|
      result = changed_call("inspection", changed: changed, path: path, only: [COP])
      result.fetch("files").map { |file| file.fetch("path") }.sort
    end
    assert_equal %w[lib/café.rb new.rb], inspect_paths.call(true)
    assert_equal %w[lib/café.rb lib/hello.rb], inspect_paths.call("HEAD~1", "lib")
    assert_empty inspect_paths.call(true, "edit.rb")
    assert_equal ["edit.rb"], inspect_paths.call(false, "edit.rb")
    literal = "file;touch injected.rb"
    write(literal, SAMPLE)
    assert_equal [literal], inspect_paths.call(true, literal)
    refute File.exist?(File.join(@dir, "injected.rb"))
  end

  def test_mcp_applies_hard_links_in_one_batch
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/one.rb", "p :one  \n")
    File.link(File.join(@dir, "lib/one.rb"), File.join(@dir, "lib/two.rb"))
    result = changed_call("autocorrection", path: "lib", safety: true, apply: true,
                          only: ["Layout/TrailingWhitespace"])
    assert_equal 2, result.dig("summary", "corrected_file_count")
    assert_equal "p :one\n", read_output("lib/two.rb")
    assert File.identical?(File.join(@dir, "lib/one.rb"), File.join(@dir, "lib/two.rb"))
  end

  def test_mcp_withholds_other_corrections_on_a_read_only_or_invalid_target
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/a.rb", "p :one  \n")
    ["p :two  \n", "def incomplete(\n"].each do |source|
      write("lib/z.rb", source)
      File.chmod(0o444, File.join(@dir, "lib/z.rb")) if source.start_with?("p ")
      error = changed_call("autocorrection", path: "lib", safety: true, apply: true,
                           only: ["Layout/TrailingWhitespace"], error: true)
      assert_includes error, "lib/z.rb"
      assert_equal "p :one  \n", read_output("lib/a.rb")
      assert_equal source, read_output("lib/z.rb")
      File.chmod(0o644, File.join(@dir, "lib/z.rb"))
    end
  end

  def test_mcp_inline_correction_reports_invalid_source_without_writing
    invalid = "def incomplete(\n"
    disk = "p :disk  \n"
    write("a.rb", disk)
    args = { path: "a.rb", safety: true, only: ["Layout/TrailingWhitespace"] }
    [{}, { dry_run: true }, { apply: true }, { apply: true, dry_run: true }].each do |mode|
      correct = ->(source, **opts) { tool_text("autocorrection", source_code: source, **args, **mode, **opts) }
      error = correct.call(invalid, error: true)
      assert_match(/\Aa\.rb: \S/, error)
      refute_includes error, invalid
      assert_equal "p :ok\n", correct.call("p :ok\n")
      assert_equal "p :ok\n", correct.call("p :ok  \n")
      assert_equal disk, read_output("a.rb")
    end
  end

  def test_mcp_preview_and_apply_report_invalid_files_without_writing
    invalid = "def incomplete(\n"
    write("a.rb", invalid)
    args = { path: "a.rb", safety: true, only: ["Layout/TrailingWhitespace"] }
    [{}, { dry_run: true }, { apply: true, dry_run: true }].each do |mode|
      file = changed_call("autocorrection", **args, **mode).fetch("files").first
      refute file.fetch("corrected")
      assert_includes file.fetch("offenses").map { |offense| offense.fetch("cop_name") }, "Lint/Syntax"
      assert_equal invalid, read_output("a.rb")
    end
    assert_match(/\Aa\.rb: \S/, changed_call("autocorrection", **args, apply: true, error: true))
    assert_equal invalid, read_output("a.rb")
  end

  def test_mcp_changed_autocorrection
    source = "# rubocop:enable #{COP}\n"
    args = { safety: true, only: ["Lint/RedundantCopEnableDirective"], changed: true }
    write("clean.rb", source)
    correct = ->(**opts) { changed_call("autocorrection", **args.merge(opts)) }
    correct.call(error: true, apply: true)
    assert_equal source, read_output("clean.rb")
    fixture_git("init", "-q")
    fixture_git("add", "clean.rb", "edit.rb")
    git_save
    write("new.rb", source)
    correct.call(error: true, apply: true, source_code: source)
    ["", "unknown", "HEAD;touch injected"].each do |revision|
      correct.call(error: true, apply: true, changed: revision)
    end
    refute File.exist?(File.join(@dir, "injected"))
    preview = correct.call
    assert_equal ["new.rb"], preview.fetch("files").map { |file| file.fetch("path") }
    assert_includes preview.fetch("files").first.fetch("diff"), "rubocop:enable"
    assert_equal preview, correct.call(apply: true, dry_run: true)
    assert_equal source, read_output("new.rb")
    assert_equal 1, correct.call(changed: "HEAD", apply: true).dig("summary", "corrected_file_count")
    refute_equal source, read_output("new.rb")
    assert_equal source, read_output("clean.rb")
  end
end
