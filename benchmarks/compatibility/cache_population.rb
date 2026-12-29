# frozen_string_literal: true

# Compare warm checks before and after unrelated projects fill the same cache.
# With _env.sh loaded and both binary paths set, from benchmarks/:
# bundle exec ruby compatibility/cache_population.rb > population.json
# TIMED_FILES and POPULATION_FILES shrink the workload for a smoke test.
require "json"
require_relative "measurement"

module CachePopulation
  RULES = %w[Layout/SpaceAfterComma Layout/TrailingWhitespace Lint/DuplicateHashKey].freeze
  PROJECTS = 4
  # Three findings per line. This makes 10,000 results occupy roughly 175 MiB.
  LINES = 14
  TARGET_BYTES = ((120 << 20)..(200 << 20))
  CONFIG = <<~YAML + RULES.map { |name| "#{name}:\n  Enabled: true\n" }.join
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      DisabledByDefault: true
  YAML

  module_function

  # Shift both lines and columns so another file's result cannot pass the check.
  def source(id)
    "# Source #{id}\n#{"\n" * (id % 7)}" + LINES.times.map { |i| "{ a: #{id + i},a: 2 }  \n" }.join
  end

  # Derive locations from the generator rather than trusting either release.
  def expected(path, id)
    LINES.times.flat_map do |i|
      line = 2 + (id % 7) + i
      comma = 6 + (id + i).to_s.size
      [["Layout/SpaceAfterComma", "convention", "Space missing after comma.", comma, comma, true],
       ["Layout/TrailingWhitespace", "convention", "Trailing whitespace detected.", comma + 7, comma + 8, true],
       ["Lint/DuplicateHashKey", "warning", "Duplicated key in hash literal.", comma + 1, comma + 1, false]]
        .map { |cop, severity, message, first, last, fix| [path, cop, severity, message, line, first, line, last, fix] }
    end.sort_by { |row| row.values_at(0, 4, 5) }
  end

  def install(dir, ids)
    Dir.mkdir(dir)
    File.write(File.join(dir, ".rubocop.yml"), CONFIG)
    ids.each_with_index.to_h do |id, i|
      path = format("lib/part_%02d/source_%05d.rb", i / 100, i)
      FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
      File.write(File.join(dir, path), source(id))
      [path, id]
    end
  end

  def validate(raw, status, files)
    doc = JSON.parse(raw)
    raise "Incomplete scan" if doc["complete"] == false
    raise "Skipped rules" if doc.dig("skipped", "total").to_i.positive?
    raise "Wrong exit status #{status}" unless status == 1
    paths = doc.fetch("files").map { |file| file.fetch("path").delete_prefix("./") }
    raise "Different file list" unless paths.sort == files.keys.sort
    rows = doc.fetch("files").flat_map do |file|
      file.fetch("offenses").map do |o|
        raise "Unexpected correction" if o.fetch("corrected")
        location = o.fetch("location")
        first, last = location.values_at("start_column", "last_column")
        raise "Inconsistent location" unless location.values_at("line", "column", "length") ==
                                             [location.fetch("start_line"), first, last - first + 1]
        cop = o.fetch("cop_name")
        [file.fetch("path").delete_prefix("./"), cop, o.fetch("severity"),
         o.fetch("message").delete_prefix("#{cop}: "), location.fetch("start_line"), first,
         location.fetch("last_line"), last, o.fetch("correctable")]
      end
    end
    summary = doc.fetch("summary")
    raise "Wrong inspection count" unless summary.fetch("inspected_file_count") == files.size
    raise "Wrong offense count" unless summary.fetch("offense_count") == rows.size
    wanted = files.sort.flat_map { |path, id| expected(path, id) }
    raise "Different diagnostics" unless rows.sort_by { |row| row.values_at(0, 4, 5) } == wanted
  end

  # Every path must have one event. An unreported file is neither a hit nor a miss.
  def misses(trace, files)
    events = trace.lines.map do |line|
      line.chomp.match(/\ACache (hit|miss): (.+)\z/)&.captures or raise "Unexpected trace: #{line.inspect}"
    end
    paths = events.map { |_, path| path.delete_prefix("./") }
    raise "Incomplete cache trace" unless paths.sort == files.keys.sort
    events.count { |event, _| event == "miss" }
  end

  # Count every regular file without relying on cache names or formats.
  def footprint(cache)
    stats = Dir.glob("**/*", File::FNM_DOTMATCH, base: cache).filter_map do |path|
      stat = File.lstat(File.join(cache, path))
      stat if stat.file?
    end
    { files: stats.size, bytes: stats.sum(&:size), allocated_bytes: stats.sum { |stat| stat.blocks.to_i * 512 } }
  end

  class Suite
    def initialize(root, binaries, timed_files, population_files)
      @binaries = binaries
      @envs = binaries.keys.to_h do |name|
        cache = File.join(root, "cache-#{name}")
        Dir.mkdir(cache)
        [name, { "XDG_CACHE_HOME" => cache, "RUBOCOP_CACHE_ROOT" => nil, "RUBOCOP_OPTS" => nil }]
      end
      @project = File.join(root, "timed")
      files = CachePopulation.install(@project, 0...timed_files)
      # The one-file check uses the same project and cache entry as the full check.
      @workloads = { one_file: files.first(1).to_h, small_project: files }
      share, extra = population_files.divmod(PROJECTS)
      next_id = timed_files
      @population = PROJECTS.times.to_h do |i|
        ids = next_id...(next_id + share + (i < extra ? 1 : 0))
        next_id = ids.end
        dir = File.join(root, "unrelated-#{i}")
        [dir, CachePopulation.install(dir, ids)]
      end
    end

    def run
      verify_uncached
      @binaries.each_key { |name| check(name, @project, @workloads[:small_project]) }
      primed = phase(:primed)
      retention = @binaries.keys.to_h do |name|
        warn "Populating #{name}"
        @population.each { |dir, files| check(name, dir, files) }
        misses = @population.sum { |dir, files| trace(name, dir, files) }
        [name, { files: @population.values.sum(&:size), misses: misses }]
      end
      { before_population: primed, population: retention, after_population: phase(:populated) }
    end

    private

    def command(name, files, *flags)
      paths = files.one? ? files.keys : ["."]
      [@binaries.fetch(name), "check", "--format", "rubocop", "--only", RULES.join(","), *flags, *paths]
    end

    def check(name, dir, files, *flags)
      ms, raw, status = measure(@envs.fetch(name), dir, command(name, files, *flags))
      CachePopulation.validate(raw, status, files)
      ms
    end

    def trace(name, dir, files)
      out, err, status = Open3.capture3(@envs.fetch(name), *command(name, files, "--debug"), chdir: dir)
      CachePopulation.validate(out, status.exitstatus, files)
      CachePopulation.misses(err, files)
    end

    def usage
      @envs.transform_values { |env| CachePopulation.footprint(env.fetch("XDG_CACHE_HOME")) }
    end

    def verify_uncached
      @binaries.each_key do |name|
        @workloads.each_value { |files| check(name, @project, files, "--no-cache") }
      end
      raise "Uncached check wrote results" unless usage.values.all? { |row| row[:files].zero? }
    end

    # A crowded cache may legally evict a timed entry. Record that, then restore
    # it so every sample measures a hit. A result that never sticks is an error.
    def restore(name)
      files = @workloads[:small_project]
      initial = trace(name, @project, files)
      remaining = initial
      3.times { remaining = trace(name, @project, files) if remaining.positive? }
      raise "#{name}: timed results do not stay cached" if remaining.positive?
      initial
    end

    def verify_hits
      @binaries.each_key do |name|
        @workloads.each do |kind, files|
          raise "#{name} / #{kind}: expected only cache hits" if trace(name, @project, files).positive?
        end
      end
    end

    def phase(label)
      loads = { before: Measurement.load_averages }
      evicted = @binaries.keys.to_h { |name| [name, restore(name)] }
      verify_hits
      before = usage
      raise "#{label}: empty cache" unless before.values.all? { |row| row[:bytes].positive? }
      workloads = @workloads.to_h do |kind, files|
        warn "Measuring #{label} #{kind}"
        [kind, sample(files)]
      end
      after = usage
      # Prove the samples started and ended with hits, outside the timers.
      verify_hits
      raise "Warm checks wrote cache data" unless before == after
      loads[:after] = Measurement.load_averages
      { timed_misses_before_restore: evicted, cache_before: before, cache_after: after, workloads: workloads,
        load_averages: loads }
    end

    def sample(files)
      samples = @binaries.keys.to_h { |name| [name, []] }
      (0..REPS).each do |round|
        @binaries.keys.rotate(round).each do |name|
          GC.start
          ms = check(name, @project, files)
          samples.fetch(name) << ms if round.positive?
        end
      end
      samples.transform_values { |values| summarize(values) }
    end
  end

  def main
    abort "Set BASE_SWEEP_BIN and SWEEP_BIN" unless ENV["BASE_SWEEP_BIN"] && ENV["SWEEP_BIN"]
    binaries = { base: File.realpath(ENV.fetch("BASE_SWEEP_BIN")), candidate: SWEEP }
    timed = Integer(ENV.fetch("TIMED_FILES", "50"))
    population = Integer(ENV.fetch("POPULATION_FILES", "10000"))
    abort "TIMED_FILES must be at least 2" if timed < 2
    abort "POPULATION_FILES must be at least #{2 * PROJECTS}" if population < 2 * PROJECTS
    identity = -> { binaries.transform_values { |path| { sha256: Digest::SHA256.file(path).hexdigest } } }
    report = {
      started_utc: Time.now.utc.iso8601, runs: REPS, warmups: 1, rules: RULES,
      timed_files: timed, population_projects: PROJECTS, population_files: population,
      findings_per_file: LINES * 3, ruby: RUBY_DESCRIPTION,
      machine: Etc.uname.slice(:sysname, :release, :machine), logical_cpus: Etc.nprocessors,
      binaries: identity.call, runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
      measurement_sha256: Digest::SHA256.file(File.join(__dir__, "measurement.rb")).hexdigest,
      corpus_runner_sha256: Digest::SHA256.file(File.expand_path("../run.rb", __dir__)).hexdigest,
      lock_sha256: Digest::SHA256.file("#{GEMFILE}.lock").hexdigest
    }
    Bundler.with_unbundled_env do
      Dir.mktmpdir("sweep-population-") do |tmp|
        report.merge!(Suite.new(File.realpath(tmp), binaries, timed, population).run)
      end
    end
    abort "Binary changed during the benchmark" unless report[:binaries] == identity.call
    report[:target_bytes_met] = report.dig(:after_population, :cache_before).transform_values do |row|
      TARGET_BYTES.cover?(row[:bytes])
    end
    puts JSON.pretty_generate(report.merge(finished_utc: Time.now.utc.iso8601))
  end
end

if $PROGRAM_NAME == __FILE__
  ENV["RUNS"] ||= "20"
  require_relative "../run"
  CachePopulation.main
end
