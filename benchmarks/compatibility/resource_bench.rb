# frozen_string_literal: true

# Compare fresh project scans with two narrower baselines. Prism builds
# syntax trees; ruby -wc checks syntax in a new interpreter for each file.
# Only Fuz and RuboCop are expected to produce equivalent lint diagnostics.
ENV["RUNS"] ||= "24"
require_relative "full_bench"
require_relative "macos_memory"

class ResourceBench < FullBench
  TOOLS = %i[fuz rubocop prism ruby_wc].freeze
  MEMORY_RUNS = 4
  PARSE = <<~'CODE'
    require "prism"
    abort "Unexpected Prism" unless Prism::VERSION == ARGV.shift && Prism::BACKEND == :CEXT
    warnings = 0
    ARGV.each do |path|
      result = Prism.parse_file(path, version: "3.4.0")
      abort "Parse error in #{path}" unless result.success?
      warnings += result.warnings.size
    end
    puts "#{ARGV.size} #{warnings}"
  CODE

  def initialize(root)
    super(root, "default")
    @memory = MacOSMemory.new
    @jobs = Etc.nprocessors
    @stdin_paths = @paths.join("\0") + "\0"
    prism = Gem.loaded_specs.fetch("prism")
    # Load only the pinned C extension and its Ruby interface. Avoid
    # charging the parser or every syntax check for Bundler setup.
    @prism_lib = prism.full_require_paths.join(File::PATH_SEPARATOR)
    @prism_version = prism.version.to_s
    @baselines = {}
  end

  def self.baseline(tool, out, err, status, paths)
    raise "#{tool} failed (#{status}): #{err[0, 400]}" unless status == 0

    case tool
    when :prism
      counts = out.match(/\A(\d+) (\d+)\n\z/)
      raise "Incomplete Prism scan: #{err[0, 400]}" unless err.empty? && counts && counts[1].to_i == paths.size

      { parsed: paths.size, warnings: counts[2].to_i }
    when :ruby_wc
      raise "Expected one successful syntax check per file" unless out == "Syntax OK\n" * paths.size

      { syntax_ok: paths.size, warnings: err.scan(/warning:/).size }
    else raise "Unexpected baseline #{tool}"
    end
  end

  def verify(tool, output, err, status, cache)
    if %i[rubocop fuz].include?(tool)
      raise "#{tool}: #{err[0, 400]}" unless err.empty?

      rows = FullDiagnostics.validate(tool, output, status, @paths)
      raise "#{tool} diagnostics changed" unless rows.tally == @gold.tally

      Measurement.check_output!(@outputs, 0, output) if tool == :fuz
      count = result_paths(tool, cache).size
      raise "#{tool} did not populate its fresh cache" unless count.positive?

      @cache_counts ||= {}
      @cache_counts[tool] ||= count
      raise "#{tool} cache count changed" unless @cache_counts.fetch(tool) == count
    else
      result = self.class.baseline(tool, output, err, status, @paths)
      @baselines[tool] ||= result
      raise "#{tool} results changed" unless result == @baselines.fetch(tool)
    end
  end

  def command_for(tool, display: false)
    ruby = display ? "ruby" : RbConfig.ruby
    case tool
    when :prism
      [ruby, "--disable-gems", "-I", display ? "PRISM_LIB" : @prism_lib,
       "-e", PARSE, "--", @prism_version, *(display ? ["FILES..."] : @paths)]
    when :ruby_wc
      ["/usr/bin/xargs", "-0", "-P", @jobs.to_s, "-n", "1", ruby, "-wc", "--"]
    else
      args = scan_command(tool, true) + ["."]
      args[0] = "fuz" if display && tool == :fuz
      args
    end
  end

  def trial(tool, phase, round)
    env = cache_environment(phase, tool, round)
    cache = env.fetch("XDG_CACHE_HOME")
    command = command_for(tool)
    if %i[prism ruby_wc].include?(tool)
      env = env.merge("GEM_HOME" => nil, "GEM_PATH" => nil, "BUNDLE_GEMFILE" => nil,
                      "RUBYOPT" => nil, "RUBYLIB" => nil)
    end
    input = tool == :ruby_wc ? @stdin_paths : ""
    GC.start
    if phase == :memory
      out, err, status, sample = @memory.capture(env, command, @dir, input)
      if %i[rubocop ruby_wc].include?(tool) && @jobs > 1 && sample[:max_processes] < 3
        raise "Did not observe parallel #{tool} workers"
      end
    else
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      out, err, status = Open3.capture3(env, *command, chdir: @dir, stdin_data: input)
      sample = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000).round(3)
    end
    verify(tool, out, err, status.exitstatus, cache)
    sample
  ensure
    FileUtils.remove_entry(cache) if cache && File.directory?(cache)
  end

  def run
    start = Time.now.utc.iso8601
    binary = Digest::SHA256.file(FUZ).hexdigest
    scope = preflight
    raise "Diagnostic mismatch: #{scope[:passes]}" unless scope[:match]
    raise "Unexpected syntax finding" if @gold.any? { |row| row.first == "Lint/Syntax" }

    parallel = verify_rubocop_parallelism
    wall = TOOLS.to_h { |tool| [tool, []] }
    memory = TOOLS.to_h { |tool| [tool, []] }
    loads = { before: Measurement.load_averages }
    orders = (1..REPS).map { |round| Measurement.order(TOOLS, round) }
    [TOOLS, *orders].each_with_index do |order, round|
      order.each do |tool|
        ms = trial(tool, :timing, round)
        wall.fetch(tool) << ms if round.positive?
      end
      warn "timing #{round}/#{REPS} verified #{wall.transform_values(&:last)}"
    end
    loads[:after] = Measurement.load_averages
    MEMORY_RUNS.times do |round|
      TOOLS.rotate(round).each { |tool| memory.fetch(tool) << trial(tool, :memory, round) }
      warn "memory #{round + 1}/#{MEMORY_RUNS} verified #{memory.transform_values { |v| v.last[:peak_group_footprint_bytes] }}"
    end
    raise "Binary changed while measuring" unless binary == Digest::SHA256.file(FUZ).hexdigest

    source_files = %w[resource_bench.rb macos_memory.rb full_bench.rb full_diagnostics.rb measurement.rb
                      benchmark_rules.rb ../run.rb ../Gemfile.lock]
    {
      started_utc: start, finished_utc: Time.now.utc.iso8601,
      machine: Etc.uname.slice(:sysname, :release, :machine),
      cpu: IO.popen(%w[/usr/sbin/sysctl -n machdep.cpu.brand_string], &:read).strip,
      logical_cpus: @jobs, ruby: RUBY_DESCRIPTION, target_ruby: "3.4",
      fuz: IO.popen([FUZ, "--version"], &:read).strip, fuz_sha256: binary,
      versions: %w[rubocop rack bundler prism].to_h { |n| [n, Gem.loaded_specs.fetch(n).version.to_s] },
      sources_sha256: source_files.to_h { |n| [n, Digest::SHA256.file(File.join(__dir__, n)).hexdigest] },
      scope: scope, checks: @baselines, rubocop_parallel_validation: parallel,
      fuz_output: @outputs.fetch(0), fresh_cache_files: @cache_counts,
      commands: TOOLS.to_h { |tool| [tool, command_for(tool, display: true)] },
      runs: REPS, warmups: 1, order: orders, load_averages: loads,
      timing: wall.transform_values { |v| summarize(v) },
      memory_runs: MEMORY_RUNS, sample_interval_ms: MacOSMemory::INTERVAL * 1000,
      memory: memory.transform_values do |samples|
        medians = %i[peak_process_rss_bytes peak_group_footprint_bytes].to_h do |field|
          sorted = samples.map { |s| s.fetch(field) }.sort
          [field, (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0]
        end
        { median: medians, samples: samples }
      end
    }
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: full_bench resources" unless ARGV.empty? && defined?(FUZ)
  Bundler.with_unbundled_env do
    Dir.mktmpdir("fuz-resources-") do |root|
      puts JSON.pretty_generate(ResourceBench.new(File.realpath(root)).run)
    end
  end
end
