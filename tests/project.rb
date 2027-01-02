# frozen_string_literal: true

require "rexml/document"
require "yaml"

class FuzCliTest
  UNUSED = "Lint/RedundantCopDisableDirective"

  def project_config(extra = "")
    write(".rubocop.yml", <<~YAML + extra)
      AllCops:
        DisabledByDefault: true
        NewCops: disable
        TargetRubyVersion: 3.4
      Lint/DuplicateHashKey:
        Enabled: true
    YAML
  end

  def test_directory_targets_and_native_json
    project_config
    FileUtils.mkdir_p(File.join(@dir, "lib"))
    FileUtils.mkdir_p(File.join(@dir, "vendor"))
    write("lib/b.rb", "x = 1\n")
    write("Gemfile", "source 'https://example.invalid'\n")
    write("notes.txt", SAMPLE)
    write("vendor/gem.rb", SAMPLE)
    write("lib/worker", "#!/usr/bin/env ruby\nputs 1\n")
    paths = %w[Gemfile edit.rb lib/b.rb lib/worker]
    assert_equal paths, invoke(0, "check", "--show-files", ".").first.lines.map(&:chomp)
    result = JSON.parse(invoke(1, "check", ".", "--format", "json").first)
    assert_equal true, result["complete"]
    assert_equal paths, result["files"].map { |file| file["path"] }
    assert_equal 4, result.dig("summary", "inspected_file_count")
    assert_equal 1, result.dig("summary", "offense_count")
    assert_equal 21, result.dig("files", 1, "offenses", 0, "location", "last_column")
    assert_equal "vendor/gem.rb\n", invoke(0, "check", "--show-files", "vendor/gem.rb").first
    assert_empty invoke(0, "check", "--show-files", "--force-exclusion", "vendor/gem.rb").first
    assert_equal "lib/b.rb\n", invoke(0, "check", "-L", "lib/**/*.rb").first
  end

  def test_show_cops_preserves_reference_defaults_and_project_settings
    report = invoke(0, "--show-cops").first
    assert_includes report, "# Available cops (613)"
    all = YAML.safe_load(report, permitted_classes: [Regexp, Symbol])
    assert_equal 613, all.size
    assert_equal %w[single_quotes double_quotes], all.fetch("Style/StringLiterals").fetch("SupportedStyles")
    assert_equal "pending", all.dig("Lint/DeprecatedReference", "Enabled")
    assert_equal "0.34", all.dig(COP, "VersionAdded")
    project_config(<<~YAML)
      Layout/LineLength:
        Max: 93
        AllowedPatterns: &terms ['no', 'a:b']
      Style/StringLiterals:
        EnforcedStyle: double_quotes
        Description: >-
          Project-specific
          quotes.
    YAML
    rules = YAML.safe_load(invoke(0, "--show-cops", "Layout/LineLength,Style/StringLiterals,Lint/DeprecatedReference").first)
    assert_equal 3, rules.size
    assert_equal false, rules.dig("Lint/DeprecatedReference", "Enabled")
    assert_equal true, rules.dig("Layout/LineLength", "Enabled")
    assert_equal 93, rules.dig("Layout/LineLength", "Max")
    assert_equal %w[no a:b], rules.dig("Layout/LineLength", "AllowedPatterns")
    assert_equal "double_quotes", rules.dig("Style/StringLiterals", "EnforcedStyle")
    assert_equal "Project-specific quotes.", rules.dig("Style/StringLiterals", "Description")
  end

  def test_stdin_and_project_config
    project_config("#{UNUSED}:\n  Enabled: true\n")
    data = %q(puts "é#{ { one: 1, one: 2 } }") + "\n"
    out, err = invoke(1, "check", "--stdin", "lib/buffer.rb", "-f", "json", input: data)
    assert_empty err
    result = JSON.parse(out)
    assert_equal "lib/buffer.rb", result["file"]
    assert_equal data.rindex("one") + 1, result.dig("diagnostics", 0, "start", "column")
    assert_equal [], Dir.glob(File.join(@dir, "lib", "*"))
    assert_equal "x = 2\n", invoke(0, "check", "--stdin", "edit.rb", "-a", input: "x = 2 # rubocop:disable #{COP}\n").first
    assert_equal SAMPLE, File.read(File.join(@dir, "edit.rb"))
  end

  def test_project_index_uses_other_files_and_replaces_the_stdin_copy
    write(".rubocop.yml", <<~YAML)
      AllCops:
        UseProjectIndex: true
        TargetRubyVersion: 3.4
        DisabledByDefault: true
      Lint/ArgumentMismatch:
        Enabled: true
      Lint/SuperArgumentMismatch:
        Enabled: true
      Lint/DeprecatedReference:
        Enabled: true
      Lint/NameTypo:
        Enabled: true
    YAML
    write("api.rb", <<~RUBY)
      class API
        # @deprecated Use load
        def self.read(path, binary: false); end
        def render(arg); end
        TOTAL = 42
      end
    RUBY
    write("edit.rb", <<~RUBY)
      API.read()
      API::TOTLA
      class Child < API
        def render(arg)
          super()
        end
      end
    RUBY
    report = JSON.parse(invoke(1, "check", "edit.rb", "-f", "json").first)
    assert_equal true, report["complete"]
    assert_equal %w[Lint/ArgumentMismatch Lint/DeprecatedReference Lint/NameTypo Lint/SuperArgumentMismatch],
                 report["diagnostics"].map { |d| d["code"] }.sort
    assert_equal [1, 1, 2, 5], report["diagnostics"].map { |d| d.dig("start", "line") }
    assert_match(/Use load/, report["diagnostics"].find { |d| d["code"] == "Lint/DeprecatedReference" }["message"])
    # The unsaved API provides a different signature. Combining both copies
    # would mark the signature as ambiguous and miss the call below.
    pending = "class API; def self.read(x, y); end; end\nAPI.read(1)\n"
    change = JSON.parse(invoke(1, "check", "-f", "json", "--stdin", "api.rb", input: pending).first)
    assert_equal ["Lint/ArgumentMismatch"], change["diagnostics"].map { |item| item["code"] }
    assert_includes change.dig("diagnostics", 0, "message"), "expected 2"
    assert_includes File.read(File.join(@dir, "api.rb")), "@deprecated"
    write("bad.rb", "def partial(\n")
    error = JSON.parse(invoke(2, "check", "-f", "json", "--exit-zero", "edit.rb").first)
    assert_equal false, error["complete"]
    assert_equal "ProjectIndexError", error.dig("diagnostics", 0, "code")
    invoke(0, "check", "--isolated", "--only", "Lint/ArgumentMismatch", "edit.rb")
  end

  def test_result_cache_reuses_complete_results_and_validates_identity
    args = ["check", "--debug", "--cache-root", "cache", "--only", COP, "-f", "json", "edit.rb"]
    first, log = invoke(1, *args)
    assert_includes log, "Cache miss"
    second, log = invoke(1, *args)
    assert_includes log, "Cache hit"
    assert_equal first, second
    files = Dir.glob(File.join(@dir, "cache/fuz/v1/*.json"))
    assert_equal 1, files.size
    original = File.binread(files.first)
    File.binwrite(files.first, original.sub("Duplicated", "Corrupted"))
    fresh, log = invoke(1, *args)
    assert_equal first, fresh
    assert_includes log, "Cache miss"
    write("edit.rb", "{ timeout: 5, refresh: 30 }\n")
    assert_includes invoke(0, *args).last, "Cache miss"
    assert_includes invoke(0, *args).last, "Cache hit"
    write("edit.rb", SAMPLE)
    assert_includes invoke(1, *args).last, "Cache miss"
    assert_equal files, Dir.glob(File.join(@dir, "cache/fuz/v1/*.json"))
    project_config("#{UNUSED}:\n  Enabled: true\n")
    assert_includes invoke(1, *args).last, "Cache miss"
    other = args.map { |v| v == COP ? UNUSED : v }
    assert_includes invoke(0, *other).last, "Cache miss"
    assert_empty invoke(1, *args, "--no-cache").last
    assert_empty invoke(1, *args, "--fix", "--dry-run").last
    write("edit.rb", "def broken(\n")
    2.times { assert_includes invoke(2, *args).last, "Cache miss" }
    write("cache/fuz/v1/results-999999.json", "{}")
    invoke(0, "clean", "--cache-root", "cache")
    assert_equal ["results-999999.json"], Dir.children(File.join(@dir, "cache/fuz/v1"))
    assert_equal "def broken(\n", File.binread(File.join(@dir, "edit.rb"))
  end

  def test_cache_controls_symlinks_and_stdin_are_safe
    args = ["check", "--debug", "--only", COP, "-f", "json"]
    write(".rubocop.yml", "AllCops:\n  UseCache: false\n  CacheRootDirectory: .state\n")
    assert_empty invoke(1, *args, "edit.rb").last
    refute File.exist?(File.join(@dir, ".state"))
    assert_includes invoke(1, *args, "-C", "true", "edit.rb").last, "Cache miss"
    assert_includes invoke(1, *args, "--cache", "true", "edit.rb").last, "Cache hit"
    assert_empty invoke(1, *args, "-C", "true", "--stdin", "edit.rb", input: SAMPLE).last
    File.symlink(".state", File.join(@dir, "other-cache"))
    linked = ["-C", "true", "--cache-root", "other-cache", "edit.rb"]
    output, log = invoke(1, *args, *linked)
    assert_equal "Cache bypassed: cache directory unavailable or contains a disallowed symlink\n", log
    quiet, log = invoke(1, *args.reject { |arg| arg == "--debug" }, *linked)
    assert_empty log
    assert_equal JSON.parse(output), JSON.parse(quiet)
    assert_includes invoke(0, "clean").first, "Removed 1 cached result"
    invoke(2, "clean", "edit.rb")
  end

  def test_cache_preserves_colliding_files_and_foreign_contents
    root = File.join(@dir, "cache/fuz/v1")
    FileUtils.mkdir_p(root)
    write("cache/fuz/v1/results-0.json", "user data")
    File.symlink(File.join(@dir, "edit.rb"), File.join(root, "results-1.json"))
    write(".rubocop.yml", "AllCops:\n  MaxFilesInCache: 8\n")
    paths = 6.times.map do |i|
      name = "input-#{i}.rb"
      write(name, i.even? ? SAMPLE : "ok = #{i}\n")
      name
    end
    args = ["check", "--debug", "--cache-root", "cache", "--only", COP, "-f", "json", *paths]
    first, log = invoke(1, *args)
    assert_equal 6, log.scan("Cache miss").size
    second, log = invoke(1, *args)
    assert_equal first, second
    assert_equal 6, log.scan("Cache hit").size
    write(paths.first, "changed = true\n")
    changed, log = invoke(1, *args)
    assert_equal 5, log.scan("Cache hit").size
    assert_equal 2, JSON.parse(changed).dig("summary", "offense_count")
    assert_equal 8, Dir.children(root).size
    assert_includes invoke(0, "clean", "--cache-root", "cache").first, "Removed 6 cached results"
    assert_equal "user data", File.binread(File.join(root, "results-0.json"))
    assert File.symlink?(File.join(root, "results-1.json"))
    assert_equal SAMPLE, File.binread(File.join(@dir, "edit.rb"))
  end

  def test_cache_keys_include_local_config_filters_and_inline_directives
    args = ["check", "--debug", "--cache-root", ".state", "-f", "json", "."]
    FileUtils.mkdir_p(File.join(@dir, "sub"))
    project_config
    write("sub/.rubocop.yml", "AllCops:\n  DisabledByDefault: true\n")
    write("sub/edit.rb", SAMPLE)
    write("edit.rb", SAMPLE.chomp + " # rubocop:disable #{COP}\n")
    invoke(0, *args)
    assert_equal 2, invoke(0, *args).last.scan("Cache hit").size
    assert_equal 2, invoke(1, *args, "--ignore-disable-comments").last.scan("Cache miss").size
    write("sub/.rubocop.yml", "AllCops:\n  DisabledByDefault: true\n#{COP}:\n  Enabled: true\n")
    results, log = invoke(1, *args)
    assert_equal 1, log.scan("Cache hit").size
    assert_equal 1, JSON.parse(results).dig("summary", "offense_count")
  end

  def test_config_inheritance_and_fail_level
    write("base.yml", "AllCops:\n  DisabledByDefault: true\n#{COP}:\n  Severity: info\n")
    write(".rubocop.yml", "inherit_from: base.yml\n")
    result = JSON.parse(invoke(0, "check", "edit.rb", "-f", "json").first)
    assert_equal "info", result.dig("diagnostics", 0, "severity")
    invoke(1, "check", "edit.rb", "--fail-level", "info")
    invoke(0, "check", "--except", "Lint", "edit.rb")
    write(".rubocop.yml", "#{COP}:\n  Enabled: false\n")
    invoke(1, "check", "--only=DuplicateHashKey", "edit.rb")
    invoke(0, "check", "--only=DuplicateHashKey", "--except=Lint", "edit.rb")
  end

  def test_static_ruby_version_detection_precedence_and_isolation
    FileUtils.mkdir_p(File.join(@dir, ".git"))
    version = lambda do |*args, env: {}|
      out, err, status = Open3.capture3({ "PATH" => "" }.merge(env), @exe, "check", "edit.rb",
        "--show-settings", "--only", COP, "--format=json", *args, chdir: @dir, unsetenv_others: true)
      assert_equal 0, status.exitstatus, "#{out}\n#{err}"
      JSON.parse(out).first.fetch("settings")["AllCops.TargetRubyVersion"]&.first
    end
    write("Gemfile.lock", "RUBY VERSION\n   ruby 3.0.5p211\n")
    assert_equal "3.0", version.call
    write(".tool-versions", "nodejs 20.1.0\nruby 3.1.6\n")
    assert_equal "3.1", version.call
    write("mise.toml", "[tools]\nruby = \"3.2.5\"\n")
    assert_equal "3.2", version.call
    write(".ruby-version", "ruby-3.3.2\n")
    assert_equal "3.3", version.call
    write("demo.gemspec", <<~RUBY)
      File.write("touched", "should not run")
      Gem::Specification.new do |spec|
        spec.required_ruby_version = Gem::Requirement.new(">= 3.1.0", "< 4.0")
      end
    RUBY
    assert_equal "3.1", version.call
    refute File.exist?(File.join(@dir, "touched"))
    project_config
    assert_equal "3.4", version.call
    env = { "RUBOCOP_TARGET_RUBY_VERSION" => "3.2.6" }
    assert_equal "3.2", version.call(env: env)
    assert_equal "3.3", version.call("--target-ruby-version", "3.3", env: env)
    assert_nil version.call("--isolated", env: env)
  end

  def test_ruby_4_leading_logical_operators_survive_formatting_and_safe_corrections
    write(".ruby-version", "4.0.0\n")
    write(".rubocop.yml", "AllCops:\n  NewCops: disable\n  SuggestExtensions: false\n")
    %w[&& || and or].each do |op|
      source = "if ready\n  # keep this\n  #{op} allowed\n  run\nend\n"
      [%w[fmt], %w[check --fix --only Layout/TrailingWhitespace,Layout/MultilineOperationIndentation]].each do |args|
        write("edit.rb", source.sub("ready", "ready  "))
        _, err = invoke(0, *args, "edit.rb")
        assert_equal 1, err.scan("partial support for Ruby 4.0").size
        assert_equal source, File.read(File.join(@dir, "edit.rb"))
      end
      next unless %w[and or].include?(op)

      invoke(0, "rubocop", "-A", "--only", "Style/AndOr", "edit.rb")
      assert_equal source.sub("  #{op} ", op == "and" ? "  && " : "  || "), File.read(File.join(@dir, "edit.rb"))
    end
  end

  def test_project_target_changes_parser_and_cop_availability
    write("edit.rb", "def f(&);g(&);end\n")
    diagnostics = check_json(1, "--only", "Lint/Syntax", "--target-ruby-version=2.7", "edit.rb").fetch("diagnostics")
    assert_equal [8, 13], diagnostics.map { |item| item.dig("start", "column") }
    diagnostics.each do |item|
      assert_equal "Lint/Syntax", item.fetch("code")
      assert_equal "unexpected token tRPAREN\n(Using Ruby 2.7 parser; configure using `TargetRubyVersion` parameter, under `AllCops`)", item.fetch("message")
    end
    check_json(0, "--only", "Lint/Syntax", "--target-ruby-version=3.1", "edit.rb")
    check_json(2, "--target-ruby-version", "2.7", "edit.rb")
    write("edit.rb", "def answer = 42\n")
    assert_equal 12, check_json(2, "--target-ruby-version", "2.7", "edit.rb").dig("diagnostics", 0, "start", "column")
    check_json(0, "--target-ruby-version", "3.0", "edit.rb")
    write("edit.rb", "Dir.glob('*.rb').sort\n")
    check_json(0, "--only", "Lint/RedundantDirGlobSort", "--target-ruby-version=2.7", "edit.rb")
    check_json(1, "--only", "Lint/RedundantDirGlobSort", "--target-ruby-version=3.0", "edit.rb")
  end

  def test_invalid_prefix_configuration_fails_without_applying_default_settings
    write(".rubocop.yml", "Naming/PredicatePrefix:\n  NamePrefix: [can_]\n  ForbiddenPrefixes: [has_]\n")
    report = check_json(2, "--only", "Naming/PredicatePrefix", "edit.rb")
    assert_equal "ConfigurationError", report.dig("diagnostics", 0, "code")
    assert_includes report.dig("diagnostics", 0, "message"), "has_ must be included in NamePrefix"
  end

  def test_bad_config_and_io_errors_cannot_become_success
    ["require: ./arbitrary_plugin.rb\n", "inherit_from: .rubocop.yml\n",
     "AllCops:\n  TargetRubyVersion: 0.0\n", "AllCops:\n  BadOption: true\n",
     "Lint/DuplicateHashKey:\n  Severity: nope\n", "plugins:\n  - unrecognized-plugin\n",
     "<%= File.write('touched', 'bad') %>"].each do |config|
      write(".rubocop.yml", config)
      doc = check_json(2, "--exit-zero", "edit.rb")
      assert_equal "ConfigurationError", doc.dig("diagnostics", 0, "code")
    end
    refute File.exist?(File.join(@dir, "touched"))
    check_json(1, "--isolated", "edit.rb")
    invoke(2, "check", "--isolated", "--only", COP, "-o", "edit.rb", "edit.rb")
    assert_equal SAMPLE, File.read(File.join(@dir, "edit.rb"))
  end

  def test_file_modes_diff_and_incomplete_project
    project_config("#{UNUSED}:\n  Enabled: true\n")
    path = File.join(@dir, "edit.rb")
    original = "x = 1 # rubocop:disable #{COP}\n"
    write("edit.rb", original)
    File.chmod(0o755, path)
    out, = invoke(1, "check", "--diff", "edit.rb")
    assert_includes out, "-#{original}+x = 1\n"
    assert_equal original, File.read(path)
    write("bad.rb", "x = {\n")
    invoke(2, "check", "-a", ".")
    assert_equal "x = 1\n", File.read(path)
    assert_equal "x = {\n", read_output("bad.rb")
    write("edit.rb", original)
    invoke(0, "check", "-a", "edit.rb")
    assert_equal "x = 1\n", File.read(path)
    assert_equal 0o755, File.stat(path).mode & 0o777
    invoke(0, "check", "-a", "edit.rb")
    write("edit.rb", original)
    File.symlink(path, File.join(@dir, "link.rb"))
    invoke(2, "check", "-a", "link.rb")
    assert File.symlink?(File.join(@dir, "link.rb"))
    assert_equal original, File.read(path)
  end

  def test_ci_and_rule_metadata
    project_config
    report = JSON.parse(invoke(1, "rubocop", "-f", "json", "edit.rb").first)
    assert_equal ["fuz", FUZ_VERSION], report.fetch("metadata").values_at("ruby_engine", "fuz_version")
    github = invoke(1, "check", "-f", "github", "edit.rb").first
    assert_includes github, "::error file=edit.rb,line=1,col=15::#{COP}:"
    junit = REXML::Document.new(invoke(1, "check", "-f", "junit", "edit.rb").first)
    assert_equal "testsuites", junit.root.name
    assert REXML::XPath.first(junit, "//failure")
    sarif = JSON.parse(invoke(1, "check", "-f", "sarif", "edit.rb").first)
    assert_equal ["Fuz", FUZ_VERSION, FUZ_VERSION], sarif.dig("runs", 0, "tool", "driver").values_at("name", "version", "semanticVersion")
    assert_equal COP, sarif.dig("runs", 0, "results", 0, "ruleId")
    assert_equal 15, sarif.dig("runs", 0, "results", 0, "locations", 0, "physicalLocation", "region", "startColumn")
    info = JSON.parse(invoke(0, "rule", COP, "-f", "json").first).fetch("rules").first
    assert info["implemented"]
    assert_equal "none", info["correction"]
    settings = JSON.parse(invoke(0, "check", "--show-settings", "edit.rb", "--format=json").first)
    assert_equal [COP], settings.first["rules"]
  end

  def test_todo_generation_preserves_config
    project_config
    config = File.read(File.join(@dir, ".rubocop.yml"))
    todo_path = File.join(@dir, ".rubocop_todo.yml")
    preview = invoke(0, "check", "--auto-gen-config", "--check", "edit.rb").first
    refute File.exist?(todo_path)
    assert_includes preview, "#{COP}:\n  Exclude:"
    invoke(0, "check", "--auto-gen-config", "edit.rb")
    assert_equal preview, File.read(todo_path)
    assert File.read(File.join(@dir, ".rubocop.yml")).end_with?(config)
    invoke(0, "check", "edit.rb")
    invoke(2, "check", "--auto-gen-config", "edit.rb")
    assert_equal preview, File.read(todo_path)
  end

  # A file size limit lets the small correction and reports through, then
  # stops the larger JSON report after the sources have been committed.
  def test_late_report_failure_identifies_committed_corrections
    project_config
    source = SAMPLE * 20
    fix = ["check", "--fix", "--no-cache", "--only", "#{COP},Layout/TrailingWhitespace"]
    reports = %w[-f files -o first.txt -f json -o large.json -f files -o last.txt]
    [%w[-f json -o large.json], reports].each do |outputs|
      write("edit.rb", "x = 1  \n#{source}")
      write("clean.rb", "y = 1\n")
      %w[first.txt large.json last.txt].each { |name| write(name, "previous report\n") }
      _out, err, status = with_file_size_limit(1024, *fix, *outputs, "edit.rb", "clean.rb")
      assert_equal 2, status.exitstatus, err
      assert_match(/corrections were committed before report output failed:\n  edit\.rb\n\z/, err)
      assert_equal "x = 1\n#{source}", File.read(File.join(@dir, "edit.rb"))
      assert_equal "previous report\n", File.read(File.join(@dir, "large.json"))
      next unless outputs.equal?(reports)

      %w[first.txt last.txt].each { |name| assert_includes File.read(File.join(@dir, name)), "edit.rb" }
    end

    # Without a committed correction, the same failure must not claim one.
    _out, err, status = with_file_size_limit(1024, *fix, *reports, "edit.rb", "clean.rb")
    assert_equal 2, status.exitstatus, err
    refute_includes err, "corrections were committed"
  end

  def test_console_report_failure_identifies_committed_corrections
    project_config
    write("edit.rb", "x = 1  \n#{SAMPLE}")
    write("read-only", "")
    # A descriptor opened for reading rejects writes on every platform.
    _out, err, status = Open3.capture3({ "PATH" => "" }, "/bin/sh", "-c", 'exec "$0" "$@" 1<read-only', @exe,
                                       "check", "--fix", "--no-cache", "--only", "#{COP},Layout/TrailingWhitespace",
                                       "edit.rb", chdir: @dir, unsetenv_others: true)
    assert_equal 2, status.exitstatus, err
    assert_includes err, "corrections were committed before report output failed:\n  edit.rb\n"
    assert_equal "x = 1\n#{SAMPLE}", File.read(File.join(@dir, "edit.rb"))
  end

  def with_file_size_limit(bytes, *args)
    previous = trap("XFSZ", "DEFAULT")
    Open3.capture3({ "PATH" => "" }, @exe, *args, chdir: @dir, unsetenv_others: true, rlimit_fsize: bytes, rlimit_core: 0)
  ensure
    trap("XFSZ", previous || "DEFAULT")
  end
end
