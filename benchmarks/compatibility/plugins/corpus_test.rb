# frozen_string_literal: true

require "minitest/autorun"
require_relative "corpus"

class PluginCorpusTest < Minitest::Test
  def setup
    offense = {
      "cop_name" => "Rails/Example", "severity" => "warning", "message" => "Example",
      "correctable" => false, "location" => {
        "start_line" => 2, "start_column" => 1, "last_line" => 2, "last_column" => 3, "length" => 3
      }
    }
    @doc = {
      "files" => [{ "path" => "./example.rb", "offenses" => [offense] }],
      "summary" => { "inspected_file_count" => 1, "offense_count" => 1 }
    }
  end

  def rows
    PluginCorpus.rows(@doc, ["example.rb"], 1)
  end

  def test_all_plugins_enabled
    assert_equal 9, YAML.safe_load(PluginCorpus::CONFIG).fetch("plugins").uniq.size
  end

  def test_rejects_partial_scans
    assert_raises(RuntimeError) { PluginCorpus.rows(@doc, ["other.rb"], 1) }
    assert_raises(RuntimeError) { PluginCorpus.rows(@doc, ["example.rb", "missing.rb"], 1) }
    @doc["skipped"] = { "total" => 1 }
    assert_raises(RuntimeError) { rows }
    @doc.delete("skipped")
    @doc["complete"] = false
    assert_raises(RuntimeError) { rows }
  end

  def test_rejects_invalid_counts_and_status
    assert_raises(RuntimeError) { PluginCorpus.rows(@doc, ["example.rb"], 0) }
    @doc["summary"]["offense_count"] = 0
    assert_raises(RuntimeError) { rows }
  end

  def test_every_field_matters
    expected = ["Rails/Example", "example.rb", 2, 1, 2, 3, 3, "warning", "Example", false]
    assert_equal [expected], rows
    expected.each_index do |i|
      changed = expected.dup
      changed[i] = "different"
      refute PluginCorpus.compare(rows, [changed], 1)[:equal]
    end
  end

  def test_duplicate_offenses_and_sample_limit
    report = PluginCorpus.compare(rows * 3, rows, 1)
    assert_equal 2, report[:missing]
    assert_equal 1, report[:missing_examples].size
    assert_equal({ reference: 3, sweep: 1, matched: 1 }, report[:by_cop]["Rails/Example"])
  end

  def test_correction_status_and_report
    offense = @doc.fetch("files").first.fetch("offenses").first
    assert_raises(KeyError) { PluginCorpus.rows(@doc, ["example.rb"], 1, correcting: true) }
    offense["corrected"] = true
    corrected = PluginCorpus.rows(@doc, ["example.rb"], 0, correcting: true)
    assert_raises(RuntimeError) { PluginCorpus.rows(@doc, ["example.rb"], 1, correcting: true) }
    offense["corrected"] = false
    remaining = PluginCorpus.rows(@doc, ["example.rb"], 1, correcting: true)
    refute PluginCorpus.compare(corrected, remaining, 1)[:equal]
  end

  def test_isolated_corrections_and_recheck
    Dir.mktmpdir do |root|
      base = File.join(root, "baseline")
      Dir.mkdir(base)
      file = File.join(base, "example.rb")
      File.write(file, "original")
      File.chmod(0o644, file)
      script = <<~'CODE'
        require "json"
        side = ARGV.shift
        if ARGV.include?("--autocorrect-all")
          abort unless File.read("example.rb") == "original"
          File.write("example.rb", side)
          File.chmod(0755, "example.rb") if side == "sweep"
        else
          abort unless File.read("example.rb") == side
        end
        puts JSON.generate(files: [{ path: "example.rb", offenses: [] }],
                           summary: { inspected_file_count: 1, offense_count: 0 })
      CODE
      commands = %w[reference sweep].map { |side| [RbConfig.ruby, "-e", script, side] }
      report = PluginCorpus.autocorrect(base, ["example.rb"], commands, "--autocorrect-all", 1, nil)
      assert_equal "original", File.read(file)
      assert report[:recheck][:equal]
      refute report[:equal]
      assert_equal 1, report[:sources][:bytes]
      assert_equal 1, report[:sources][:modes]
    end
  end

  def test_permissions_alone_can_fail_the_comparison
    Dir.mktmpdir do |dir|
      dirs = %w[base reference sweep].map do |name|
        path = File.join(dir, name)
        Dir.mkdir(path)
        file = File.join(path, "sample.rb")
        File.binwrite(file, "sample\r\n")
        File.chmod(name == "sweep" ? 0o644 : 0o755, file)
        path
      end
      report = PluginCorpus.compare_sources(*dirs, ["sample.rb"], 1)
      refute report[:equal]
      assert_equal 0, report[:bytes]
      assert_equal ["0755", "0644"], report[:examples].first[:modes]
    end
  end

  def test_invalid_modes_and_existing_results
    Dir.mktmpdir do |dir|
      link = File.join(dir, "dangling")
      File.symlink("absent", link)
      [%w[--autocorrect --autocorrect-all], ["--save-results", dir],
       ["--autocorrect", "--save-results", dir], ["--autocorrect-all", "--save-results", link]].each do |args|
        capture_io { assert_equal 2, PluginCorpus.main(args) }
      end
      assert File.symlink?(link)
    end
  end
end
