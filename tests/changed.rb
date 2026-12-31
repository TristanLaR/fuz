# frozen_string_literal: true

# Git is a development-only fixture builder and reference. invoke runs the
# standalone Fuz binary with an empty environment and an empty PATH.
class FuzCliTest
  def fixture_git(*args)
    env = { "GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => File::NULL, "HOME" => @dir,
            "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_INDEX_FILE" => nil, "GIT_OBJECT_DIRECTORY" => nil }
    out, err, status = Open3.capture3(env, "git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                                      "-c", "commit.gpgSign=false", "-c", "core.hooksPath=#{File::NULL}",
                                      *args, chdir: @dir)
    assert status.success?, "fixture git #{args.inspect}: #{err}"
    out
  end

  def git_project(*init_flags, skip_hash: false)
    project_config
    fixture_git("init", "-q", "-b", "trunk", *init_flags)
    fixture_git("config", "index.skipHash", "true") if skip_hash
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/hello.rb", "puts 'hello'\n")
    write("lib/café.rb", "puts 'bonjour'\n")
    write("lib/gone.rb", "puts 'remove me'\n")
    write("lib/hidden.rb", "puts 'tracked'\n")
    write("lib/script.rb", "#!/usr/bin/env ruby\nputs 'hello'\n")
    fixture_git("add", ".rubocop.yml", "edit.rb", "lib")
  end

  def git_save(message = "Initial")
    fixture_git("commit", "-qm", message)
  end

  def git_paths_since(rev = "HEAD")
    paths = [fixture_git("diff", "--name-only", "--diff-filter=d", "-z", rev),
             fixture_git("ls-files", "--others", "--exclude-standard", "-z", "--", ":/")]
    paths.flat_map { |s| s.split("\0") }.select { |s| s.end_with?(".rb") }.uniq.sort
  end

  def test_changed_without_repo_or_with_stdin_is_an_error
    refute_empty invoke(2, "--changed", "-L").join
    invoke(2, "--changed=", "-L")
    assert_includes invoke(2, "--changed", "--stdin", "edit.rb", input: SAMPLE).last, "--stdin"
  end

  def test_changed_unborn_modified_untracked_staged_deleted_ignored_and_mode_bits
    git_project
    write(".gitignore", "lib/hidden.rb\n*.generated.rb\nignored/\n")
    write(".git/info/exclude", "local.rb\n")
    write("ignored.generated.rb", SAMPLE)
    write("local.rb", SAMPLE)
    write("new.rb", SAMPLE)
    unborn = %w[edit.rb lib/café.rb lib/gone.rb lib/hello.rb lib/hidden.rb lib/script.rb new.rb]
    assert_equal unborn, invoke(0, "--changed", "-L").first.lines(chomp: true)
    git_save
    assert_equal ["new.rb"], invoke(0, "-L", "--changed").first.lines(chomp: true)
    write("lib/hidden.rb", SAMPLE)
    write("lib/café.rb", "puts :edited\n")
    write("lib/name with spaces.rb", SAMPLE)
    write("lib/.gitignore", "*.rb\n!café.rb\n!new*.rb\n")
    fixture_git("add", "--force", "lib/name with spaces.rb")
    write("lib/ignore.rb", SAMPLE)
    write("lib/new1.rb", SAMPLE)
    File.unlink(File.join(@dir, "lib/gone.rb"))
    File.chmod(0o755, File.join(@dir, "lib/script.rb"))
    expected = git_paths_since
    assert_equal expected, invoke(0, "--changed", "-L", ".").first.lines(chomp: true)
    assert_equal expected.grep(%r{^lib/}), invoke(0, "-L", "--changed", "lib").first.lines(chomp: true)
    assert_empty invoke(0, "-L", "--changed", "edit.rb").first
    report = JSON.parse(invoke(1, "--changed", "-fjson", ".").first)
    assert_equal expected, report.fetch("files").map { |row| row.fetch("path") }
    assert_equal 4, report.dig("summary", "offense_count")
    fixture_git("update-index", "--index-version=4")
    assert_equal expected, invoke(0, "--changed", "-L").first.lines(chomp: true)
  end

  def test_changed_reuses_ignored_directories_only_within_one_selection
    git_project
    FileUtils.mkdir_p(File.join(@dir, "generated"))
    write("generated/tracked.rb", "puts :before\n")
    fixture_git("add", "generated/tracked.rb")
    git_save
    write("generated/tracked.rb", SAMPLE)
    write("lib/hello.rb", SAMPLE)
    write("visible.rb", SAMPLE)
    literals = 100.times.map { |i| format("ignored%03d\n", i) }.join
    write(".gitignore", literals + "generated/\nlib/*.rb\n")
    write("lib/.gitignore", "!keep.rb\n")
    write("lib/drop.rb", SAMPLE)
    write("lib/keep.rb", SAMPLE)
    5000.times { |i| write("generated/#{i}.rb", SAMPLE) }

    expected = git_paths_since
    assert_equal %w[generated/tracked.rb lib/hello.rb lib/keep.rb visible.rb], expected
    assert_equal expected, invoke(0, "check", "--changed", "-L").first.lines(chomp: true)

    write("lib/.gitignore", "!drop.rb\n")
    expected = git_paths_since
    assert_equal %w[generated/tracked.rb lib/drop.rb lib/hello.rb visible.rb], expected
    assert_equal expected, invoke(0, "check", "--changed", "-L").first.lines(chomp: true)
  end

  def test_changed_skip_hash_matches_checksummed_index_without_rewriting_it
    git_project("--object-format=sha1", skip_hash: true)
    git_save
    write("lib/hello.rb", SAMPLE)
    write("new.rb", SAMPLE)
    write(".gitignore", "ignored.rb\n")
    write("ignored.rb", SAMPLE)
    expected = git_paths_since
    assert_equal %w[lib/hello.rb new.rb], expected

    index = File.join(@dir, ".git/index")
    skipped = File.binread(index)
    assert_equal "\0" * 20, skipped.byteslice(-20, 20)
    assert_equal expected, invoke(0, "--changed", "-L").first.lines(chomp: true)
    assert_equal skipped, File.binread(index)

    fixture_git("config", "index.skipHash", "false")
    fixture_git("read-tree", "HEAD")
    checked = File.binread(index)
    refute_equal "\0" * 20, checked.byteslice(-20, 20)
    assert_equal expected, invoke(0, "--changed", "-L").first.lines(chomp: true)
    assert_equal checked, File.binread(index)
  end

  def test_changed_loose_packed_and_annotated_revisions
    git_project
    git_save
    fixture_git("tag", "-a", "-m", "Baseline", "base")
    fixture_git("branch", "topic/first")
    oid = fixture_git("rev-parse", "HEAD").strip
    write("edit.rb", "puts 'clean'\n")
    fixture_git("add", "edit.rb")
    git_save("Second")
    write("lib/café.rb", "puts 'coucou'\n")
    2.times do |i|
      if i.positive?
        fixture_git("repack", "-adq")
        fixture_git("prune-packed")
        fixture_git("pack-refs", "--all", "--prune")
      end
      assert_equal ["lib/café.rb"], invoke(0, "-L", "--changed=HEAD").first.lines(chomp: true)
      expected = git_paths_since("base")
      %W[HEAD~ HEAD^ HEAD~1 HEAD^1 topic/first refs/heads/topic/first base base^0 #{oid} #{oid[0, 9]}].each do |rev|
        assert_equal expected, invoke(0, "--changed=#{rev}", "-L").first.lines(chomp: true), rev
      end
      assert_equal expected, invoke(0, "-L", "--changed", "HEAD~1", ".").first.lines(chomp: true)
      assert_equal ["edit.rb"], invoke(0, "--changed=HEAD~1", "-L", "edit.rb").first.lines(chomp: true)
    end
    fixture_git("branch", "lib")
    assert_equal ["lib/café.rb"], invoke(0, "-L", "--changed=lib").first.lines(chomp: true)
    assert_includes invoke(2, "-L", "--changed", "lib").join, "both a path"
    assert_equal ["lib/café.rb"], invoke(0, "-L", "--changed", "./lib").first.lines(chomp: true)
    refute_empty invoke(2, "-L", "--changed=unknown_revision").join
    refute_empty invoke(2, "-L", "--changed=HEAD~2").join
    refute_empty invoke(2, "-L", "--changed=../../outside").join
  end

  def test_unchanged_sources_and_git_state_cannot_be_overwritten_by_reports
    git_project
    git_save
    write("lib/other.rb", SAMPLE)
    original = read_output(".git/HEAD")
    assert_includes invoke(2, "--changed", "-o", "edit.rb", ".").join, "source file"
    assert_equal SAMPLE, read_output("edit.rb")
    assert_includes invoke(2, "--changed", "-o", ".git/HEAD", ".").join, "Git metadata"
    assert_equal original, read_output(".git/HEAD")
    refute_empty invoke(2, "--changed=lib", "-L").join
  end

  def test_changed_sha256_and_attributes
    git_project("--object-format=sha256")
    write(".gitattributes", "*.rb text eol=lf\n")
    fixture_git("add", ".gitattributes")
    git_save
    write("lib/hello.rb", "puts 'hello'\r\n")
    write("edit.rb", "puts 'replaced'\r\n")
    assert_equal ["edit.rb"], git_paths_since
    assert_equal ["edit.rb"], invoke(0, "--changed", "-L").first.lines(chomp: true)
    write(".gitattributes", "edit.rb filter=example\n")
    assert_includes invoke(2, "--changed", "-L").join, "conversion"
  end

  def assert_diff_applies(sources, only = "Layout/TrailingWhitespace")
    fixture_git("init", "-q")
    sources.each do |name, source|
      FileUtils.mkdir_p(File.dirname(File.join(@dir, name)))
      write(name, source)
      File.chmod(0o644, File.join(@dir, name))
    end
    paths = sources.keys
    fixture_git("add", "--", *paths)
    snapshot = lambda do
      paths.to_h do |name|
        path = File.join(@dir, name)
        [name, [File.binread(path), File.stat(path).mode & 0o777]]
      end
    end
    before = snapshot.call
    args = ["check", "--only", only]
    patch = invoke(1, *args, "--diff", *paths).first.b
    assert_equal before, snapshot.call
    write("fix.patch", patch)
    fixture_git("apply", "--check", "fix.patch")
    fixture_git("apply", "fix.patch")
    applied = snapshot.call
    fixture_git("checkout", "--", *paths)
    assert_equal before, snapshot.call
    invoke(0, *args, "--fix", *paths)
    assert_equal snapshot.call, applied
    patch
  end

  def test_diff_git_paths_and_modes
    sources = {
      "a.rb" => "puts 1  \n",
      "lib/a.rb" => "puts 2  \n",
      "lib/has space.rb" => "puts 3  \n",
      "bin/mode only.rb" => "#!/usr/bin/env ruby\nputs 4\n",
      "bin/mixed\t\"file.rb" => "#!/usr/bin/env ruby\nputs 5  \n"
    }
    patch = assert_diff_applies(sources, "Layout/TrailingWhitespace,Lint/ScriptPermission")
    assert_equal 2, patch.scan(/^old mode /).size
  end

  def test_diff_preserves_encoded_bytes
    sources = {
      "latin.rb" => "# encoding: iso-8859-1\nputs \"\xE9\"  \n".b,
      "bom.rb" => "\uFEFFputs 'hé'  \n",
      "crlf.rb" => "# keep\r\nputs 1  \r\n__END__\r\nraw  \r\n",
      "sjis.rb" => "# coding: Windows-31J\nputs '日本語'  \n".encode("Windows-31J").b
    }
    patch = assert_diff_applies(sources)
    sources.each do |name, source|
      # Disk corrections normalize code to LF and preserve the DATA section.
      expected = name == "crlf.rb" ? "# keep\nputs 1\n__END__\r\nraw  \r\n" : source.b.sub("  \n", "\n")
      assert_equal expected, File.binread(File.join(@dir, name))
    end
    assert_includes patch, "\xE9".b
  end

  def test_diff_distant_corrections
    lines = (1..100).map { |i| "# line #{i}" }
    lines.first << "  "
    lines.last << "  "
    patch = assert_diff_applies("comments.rb" => lines.join("\n"))
    assert_equal ["@@ -1,4 +1,4 @@", "@@ -97,4 +97,4 @@"], patch.lines(chomp: true).grep(/^@@/)
    assert_equal ["-# line 1  ", "-# line 100  "], patch.lines(chomp: true).grep(/^-#/)
    assert_equal ["+# line 1", "+# line 100"], patch.lines(chomp: true).grep(/^\+#/)
    assert_equal 6, patch.lines.grep(/^ /).size
    assert_equal 2, patch.scan(/No newline at end of file/).size
  end

  def test_diff_paths_from_subdirectory
    fixture_git("init", "-q")
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    %w[a.rb lib/a.rb lib/b.rb parent.rb].each { |name| write(name, "puts 1  \n") }
    args = %w[check --only Layout/TrailingWhitespace]
    root = @dir
    begin
      @dir = File.join(root, "lib")
      paths = ["./a.rb", File.join(@dir, "b.rb"), "../parent.rb"]
      patch = invoke(1, *args, "--diff", *paths).first
    ensure
      @dir = root
    end
    write("fix.patch", patch)
    fixture_git("apply", "--check", "fix.patch")
    fixture_git("apply", "fix.patch")
    assert_equal "puts 1  \n", File.binread(File.join(root, "a.rb"))
    %w[lib/a.rb lib/b.rb parent.rb].each do |name|
      assert_equal "puts 1\n", File.binread(File.join(root, name))
    end
  end

  def test_diff_resolves_directory_aliases_at_the_worktree_boundary
    fixture_git("init", "-q")
    write("inside.rb", "puts 1  \n")
    args = %w[check --only Layout/TrailingWhitespace --diff]
    Dir.mktmpdir("fuz-alias-") do |other|
      File.symlink(@dir, File.join(other, "project"))
      aliased = File.join(other, "project", "inside.rb")
      patch, = invoke(1, *args, aliased)
      assert_includes patch.lines, "diff --git a/inside.rb b/inside.rb\n"

      assert_equal patch, invoke(1, *args, aliased, "inside.rb").first

      File.binwrite(File.join(other, "outside.rb"), "puts 1  \n")
      File.symlink(other, File.join(@dir, "linked"))
      patch, error = invoke(2, *args, "linked/outside.rb")
      assert_empty patch
      assert_includes error, "cannot create a patch outside the working tree"
    end
  end

  def test_diff_encoded_output_routes
    source = "# encoding: iso-8859-1\nputs \"\xE9\"  \n".b
    write("latin.rb", source)
    args = %w[check --only Layout/TrailingWhitespace --diff]
    expected = invoke(1, *args, "latin.rb").first.b
    assert_includes expected, "\xE9".b
    assert_equal expected, invoke(1, *args, "--stdin", "latin.rb", input: source).first.b
    assert_equal expected, invoke(1, *args, "--stderr", "latin.rb").last.b
    assert_empty invoke(1, *args, "--out", "out.patch", "latin.rb").first
    assert_equal expected, File.binread(File.join(@dir, "out.patch"))
    assert_equal source, File.binread(File.join(@dir, "latin.rb"))
  end

  def test_diff_insertions_and_deletions
    source = "# frozen_string_literal: true\nputs 1\n" + ("# same\n" * 20) + "\n\n\nputs 2\n"
    patch = assert_diff_applies({ "lines.rb" => source }, "Layout/EmptyLineAfterMagicComment,Layout/EmptyLines")
    assert_includes patch.lines, "+\n"
    assert_includes patch.lines, "-\n"
    assert_equal 2, patch.lines.grep(/^@@/).size
  end
end

class FuzCliTest
  def test_changed_sparse_index_uses_indexed_ignore_rules
    git_project
    write("lib/.gitignore", "skip*.rb\nhello.rb\n")
    fixture_git("add", "lib/.gitignore")
    git_save
    fixture_git("sparse-checkout", "set", "--cone", "--sparse-index", "other")
    fixture_git("update-index", "--index-version=4")
    assert_includes fixture_git("ls-files", "--sparse").lines(chomp: true), "lib/"
    index = File.join(@dir, ".git/index")
    before = File.binread(index)
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    write("lib/hello.rb", SAMPLE)
    write("lib/new.rb", SAMPLE)
    write("lib/skip1.rb", SAMPLE)
    expected = git_paths_since
    assert_equal %w[lib/hello.rb lib/new.rb], expected
    # Git may expand entries after noticing a file outside the cone.
    File.binwrite(index, before)
    assert_equal expected, invoke(0, "--changed", "-L").first.lines(chomp: true)
    assert_equal before, File.binread(index)
    refute File.exist?(File.join(@dir, "lib/.gitignore"))
  end

  def test_changed_sparse_index_tracks_cone_changes_without_expanding
    git_project
    FileUtils.mkdir_p(File.join(@dir, "other"))
    write("other/file.rb", "puts :original\n")
    write(".gitignore", "*.ignored.rb\n")
    fixture_git("add", "other", ".gitignore")
    git_save
    fixture_git("sparse-checkout", "init", "--cone", "--sparse-index")
    index = File.join(@dir, ".git/index")
    [["lib", "hello.rb", "other"], ["other", "file.rb", "lib"]].each do |cone, file, outside|
      fixture_git("sparse-checkout", "set", cone)
      write("#{cone}/#{file}", SAMPLE)
      write("#{cone}/new.rb", SAMPLE)
      write("#{cone}/skip.ignored.rb", SAMPLE)
      expected = git_paths_since
      assert_includes fixture_git("ls-files", "--sparse").lines(chomp: true), "#{outside}/"
      before = File.binread(index)
      assert_equal expected, invoke(0, "--changed", "-L").first.lines(chomp: true)
      assert_equal before, File.binread(index)
      refute File.exist?(File.join(@dir, outside))
      broken = before.dup
      broken[broken.rindex("sdir"), 4] = "TEST"
      broken[-20, 20] = "\0" * 20
      File.binwrite(index, broken)
      invoke(2, "--changed", "-L")
      File.binwrite(index, before)
      fixture_git("sparse-checkout", "reapply", "--no-sparse-index")
      assert_equal expected, invoke(0, "--changed", "-L").first.lines(chomp: true)
      fixture_git("restore", "#{cone}/#{file}")
      %w[new.rb skip.ignored.rb].each { |name| File.unlink(File.join(@dir, cone, name)) }
      fixture_git("sparse-checkout", "reapply", "--sparse-index")
    end
  end
end

class FuzCliTest
  def test_changed_reftable_matches_files
    skip "Git lacks reftable support" unless Open3.capture2e("git", "init", "-h").first.include?("--ref-format")
    root = @dir
    results = %w[files reftable].map do |format|
      @dir = File.join(root, format)
      FileUtils.mkdir_p(@dir)
      write("edit.rb", SAMPLE)
      git_project("--ref-format=#{format}")
      git_save
      fixture_git("branch", "base")
      fixture_git("tag", "-am", "initial", "initial")
      fixture_git("symbolic-ref", "refs/heads/alias", "refs/heads/base")
      write("lib/hello.rb", "puts :second\n")
      fixture_git("commit", "-qam", "second")
      write("edit.rb", SAMPLE + "\n")
      rows = []
      compare = lambda do |rev|
        flag = rev == "HEAD" ? "--changed" : "--changed=#{rev}"
        rows << invoke(0, flag, "-L").first.lines(chomp: true)
        assert_equal git_paths_since(rev), rows.last
      end
      %w[HEAD base alias initial].each { |rev| compare.call(rev) }
      fixture_git("branch", "-f", "base", "HEAD")
      compare.call("alias")
      fixture_git("branch", "-D", "base")
      invoke(2, "--changed=base", "-L")
      fixture_git("reflog", "expire", "--expire=all", "--all")
      compare.call("HEAD")
      fixture_git("checkout", "-q", "--detach")
      write(".git/reftable/inactive.ref", "ignored") if format == "reftable"
      compare.call("HEAD")
      fixture_git("worktree", "add", "-q", "--detach", "linked", "initial")
      @dir = File.join(@dir, "linked")
      write("lib/gone.rb", SAMPLE)
      %w[HEAD trunk initial].each { |rev| compare.call(rev) }
      @dir = File.dirname(@dir)
      if format == "reftable"
        stack = File.join(@dir, ".git/reftable")
        manifest = File.join(stack, "tables.list")
        active = File.binread(manifest)
        last = active.lines(chomp: true).last
        table = File.join(stack, last)
        File.binwrite(manifest, active + last + "\n")
        invoke(2, "--changed", "-L")
        File.binwrite(manifest, active)
        bytes = File.binread(table)
        File.binwrite(table, bytes[0...-1])
        invoke(2, "--changed", "-L")
        File.unlink(table)
        invoke(2, "--changed=trunk", "-L")
      end
      rows
    end
    assert_equal results.first, results.last
  ensure
    @dir = root if root
  end
end
