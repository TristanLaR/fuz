# frozen_string_literal: true

require "etc"
require "time"
require "tmpdir"
require_relative "repository_sources"
require_relative "full_diagnostics"
require_relative "measurement"
require_relative "macos_memory"

class Workload
  # Debug cache traces include rule names. Request them on timed runs too.
  ARGS = %w[check --cache true --display-cop-names --format json .].freeze
  MEMORY_RUNS = 4

  def initialize(root, archives, name, binaries)
    @root = File.realpath(root)
    @dir = File.join(@root, name)
    Dir.mkdir(@dir)
    pins = RepositorySources::WORKLOADS
    @paths = RepositorySources.install(archives, name, @dir, pins: pins)
    File.write(File.join(@dir, ".rubocop.yml"), RepositorySources::CONFIG)
    @binaries = binaries
    @outputs = {}
    @report = pins.fetch(name).merge(bytes: @paths.sum { |path| File.size(File.join(@dir, path)) })
  end

  def capture(env, args, mode)
    return (@memory ||= MacOSMemory.new).capture(env, args, @dir, "") if mode == :memory

    start = Process.clock_gettime(Process::CLOCK_MONOTONIC) if mode == :timing
    result = Open3.capture3(env, *args, chdir: @dir)
    ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000 if start
    [*result, ms]
  end

  def scan(tool, state, mode)
    cache = File.join(@root, "#{File.basename(@dir)}-#{tool}-warm")
    cold = Dir.mktmpdir("cold-", @root) if state == :cold
    cache = cold if cold
    env = { "XDG_CACHE_HOME" => cache, "RUBOCOP_OPTS" => nil, "RUBOCOP_CACHE_ROOT" => nil,
            "RUBOCOP_TARGET_RUBY_VERSION" => nil }
    args = [@binaries.fetch(tool), *ARGS]
    args.insert(2, "--debug") if mode == :trace
    out, err, status, sample = capture(env, args, mode)
    if mode == :trace
      event = state == :prime ? "miss" : "hit"
      raise "#{tool} expected all cache #{event} events" unless err.lines(chomp: true).sort == @paths.map { |p| "Cache #{event}: #{p}" }
    elsif !err.empty?
      raise "#{tool}: #{err[0, 300]}"
    end
    rows = FullDiagnostics.validate(:fuz, out, status.exitstatus, @paths)
    raise "Syntax errors" if rows.any? { |row| row.first == "Lint/Syntax" }
    Measurement.check_output!(@outputs, 0, out)
    raise "Missing cache" if Dir.glob("fuz/v1/results-*.json", base: cache).empty?

    @report[:findings] = rows.size
    sample
  ensure
    FileUtils.remove_entry(cold) if cold
  end

  def verify
    @binaries.each_key do |tool|
      scan(tool, :cold, :verify)
      scan(tool, :prime, :trace)
      scan(tool, :warm, :trace)
      scan(tool, :warm, :verify)
    end
    @report[:output] = @outputs.fetch(0)
  end

  def rounds(state, mode, count)
    samples = @binaries.keys.to_h { |tool| [tool, []] }
    1.upto(count) do |round|
      Measurement.order(@binaries.keys, round).each do |tool|
        samples[tool] << scan(tool, state, mode)
      end
    end
    samples
  end

  def measure(runs)
    raise "Unverified workload" unless @report[:output]

    %i[cold warm].each do |state|
      @report[state] = { ms: rounds(state, :timing, runs), memory: rounds(state, :memory, MEMORY_RUNS) }
    end
    @report
  end

  def self.run(projects, runs)
    raise "Use an even RUNS >= 20" unless runs.even? && runs >= 20

    projects.each_value(&:verify)
    projects.transform_values { |project| project.measure(runs) }
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby workloads.rb ARCHIVE_DIR" unless ARGV.size == 1 && RUBY_PLATFORM.include?("darwin")
  binaries = { base: File.realpath(ENV.fetch("BASE_FUZ_BIN")), head: File.realpath(ENV.fetch("FUZ_BIN")) }
  abort "Supply separate builds" if File.identical?(*binaries.values)
  hashes = -> { binaries.transform_values { |path| Digest::SHA256.file(path).hexdigest } }
  runs = Integer(ENV.fetch("RUNS", "20"))
  report = {
    started_utc: Time.now.utc.iso8601, ruby: RUBY_DESCRIPTION, machine: Etc.uname.except(:nodename),
    cpu: IO.popen(%w[/usr/sbin/sysctl -n machdep.cpu.brand_string], &:read).strip, logical_cpus: Etc.nprocessors,
    load_before: Measurement.load_averages, ram_bytes: Integer(IO.popen(%w[/usr/sbin/sysctl -n hw.memsize], &:read)),
    binaries: binaries, sha256: hashes.call, config: RepositorySources::CONFIG, args: Workload::ARGS,
    runs: runs, memory_runs: Workload::MEMORY_RUNS, interval_ms: MacOSMemory::INTERVAL * 1000,
    order: (1..runs).map { |r| Measurement.order(binaries.keys, r) }
  }
  Dir.mktmpdir("fuz-workloads-") do |root|
    projects = RepositorySources::WORKLOADS.keys.to_h { |name| [name, Workload.new(root, ARGV.first, name, binaries)] }
    report[:projects] = Workload.run(projects, runs)
  end
  report[:load_after] = Measurement.load_averages
  raise "Build changed during comparison" unless hashes.call == report[:sha256]

  puts JSON.pretty_generate(report)
end
