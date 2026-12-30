# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class SweepCacheTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("SWEEP_BIN", File.expand_path("../sweep", __dir__)))
  SOURCE = "{ a: 1, a: 2 }  \n"
  CONFIG = "AllCops:\n  DisabledByDefault: true\nLint/DuplicateHashKey:\n  Enabled: true\n"

  def setup
    @dir = File.realpath(Dir.mktmpdir("sweep-cache-"))
    @root = File.join(@dir, "cache")
    @lib = File.join(@dir, "lib")
    Dir.mkdir(@lib)
    @config = File.join(@dir, ".rubocop.yml")
    File.write(@config, CONFIG)
    @files = 12.times.map do |i|
      path = File.join(@lib, "source_#{i}.rb")
      File.write(path, SOURCE)
      path
    end
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def invoke(*args)
    out, err, status = Open3.capture3(BINARY, *args, chdir: @dir, unsetenv_others: true)
    [status.exitstatus, out, err]
  end

  def scan(*flags)
    invoke("check", "--cache-root", @root, "--format=json", *flags, "lib")
  end

  def baseline(*flags)
    result = scan("--no-parallel", "--no-cache", *flags)
    assert_equal 1, result.first, result.inspect
    assert_empty result.last
    result
  end

  def trace(expected, event, *flags)
    status, out, err = scan("--debug", *flags)
    # Debug mode prefixes offense messages with the rule name.
    uncached = scan("--debug", "--no-cache", *flags)
    assert_equal expected.first, status
    assert_equal uncached.first(2), [status, out], err
    paths = @files.map { |path| "Cache #{event}: lib/#{File.basename(path)}" }
    assert_equal paths.sort, err.lines.map(&:chomp).sort
  end

  def entries
    files = Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH).select { |f| File.file?(f) }
    refute_empty files
    files
  end

  def test_warm_project_matches_uncached_serial_and_parallel
    expected = baseline
    refute File.exist?(@root)
    trace(expected, "miss", "--no-parallel")
    # --debug deliberately serializes work. Verify parallel hits
    # independently by checking that no cache entry was replaced.
    trace(expected, "hit")
    before = entries.to_h { |path| [path, File.stat(path).ino] }
    assert_equal expected, scan("--parallel")
    assert_equal before, entries.to_h { |path| [path, File.stat(path).ino] }
    assert_equal expected, scan("--parallel", "--no-cache")
    assert_equal expected, scan("--no-parallel")
  end

  def test_same_size_edit_with_original_timestamp_and_rename
    original = baseline
    assert_equal original, scan
    path = @files.first
    stat = File.stat(path)
    File.write(path, SOURCE.sub("a: 2", "b: 2"))
    File.utime(stat.atime, stat.mtime, path)
    edited = baseline
    refute_equal original, edited
    assert_equal edited, scan
    destination = File.join(@lib, "renamed.rb")
    File.rename(@files.last, destination)
    @files[-1] = destination
    renamed = baseline
    refute_equal edited, renamed
    assert_equal renamed, scan
    trace(renamed, "hit")
  end

  def test_configuration_and_only_change_diagnostics
    original = baseline
    assert_equal original, scan
    File.write(@config, CONFIG + "  Severity: error\n")
    changed = baseline
    refute_equal original, changed
    assert_equal changed, scan
    flags = %w[--only Layout/TrailingWhitespace]
    selected = baseline(*flags)
    refute_equal changed, selected
    assert_equal selected, scan(*flags)
    trace(selected, "hit", *flags)
    assert_equal changed, scan
  end

  def test_corruption_recovers_on_next_scan
    expected = baseline
    assert_equal expected, scan
    entries.each { |path| File.binwrite(path, "\xFF\0truncated") }
    assert_equal expected, scan
    trace(expected, "hit")
  end

  def test_concurrent_writers
    expected = baseline
    writers = Array.new(4) { Thread.new { scan("--no-parallel") } }
    writers.map(&:value).each { |result| assert_equal expected, result }
    trace(expected, "hit")
  end

  def test_symlinked_cache_root
    outside = File.join(@dir, "outside")
    Dir.mkdir(outside)
    File.symlink(outside, @root)
    assert_equal baseline, scan
    debug = scan("--debug")
    assert_equal scan("--debug", "--no-cache").first(2), debug.first(2)
    assert_equal "Cache bypassed: cache directory unavailable or contains a disallowed symlink\n", debug.last
    assert_empty Dir.children(outside)
  end

  def test_cache_entry_symlinks_are_preserved
    expected = baseline
    assert_equal expected, scan
    target = File.join(@dir, "sentinel")
    File.write(target, "keep")
    links = entries
    links.each do |path|
      File.unlink(path)
      File.symlink(target, path)
    end
    assert_equal expected, scan
    assert_equal "keep", File.read(target)
    links.each { |path| assert_equal target, File.readlink(path) }
  end

  def test_batch_writes_only_the_changed_pack_and_reuses_single_file_results
    140.times do |i|
      path = File.join(@lib, "more_#{i}.rb")
      File.write(path, SOURCE)
      @files << path
    end
    expected = baseline
    assert_equal expected, scan("--parallel")
    before = entries.to_h { |path| [path, File.stat(path).ino] }
    assert_operator before.size, :<=, 64
    assert_operator before.size, :<, @files.size
    assert_equal expected, scan("--parallel")
    assert_equal before, entries.to_h { |path| [path, File.stat(path).ino] }
    assert_equal expected, scan("--no-parallel")
    trace(expected, "hit")
    assert_equal before, entries.to_h { |path| [path, File.stat(path).ino] }

    name = "lib/#{File.basename(@files.first)}"
    cmd = ["check", "--cache-root", @root, "--debug", "--format", "json", name]
    assert_equal "Cache hit: #{name}\n", invoke(*cmd).last
    File.write(@files.first, SOURCE.sub("a: 2", "b: 2"))
    status, _, log = invoke(*cmd)
    assert_equal 0, status
    assert_equal "Cache miss: #{name}\n", log
    assert_equal 1, entries.count { |path| before.fetch(path) != File.stat(path).ino }
    trace(baseline, "hit")

    before = entries.to_h { |path| [path, File.stat(path).ino] }
    File.write(@files.first, SOURCE)
    assert_equal expected, scan("--parallel")
    assert_equal 1, entries.count { |path| before.fetch(path) != File.stat(path).ino }
    assert_includes invoke("clean", "--cache-root", @root)[1], "Removed #{@files.size} cached results."
  end

  def test_projects_share_a_limit_without_rewriting_each_others_packs
    File.write(@config, CONFIG.sub("AllCops:\n", "AllCops:\n  MaxFilesInCache: 256\n"))
    228.times do |i|
      path = File.join(@lib, "near_limit_#{i}.rb")
      File.write(path, SOURCE)
      @files << path
    end
    expected = baseline
    assert_equal expected, scan("--parallel")
    trace(expected, "hit")
    original = entries.to_h { |path| [path, File.stat(path).ino] }
    assert_equal 240, original.keys.sum { |path| JSON.parse(File.binread(path)).first }

    other = File.join(@dir, "other")
    Dir.mkdir(other)
    FileUtils.cp(@config, other)
    12.times { |i| File.write(File.join(other, "another_#{i}.rb"), SOURCE) }
    cmd = ["check", "--cache-root", @root, "--format=json", "other"]
    assert_equal 1, invoke(*cmd).first
    assert_operator entries.size, :>, original.size
    assert_equal original, original.keys.to_h { |path| [path, File.stat(path).ino] }
    trace(expected, "hit")

    # The limit is shared. Evict old packs, keep this project hot, and
    # leave unrecognized files alone, even under a valid-looking name.
    foreign = File.join(File.dirname(entries.first), "results-pack-#{'f' * 64}-4-0.json")
    File.binwrite(foreign, "keep")
    50.times { |i| File.write(File.join(other, "new_#{i}.rb"), SOURCE) }
    assert_equal 1, invoke(*cmd).first
    assert_equal "keep", File.binread(foreign)
    stored = (entries - [foreign]).sum { |path| JSON.parse(File.binread(path)).first }
    assert_operator stored, :<=, 256
    assert_operator stored, :>=, 62
    log = invoke(*cmd, "--debug").last
    assert_equal 62, log.lines.grep(/Cache hit/).size
    assert_includes invoke("clean", "--cache-root", @root)[1], "Removed #{stored} cached results."
    assert_equal [foreign], entries
  end

  def test_malformed_packs_backups_and_multiple_collisions_survive
    expected = baseline
    assert_equal expected, scan
    known = entries.first
    root = File.dirname(known)
    backup = File.join(root, "results-pack-personal-backup.json")
    FileUtils.cp(known, backup)
    original = File.binread(backup)
    foreign = JSON.generate("personal" => true, "entries" => [
                              { "version" => "sweep-v1", "route" => "?" * 64, "key" => "?" * 64,
                                "checksum" => "?" * 64, "diagnostics" => [] }
                            ])
    preserved = { backup => original }
    5.times do |attempt|
      path = known.sub(/-0\.json\z/, "-#{attempt}.json")
      preserved[path] = attempt.zero? ? foreign : "truncated: #{attempt}"
      File.binwrite(path, preserved.fetch(path))
    end
    assert_equal expected, scan
    trace(expected, "hit")
    assert_includes invoke("clean", "--cache-root", @root)[1], "Removed #{@files.size} cached results."
    assert_equal preserved, entries.to_h { |path| [path, File.binread(path)] }
  end

  def test_cache_never_persists_report_limits_or_partial_edits
    expected = baseline
    limited = scan("--max-offenses-per-cop", "1")
    assert_equal 1, JSON.parse(limited[1]).fetch("summary").fetch("offense_count")
    assert_equal expected, scan
    File.write(@files.first, "def broken(\n")
    2.times do
      status, out, err = scan("--debug")
      assert_equal 2, status
      assert_equal 1, err.lines.grep(/Cache miss/).size
      assert_equal @files.size - 1, err.lines.grep(/Cache hit/).size
      assert_equal [status, out], scan("--debug", "--no-cache").first(2)
    end
  end

  def test_script_permission_depends_on_mode_even_if_source_is_unchanged
    path = @files.first
    File.write(path, "#!/usr/bin/env ruby\nputs 1\n")
    name = "lib/#{File.basename(path)}"
    cmd = ["check", "--cache-root", @root, "--debug", "--only", "Lint/ScriptPermission", name]
    [0o644, 0o755, 0o644].each do |mode|
      File.chmod(mode, path)
      cold = invoke(*cmd)
      assert_equal(mode == 0o644 ? 1 : 0, cold.first)
      assert_equal "Cache miss: #{name}\n", cold.last
      assert_equal [*cold.first(2), "Cache hit: #{name}\n"], invoke(*cmd)
    end
  end

  def test_dense_file_fits_both_shared_packs_and_individual_slots
    # Small source, but its diagnostics take well over 4 MiB uncompressed.
    path = File.join(@dir, "dense.rb")
    lines = Array.new(16_000, "a = 1  \n")
    cmd = ["check", "--cache-root", @root, "--debug", "--format=rubocop",
           "--only", "Layout/TrailingWhitespace", "dense.rb"]
    # Compare with assert so a failure does not diff megabytes of JSON.
    verify = lambda do |count|
      File.write(path, lines.join)
      expected = invoke(*cmd, "--no-cache").first(2)
      report = JSON.parse(expected.last)
      assert_equal 1, expected.first
      assert_equal count, report.dig("summary", "offense_count")
      assert report.fetch("files").first.fetch("offenses").all? { |offense| offense.dig("correction", "edits")&.any? },
             "every offense must carry its edits"
      %w[miss hit].each do |event|
        status, out, log = invoke(*cmd)
        assert_equal "Cache #{event}: dense.rb\n", log
        assert expected == [status, out], "cache #{event} must match the uncached report"
      end
    end

    [CONFIG, CONFIG.sub("AllCops:\n", "AllCops:\n  MaxFilesInCache: 8\n")].each do |config|
      File.write(@config, config)
      lines[lines.size / 2] = lines.first
      verify.call(lines.size)
      # Keep the size identical so only the content can invalidate the result.
      lines[lines.size / 2] = "a = 123\n"
      verify.call(lines.size - 1)
      assert_includes invoke("clean", "--cache-root", @root)[1], "Removed 1 cached result"
      assert_empty Dir.glob(File.join(@root, "**", "results-*.json"))
    end
  end

  def test_check_cannot_overwrite_an_explicit_cache_file_input
    [8, 20_000].product(%w[--no-parallel --parallel]).each do |limit, flag|
      File.write(@config, CONFIG.sub("AllCops:\n", "AllCops:\n  MaxFilesInCache: #{limit}\n"))
      root = File.join(@root, "#{limit}-#{flag}")
      command = ["check", "--cache-root", root, flag, "--format=json", "lib/source_0.rb"]
      File.write(@files.first, SOURCE)
      assert_equal 1, invoke(*command).first
      input = Dir.glob("**/results-*.json", base: root).fetch(0)
      path = File.join(root, input)
      before = File.binread(path)
      File.write(@files.first, SOURCE.sub("a: 2", "b: 2"))
      file_link = File.join(@dir, "alias-#{limit}-#{flag}.rb")
      parent_link = File.join(@dir, "dir-#{limit}-#{flag}")
      File.symlink(path, file_link)
      File.symlink(File.dirname(path), parent_link)
      [path, file_link, File.join(parent_link, File.basename(path))].each do |source|
        result = invoke(*command, source)
        assert_equal 0, result.first, result.inspect
        assert_equal 2, JSON.parse(result[1]).dig("summary", "inspected_file_count")
        assert_equal before, File.binread(path), "cache must not modify #{source}"
      end
    end
  end

  def test_clean_preserves_unrelated_files
    expected = baseline
    assert_equal expected, scan
    sentinel = File.join(File.dirname(entries.first), "unrelated")
    File.write(sentinel, "keep")
    result = invoke("clean", "--cache-root", @root)
    assert_equal 0, result.first, result.inspect
    assert_includes result[1], "Removed #{@files.size} cached results."
    assert_equal "keep", File.read(sentinel)
    trace(expected, "miss")
  end
end
