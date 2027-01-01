# frozen_string_literal: true

# An editor can save a file after Fuz corrects it but before a failed batch is
# rolled back. The newer version must win, with the original kept beside it.
require "fileutils"
require "minitest/autorun"
require "tmpdir"

class FuzConcurrentSaveTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  CONFIG = "AllCops:\n  NewCops: disable\n  SuggestExtensions: false\n"
  SOURCE = "puts 1  \n"
  FORMATTED = "puts 1\n"
  # As long as the correction, so the size alone cannot reveal the save.
  EDITED = "puts 2\n"
  FILES = Array.new(192) { |i| format("%03d.rb", i) }.freeze
  TIMEOUT = 20

  def setup
    @dir = File.realpath(Dir.mktmpdir("fuz-concurrent-save-"))
    File.write(path(".rubocop.yml"), CONFIG)
    FILES.each { |name| File.binwrite(path(name), SOURCE) }
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def path(name)
    File.join(@dir, name)
  end

  def wait_until(message)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
    until (result = yield)
      flunk message if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.0005
    end
    result
  end

  # Pause the writer once it has moved past the first file, save, then resume.
  def save_while_paused(interrupt:)
    log = path("output.log")
    pid = Process.spawn(BINARY, "check", "--fix", "--only", "Layout/TrailingWhitespace", "--no-cache", ".",
                        chdir: @dir, in: File::NULL, %i[out err] => log)
    wait_until("Timed out waiting for the second correction") do
      if Process.wait(pid, Process::WNOHANG)
        pid = nil
        flunk "Writer exited early: #{File.read(log)}"
      end
      File.size(path(FILES[1])) == FORMATTED.bytesize
    end
    Process.kill("STOP", pid)
    _, status = wait_until("Writer did not pause") { Process.wait2(pid, Process::WNOHANG | Process::WUNTRACED) }
    unless status.stopped?
      pid = nil
      flunk "Writer finished before the save: #{File.read(log)}"
    end
    assert_equal FORMATTED, File.binread(path(FILES.first))
    assert_equal SOURCE, File.binread(path(FILES.last)), "The batch must still be in progress"

    yield
    Process.kill("TERM", pid) if interrupt
    Process.kill("CONT", pid)
    _, status = wait_until("Writer did not stop") { Process.wait2(pid, Process::WNOHANG) }
    pid = nil
    assert_equal 2, status.exitstatus, "#{status.inspect}\n#{File.read(log)}"
    File.read(log)
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
  end

  # Only rollback can see the new version.
  def interrupt_after_save
    save_while_paused(interrupt: true) { yield path(FILES.first) }
  end

  def assert_edit_and_original_kept(output)
    edited, *others = FILES
    assert_equal EDITED, File.binread(path(edited)), "Rollback overwrote the editor's version"
    others.each { |name| assert_equal SOURCE, File.binread(path(name)), name }

    copies = Dir.glob(".*blood-tmp*", base: @dir)
    assert_equal 1, copies.size, "Expected a recovery copy for the edited file only: #{copies.inspect}"
    assert_equal SOURCE, File.binread(path(copies.first))
    assert_equal 0o600, File.stat(path(copies.first)).mode & 0o7777
    assert_includes output, "interrupted during correction"
    assert_match(/check \S*#{Regexp.escape(edited)}, original saved to \S*#{Regexp.escape(copies.first)}/, output)
  end

  def test_rollback_keeps_an_in_place_save_and_the_original
    output = interrupt_after_save { |file| File.binwrite(file, EDITED) }
    assert_edit_and_original_kept(output)
  end

  def test_rollback_keeps_an_atomic_save_and_the_original
    output = interrupt_after_save do |file|
      replacement = "#{file}.editor"
      File.binwrite(replacement, EDITED)
      File.rename(replacement, file)
    end
    assert_edit_and_original_kept(output)
  end

  # The batch is already staged, so only the check before each write can
  # notice a save to a file whose turn has not come.
  def test_a_save_before_its_write_stops_the_batch
    last = FILES.last
    output = save_while_paused(interrupt: false) { File.binwrite(path(last), EDITED) }
    assert_includes output, "file changed during inspection: "
    assert_includes output, last
    assert_equal EDITED, File.binread(path(last)), "The correction overwrote the editor's version"
    FILES[0...-1].each { |name| assert_equal SOURCE, File.binread(path(name)), name }
    assert_empty Dir.glob(".*blood-tmp*", base: @dir)
  end
end
