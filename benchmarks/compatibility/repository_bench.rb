# frozen_string_literal: true

# The full suite checks defaults and --lint. The --large suite uses defaults
# for both applications and a fixed 1,000-file library sample. Only time
# matching results. Run via full_bench after fetching with repository_sources.rb.
ENV["RUNS"] ||= "10"
require_relative "../run"
require_relative "full_diagnostics"
require_relative "measurement"
require_relative "repository_sources"
require_relative "macos_memory"

class RepositoryBench
  CONFIG = <<~YAML
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      SuggestExtensions: false
      UseProjectIndex: false
  YAML
  POLICIES = { default: [], lint: ["--lint"] }.freeze
  # Exercise the CLI a project can substitute directly. Both tools use
  # their default cache options and neither starts through bundle exec.
  COMMANDS = { fuz: %w[fuz], rubocop: %w[rubocop --no-server] }.freeze
  CACHE = { fuz: "fuz/v1/results-*.json", rubocop: "*/rubocop_cache/*/*/*" }.freeze
  MEMORY_RUNS = RUBY_PLATFORM.include?("darwin") ? 4 : 0

  def initialize(root, archives, name, large: false)
    @root = root
    @name = name
    @large = large
    @pins = large ? RepositorySources::LARGE : RepositorySources::PINS
    @dir = File.join(root, "project")
    Dir.mkdir(@dir)
    if name == "control" && large
      @paths = RepositorySources.sample_libraries(SOURCES, @dir)
    elsif name == "control"
      install_corpus(@dir, single: false)
      edit_probe(@dir, 0)
      @paths = Dir.glob("**/*.rb", base: @dir).sort
    else
      @paths = RepositorySources.install(archives, name, @dir, pins: @pins)
    end
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG)
    @memory = MacOSMemory.new if MEMORY_RUNS.positive? && (!large || name == "control")
  end

  def scan(tool, memory: false)
    Dir.mktmpdir("results-", @root) do |cache|
      env = { "XDG_CACHE_HOME" => cache, "BUNDLE_GEMFILE" => nil, "RUBYGEMS_GEMDEPS" => nil,
              "RUBOCOP_OPTS" => nil, "RUBOCOP_TARGET_RUBY_VERSION" => nil, "RUBOCOP_CACHE_ROOT" => nil }
      args = @commands.fetch(tool).dup
      args[0] = tool == :fuz ? FUZ : File.join(Gem.bindir, "rubocop")
      GC.start
      if memory
        out, err, status, observation = @memory.capture(env, args, @dir, "")
        code = status.exitstatus
        raise "#{tool}: #{err[0, 300]}" unless err.empty?
        raise "RuboCop workers missing" if tool == :rubocop && observation[:max_processes] < 3
      else
        observation, out, code = measure(env, @dir, args)
      end
      rows = FullDiagnostics.validate(tool, out, code, @paths)
      raise "Syntax errors in #{@name}" if rows.any? { |r| r.first == "Lint/Syntax" }
      raise "Unexpected rule in --lint" if @policy == :lint && rows.any? { |r| !r.first.start_with?("Lint/") }
      count = Dir.glob(CACHE.fetch(tool), base: cache).size
      raise "Expected fresh cache for #{tool}" unless count.positive? && (tool != :rubocop || count == @paths.size)
      @counts[tool] ||= count
      raise "Cache count changed for #{tool}" unless @counts.fetch(tool) == count
      Measurement.check_output!(@outputs, 0, out) if tool == :fuz
      raise "#{tool} findings changed" if @gold && rows.tally != @gold

      [rows, observation]
    end
  end

  def digest(rows)
    Digest::SHA256.hexdigest(JSON.generate(rows.sort_by { |row| JSON.generate(row) }))
  end

  def compare(policy, options)
    @policy = policy
    @counts = {}
    @outputs = {}
    @gold = nil
    @commands = COMMANDS.transform_values { |args| args + options + %w[--format json .] }
    # One untimed run of each command verifies equivalence and warms the filesystem.
    reference = scan(:rubocop).first
    candidate = scan(:fuz).first
    diff = FullDiagnostics.compare(reference, candidate, :fuz)
    %i[missing extra].each { |side| diff.fetch(side).delete(:samples) }
    record = { commands: @commands, rubocop: reference.size, fuz: candidate.size,
               matched: reference.size - diff[:missing][:count], **diff,
               diagnostic_sha256: { rubocop: digest(reference), fuz: digest(candidate) },
               result_cache_files: @counts, fuz_output: @outputs.fetch(0) }
    warn "#{@name} #{policy}: #{record[:matched]} exact, #{diff[:missing][:count]} missing, #{diff[:extra][:count]} extra"
    return record unless diff[:match]

    @gold = reference.tally
    record[:timing] = rounds(REPS, memory: false).transform_values { |samples| summarize(samples) }
    record[:memory] = rounds(MEMORY_RUNS, memory: true) if @memory
    record
  end

  def rounds(count, memory:)
    samples = COMMANDS.keys.to_h { |tool| [tool, []] }
    1.upto(count) do |round|
      Measurement.order(COMMANDS.keys, round).each do |tool|
        samples[tool] << scan(tool, memory: memory).last
      end
      warn "#{@name} #{@policy} #{memory ? 'memory' : 'timing'} #{round}/#{count} verified #{samples.transform_values(&:last)}"
    end
    samples
  end

  def run
    lines = @paths.sum do |path|
      bytes = File.binread(File.join(@dir, path))
      bytes.count("\n") + (bytes.empty? || bytes.end_with?("\n") ? 0 : 1)
    end
    if @name == "control"
      sha = if @large
              fingerprint = RepositorySources.source_digest(@dir, @paths)
              raise "Library sample changed" unless fingerprint == RepositorySources::SAMPLE_SHA256

              fingerprint
            else
              # Retain the original 1,010-file control's path and content digest.
              digest(@paths.map { |file| [file, Digest::SHA256.file(File.join(@dir, file)).hexdigest] })
            end

      return { files: @paths.size, lines: lines, source_sha256: sha, default: compare(:default, []) }
    end
    policies = @large ? POLICIES.slice(:default) : POLICIES
    { **@pins.fetch(@name), lines: lines, policies: policies.to_h { |policy, flags| [policy, compare(policy, flags)] } }
  end
