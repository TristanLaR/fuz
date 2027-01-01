# frozen_string_literal: true

ENV["RUNS"] ||= "5"
require_relative "repository_bench"

# Share corpus verification, CLI invocation and fresh-cache checks with
# RepositoryBench. Compare lint findings separately from fix availability.
class PortableBench < RepositoryBench
  def compare(policy, options)
    @commands = COMMANDS.transform_values { |args| args + options + %w[--format json .] }
    @counts = {}
    @outputs = {}
    gold = {}
    observations = []
    flags = nil
    samples = COMMANDS.keys.to_h { |tool| [tool, []] }
    (1..(2 + REPS)).each do |round|
      Measurement.order(COMMANDS.keys, round).each do |tool|
        load = Measurement.load_averages
        before = Process.times
        rows, ms = scan(tool)
        after = Process.times
        gold[tool] ||= rows.tally
        raise "#{tool} diagnostics changed" unless rows.tally == gold.fetch(tool)

        samples[tool] << ms if round > 2
        observations << { round: round, warmup: round <= 2, tool: tool, ms: ms, load_before: load,
                          child_user_ms: ((after.cutime - before.cutime) * 1000).round(3),
                          child_system_ms: ((after.cstime - before.cstime) * 1000).round(3) }
      end
      if round == 1
        findings = gold.transform_values do |tally|
          tally.each_with_object(Hash.new(0)) { |(row, n), counts| counts[row[0...-1]] += n }
        end
        raise "#{@name}: lint findings differ" unless findings[:rubocop] == findings[:fuz]

        flags = FullDiagnostics.difference(gold[:rubocop], gold[:fuz])
        warn "#{@name}: #{findings[:fuz].values.sum} findings matched, #{flags[:count]} fix flags differ"
      end
      warn "#{@name} #{round <= 2 ? "warmup #{round}/2" : "run #{round - 2}/#{REPS}"} verified"
    end
    timing = samples.transform_values { |values| summarize(values) }
    speedup = timing[:rubocop][:median_ms] / timing[:fuz][:median_ms]
    warn format("%s: Fuz %.3f ms, RuboCop %.3f ms, %.2fx", @name, timing[:fuz][:median_ms],
                timing[:rubocop][:median_ms], speedup)
    { commands: @commands, findings: gold[:fuz].values.sum, correctability_differences: flags,
      timing: timing, speedup: speedup.round(3), observations: observations }
  end
end

abort "Usage: full_bench portable [ARCHIVE_DIR]" if ARGV.size > 1
archives = File.realpath(ARGV.first) unless ARGV.empty?
names = archives ? RepositorySources::LARGE.keys + ["control"] : ["control"]
cpu = if File.readable?("/proc/cpuinfo")
        File.read("/proc/cpuinfo")[/^model name\s*:\s*(.+)$/, 1]
      elsif RUBY_PLATFORM.include?("darwin")
        IO.popen(%w[/usr/sbin/sysctl -n machdep.cpu.brand_string], &:read).strip
      end
report = {
  started_utc: Time.now.utc.iso8601, machine: Etc.uname.slice(:sysname, :machine, :release),
  cpu: cpu, logical_cpus: Etc.nprocessors, ruby: RUBY_DESCRIPTION,
  rubocop: Gem.loaded_specs.fetch("rubocop").version.to_s, fuz_sha256: Digest::SHA256.file(FUZ).hexdigest,
  config: RepositoryBench::CONFIG, warmups: 2, runs: REPS, cache: "fresh per invocation", samples: {}
}
Bundler.with_unbundled_env do
  %w[BLOOD_THREADS PARALLEL_PROCESSOR_COUNT RUBOCOP_OPTS RUBOCOP_CACHE_ROOT].each { |key| ENV.delete(key) }
  report[:fuz] = IO.popen([FUZ, "--version"], &:read).strip
  version = IO.popen([File.join(Gem.bindir, "rubocop"), "--version"], &:read).strip
  abort "Unexpected RuboCop version" unless version == report[:rubocop]
  names.each do |name|
    report[:samples][name] = Dir.mktmpdir("fuz-portable-") do |root|
      PortableBench.new(File.realpath(root), archives, name, large: true).run
    end
  end
end
abort "Fuz binary changed" unless Digest::SHA256.file(FUZ).hexdigest == report[:fuz_sha256]
puts JSON.pretty_generate(report.merge(finished_utc: Time.now.utc.iso8601))
