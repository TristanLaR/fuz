# frozen_string_literal: true

# On macOS, compare the work two development binaries do on the same Ruby
# input. Retired instructions include startup and JSON rendering. They do
# not measure elapsed time. See benchmarks/README.md for the driver.
require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "full_diagnostics"

module InstructionScaling
  SHAPES = %w[mixed branch service interpolation siblings constants].freeze
  CONFIG = <<~YAML
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      SuggestExtensions: false
      UseProjectIndex: false
  YAML
  # Every method has a call chain, blocks, branches, a hash and interpolation.
  UNIT = <<~'RUBY'.gsub(/^(?=.)/, "    ")
    def method_%<id>d(first, second = nil, *rest)
      value = first.fetch(:key_%<id>d) { |k| "missing #{k} of #{second}" }
      if value.nil? && !rest.empty?
        rest.each do |item|
          logger.info("item: #{item.name}") unless item.hidden?
        end
      elsif value.is_a?(Hash)
        value = value.map { |k, v| [k.to_s, v] }.to_h
      end
      [value, first.size, { a: 1, b: second }]
    end
  RUBY

  BRANCH = <<~'RUBY'.gsub(/^(?=.)/, "    ")
    def pick_%<id>d(record, code)
      value = record.fetch(:label)
      if (value == code)
        record.store(value)
      elsif record.items.length == 0
        record.warn(:empty)
      end
    end
  RUBY
  SERVICE = <<~'RUBY'.gsub(/^(?=.)/, "    ")
    def process_%<id>d(item)
      begin
        item.log(:value) if item.ready?
      rescue ArgumentError
        nil
      end
    end
  RUBY

  module_function

  def source(size, shape = "mixed")
    if shape == "constants"
      # All but the final assignment inherit the first directive. Keep the
      # report small while varying the distance to that directive.
      return "# shareable_constant_value: literal\n" +
             Array.new(size) { |id| "ENTRY_#{id} = []\n" }.join +
             "# shareable_constant_value: none\nLAST = []\n"
    end
    if shape == "siblings"
      # One finding after a long series of disjoint spans. Keep the
      # diagnostic payload fixed as the number of siblings increases.
      return "if ready\n  work\nend\n" * size + <<~RUBY
        if a
          if b
            if c
              if d
                work
              end
            end
          end
        end
      RUBY
    end
    if shape == "interpolation"
      return "# frozen_string_literal: true\n\n" +
             (1..(2 * size)).map { |id| "puts \"item #{id} \#{item.id} \#{item.name}\"\n" }.join
    end
    unit = { "mixed" => UNIT, "branch" => BRANCH, "service" => SERVICE }.fetch(shape)
    "# frozen_string_literal: true\n\n# Doc\nmodule Outer\n  # Doc\n  class Big\n" +
      Array.new(size) { |id| format(unit, id: id) }.join("\n") + "  end\nend\n"
  end

  def inspect_files(tool, command, dir, paths)
    out, err, status = Open3.capture3(*command, *paths, chdir: dir)
    raise "#{tool} failed (#{status}): #{err}" unless err.empty?

    rows = FullDiagnostics.validate(tool, out, status.exitstatus, paths)
    raise "Invalid Ruby fixture" if rows.any? { |row| row.first == "Lint/Syntax" }

    [rows, Digest::SHA256.hexdigest(out), status.exitstatus]
  end

  def measure(command, dir, path, digest, exit_code)
    stats = File.join(dir, "time.txt")
    out, err, status = Open3.capture3("/usr/bin/time", "-l", "-o", stats, *command, path, chdir: dir)
    unless status.exitstatus == exit_code && Digest::SHA256.hexdigest(out) == digest &&
           (err.empty? || (exit_code == 1 && err.strip == "Command exited with non-zero status 1"))
      raise "Different report during measurement of #{path}: #{status} #{err}"
    end

    counters = File.read(stats)
    { instructions: Integer(counters[/(\d+)\s+instructions retired/, 1]),
      peak_bytes: Integer(counters[/(\d+)\s+peak memory footprint/, 1]) }.tap do |sample|
      raise "Missing hardware counters" unless sample.values.all?(&:positive?)
    end
  end

  def compare(commands, dir, path, gold, runs)
    expected = gold.tally
    reports = commands.map do |label, cmd|
      rows, digest, status = inspect_files(:fuz, cmd, dir, [path])
      raise "#{label} differs from RuboCop on #{path}" unless rows.tally == expected

      [digest, status]
    end
    raise "Fuz reports differ on #{path}" unless reports.uniq.size == 1

    digest, status = reports.first
    samples = commands.keys.to_h { |label| [label, []] }
    runs.times do |round|
      order = round.even? ? commands.keys : commands.keys.reverse
      order.each { |label| samples[label] << measure(commands.fetch(label), dir, path, digest, status) }
    end
    { path: path, input_sha256: Digest::SHA256.file(File.join(dir, path)).hexdigest,
      findings: gold.size, stdout_sha256: digest, samples: samples }
  end

  def median_instructions(samples)
    counts = samples.map { |sample| sample.fetch(:instructions) }.sort
    middle = counts.size / 2
    (counts.fetch((counts.size - 1) / 2) + counts.fetch(middle)) / 2.0
  end

  # Evaluate each input independently so improvements on one shape cannot
  # conceal a regression on another. Keep the raw samples in the report.
  def regressions(results, limit)
    results.filter_map do |result|
      samples = result.fetch(:samples)
      before = median_instructions(samples.fetch(:before))
      after = median_instructions(samples.fetch(:after))
      growth = 100 * (after - before) / before
      next if growth <= limit

      format("%s increased retired instructions by %.2f%% (budget %g%%)", result.fetch(:path), growth, limit)
    end
  end

  def run(binaries, shapes, sizes, runs, only)
    raise "Choose from #{SHAPES.join(',')}" if shapes.empty? || (shapes - SHAPES).any? || shapes.uniq != shapes
    unless runs.positive? && sizes.any? && sizes.all?(&:positive?) && sizes == sizes.sort.uniq
      raise "Use positive RUNS and increasing positive SIZES"
    end

    hashes = binaries.transform_values { |path| Digest::SHA256.file(path).hexdigest }
    raise "Use distinct before and after builds" unless hashes.values.uniq.size == 2

    flags = %w[--cache false --no-parallel -f json]
    flags += ["--only", only] unless only.empty?
    commands = binaries.transform_values { |binary| [binary, "rubocop", *flags] }
    reference = [RbConfig.ruby, "-rrubocop", "-e",
                 'abort unless RuboCop::Version::STRING == "1.93.0"; exit RuboCop::CLI.new.run(ARGV)',
                 "--", "--no-server", *flags]
    Dir.mktmpdir("fuz-instructions-") do |dir|
      File.write(File.join(dir, ".rubocop.yml"), CONFIG)
      paths = shapes.product(sizes).map do |shape, size|
        path = "src/#{shape}/#{size}.rb"
        FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
        File.write(File.join(dir, path), source(size, shape))
        path
      end
      rows, = inspect_files(:rubocop, reference, dir, paths.sort)
      by_path = rows.group_by { |row| row[1] }
      results = paths.map { |path| compare(commands, dir, path, by_path.fetch(path, []), runs) }
      binaries.each do |label, path|
        raise "Changed binary: #{label}" unless Digest::SHA256.file(path).hexdigest == hashes.fetch(label)
      end
      { system: RUBY_PLATFORM, rubocop: "1.93.0", flags: flags, runs: runs, config: CONFIG,
        binaries: hashes, results: results }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Requires macOS /usr/bin/time -l" unless RUBY_PLATFORM.include?("darwin")
  files = { before: ENV.fetch("BASE_FUZ_BIN"), after: ENV.fetch("FUZ_BIN") }.transform_values { |p| File.realpath(p) }
  shapes = ENV.fetch("SHAPES", "mixed").split(",")
  sizes = ENV.fetch("SIZES", "100,200,400").split(",").map { |n| Integer(n) }
  if ENV.key?("MAX_INSTRUCTION_GROWTH_PCT")
    limit = Float(ENV.fetch("MAX_INSTRUCTION_GROWTH_PCT"), exception: false)
    abort "Expected a nonnegative finite percentage" unless limit&.finite? && limit >= 0
  end
  report = InstructionScaling.run(files, shapes, sizes, Integer(ENV.fetch("RUNS", "2")), ENV.fetch("ONLY", ""))
  puts JSON.pretty_generate(report)
  if limit
    failures = InstructionScaling.regressions(report.fetch(:results), limit)
    abort failures.join("\n") unless failures.empty?
  end
end