end

if $PROGRAM_NAME == __FILE__
  large = !!ARGV.delete("--large")
  pins = large ? RepositorySources::LARGE : RepositorySources::PINS
  abort "Usage: full_bench repositories [--large] ARCHIVE_DIR" unless ARGV.size == 1 && defined?(FUZ)
  abort "Use an even RUNS to balance order" unless REPS.even?
  archives = File.realpath(ARGV.first)
  files = %w[repository_bench.rb repository_sources.rb repository_sources.json gitlab_project.rb full_diagnostics.rb
             macos_memory.rb measurement.rb ../run.rb ../Gemfile.lock]
  identity = -> { files.to_h { |n| [n, Digest::SHA256.file(File.join(__dir__, n)).hexdigest] } }
  report = {
    started_utc: Time.now.utc.iso8601, fuz_sha256: Digest::SHA256.file(FUZ).hexdigest,
    fuz: IO.popen([FUZ, "--version"], &:read).strip, ruby: RUBY_DESCRIPTION,
    versions: %w[rubocop rack bundler].to_h { |n| [n, Gem.loaded_specs.fetch(n).version.to_s] },
    machine: Etc.uname.slice(:sysname, :machine, :release), logical_cpus: Etc.nprocessors,
    config: RepositoryBench::CONFIG, runs: REPS, warmups: 1, memory_runs: RepositoryBench::MEMORY_RUNS,
    order: (1..REPS).map { |r| Measurement.order(RepositoryBench::COMMANDS.keys, r) },
    sources_sha256: identity.call, repositories: {}
  }
  if large
    report[:suite] = "large"
    report[:library_sample] = "First 1,000 lib/**/*.rb files from RuboCop and Rack by SHA-256 of gem/relative/path"
    report[:repository_memory_runs] = 0
    report[:reproduce] = [
      "blood build --release -o fuz",
      "ruby benchmarks/compatibility/repository_sources.rb --large ARCHIVE_DIR",
      "RUNS=#{REPS} ./benchmarks/compatibility/full_bench repositories --large ARCHIVE_DIR"
    ]
  end
  if RepositoryBench::MEMORY_RUNS.positive?
    report[:cpu] = IO.popen(%w[/usr/sbin/sysctl -n machdep.cpu.brand_string], &:read).strip
    report[:sample_interval_ms] = MacOSMemory::INTERVAL * 1000
  end
  Bundler.with_unbundled_env do
    version = IO.popen([File.join(Gem.bindir, "rubocop"), "--version"], &:read).strip
    abort "Unexpected direct RuboCop version" unless version == report[:versions].fetch("rubocop")
    pins.each_key do |name|
      report[:repositories][name] = Dir.mktmpdir("fuz-repo-") do |root|
        RepositoryBench.new(File.realpath(root), archives, name, large: large).run
      end
    end
    report[:control] = Dir.mktmpdir("fuz-control-") do |root|
      RepositoryBench.new(File.realpath(root), archives, "control", large: large).run
    end
  end
  raise "Benchmark inputs changed" unless report[:sources_sha256] == identity.call &&
                                        report[:fuz_sha256] == Digest::SHA256.file(FUZ).hexdigest

  puts JSON.pretty_generate(report.merge(finished_utc: Time.now.utc.iso8601))
end
