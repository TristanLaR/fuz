# frozen_string_literal: true

class SweepCliTest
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
end
