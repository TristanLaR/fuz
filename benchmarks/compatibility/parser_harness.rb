# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"
require "rubocop"

module ParserHarness
  abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
  FUZ = File.realpath(ENV.fetch("FUZ_BIN"))
  REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--",
               "--no-parallel", "--cache", "false"].freeze
  ONLY = %w[--only Lint/Syntax].freeze
  MODES = { syntax: ONLY, lint: [], rubocop_syntax: ["rubocop", *ONLY],
            rubocop_lint: ["rubocop"], check: ["check"] }.freeze
  FIELDS = %w[cop_name message severity location].freeze

  module_function

  def invoke(paths, mode)
    command = mode == :reference ? [*REFERENCE, *ONLY] : [FUZ, *MODES.fetch(mode)]
    format = mode == :check ? "rubocop" : "json"
    out, err, status = Open3.capture3({ "RUBOCOP_OPTS" => nil, "HOME" => Dir.pwd },
                                      *command, "--format", format, "--config", ".rubocop.yml", *paths)
    raise "#{status} #{err}" unless [0, 1, 2].include?(status.exitstatus)

    data = JSON.parse(out)
    files = data.fetch("files")
    found = files.map { |file| file.fetch("path") }.sort
    raise "Missing #{paths - found}, unexpected #{found - paths}, got #{found.size} files: #{err}" unless found == paths.sort

    diagnostics = files.to_h do |file|
      offenses = file.fetch("offenses")
      unless command.include?("--only")
        offenses = offenses.select { |o| %w[Lint/Syntax UnsupportedSyntax].include?(o.fetch("cop_name")) }
      end
      [file.fetch("path"), offenses.map { |o| o.slice(*FIELDS) }]
    end
    [status.exitstatus, data.fetch("complete", true), diagnostics, files.any? { |f| f.fetch("offenses").any? }]
  end

  def batch(paths, mode, reference, batches)
    code, complete, files, offenses = invoke(paths, mode)
    invalid = reference.values_at(*paths).any?(&:any?)
    unsupported = files.values.flatten.any? { |o| o["cop_name"] == "UnsupportedSyntax" }
    incomplete = unsupported || (mode == :check && invalid)
    expected_code = incomplete ? 2 : (invalid || offenses ? 1 : 0)
    failures = []
    failures << "exit" unless code == expected_code
    failures << "complete" unless complete == !incomplete
    batches << { mode:, paths:, size: files.size, code:, complete:, expected_code:, failures: }
    files
  rescue RuntimeError, JSON::ParserError, KeyError, TypeError => error
    # Preserve a failed batch even if every smaller retry succeeds.
    batches << { mode:, paths:, error: error.message, failures: ["run_error"] }
    return { paths.first => nil } if paths.one?

    paths.each_slice((paths.size + 1) / 2).flat_map do |part|
      batch(part, mode, reference, batches).to_a
    end.to_h
  end

  def compare(expected, actual, mode)
    return ["run_error"] unless actual
    return ["unsupported"] if actual.any? { |o| o["cop_name"] == "UnsupportedSyntax" }
    return ["false_clean"] if expected.any? && actual.empty?
    return ["false_rejection"] if expected.empty? && actual.any?
    return [] if mode == :check

    differences = FIELDS.reject { |key| expected.map { |o| o[key] } == actual.map { |o| o[key] } }
    differences << "count" unless actual.size == expected.size
    differences
  end

  def measure(version, sources, individual, batches)
    File.write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: #{version}\n  NewCops: disable\n")
    paths = sources.keys.sort
    status, complete, reference = invoke(paths, :reference)
    raise "Reference failed for #{version}" unless status == 1 && complete && reference.values.any?(&:any?)

    paths.each_slice(individual ? 1 : paths.size).flat_map do |group|
      runs = []
      results = MODES.keys.to_h { |mode| [mode, batch(group, mode, reference, runs)] }
      runs.each { |run| batches << run.merge(version:) }
      group.map do |path|
        expected = reference.fetch(path)
        actual = results.transform_values { |files| files.fetch(path) }
        differences = actual.to_h { |mode, got| [mode, compare(expected, got, mode)] }.reject { |_, d| d.empty? }
        failures = runs.select { |run| run[:failures].any? && run[:paths] == [path] }
                       .flat_map { |run| run[:failures].map { |failure| "#{run[:mode]}_#{failure}" } }
        { version:, name: path.delete_suffix(".rb"), source: sources.fetch(path), reference: expected,
          fuz: actual[:syntax], lint_syntax: actual[:lint], **actual.except(:syntax, :lint), differences:, failures: }
      end
    end
  end

  def run(suites, **options)
    sources = {}
    suites.each do |suite|
      JSON.parse(File.read(File.join(__dir__, "#{suite}_cases.json"))).each do |name, source|
        name = "#{suite}_#{name}" if suites.size > 1
        sources["#{name}.rb"] = suite == "version" ? "#{source}\n" : source
      end
    end
    run_sources(sources, **options)
  end

  def run_sources(sources, versions: ["3.4"], individual: false, guard: nil)
    batches = []
    rows = Dir.mktmpdir("fuz-parser") do |dir|
      Dir.chdir(dir) do
        sources.each { |path, source| File.binwrite(path, source) }
        versions.flat_map { |version| measure(version, sources, individual, batches) }
      end
    end
    mismatches = rows.select { |r| r[:differences].any? }
    failed = rows.select { |r| r[:failures].any? || r[:differences].any? }
    per_version = rows.group_by { |row| row[:version] }.transform_values do |group|
      { files: group.size, reference_diagnostics: group.sum { |row| row[:reference].size },
        exact_files: (MODES.keys - [:check]).to_h do |mode|
          [mode, group.count { |row| !row[:differences].key?(mode) }]
        end }
    end
    summary = { per_version:, cases: rows.size, files_per_version: sources.size, rejected: rows.count { |r| r[:reference].any? },
                failed_cases: failed.size, failed_batches: batches.count { |b| b[:failures].any? },
                exact_mismatches: mismatches.size, reference_diagnostics: rows.sum { |r| r[:reference].size },
                differences: mismatches.flat_map { |r| r[:differences].flat_map { |m, ds| ds.map { |d| "#{m}_#{d}" } } }.tally,
                mismatch_names: mismatches.map { |r| "#{r[:version]}/#{r[:name]}" } }
    warn summary.except(:mismatch_names).to_json
    puts JSON.pretty_generate(summary:, batches:, rows:)
    # An optional version guard may recognize precise diagnostic differences.
    # A failed process or batch always fails the run, including successful retries.
    accepted = guard ? guard.call(failed) : failed.empty?
    exit 1 unless accepted && summary[:failed_batches].zero?
  end
end
