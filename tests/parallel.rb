# frozen_string_literal: true

class FuzCliTest
  def test_parallel_scans_preserve_order_policy_and_output_limits
    project_config
    FileUtils.mkdir_p(File.join(@dir, "warn"))
    write("warn/.rubocop.yml", "AllCops:\n  DisabledByDefault: true\n#{COP}:\n  Enabled: true\n  Severity: error\n")
    20.times { |i| write("#{i.even? ? 'warn/' : ''}café_#{i}.rb", SAMPLE) }
    args = %w[--format=json --cache-root=.cache .]
    serial = invoke(1, "--no-parallel", "--no-cache", *args)
    assert_equal 21, JSON.parse(serial.first).dig("summary", "offense_count")
    assert_equal %w[error warning], JSON.parse(serial.first).fetch("files").map { |f| f.dig("offenses", 0, "severity") }.uniq.sort
    2.times { assert_equal serial, invoke(1, "-P", *args) }
    limited = %w[--max-offenses-per-cop 3 --no-cache --format=json .]
    assert_equal invoke(1, "check", "--no-parallel", *limited), invoke(1, "check", "--parallel", *limited)
    assert_includes invoke(1, "rubocop", "-P", "--cache", "false", ".").last, "--cache false"
    out, err = invoke(1, "rubocop", "-PF", "-fj", ".")
    assert_equal 1, JSON.parse(out).dig("summary", "inspected_file_count")
    assert_includes err, "-F/--fail-fast"
  end

  def test_parallel_corrections_are_withheld_after_an_incomplete_inspection
    project_config("Layout/TrailingWhitespace:\n  Enabled: true\n")
    12.times { |i| write("clean_#{i}.rb", "a = #{i}  \n") }
    write("error.rb", "def broken(\n")
    flags = %w[--only Layout/TrailingWhitespace -aP .]
    _, err = invoke(2, "check", *flags)
    assert_match(/\Aerror\.rb:\d+:\d+: .*SyntaxError/, err)
    assert_includes err, "Changes withheld in 12 files"
    refute_includes err, "clean_"
    out, err = invoke(2, "check", "--format=json", *flags)
    assert_empty err
    doc = JSON.parse(out)
    refute doc.fetch("complete")
    errors = doc.fetch("files").flat_map { |f| f.fetch("offenses") }
    assert_equal 12, errors.count { |d| d.fetch("cop_name") == "CorrectionError" }
    invoke(2, *flags)
    12.times { |i| assert_equal "a = #{i}  \n", read_output("clean_#{i}.rb") }
    write("error.rb", "# fixed\n")
    invoke(0, *flags)
    12.times { |i| assert_equal "a = #{i}\n", read_output("clean_#{i}.rb") }
  end

  def test_fail_fast_corrections_require_a_complete_inspection
    cop = "Layout/TrailingWhitespace"
    project_config("#{cop}:\n  Enabled: true\n")
    # Directory targets run newest first, so the malformed file comes last.
    write("broken.rb", "def broken(\n")
    write("older.rb", "a = 1  \n")
    write("latest.rb", "{ timeout: 5, timeout: 30 }  \n")
    %w[broken older latest].each_with_index { |name, i| File.utime(i + 100, i + 100, File.join(@dir, "#{name}.rb")) }
    FileUtils.rm(File.join(@dir, "edit.rb"))
    sources = %w[broken.rb latest.rb older.rb].to_h { |name| [name, read_output(name)] }
    fixes = ["-F", "-a", "--only", "#{cop},#{COP}", "."]
    # Either a changed file or a remaining offense used to end the scan.
    [[], ["--exit-non-zero-on-fix"], ["-P"], ["--no-parallel"]].each do |flags|
      [[], ["check"]].each do |command|
        invoke(2, *command, *flags, *fixes)
        sources.each { |name, source| assert_equal source, read_output(name), "#{command} #{flags} #{name}" }
      end
    end

    # Passes that leave the sources alone still stop at the first failure.
    [["-F", "--only", cop, "."], ["-F", "-a", "--dry-run", "--only", cop, "."]].each do |flags|
      out, = invoke(1, "check", "--format=json", *flags)
      assert_equal ["latest.rb"], JSON.parse(out).fetch("files").map { |f| f.fetch("path") }
      sources.each { |name, source| assert_equal source, read_output(name) }
    end

    write("broken.rb", "b = 2  \n")
    invoke(1, "check", "--exit-non-zero-on-fix", *fixes)
    assert_equal "b = 2\n", read_output("broken.rb")
    assert_equal "a = 1\n", read_output("older.rb")
    assert_equal "{ timeout: 5, timeout: 30 }\n", read_output("latest.rb")
    invoke(0, "check", "--exit-non-zero-on-fix", "-F", "-a", "--only", cop, ".")
    write("older.rb", "a = 1  \n")
    invoke(0, "check", "-F", "-a", "--only", cop, ".")
    assert_equal "a = 1\n", read_output("older.rb")
  end
end
