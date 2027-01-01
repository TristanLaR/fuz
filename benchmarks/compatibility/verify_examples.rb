# frozen_string_literal: true

# Rebuild the compact report from four unfiltered runs on the same executable.
# Keep the full probe output in a disposable directory or --results-dir.
require "digest"
require "json"
require "optparse"
require "tmpdir"
require_relative "example_gate"
require_relative "known_differences"

module VerifyExamples
  BUCKETS = %w[match mismatch unsupported invalid rejected].freeze
  TOTALS = (BUCKETS + ["invalid_reference"]).freeze
  RUNS = {
    "core_examples" => ["probes", nil],
    "plugin_examples" => ["plugins/probes", nil],
    "core_specs" => ["probes", :core],
    "plugin_specs" => ["plugins/probes", :plugins]
  }.freeze
  module_function

  def counts(rows, summary)
    actual = rows.map { |r| r.fetch("bucket") }.tally
    raise "Unknown probe result" unless (actual.keys - BUCKETS).empty?
    raise "Inconsistent probe counts" unless actual == summary.fetch("buckets").reject { |_, v| v.zero? }

    # An invalid Fuz report must still count against the comparison.
    # Exclude a case only when the probe explicitly blames the reference.
    counts = TOTALS.to_h { |key| [key, actual.fetch(key, 0)] }
    counts["invalid_reference"] = rows.count { |row| invalid_reference?(row) }
    counts["invalid"] -= counts["invalid_reference"]
    counts
  end

  def invalid_reference?(row)
    row.fetch("bucket") == "invalid" &&
      row.fetch("reason", "").start_with?("oracle fixture invalid", "oracle fix expectation unavailable:")
  end

  def summarize(report)
    raise "Unexpected probe schema" unless report.fetch("schema") == 1 && report.fetch("config_mode") == "generated"
    if report.fetch("oracle").fetch("filtered") || report.fetch("selection").values.any?(&:any?)
      raise "Expected the complete corpus"
    end

    rows = report.fetch("results")
    fixes = report.fetch("fix_results")
    raise "Empty diagnostic or correction corpus" if rows.empty? || fixes.empty?
    raise "Incomplete probe" unless rows.size == report.fetch("summary").fetch("fixtures") &&
                                    fixes.size == report.fetch("fixes").fetch("summary").fetch("applicable_fixtures")

    summary = report.fetch("oracle").slice("corpus_sha256", "fixture_set_sha256")
    summary["reference_ruby"] = report["reference_ruby"]
    summary["plugin_manifest"] = report["plugin_manifest"] if report.key?("plugin_manifest")
    summary["cops"] = rows.map { |r| r.fetch("cop") }.uniq.size
    summary["diagnostics"] = counts(rows, report.fetch("summary"))
    summary["corrections"] = counts(fixes, report.fetch("fixes").fetch("summary"))
    summary["cases"] = { "diagnostics" => rows, "corrections" => fixes }.flat_map do |kind, results|
      results.map do |result|
        bucket = invalid_reference?(result) ? "invalid_reference" : result.fetch("bucket")
        ExampleGate.outcome(kind, result, bucket)
      end
    end
    summary["exceptions"] = summary["cases"].reject { |row| row["bucket"] == "match" }
    summary
  end

  def aggregate(runs)
    raise "Missing comparison" unless runs.keys.sort == RUNS.keys.sort

    %w[diagnostics corrections].to_h do |kind|
      totals = TOTALS.to_h { |bucket| [bucket, runs.values.sum { |s| s.fetch(kind).fetch(bucket) }] }
      totals["comparable"] = totals.values_at("match", "mismatch", "unsupported", "invalid").sum
      [kind, totals]
    end
  end

  def compare(options, destination)
    binary = options.fetch(:binary)
    digest = Digest::SHA256.file(binary).hexdigest
    metadata = nil
    runs = RUNS.to_h do |name, (folder, archive)|
      warn "Comparing #{name}"
      path = File.join(destination, "#{name}.json")
      command = [File.expand_path("#{folder}/probe", __dir__)]
      command.push("specs", options.fetch(archive)) if archive
      command.push("compare", "--fuz-bin", binary, "--check-fixes", "--no-progress",
                   "--jobs", options.fetch(:jobs).to_s, "--results", path)
      command << "--no-build" if options[:no_build]
      system(*command, chdir: File.dirname(command.first), out: File.join(destination, "#{name}.log"))
      status = $?.exitstatus
      raise "Probe failed for #{name} (status #{status.inspect})" unless [0, 1].include?(status) && File.file?(path)

      report = JSON.parse(File.binread(path))
      raise "Inconsistent probe exit status" unless report.fetch("overall_pass") == status.zero?
      raise "Executable changed" unless File.identical?(binary, report.fetch("fuz_bin")) &&
                                        Digest::SHA256.file(binary).hexdigest == digest

      settings = %w[rubocop_version target_ruby config_mode].to_h { |key| [key, report.fetch(key)] }
      metadata ||= settings
      raise "Reference versions differ" unless settings == metadata

      [name, summarize(report)]
    end
    passed = runs.values.all? { |run| run.fetch("exceptions").empty? }
    metadata.merge("fuz_sha256" => digest, "all_matched" => passed, "totals" => aggregate(runs), "runs" => runs)
  end

  def main(argv)
    options = { jobs: 2, binary: ENV.fetch("FUZ_BIN", File.expand_path("../../fuz", __dir__)) }
    parser = OptionParser.new do |o|
      o.banner = "Usage: ruby verify_examples.rb --core-specs ARCHIVE --plugin-specs DIRECTORY [options]"
      o.on("--core-specs PATH") { |v| options[:core] = File.realpath(v) }
      o.on("--plugin-specs DIR") { |v| options[:plugins] = File.realpath(v) }
      o.on("--fuz-bin FILE") { |v| options[:binary] = v }
      o.on("--baseline FILE", "Compare against a reviewed verification report") { |v| options[:baseline] = v }
      o.on("--known FILE", "Fail unless the differences are exactly those listed") { |v| options[:known] = v }
      o.on("--write-known FILE", "Record the current differences for review") { |v| options[:write_known] = File.expand_path(v) }
      o.on("--jobs N", Integer) { |v| options[:jobs] = v }
      o.on("--no-build", "Require prepared reference data") { options[:no_build] = true }
      o.on("--results-dir DIR", "Keep detailed reports in a new directory") { |v| options[:dir] = File.expand_path(v) }
    end
    parser.parse!(argv)
    raise OptionParser::InvalidArgument, parser.to_s unless argv.empty? && options[:core] && options[:plugins] &&
                                                            options[:jobs].positive?
    if options.keys.count { |key| %i[baseline known write_known].include?(key) } > 1
      raise OptionParser::InvalidArgument, "choose one of --baseline, --known and --write-known"
    end
    known = JSON.load_file(options[:known]) if options[:known]
    baseline = JSON.load_file(options[:baseline]) if options[:baseline]
    ExampleGate.index(baseline) if baseline
    options[:binary] = File.realpath(options[:binary])
    result = if options[:dir]
               Dir.mkdir(options[:dir])
               compare(options, options[:dir])
             else
               Dir.mktmpdir("fuz-verification-") { |dir| compare(options, dir) }
             end
    result["gate"] = ExampleGate.compare(baseline, result) if baseline
    if options[:write_known]
      File.write(options[:write_known], KnownDifferences.dump(result))
      return 0
    end
    result["known"] = KnownDifferences.compare(known, result) if known
    puts JSON.pretty_generate(result)
    KnownDifferences.report(result["known"]) if known
    gate = result["gate"] || result["known"]
    passed = gate ? gate.fetch("passed") : result.fetch("all_matched")
    passed ? 0 : 1
  rescue StandardError => e
    warn "verify_examples: #{e.message}"
    2
  end
end

exit VerifyExamples.main(ARGV) if $PROGRAM_NAME == __FILE__
