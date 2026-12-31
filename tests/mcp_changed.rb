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
