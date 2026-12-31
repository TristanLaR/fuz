# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "tmpdir"

abort "usage: ruby benchmarks/rails_schema.rb BASELINE CANDIDATE RAILS_ROOT" unless ARGV.size == 3
bins = ARGV.first(2).map { |path| File.realpath(path) }
root = File.realpath(ARGV.last)
runs = Integer(ENV.fetch("RUNS", "5"))
abort "RUNS must be positive" unless runs.positive?
models = Dir.glob("app/models/**/*.rb", base: root).sort
abort "expected multiple Rails models" unless models.size >= 2
rules = %w[Rails/UnusedIgnoredColumns Rails/UniqueValidationWithoutIndex Layout/TrailingWhitespace]
args = ["check", "--no-cache", "--only", rules.join(","), "-f", "json", "app/models"]

Dir.mktmpdir("fuz-rails-") do |dir|
  # Keep config discovery and absolute paths identical across both binaries.
  FileUtils.mkdir_p("#{dir}/.git")
  File.write("#{dir}/.rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n")
  originals = (models + ["db/schema.rb"]).to_h do |path|
    FileUtils.mkdir_p(File.dirname("#{dir}/#{path}"))
    [path, File.binread("#{root}/#{path}")]
  end
  restore = -> { originals.each { |path, bytes| File.binwrite("#{dir}/#{path}", bytes) } }
  inspect_run = lambda do |bin, *flags|
    out, err, status = Open3.capture3(bin, *args, *flags, chdir: dir)
    abort "#{bin} failed: #{err}\n#{out}" unless [0, 1].include?(status.exitstatus)
    [status.exitstatus, JSON.parse(out).fetch("files"), err]
  end
  probe = "#{dir}/app/models/fuz_correction_probe.rb"
  abort "fixture already contains correction probe" if originals.key?("app/models/fuz_correction_probe.rb")
  reference = nil
  bins.product(%w[--no-parallel --parallel]).each do |bin, mode|
    restore.call
    before = inspect_run.call(bin, mode)
    offenses = before[1].flat_map { |file| file.fetch("offenses") }
    abort "no schema diagnostics in fixture" unless offenses.any? { |row| rules.first(2).include?(row["cop_name"]) }
    File.binwrite(probe, "class FuzCorrectionProbe  \nend\n")
    fixed = inspect_run.call(bin, mode, "--fix")
    abort "correction probe failed" unless File.binread(probe) == "class FuzCorrectionProbe\nend\n"
    File.delete(probe)
    result = [before, fixed, models.map { |path| File.binread("#{dir}/#{path}") }]
    reference ||= result
    abort "diagnostics or corrected bytes differ for #{bin} #{mode}" unless result == reference
  end
  restore.call
  samples = [[], []]
  runs.times do |round|
    (round.even? ? [0, 1] : [1, 0]).each do |i|
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      ok = system(bins[i], *args, "--parallel", chdir: dir, out: File::NULL)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      abort "unexpected benchmark exit" unless !ok.nil? && $?.exitstatus == reference[0][0]
      samples[i] << elapsed
    end
  end
  puts JSON.pretty_generate(models: models.size, binaries: bins, seconds: samples)
end
