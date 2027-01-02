# frozen_string_literal: true

# Corrections rewrite the user's only copy of a file. These tests check what
# must survive a write, and what must be refused.
require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"

class FuzFileWritesTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  CONFIG = "AllCops:\n  NewCops: disable\n  SuggestExtensions: false\n"
  SOURCE = "puts 1  \n"
  FORMATTED = "puts 1\n"
  FIX = %w[check --fix --only Layout/TrailingWhitespace].freeze

  def setup
    @dir = File.realpath(Dir.mktmpdir("fuz-file-writes-"))
    File.write(path(".rubocop.yml"), CONFIG)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def path(name)
    File.join(@dir, name)
  end

  def write(name, source = SOURCE, mode: 0o644)
    File.binwrite(path(name), source)
    File.chmod(mode, path(name))
  end

  def fuz(*args, status: 0, **options)
    out, process = Open3.popen2e(BINARY, *args, "--no-cache", chdir: @dir, umask: 0o022, **options) do |stdin, io, wait|
      stdin.close
      reader = Thread.new { io.read }
      unless wait.join(15)
        Process.kill("KILL", wait.pid)
        flunk "Writer did not finish within 15 seconds"
      end
      [reader.value, wait.value]
    end
    assert_equal status, process.exitstatus, "#{process.inspect}\n#{out}"
    assert_empty Dir.glob("**/.*blood-tmp*", base: @dir), "A recovery copy was left behind"
    out
  end

  # Both dispositions must reach the same recovery path.
  def refuse_over_size_limit(*args, limit:, message:)
    %w[DEFAULT IGNORE].each do |handling|
      previous = trap("XFSZ", handling)
      begin
        out = fuz(*args, rlimit_fsize: limit, rlimit_core: 0, status: 2)
      ensure
        trap("XFSZ", previous || "DEFAULT")
      end
      assert_includes out, message
      yield
    end
  end

  def assert_source(expected, name)
    assert_equal expected.b, File.binread(path(name)), name
  end

  def test_report_respects_volume_case_sensitivity
    write("a.rb")
    args = %w[check --only Layout/TrailingWhitespace --format json --out A.RB a.rb]
    if File.identical?(path("a.rb"), path("A.RB"))
      assert_includes fuz(*args, status: 2), "replace a source file"
    else
      write("A.RB", "old report")
      fuz(*args, status: 1)
      assert_includes File.binread(path("A.RB")), "TrailingWhitespace"
    end
    assert_source SOURCE, "a.rb"
  end

  def test_report_protects_unchanged_sources_under_changed
    write("a.rb")
    system("git", "init", "-q", chdir: @dir, exception: true)
    system("git", "add", "a.rb", chdir: @dir, exception: true)
    system("git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
           "-c", "core.hooksPath=/dev/null", "commit", "--no-gpg-sign", "-qm", "fixture",
           chdir: @dir, exception: true)
    File.link(path("a.rb"), path("alias"))
    out = fuz("check", "--changed=HEAD", "--out", "alias", "a.rb", status: 2)
    assert_includes out, "replace a source file"
    assert_source SOURCE, "a.rb"
    assert_source SOURCE, "alias"
  end

  def test_later_report_collision_precedes_corrections_and_all_reports
    write("a.rb")
    File.link(path("a.rb"), path("alias"))
    out = fuz(*FIX, "-f", "json", "-o", "first", "-f", "simple", "-o", "alias", "a.rb", status: 2)
    assert_includes out, "replace a source file"
    refute File.exist?(path("first"))
    assert_source SOURCE, "a.rb"
    assert_source SOURCE, "alias"
  end

  def test_reports_protect_index_inputs_before_any_publication_or_fix
    write(".rubocop.yml", <<~YAML)
      AllCops:
        UseProjectIndex: true
        DisabledByDefault: true
      Lint/ArgumentMismatch:
        Enabled: true
      Layout/TrailingWhitespace:
        Enabled: true
    YAML
    api = "class API\n  def self.read(path); end\nend\n"
    write("api.rb", api)
    write("edit.rb")
    File.link(path("api.rb"), path("alias"))
    [%w[edit.rb], %w[--stdin edit.rb]].each do |target|
      out = fuz("check", "-f", "json", "-o", "api.rb", *target, status: 2)
      assert_includes out, "indexed source file"
      assert_source api, "api.rb"
      assert_source SOURCE, "edit.rb"
    end
    out = fuz("check", "--fix", "-f", "json", "-o", "first", "-f", "simple", "-o", "alias", "edit.rb", status: 2)
    assert_includes out, "indexed source file"
    refute File.exist?(path("first"))
    assert_source api, "api.rb"
    assert_source api, "alias"
    assert_source SOURCE, "edit.rb"

    write("report", "old report")
    fuz("check", "--fix", "-f", "json", "-o", "report", "edit.rb")
    assert_source FORMATTED, "edit.rb"
    assert_includes File.read(path("report")), "edit.rb"
  end

  def test_stdin_index_error_protects_remaining_dependencies
    write(".rubocop.yml", "AllCops:\n  UseProjectIndex: true\n  DisabledByDefault: true\nLint/ArgumentMismatch:\n  Enabled: true\n")
    write("broken.rb", "def broken(\n")
    write("z.rb")
    out = fuz("check", "--stdin", "edit.rb", "-f", "json", "-o", "z.rb", status: 2)
    assert_includes out, "indexed source file"
    assert_source SOURCE, "z.rb"
  end

  def test_report_protects_lockfile_used_only_for_inherit_gem
    write(".rubocop.yml", "inherit_gem:\n  style-team: config.yml\nAllCops:\n  TargetRubyVersion: 3.4\n")
    FileUtils.mkdir_p(path("vendor/gems/style-team-2.1.0"))
    write("vendor/gems/style-team-2.1.0/config.yml", "Layout/LineLength:\n  Max: 91\n")
    lock = "GEM\n  specs:\n    style-team (2.1.0)\n"
    write("Gemfile.lock", lock)
    write("edit.rb")
    out = fuz("check", "--only", "Layout/TrailingWhitespace", "-o", "Gemfile.lock", "edit.rb", status: 2)
    assert_includes out, "replace a project input"
    assert_source lock, "Gemfile.lock"
  end

  def test_reports_protect_consumed_project_settings
    write("edit.rb")
    FileUtils.mkdir_p(path("db"))
    FileUtils.mkdir_p(path("config"))
    {
      ".ruby-version" => ["3.4.0\n", "Layout/TrailingWhitespace"],
      "db/schema.rb" => ["create_table :users do |t|\n  t.string 'email'\nend\n", "Rails/UniqueValidationWithoutIndex"],
      "config/database.yml" => ["development:\n  adapter: postgresql\n", "Rails/BulkChangeTable"],
      "Gemfile.lock" => ["    railties (7.1.0)\n", "Rails/BulkChangeTable"]
    }.each do |name, (source, rule)|
      write(name, source)
      File.link(path(name), path("alias"))
      [name, "alias"].each do |dest|
        out = fuz("check", "--only", rule, "-o", dest, "edit.rb", status: 2)
        assert_includes out, "replace a project input"
        assert_source source, name
        assert_source source, "alias"
      end
      File.unlink(path("alias"))
    end
  end

  def test_reports_cannot_share_an_existing_file_through_aliases
    write("a.rb")
    write("report", "original")
    File.link(path("report"), path("alias"))
    out = fuz("-f", "json", "-o", "report", "-f", "simple", "-o", "alias", "a.rb", status: 2)
    assert_includes out, "duplicate report path"
    assert_source "original", "report"
    assert_source "original", "alias"
  end

  def test_report_cannot_replace_inherited_configuration
    write("a.rb")
    write(".rubocop.yml", "inherit_from: base.yml\n")
    write("base.yml", CONFIG)
    File.link(path("base.yml"), path("alias"))
    assert_includes fuz("check", "--out", "alias", "a.rb", status: 2), "replace a configuration file"
    assert_source CONFIG, "alias"
    assert_source CONFIG, "base.yml"
  end

  def test_init_does_not_leave_a_truncated_configuration
    File.unlink(path(".rubocop.yml"))
    refuse_over_size_limit("--init", limit: 64, message: "cannot prepare") do
      assert_empty Dir.children(@dir)
    end
  end

  def test_todo_and_its_parent_are_one_batch
    write("example.rb")
    File.chmod(0o444, path(".rubocop.yml"))
    fuz("--auto-gen-config", "--only", "Layout/TrailingWhitespace", "example.rb", status: 2)
    assert_source CONFIG, ".rubocop.yml"
    refute File.exist?(path(".rubocop_todo.yml"))
  end

  def test_failed_parent_update_does_not_leave_a_new_todo
    # The new TODO fits the quota. Adding inherit_from to the parent does not.
    parent = CONFIG + "# " + "x" * (1020 - CONFIG.bytesize) + "\n"
    write(".rubocop.yml", parent)
    write("example.rb")
    refuse_over_size_limit("--auto-gen-config", "--only", "Layout/TrailingWhitespace", "example.rb",
                           limit: 1024, message: "cannot write") do
      assert_source parent, ".rubocop.yml"
      refute File.exist?(path(".rubocop_todo.yml"))
    end
  end

  def test_hard_links_stay_connected
    [%w[fmt], FIX].each do |command|
      write("one.rb")
      FileUtils.rm_f(path("other.txt"))
      File.link(path("one.rb"), path("other.txt"))
      fuz(*command, "one.rb")
      assert File.identical?(path("one.rb"), path("other.txt")), command.inspect
      assert_source FORMATTED, "other.txt"
    end
  end

  def test_one_file_under_several_names_is_written_once
    FileUtils.mkdir(path("lib"))
    write("lib/one.rb")
    File.link(path("lib/one.rb"), path("lib/two.rb"))
    File.symlink("lib", path("alias"))
    fuz("fmt", "lib/one.rb", "lib/two.rb", "alias/one.rb")
    assert File.identical?(path("lib/one.rb"), path("lib/two.rb"))
    assert_source FORMATTED, "lib/one.rb"
  end

  def test_permissions_wider_than_the_umask_are_kept
    modes = [0o600, 0o640, 0o664, 0o666, 0o777]
    modes.each { |mode| write("m#{mode}.rb", mode: mode) }
    fuz("fmt", ".")
    modes.each do |mode|
      assert_source FORMATTED, "m#{mode}.rb"
      assert_equal mode, File.stat(path("m#{mode}.rb")).mode & 0o7777
    end
  end

  def test_group_is_kept
    write("one.rb")
    group = (Process.groups - [File.stat(path("one.rb")).gid]).find do |gid|
      File.chown(nil, gid, path("one.rb"))
    rescue SystemCallError
      false
    end
    skip "needs a second group" unless group
    fuz("fmt", "one.rb")
    assert_source FORMATTED, "one.rb"
    assert_equal group, File.stat(path("one.rb")).gid
  end

  def test_extended_attributes_are_kept
    skip "needs xattr" unless RUBY_PLATFORM.include?("darwin")
    write("one.rb")
    assert system("xattr", "-w", "fuz.test", "kept", path("one.rb"))
    assert system("chmod", "+a", "everyone allow read", path("one.rb"))
    fuz("fmt", "one.rb")
    assert_source FORMATTED, "one.rb"
    assert_equal "kept\n", IO.popen(["xattr", "-p", "fuz.test", path("one.rb")], &:read)
    assert_includes IO.popen(["ls", "-le", path("one.rb")], &:read), "everyone allow read"
  end

  def test_script_permission_keeps_hard_links
    script = "#!/usr/bin/env ruby\nputs 1\n"
    write("one.rb", script)
    File.link(path("one.rb"), path("other.txt"))
    fuz("check", "--fix", "--only", "Lint/ScriptPermission", "one.rb")
    assert File.identical?(path("one.rb"), path("other.txt"))
    assert_source script, "one.rb"
    assert_equal 0o755, File.stat(path("one.rb")).mode & 0o7777
  end

  def test_symlink_policy_must_agree_with_mode_only_correction
    script = "#!/usr/bin/env ruby\nputs 1\n"
    write("run.rb", script)
    File.symlink("run.rb", path("alias.rb"))
    args = %w[check --fix --only Lint/ScriptPermission run.rb alias.rb]
    write(".rubocop.yml", CONFIG + "Lint/ScriptPermission:\n  Exclude: ['alias.rb']\n")
    assert_includes fuz(*args, status: 2), "conflicting"
    assert_equal 0o644, File.stat(path("run.rb")).mode & 0o7777
    write(".rubocop.yml", CONFIG)
    fuz(*args)
    assert_equal 0o755, File.stat(path("run.rb")).mode & 0o7777
    assert_equal "run.rb", File.readlink(path("alias.rb"))
    assert_source script, "run.rb"
  end

  def test_refused_targets_do_not_change
    write("target.txt")
    File.symlink("target.txt", path("link.rb"))
    write("locked.rb", mode: 0o444)
    write("special.rb", mode: 0o4755)
    File.mkfifo(path("pipe.rb"))
    %w[link.rb locked.rb special.rb pipe.rb].each { |name| fuz("fmt", name, status: 2) }
    assert_source SOURCE, "target.txt"
    assert_equal "target.txt", File.readlink(path("link.rb"))
    assert_source SOURCE, "locked.rb"
    assert_source SOURCE, "special.rb"
    assert_equal 0o4755, File.stat(path("special.rb")).mode & 0o7777
    assert File.pipe?(path("pipe.rb"))
  end

  def test_a_refused_target_withholds_earlier_and_later_edits
    write("a.rb")
    write("z.rb")
    [0o444, 0o4755].each do |mode|
      write("b.rb", mode: mode)
      fuz(*FIX, "a.rb", "b.rb", "z.rb", status: 2)
      %w[a b z].each { |file| assert_source SOURCE, "#{file}.rb" }
      File.chmod(0o644, path("b.rb"))
    end
  end

  def test_respects_another_process_holding_a_lock
    write("a.rb")
    write("b.rb")
    File.open(path("b.rb"), "r+") do |io|
      assert io.flock(File::LOCK_EX | File::LOCK_NB)
      out = fuz(*FIX, "a.rb", "b.rb", status: 2)
      assert_includes out, "b.rb"
      %w[a b].each { |file| assert_source SOURCE, "#{file}.rb" }
    end
  end

  def test_conflicting_edits_through_aliases_are_refused
    write(".rubocop.yml", CONFIG + <<~YAML)
      Style/StringLiterals:
        Enabled: true
        Exclude: ['other.rb']
    YAML
    write("one.rb", "puts \"ok\"  \n")
    File.link(path("one.rb"), path("other.rb"))
    out = fuz("check", "--fix", "--only", "Layout/TrailingWhitespace,Style/StringLiterals",
              "one.rb", "other.rb", status: 2)
    assert_includes out, "conflicting"
    assert_source "puts \"ok\"  \n", "one.rb"
    assert File.identical?(path("one.rb"), path("other.rb"))
  end

  def test_an_unchanged_alias_cannot_be_modified_by_another_target
    write(".rubocop.yml", CONFIG + <<~YAML)
      Layout/TrailingWhitespace:
        Exclude: ['other.rb']
    YAML
    write("one.rb")
    File.link(path("one.rb"), path("other.rb"))
    %w[one.rb other.rb].permutation.each do |files|
      out = fuz(*FIX, *files, status: 2)
      assert_includes out, "conflicting"
      assert_source SOURCE, "one.rb"
      assert_source SOURCE, "other.rb"
    end
  end

  def test_an_unchanged_symlink_protects_only_its_own_target
    write(".rubocop.yml", CONFIG + <<~YAML)
      Layout/TrailingWhitespace:
        Exclude: ['other.rb']
    YAML
    write("pending.rb")
    write("one.rb", mode: 0o750)
    File.symlink("one.rb", path("other.rb"))
    %w[one.rb other.rb].permutation.each do |files|
      out = fuz(*FIX, "pending.rb", *files, status: 2)
      assert_includes out, "conflicting"
      assert_includes out, "one.rb"
      assert_includes out, "other.rb"
      assert_equal "one.rb", File.readlink(path("other.rb"))
      assert_equal 0o750, File.stat(path("one.rb")).mode & 0o7777
      assert_source SOURCE, "one.rb"
      assert_source SOURCE, "pending.rb"
    end
    fuz(*FIX, "pending.rb", "other.rb")
    assert_source FORMATTED, "pending.rb"
    assert_source SOURCE, "one.rb"
    assert_equal "one.rb", File.readlink(path("other.rb"))
  end

  # Interrupt after the first write to exercise restoration, not just
  # cancellation during the inspection or backup phase.
  def interrupt_batch(signal)
    files = Array.new(192) { |i| format("%03d.rb", i) }
    files.each { |name| write(name) }
    first = path(files.first)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    Open3.popen2e(BINARY, *FIX, "--no-cache", ".", chdir: @dir) do |stdin, io, wait|
      stdin.close
      output = Thread.new { io.read }
      begin
        until File.size(first) == FORMATTED.bytesize
          flunk "Writer exited before correcting #{first}: #{output.value}" unless wait.alive?
          flunk "Timed out waiting for first correction" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          sleep 0.0005
        end
        Process.kill(signal, wait.pid)
        assert wait.join(15), "Interrupted writer did not stop"
        if signal == "KILL"
          assert_equal Signal.list.fetch(signal), wait.value.termsig
        else
          assert_equal 2, wait.value.exitstatus, "#{wait.value.inspect}\n#{output.value}"
          assert_includes output.value.downcase, "interrupted"
        end
      ensure
        Process.kill("KILL", wait.pid) if wait.alive?
      end
    end
    files
  end

  def test_interrupted_parallel_correction_rolls_back
    %w[TERM QUIT].each do |signal|
      interrupt_batch(signal).each { |name| assert_source SOURCE, name }
      assert_empty Dir.glob(".*blood-tmp*", base: @dir)
    end
  end

  def read_only_report
    Open3.capture3(BINARY, "check", "--only", "Layout/TrailingWhitespace", "--format", "json",
                   "--no-cache", ".", chdir: @dir)
  end

  def test_killed_batch_warns_on_follow_up_without_touching_copies
    files = interrupt_batch("KILL")
    copies = Dir.glob(".fuz-recovery.*.blood-tmp-*", base: @dir).sort
    assert_equal files.size, copies.size
    assert_source FORMATTED, files.first
    assert_source SOURCE, files.last
    # Neither the current file nor its correction matches this saved data.
    write(copies.first, "private edits\n", mode: 0o600)
    out, err, status = read_only_report
    assert_equal 1, status.exitstatus
    assert_equal files.size, JSON.parse(out).fetch("files").size
    assert_includes err, "interrupted write"
    assert_includes err, "Compare each source"
    copies.each { |name| assert_includes err, name }
    assert_source "private edits\n", copies.first
    copies.drop(1).each { |name| assert_source SOURCE, name }
    # Outside the inspected subtree there should be no change to the report.
    Dir.mkdir(path(".git"))
    copies.each { |name| File.rename(path(name), path(".git/#{name}")) }
    clean_out, clean_err, clean_status = read_only_report
    assert_equal status.exitstatus, clean_status.exitstatus
    assert_equal out, clean_out
    assert_empty clean_err
  end

  def test_recovery_scan_ignores_live_writers_links_and_lookalikes
    write("one.rb", FORMATTED)
    live = ".fuz-recovery.one.rb.blood-tmp-#{Process.pid}-42"
    write(live, mode: 0o600)
    write(".fuz-recovery.one.rb.blood-tmp-9999999-42.tmp")
    write(".fuz-recovery.one.rb.blood-tmp-0-42")
    write(".fuz-recovery.one.rb.blood-tmp-2147483648-42")
    write(".cache.blood-tmp-9999999-42")
    File.symlink("one.rb", path(".fuz-recovery.one.rb.blood-tmp-9999999-42"))
    _, err, status = read_only_report
    assert_equal 0, status.exitstatus
    assert_empty err
    assert_source SOURCE, live
    legacy = ".one.rb.blood-tmp-9999999-12"
    write(legacy, mode: 0o600)
    _, err, status = read_only_report
    assert_equal 0, status.exitstatus
    assert_includes err, legacy
    refute_includes err, live
  end

  def test_unreadable_encoding_leaves_only_that_file
    broken = "puts 1  \n__END__\n\xFF\n".b
    write("broken.rb", broken)
    write("good.rb")
    fuz("fmt", "good.rb", "broken.rb", status: 2)
    assert_source broken, "broken.rb"
    assert_source FORMATTED, "good.rb"
  end

  def test_encoded_bytes_survive
    {
      "bom.rb" => ["\xEF\xBB\xBFputs 1  \n", "\xEF\xBB\xBFputs 1\n"],
      "latin.rb" => ["# encoding: iso-8859-1\n\nputs \"\xE9\"  \n", "# encoding: iso-8859-1\n\nputs \"\xE9\"\n"],
      "data.rb" => ["puts 1  \n__END__\n\x00\xC3\xA9 x  \r\n", "puts 1\n__END__\n\x00\xC3\xA9 x  \r\n"]
    }.each do |name, (before, after)|
      write(name, before.b)
      File.link(path(name), path("#{name}.txt"))
      fuz("fmt", name)
      assert_source after, "#{name}.txt"
    end
  end

  def test_correction_past_the_size_limit_leaves_the_batch_untouched
    sources = { "earlier.rb" => "a=1\n", "one.rb" => "a=1\n" * 250, "later.rb" => "a=2\n" }
    modes = { "earlier.rb" => 0o755, "one.rb" => 0o640, "later.rb" => 0o600 }
    sources.each do |name, source|
      write(name, source, mode: modes[name])
      File.link(path(name), path("#{name}.txt"))
    end
    spacing = %w[check --fix --only Layout/SpaceAroundOperators]
    # At 600 bytes even the original could not be saved for recovery.
    [600, 1024, 1499].each do |limit|
      refuse_over_size_limit(*spacing, *sources.keys, limit: limit, message: limit < 1000 ? "cannot prepare one.rb" : "cannot write one.rb") do
        sources.each do |name, source|
          assert_source source, name
          assert_equal modes[name], File.stat(path(name)).mode & 0o7777
          assert File.identical?(path(name), path("#{name}.txt"))
        end
      end
    end
    fuz(*spacing, *sources.keys, rlimit_fsize: 1500)
    assert_source "a = 1\n" * 250, "one.rb.txt"
  end

  def test_shrinking_correction_needs_room_to_save_the_original
    source = SOURCE * 150
    write("one.rb", source)
    refuse_over_size_limit(*FIX, "one.rb", limit: source.bytesize - 1, message: "cannot prepare one.rb") do
      assert_source source, "one.rb"
    end
  end
end
