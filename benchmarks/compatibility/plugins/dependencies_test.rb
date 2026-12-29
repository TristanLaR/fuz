# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require_relative "dependencies"

class DependencyCorpusTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir
    @source = File.join(@root, "source")
    @project = File.join(@root, "project")
    FileUtils.mkdir_p(File.join(@source, "lib/nested"))
    File.write(File.join(@source, "lib/nested/x.rb"), "x\n")
    File.chmod(0o755, File.join(@source, "lib/nested/x.rb"))
    File.write(File.join(@source, "lib/a.rb"), "a\n")
    File.write(File.join(@source, "lib/b.txt"), "")
    File.write(File.join(@source, "test.rb"), "")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def install(rails = false)
    DependencyCorpus.install(@project, { "example" => @source }, rails)
  end

  def config
    YAML.load_file(File.join(@project, ".rubocop.yml"))
  end

  def test_sorted_library_copies_and_core_defaults
    assert_equal %w[example/lib/a.rb example/lib/nested/x.rb], install
    assert_equal %w[.rubocop.yml example/lib/a.rb example/lib/nested/x.rb],
                 Dir.glob("**/*", File::FNM_DOTMATCH, base: @project).select { |f| File.file?(File.join(@project, f)) }
    copy = File.join(@project, "example/lib/nested/x.rb")
    assert_equal 0o755, File.stat(copy).mode & 0o777
    refute File.identical?(File.join(@source, "lib/nested/x.rb"), copy)
    assert_equal 3.4, config.dig("AllCops", "TargetRubyVersion")
    refute config.key?("plugins")
  end

  def test_rails
    install(true)
    assert_equal ["rubocop-rails"], config.fetch("plugins")
  end

  def test_cache_tracks_content_mode_and_config
    paths = install
    digest = -> { DependencyCorpus.fingerprint(@project, paths) }
    original = digest.call
    file = File.join(@project, paths.last)
    File.chmod(0o644, file)
    refute_equal original, digest.call
    File.chmod(0o755, file)
    File.write(file, "y\n")
    refute_equal original, digest.call
    assert_equal "x\n", File.read(File.join(@source, "lib/nested/x.rb"))
    install(true)
    refute_equal original, digest.call
  end

  def test_reuse_rejects_different_rule_selection_before_running_sweep
    paths = install
    cache = File.join(@root, "reference.json")
    saved = { paths: paths, digest: DependencyCorpus.fingerprint(@project, paths), rails: false, rows: [] }
    [[[], ["--preview"]], [["--enable-pending-cops"], []], [["--preview"], ["--enable-pending-cops"]]].each do |old, requested|
      # Previously saved default scans omit the selection key.
      File.write(cache, JSON.generate(old.empty? ? saved : saved.merge(options: old)))
      error = assert_raises(RuntimeError) do
        DependencyCorpus.scan_report(@project, cache, {}, false, 1, true, [], options: requested)
      end
      assert_equal "Reference options changed", error.message
    end
  end

  def test_correction_options_exclude_cache_and_conflicting_modes
    [%w[--autocorrect --reuse old], %w[--autocorrect-all --save new],
     %w[--autocorrect --autocorrect-all], %w[--save-results new]].each do |args|
      out, = capture_io { assert_equal 2, DependencyCorpus.main(args) }
      assert_match(/Usage:/, JSON.parse(out).fetch("error"))
    end
  end

  def test_results_must_be_fresh_and_outside_vendor_and_saved_projects
    install
    File.write(File.join(@root, "reference.json"), "{}")
    link = File.join(@root, "vendor")
    File.symlink(PluginCorpus::Paths::VENDOR_DIR, link)
    [@project, File.join(link, "new"), File.join(@project, "example/lib/new")].each do |path|
      out, = capture_io { assert_equal 2, DependencyCorpus.main(["--autocorrect", "--save-results", path]) }
      assert_match(/already exists|Refusing/, JSON.parse(out).fetch("error"))
    end
  end

  def test_corrections_use_independent_copies_and_recheck_them
    paths = install
    saved = File.join(@root, "results")
    script = <<~'RUBY'
      file = "example/lib/nested/x.rb"
      if ARGV.include?("--autocorrect-all")
        abort unless File.read(file) == "x\n"
        File.write(file, ARGV.first)
        File.chmod(0644, file) if ARGV.first == "native"
      else
        abort unless File.read(file) == ARGV.first
      end
      files = Dir["**/*.rb"].map { |path| { path: path, offenses: [] } }
      puts JSON.generate(files: files, summary: { inspected_file_count: files.size, offense_count: 0 })
    RUBY
    commands = %w[gold native].map { |name| [RbConfig.ruby, "-rjson", "-e", script, "--", name] }
    report = PluginCorpus.autocorrect(@project, paths, commands, "--autocorrect-all", 1, saved)
    refute report[:equal]
    assert report.dig(:recheck, :equal)
    assert_equal [1, 1], report[:sources].values_at(:bytes, :modes)
    assert_equal paths.last, report.dig(:sources, :examples, 0, :path)
    assert_equal ["x\n", 0o755], PluginCorpus.source(@project, paths.last)
    assert_equal ["gold", 0o755], PluginCorpus.source(File.join(saved, "reference"), paths.last)
    assert_equal ["native", 0o644], PluginCorpus.source(File.join(saved, "sweep"), paths.last)
  end
end
