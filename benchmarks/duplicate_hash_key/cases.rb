# frozen_string_literal: true

# Development only. Validate each tool against the same recorded ranges,
# both before benchmarking and on every individual timed invocation.
require "bundler/setup"
require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "time"
require "tmpdir"

module DuplicateHashKey
  CORPUS = File.join(__dir__, "fixtures")
  REFERENCE = JSON.parse(File.read(File.join(__dir__, "reference.json")))
  FIXTURES = REFERENCE.fetch("fixtures")
  RULE = REFERENCE.fetch("rule")
  MESSAGE = REFERENCE.fetch("message")
  SEVERITY = REFERENCE.fetch("severity")
  WITH_NITROCOP = ENV["WITH_NITROCOP"] == "1"
  REFERENCE_GEMS = WITH_NITROCOP ? %w[rubocop nitrocop] : %w[rubocop]
  if WITH_NITROCOP
    require "nitrocop"
    NATIVE = Nitrocop.executable or abort "No native NitroCop for this platform"
  end
  CONFIG = <<~YAML
    AllCops:
      TargetRubyVersion: #{REFERENCE.fetch("target_ruby")}
      NewCops: disable
      DisabledByDefault: true
    #{RULE}:
      Enabled: true
  YAML

  def self.verify_setup!
    raise "Fixture list differs from reference.json" unless FIXTURES.keys.sort == Dir.glob("*.rb", base: CORPUS).sort

    REFERENCE_GEMS.each do |gem|
      version = Gem.loaded_specs.fetch(gem).version.to_s
      raise "#{gem} version #{version} differs from reference.json" unless version == REFERENCE.fetch(gem)
    end
  end

  def self.binary(options)
    return if options[:reference_only]

    path = File.realpath(options[:sweep_bin] || ENV.fetch("SWEEP_BIN", File.expand_path("../../sweep", __dir__)))
    abort "Expected an executable file at #{path}" unless File.file?(path) && File.executable?(path)
    path
  rescue Errno::ENOENT
    abort "Build Sweep with blood build --release -o sweep or provide SWEEP_BIN"
  end

  def self.commands(file, sweep)
    args = ["--config", ".rubocop.yml", "--format", "json", "--only", RULE, "./#{file}"]
    {
      "rubocop" => %w[bundle exec rubocop --no-server] + args,
      "nitrocop_native" => ([NATIVE] + args if WITH_NITROCOP),
      "sweep_native" => sweep && [sweep, "check", "./#{file}", "--only", RULE, "--format", "json"]
    }.compact
  end

  def self.metadata(sweep)
    versions = (%w[bundler rubocop-ast] + REFERENCE_GEMS).to_h { |name| [name, Gem.loaded_specs.fetch(name).version.to_s] }
    argv = commands("{file}", sweep)
    argv["nitrocop_native"][0] = "{nitrocop_native}" if WITH_NITROCOP
    if sweep
      argv["sweep_native"][0] = "{sweep_native}"
      version, error, status = Open3.capture3(sweep, "--version")
      raise "Invalid Sweep version output" unless status.success? && error.empty? && !version.empty?

      versions["sweep"] = version.strip
    end
    {
      "rule" => RULE, "config" => CONFIG, "commands" => argv,
      "ruby" => RUBY_DESCRIPTION, "versions" => versions,
      "sweep_sha256" => sweep && Digest::SHA256.file(sweep).hexdigest,
      "lock_sha256" => Digest::SHA256.file(File.join(__dir__, "../Gemfile.lock")).hexdigest,
      "reference_sha256" => Digest::SHA256.file(File.join(__dir__, "reference.json")).hexdigest
    }.compact
  end

  def self.environment(root, tool)
    keys = %w[PATH TMPDIR LANG LC_ALL LC_CTYPE]
    unless tool == "sweep_native"
      keys += %w[GEM_HOME GEM_PATH BUNDLE_GEMFILE BUNDLE_USER_HOME BUNDLE_APP_CONFIG BUNDLE_FROZEN BUNDLE_DISABLE_VERSION_CHECK]
    end
    env = ENV.to_h.slice(*keys)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME RUBOCOP_CACHE_ROOT].each do |key|
      env[key] = File.join(root, tool, key)
      FileUtils.mkdir_p(env[key])
    end
    env
  end

  # Paths, counts, rule, severity, message and status are checked separately
  # from coordinates. The reference uses one-based, exclusive end positions.
  def self.rubocop_ranges(doc, file, syntax)
    summary = doc.fetch("summary")
    files = doc.fetch("files")
    raise "Unexpected file list" unless files.map { |item| item.fetch("path").delete_prefix("./") } == [file]

    offenses = files.first.fetch("offenses")
    raise "Unexpected inspected count" unless summary.fetch("inspected_file_count") == 1
    raise "Unexpected offense count" unless summary.fetch("offense_count") == offenses.size

    offenses.map do |o|
      if syntax
        raise "Expected syntax error" unless o.values_at("cop_name", "severity") == ["Lint/Syntax", "fatal"]
      elsif o.values_at("cop_name", "severity", "message") != [RULE, SEVERITY, MESSAGE]
        raise "Unexpected finding #{o.inspect}"
      end
      loc = o.fetch("location")
      [loc.fetch("start_line"), loc.fetch("start_column"), loc.fetch("last_line"), loc.fetch("last_column") + 1]
    end
  end

  def self.nitrocop_starts(doc, file)
    metadata = doc.fetch("metadata")
    offenses = doc.fetch("offenses")
    raise "Unexpected inspected count" unless metadata.fetch("files_inspected") == 1
    raise "Unexpected offense count" unless metadata.fetch("offense_count") == offenses.size
    raise "Skipped rules" unless doc.fetch("skipped", {}).fetch("total", 0).zero?

    # This NitroCop version supplies zero-based columns and no end position.
    offenses.map do |o|
      raise "Unexpected path" unless o.fetch("path").delete_prefix("./") == file
      raise "Unexpected finding #{o.inspect}" unless o.values_at("cop_name", "severity", "message") == [RULE, "W", MESSAGE]

      [o.fetch("line"), o.fetch("column") + 1]
    end
  end

  def self.sweep_ranges(doc, file, syntax)
    raise "Unexpected path" unless doc.fetch("file") == "./#{file}"
    raise "Unexpected completion flag" unless doc.fetch("complete") == !syntax

    findings = doc.fetch("diagnostics")
    raise "Missing syntax diagnostic" if syntax && findings.empty?

    findings.map do |d|
      if syntax
        raise "Expected a syntax diagnostic" unless d.fetch("severity") == "error" && d.fetch("code") == "SyntaxError"
      elsif d.values_at("code", "severity", "message") != [RULE, SEVERITY, MESSAGE]
        raise "Unexpected finding #{d.inspect}"
      end
      [d.fetch("start").fetch("line"), d.fetch("start").fetch("column"),
       d.fetch("end").fetch("line"), d.fetch("end").fetch("column")]
    end
  end

  def self.validate(tool, file, doc, status, expected)
    syntax = expected.key?("syntax_ranges")
    wanted = expected.fetch(syntax ? "syntax_ranges" : "ranges")
    expected_status = wanted.empty? ? 0 : 1
    case tool
    when "rubocop"
      ranges = rubocop_ranges(doc, file, syntax)
    when "nitrocop_native"
      wanted = expected["nitrocop"] ? [] : wanted.map { |range| range.first(2) }
      expected_status = wanted.empty? ? 0 : 1
      ranges = nitrocop_starts(doc, file)
    when "sweep_native"
      ranges = sweep_ranges(doc, file, syntax)
      # A single actionable error is enough on malformed input. Record the
      # error range without claiming RuboCop parser-error parity.
      if syntax
        expected_status = 2
        wanted = nil
      end
    else raise "Unknown tool #{tool}"
    end
    raise "Exit #{status.inspect}, expected #{expected_status}" unless status == expected_status
    raise "Ranges #{ranges.inspect}, expected #{wanted.inspect}" if wanted && ranges.sort != wanted.sort

    { "status" => status, "positions" => ranges }
  end

  # Each project has a single source path and a private cache per tool.
  # Source changes, manifest discovery and validation are outside the timer.
  def self.project(file, sweep, initial_source)
    Dir.mktmpdir("sweep-dhk-") do |tmp|
      # RuboCop rejects cache paths through symlinks, including /var on macOS.
      root = File.realpath(tmp)
      dir = File.join(root, "project")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, ".rubocop.yml"), CONFIG)
      path = File.join(dir, file)
      File.binwrite(path, initial_source)
      argv = commands(file, sweep)
      envs = argv.keys.to_h { |tool| [tool, environment(root, tool)] }
      opts = { chdir: dir, unsetenv_others: true }
      if WITH_NITROCOP
        _, error, status = Open3.capture3(envs.fetch("nitrocop_native"), NATIVE, "--init", **opts)
        raise "NitroCop --init failed: #{error}" unless status.success?
      end

      run = lambda do |tool, expected|
        env, command = envs.fetch(tool), argv.fetch(tool)
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        out, err, exit_status = Open3.capture3(env, *command, **opts)
        ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000.0
        raise "Unexpected stderr #{err[0, 500].inspect}" unless err.empty?

        result = validate(tool, file, JSON.parse(out), exit_status.exitstatus, expected)
        [result, ms.round(3)]
      rescue StandardError => e
        raise "#{file}, #{tool}: #{e.message}"
      end
      yield path, argv.keys, run
    end
  end

  def self.check(file, sweep, source, expected)
    project(file, sweep, source) do |_, tools, run|
      results = tools.to_h { |tool| [tool, run.call(tool, expected).first] }
      excluded = WITH_NITROCOP ? expected["nitrocop"] : ("malformed" if expected.key?("syntax_ranges"))
      { "sha256" => Digest::SHA256.hexdigest(source), "tools" => results,
        "excluded" => excluded }.compact
    end
  end

  def self.parity(sweep)
    verify_setup!
    FIXTURES.to_h do |file, expected|
      [file, check(file, sweep, File.binread(File.join(CORPUS, file)), expected)]
    end
  end
end
