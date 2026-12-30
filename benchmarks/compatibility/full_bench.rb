# frozen_string_literal: true

# From benchmarks/ with the frozen development bundle and SWEEP_BIN set:
# RUNS=20 bundle exec ruby compatibility/full_bench.rb all
# --verify compares the reports without collecting any timings.
ENV["RUNS"] ||= "20"
require_relative "../run"
require_relative "full_diagnostics"
require_relative "measurement"
require_relative "plugins/probes/lib/manifest"
require "rubocop"

class FullBench
  CASES = %w[empty_cache unchanged edit_one disabled_cache].freeze
  MODES = %w[all plugins mixed default stdlib gitlab shared matched].freeze

  def initialize(root, mode, single: false, compare_sweep: false)
    @root = root
    @cache_files = {}
    @writes = {}
    @loads = {}
    @mode = mode
    @dir = File.join(root, "project")
    Dir.mkdir(@dir)
    @probe_path = "probe.rb"
    if mode == "gitlab"
      raise "The GitLab benchmark uses all of app/" if single

      require_relative "gitlab_project"
      @gitlab = GitLabProject.install(@dir)
      @probe_path = GitLabProject::EDIT_PATH
    elsif mode == "stdlib"
      raise "The standard library requires multiple files" if single

      require_relative "corpus"
      RealCorpus.install_stdlib(@dir)
    else
      install_corpus(@dir, single: single)
    end
    edit_source(0)
    @paths = Dir.glob("**/*.rb", base: @dir).sort
    if @gitlab
      raise "Unexpected GitLab manifest" unless @paths.size == GitLabProject::FILES && @paths.include?(@probe_path)
    elsif mode == "stdlib"
      # Ruby distributions ship different sets of files. Record the exact
      # manifest and its contents and never time a probe by itself.
      raise "Empty standard library" unless @paths.size > 1
    elsif @paths.size != (single ? 1 : 1010)
      raise "Unexpected manifest"
    end
    @commands = { rubocop: %w[bundle exec rubocop --no-server], sweep: [SWEEP, "check"] }
    @env = { "BUNDLE_GEMFILE" => GEMFILE, "RUBOCOP_OPTS" => nil, "RUBOCOP_CACHE_ROOT" => nil,
             "RUBOCOP_TARGET_RUBY_VERSION" => nil, "XDG_CACHE_HOME" => root }
    @extensions = %w[plugins mixed].include?(mode)
    if mode == "mixed"
      raise "The mixed project requires multiple files" if single

      require_relative "mixed_project"
      @extra_paths = MixedProject.install(@dir)
      @paths = (@paths + @extra_paths).sort
      raise "Duplicate paths in mixed project" unless @paths.uniq == @paths
    end
    if @extensions
      gems = PluginProbes::Paths::PLUGIN_GEMS_ROOT
      core = PluginProbes::Paths::CORE_GEMS_ROOT
      system_gems = File.join(RbConfig::CONFIG["libdir"], "ruby", "gems", RbConfig::CONFIG["ruby_version"])
      @env.merge!("GEM_HOME" => gems, "GEM_PATH" => [gems, core, system_gems].join(File::PATH_SEPARATOR),
                  "PATH" => [File.join(gems, "bin"), File.join(core, "bin"), ENV.fetch("PATH")].join(File::PATH_SEPARATOR),
                  "BUNDLE_GEMFILE" => File.join(__dir__, "plugins/Gemfile"),
                  "BUNDLE_FROZEN" => "true", "BUNDLE_IGNORE_CONFIG" => "true")
    end
    @core = RuboCop::Cop::Registry.global.names.uniq.sort
    raise "Expected 613 core cops" unless @core.size == 613
    @three_way = %w[shared matched].include?(mode)
    @outputs = {} unless @three_way
    if compare_sweep
      raise "Select a RuboCop workload for --compare-sweep" if @three_way

      @base = File.realpath(ENV.fetch("BASE_SWEEP_BIN"))
      @commands[:sweep_before] = [@base, "check"]
    end
    return unless @three_way

    @native = nitrocop_executable
    catalog = measure(@env, @dir, [@native, "--list-cops"], acceptable: [0])[1]
    @shared = @core & catalog.lines.map(&:strip)
    raise "Unexpected NitroCop catalog" unless @shared.size == 592
    @commands[:nitrocop] = [@native, "--preview", "--strict=all"]
  end

  def configure(selected)
    all = @mode == "all" || @extensions
    new_cops = all || @mode == "gitlab"
    config = +""
    if @extensions
      config << "plugins:\n"
      PluginProbes::Manifest::PLUGINS.each_value { |name| config << "  - #{name}\n" }
    end
    config << <<~YAML
      AllCops:
        TargetRubyVersion: 3.4
        NewCops: #{new_cops ? 'enable' : 'disable'}
        SuggestExtensions: false
        UseProjectIndex: false
    YAML
    config << "  EnabledByDefault: true\n" if all
    config << "  TargetRailsVersion: 8.0\n" if @mode == "mixed"
    if @three_way
      # Explicit exclusions also prevent source comments from opting a
      # previously eliminated cop back in for only part of the project.
      omitted = @shared - selected
      @except = omitted.empty? ? [] : ["--except", omitted.join(",")]
      config << "  DisabledByDefault: true\n"
      selected.each { |name| config << "#{name}:\n  Enabled: true\n" }
    end
    File.write(File.join(@dir, ".rubocop.yml"), config)
    @config_hash = Digest::SHA256.hexdigest(config)
    return unless @three_way

    prepare(@env, @dir, "nitrocop_native")
    args = @commands[:nitrocop] + @except + %w[--cache false -L .]
    list = measure(@env, @dir, args, acceptable: [0])[1].lines.map { |line| FullDiagnostics.path(line.chomp) }
    raise "NitroCop file list differs" unless list.sort == @paths
  end

  def rule_coverage
    command = ["bundle", "exec", "ruby", File.join(__dir__, "benchmark_rules.rb"), *@paths]
    inventory = JSON.parse(measure(@env, @dir, command, acceptable: [0])[1])
    enabled = inventory.fetch("enabled")
    eligible = inventory.fetch("eligible")
    raise "Expected all core rules" if @mode == "all" && enabled != @core
    raise "Expected all core and plugin rules" if @extensions && enabled.size != 1037
    raise "Rule selection changed" if @three_way && enabled != @selected
    outside = @gold.map(&:first).uniq - enabled
    raise "Findings outside enabled rules: #{outside}" unless outside.empty?
    positive = @gold.map(&:first).uniq
    departments = enabled.group_by { |cop| cop.split("/").first }.transform_values do |names|
      { enabled: names.size, eligible: (names & eligible).size, with_findings: (names & positive).size }
    end
    { enabled: enabled.size, eligible: eligible.size, ineligible: enabled - eligible,
      with_findings: positive.size, by_department: departments, config_sha256: @config_hash }
  end

  def scan_command(tool, cached)
    # Even --cache true opts RuboCop 1.93 out of default parallelism.
    cache = tool == :rubocop && cached ? [] : ["--cache", cached.to_s]
    @commands.fetch(tool) + Array(@except) + cache + %w[--format json]
  end

  def inspect_once(tool, env, cached, files = @paths, revision: 0)
    args = scan_command(tool, cached) + (files == @paths ? ["."] : files)
    GC.start
    ms, raw, status = measure(env, @dir, args)
    rows = FullDiagnostics.validate(tool, raw, status, files)
    Measurement.check_output!(@outputs, revision, raw) if @outputs && tool != :rubocop
    [ms, rows]
  end

  def preflight
    @selected = @shared
    passes = []
    loop do
      warn "Checking #{[@mode, @selected&.size].compact.join(' ')} on #{@paths.size} file(s)"
      configure(@selected)
      results = @commands.keys.to_h { |tool| [tool, inspect_once(tool, @env, false).last] }
      @gold = results.fetch(:rubocop)
      comparisons = results.except(:rubocop).to_h do |tool, rows|
        [tool, FullDiagnostics.compare(@gold, rows, tool)]
      end
      passes << { selected: @selected&.size, counts: results.transform_values(&:size),
                  versus_rubocop: comparisons }
      @match = comparisons.values.all? { |diff| diff[:match] }
      break unless @mode == "matched" && !@match && comparisons[:sweep][:match]

      # Select whole rules using the reference and NitroCop only. Never remove
      # findings, files, or a rule to hide a difference in Sweep.
      diff = comparisons.fetch(:nitrocop)
      removed = diff[:missing][:by_rule].keys | diff[:extra][:by_rule].keys
      remaining = @selected - removed
      raise "Cannot form a matching set" if remaining.empty? || remaining == @selected
      @selected = remaining
    end
    bytes = lines = 0
    sources = @paths.map do |path|
      source = File.binread(File.join(@dir, path))
      bytes += source.bytesize
      lines += source.count("\n") + (source.empty? || source.end_with?("\n") ? 0 : 1)
      [path, Digest::SHA256.hexdigest(source)]
    end
    { match: @match, passes: passes, rules: rule_coverage, files: @paths.size,
      bytes: bytes, lines: lines, findings: @gold.size, diagnostic_sha256: digest(@gold),
      manifest_sha256: digest(@paths), source_sha256: digest(sources),
      absent_from_nitrocop: @three_way ? @core - @shared : nil,
      excluded_shared_rules: @three_way ? @shared - @selected : nil }.compact
  end

  def digest(rows)
    Digest::SHA256.hexdigest(JSON.generate(rows.sort_by { |row| JSON.generate(row) }))
  end

  def cache_environment(kind, tool, round)
    dir = File.join(@root, "#{kind}-#{tool}-#{round}")
    Dir.mkdir(dir)
    env = @env.merge("XDG_CACHE_HOME" => dir)
    prepare(env, @dir, "nitrocop_native") if tool == :nitrocop
    env
  end

  def check(tool, env, kind, expected, revision: 0)
    ms, actual = inspect_once(tool, env, kind != "disabled_cache", revision: revision)
    unless FullDiagnostics.project(tool, expected).tally == actual.tally
      details = FullDiagnostics.compare(expected, actual, tool)
      raise "#{kind} / #{tool}: diagnostics changed: #{details.inspect[0, 700]}"
    end
    ms
  end

  def edit_source(revision)
    return @gitlab.edit(revision) if @gitlab

    edit_probe(@dir, revision)
  end

  def edit_references
    # Compare each probe revision with an independent uncached reference.
    # The rest of the project must still match the original preflight.
    @stable = @gold.reject { |row| row[1] == @probe_path }
    previous = @gold - @stable
    @probes = (1..REPS + 1).map do |revision|
      edit_source(revision)
      current = inspect_once(:rubocop, @env, false, [@probe_path]).last
      raise "Edit did not change diagnostics" if previous.tally == current.tally
      previous = current
      current
    end
    edit_source(0)
  end

  # Probe the pinned CLI itself. --debug is compatible with RuboCop's
  # parallel default. Only one target file never needs multiple workers.
  def verify_rubocop_parallelism
    env = cache_environment("validation", :rubocop, "parallel")
    paths = ([@probe_path] + @paths).uniq.take(2)
    [true, false].to_h do |cached|
      args = scan_command(:rubocop, cached) + ["--debug", *paths]
      _, out, = measure(env, @dir, args)
      parallel = out.lines.any? { |line| line.chomp == "Running parallel inspection" }
      raise "Unexpected RuboCop parallel mode (cache=#{cached})" unless parallel == (cached && paths.size > 1)

      [cached ? :cached : :disabled_cache, { targets: paths.size, parallel: parallel }]
    end
  end

  # Prove we are timing a real cache hit and genuine one-file invalidation.
  # Debug mode is serial and prefixes messages. Keep it out of the samples
  # and use a separate disposable cache, with the same diagnostic checks.
  def verify_cache(tool)
    env = cache_environment("validation", tool, "trace")
    edit_source(0)
    expected = @gold
    traces = {}
    %w[cold unchanged edit_one].each do |kind|
      if kind == "edit_one"
        edit_source(1)
        expected = @stable + @probes.first
      end
      args = @commands.fetch(tool) + Array(@except) + %w[--cache true --debug --format json .]
      out, err, status = Open3.capture3(env, *args, chdir: @dir)
      rows = FullDiagnostics.validate(tool, out, status.exitstatus, @paths)
      raise "Incorrect diagnostics tracing #{kind}" unless rows.tally == expected.tally
      misses = { "cold" => @paths, "unchanged" => [], "edit_one" => [@probe_path] }.fetch(kind)
      hits = @paths - misses
      events = hits.map { |f| "Cache hit: #{f}" } + misses.map { |f| "Cache miss: #{f}" }
      actual = err.lines(chomp: true)
      unless actual.sort == events.sort
        raise "Unexpected Sweep cache trace (#{kind}): #{(actual - events).take(3)}, missing #{(events - actual).take(3)}"
      end
      files = Dir.glob("sweep/v1/results-*.json", base: env.fetch("XDG_CACHE_HOME"))
      traces[kind] = { hits: hits.size, misses: misses.size, cache_files: files.size,
                       bytes: files.sum { |path| File.size(File.join(env.fetch("XDG_CACHE_HOME"), path)) } }
    end
    edit_source(0)
    traces
  end

  def verify_nitrocop_cache
    env = cache_environment("validation", :nitrocop, "trace")
    %w[cold unchanged edit_one].to_h do |kind|
      edit_source(1) if kind == "edit_one"
      expected = kind == "edit_one" ? @stable + @probes.first : @gold
      args = scan_command(:nitrocop, true) + %w[--debug .]
      out, err, status = Open3.capture3(env, *args, chdir: @dir)
      actual = FullDiagnostics.validate(:nitrocop, out, status.exitstatus, @paths)
      raise "NitroCop trace diagnostics differ" unless actual.tally == FullDiagnostics.project(:nitrocop, expected).tally

      trace = err.match(/^debug: cache stat_hits: (\d+), content_hits: (\d+), misses: (\d+)$/)
      raise "Missing NitroCop cache trace" unless trace
      stat, content, misses = trace.captures.map(&:to_i)
      wanted = { "cold" => @paths.size, "unchanged" => 0, "edit_one" => 1 }.fetch(kind)
      raise "Unexpected NitroCop cache usage" unless misses == wanted && stat + content + misses == @paths.size

      [kind, { stat_hits: stat, content_hits: content, misses: misses }]
    end
  ensure
    edit_source(0)
  end

  def result_paths(tool, cache)
    # NitroCop also caches Bundler resolution. Those lockfiles are set up
    # before timing and are independent of its per-project result index.
    mask = case tool
           when :rubocop then "*/rubocop_cache/*/*/*"
           when :sweep, :sweep_before then "sweep/v1/results-*.json"
           when :nitrocop then "nitrocop/*.index"
           else raise "Unexpected tool #{tool}"
           end
    Dir.glob(File.join(cache, mask))
  end

  def validate_storage(tool, kind, cache, round, before)
    files = result_paths(tool, cache)
    count = files.size
    unless (kind == "disabled_cache") == count.zero?
      raise "#{tool} did not honor #{kind} (#{count} cache files)"
    end
    @cache_files[kind][tool] = count
    return unless before

    writes = Measurement.replacements(before, Measurement.fingerprints(files))
    expected = kind == "edit_one" ? 1 : 0
    raise "#{kind}: #{tool} changed #{writes} result files, expected #{expected}" unless writes == expected
    raise "Expected a new RuboCop result path" if tool == :rubocop && count != before.size + expected
    raise "Sweep pack count changed on edit" if %i[sweep sweep_before].include?(tool) && count != before.size

    (@writes[kind][tool] ||= []) << writes if round.positive?
  end

  def scenario(kind)
    edit_source(0)
    tools = @commands.keys
    @cache_files[kind] = {}
    @writes[kind] = {}
    @loads[kind] = { before: Measurement.load_averages }
    samples = tools.to_h { |tool| [tool, []] }
    envs = {}
    if %w[unchanged edit_one].include?(kind)
      tools.each do |tool|
        envs[tool] = cache_environment(kind, tool, "warm")
        check(tool, envs.fetch(tool), kind, @gold)
      end
    end
    (0..REPS).each do |round|
      expected = @gold
      if kind == "edit_one"
        edit_source(round + 1)
        expected = @stable + @probes.fetch(round)
      end
      Measurement.order(tools, round).each do |tool|
        env = envs[tool] || cache_environment(kind, tool, round)
        cache = env.fetch("XDG_CACHE_HOME")
        before = if envs.key?(tool) && tool != :nitrocop
                   Measurement.fingerprints(result_paths(tool, cache))
                 end
        revision = kind == "edit_one" ? round + 1 : 0
        ms = check(tool, env, kind, expected, revision: revision)
        samples[tool] << ms if round.positive?
        validate_storage(tool, kind, cache, round, before)
        FileUtils.remove_entry(cache) unless envs.key?(tool)
      end
      warn "#{@mode} #{kind} verified #{round}/#{REPS} #{samples.transform_values(&:last)}"
    end
    @loads[kind][:after] = Measurement.load_averages
    samples.transform_values { |values| summarize(values) }
  end

  def run(verify)
    gems = %w[rubocop rack bundler]
    gems << "nitrocop" if @three_way
    report = { started_utc: Time.now.utc.iso8601, mode: @mode, ruby: RUBY_DESCRIPTION,
               logical_cpus: Etc.nprocessors, machine: Etc.uname.slice(:sysname, :release, :machine),
               target_ruby: "3.4",
               versions: gems.to_h { |n| [n, Gem.loaded_specs.fetch(n).version.to_s] },
               sweep_sha256: Digest::SHA256.file(SWEEP).hexdigest,
               **(@base ? { base_sweep_sha256: Digest::SHA256.file(@base).hexdigest } : {}),
               lock_sha256: Digest::SHA256.file("#{GEMFILE}.lock").hexdigest,
               runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
               measurement_sha256: Digest::SHA256.file(File.join(__dir__, "measurement.rb")).hexdigest,
               corpus_runner_sha256: Digest::SHA256.file(File.expand_path("../run.rb", __dir__)).hexdigest,
               inventory_sha256: Digest::SHA256.file(File.join(__dir__, "benchmark_rules.rb")).hexdigest,
               validation_sha256: Digest::SHA256.file(File.join(__dir__, "full_diagnostics.rb")).hexdigest,
               scope: preflight, runs: 0 }
    report[:nitrocop_sha256] = Digest::SHA256.file(@native).hexdigest if @three_way
    if @mode == "stdlib"
      report[:stdlib_runner_sha256] = Digest::SHA256.file(File.join(__dir__, "corpus.rb")).hexdigest
    end
    if @gitlab
      report[:gitlab] = @gitlab.metadata
      report[:application_sha256] = Digest::SHA256.file(File.join(__dir__, "gitlab_project.rb")).hexdigest
    end
    if @extra_paths
      report[:additional_files] = @extra_paths
      report[:target_rails] = "8.0"
      report[:application_sha256] = Digest::SHA256.file(File.join(__dir__, "mixed_project.rb")).hexdigest
    end
    if @extensions
      report[:plugins] = PluginProbes::Manifest::PLUGINS.values.to_h do |name|
        [name, PluginProbes::Manifest.locked_version(name)]
      end
      report[:plugin_lock_sha256] = Digest::SHA256.file(PluginProbes::Paths::LOCKFILE).hexdigest
    end
    if !verify && @match
      edit_references
      report[:edit_reference] = @probes.map.with_index(1) do |rows, revision|
        { revision: revision, probe_findings: rows.size, diagnostic_sha256: digest(rows) }
      end
      report[:rubocop_parallel_validation] = verify_rubocop_parallelism
      report[:sweep_cache_validation] = verify_cache(:sweep)
      report[:base_sweep_cache_validation] = verify_cache(:sweep_before) if @base
      report[:nitrocop_cache_validation] = verify_nitrocop_cache if @three_way
      report[:runs] = REPS
      report[:warmups] = 1
      report[:scenarios] = CASES.to_h do |kind|
        warn "Measuring #{@mode} #{kind}"
        stats = scenario(kind)
        warn "#{@mode} #{kind} median/p95 ms: #{stats.transform_values { |r| r.values_at(:median_ms, :p95_ms) }}"
        [kind, stats]
      end
      report[:result_cache_files] = @cache_files
      report[:result_cache_writes] = @writes.reject { |_, writes| writes.empty? }
      report[:load_averages] = @loads
    end
    if @base && report[:base_sweep_sha256] != Digest::SHA256.file(@base).hexdigest
      raise "Base Sweep binary changed"
    end
    report[:sweep_outputs] = @outputs if @outputs
    raise "Sweep binary changed" unless report[:sweep_sha256] == Digest::SHA256.file(SWEEP).hexdigest
    report.merge(finished_utc: Time.now.utc.iso8601)
  end
end

if $PROGRAM_NAME == __FILE__
  verify = ARGV.delete("--verify")
  single = ARGV.delete("--single")
  compare_sweep = ARGV.delete("--compare-sweep")
  abort "Set BASE_SWEEP_BIN for --compare-sweep" if compare_sweep && !ENV["BASE_SWEEP_BIN"]
  mode = ARGV.shift
  abort "Usage: full_bench.rb #{FullBench::MODES.join('|')} [--verify] [--single] [--compare-sweep]" unless
    FullBench::MODES.include?(mode) && ARGV.empty? && defined?(SWEEP)
  Bundler.with_unbundled_env do
    Dir.mktmpdir("sweep-benchmark-") do |root|
      report = FullBench.new(File.realpath(root), mode, single: single, compare_sweep: compare_sweep).run(verify)
      puts JSON.pretty_generate(report)
      exit 1 unless report.dig(:scope, :match)
    end
  end
end
