# frozen_string_literal: true

require "json"
require "minitest/autorun"
require_relative "cache_population"

# A sample counts only if both releases reported exactly the generated findings.
class CachePopulationTest < Minitest::Test
  FILES = { "lib/a.rb" => 8, "lib/b.rb" => 95 }.freeze

  def report
    files = FILES.map do |path, id|
      offenses = CachePopulation.expected(path, id).map do |_, cop, severity, message, line, first, last_line, last, fix|
        { "cop_name" => cop, "severity" => severity, "message" => "#{cop}: #{message}", "corrected" => false,
          "correctable" => fix, "location" => {
            "start_line" => line, "start_column" => first, "last_line" => last_line, "last_column" => last,
            "line" => line, "column" => first, "length" => last - first + 1
          } }
      end
      { "path" => path, "offenses" => offenses }
    end
    { "complete" => true, "files" => files,
      "summary" => { "inspected_file_count" => 2, "offense_count" => files.sum { |f| f["offenses"].size } } }
  end

  def rejects(message, status: 1)
    doc = report
    yield doc if block_given?
    error = assert_raises(RuntimeError) { CachePopulation.validate(JSON.generate(doc), status, FILES) }
    assert_match message, error.message
  end

  def test_locations_select_the_generated_text
    FILES.each do |path, id|
      lines = CachePopulation.source(id).lines
      CachePopulation.expected(path, id).each do |row|
        text = lines[row[4] - 1][(row[5] - 1)..(row[7] - 1)]
        wanted = { "Layout/SpaceAfterComma" => ",", "Layout/TrailingWhitespace" => "  ", "Lint/DuplicateHashKey" => "a" }
        assert_equal wanted.fetch(row[1]), text
      end
    end
  end

  def test_accepts_only_complete_expected_reports
    CachePopulation.validate(JSON.generate(report), 1, FILES)
    rejects(/exit status/, status: 0)
    rejects(/Incomplete/) { |doc| doc["complete"] = false }
    rejects(/file list/) { |doc| doc["files"].pop }
    rejects(/inspection count/) { |doc| doc["summary"]["inspected_file_count"] = 1 }
    rejects(/offense count/) { |doc| doc["files"][0]["offenses"].pop }
    rejects(/diagnostics/) { |doc| doc["files"][0]["offenses"][0]["location"].merge!("start_line" => 9, "line" => 9) }
    rejects(/diagnostics/) { |doc| doc["files"][0]["offenses"][0]["message"] = "Stale" }
  end

  def test_trace_requires_one_event_per_file
    assert_equal 1, CachePopulation.misses("Cache hit: lib/a.rb\nCache miss: ./lib/b.rb\n", FILES)
    assert_raises(RuntimeError) { CachePopulation.misses("Cache hit: lib/a.rb\n", FILES) }
    assert_raises(RuntimeError) { CachePopulation.misses("Cache bypassed: x\n", FILES) }
  end
end
