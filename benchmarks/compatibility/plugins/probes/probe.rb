#!/usr/bin/env ruby
# frozen_string_literal: true

begin
  require "bundler/setup" if ENV["BUNDLE_GEMFILE"]
rescue LoadError
  # The launcher provides the pinned gem paths. Stdlib-only commands still run.
end

require "digest"
require "fileutils"
require "json"
require "optparse"
if ARGV.first == "specs" && $PROGRAM_NAME == __FILE__
  ARGV.shift
  ENV["FUZ_PLUGIN_SPEC_ARCHIVES"] = File.expand_path(ARGV.shift || "")
end
require_relative "../../probes/probe"
require_relative "lib/paths"
require_relative "lib/manifest"
require_relative "lib/corpus"
require_relative "lib/oracle"
require_relative "lib/compare"
require_relative "lib/selftest"

module PluginProbes
  module CLI
    module_function

    USAGE = <<~TEXT
      Usage: probe COMMAND [OPTIONS]
             probe specs ARCHIVE_DIRECTORY {overview|oracle|compare} [OPTIONS]

      Plugin differential probes for the eleven locked RuboCop plugins
      (RuboCop #{Paths::RUBOCOP_VERSION}, target Ruby #{Paths::TARGET_RUBY}).

      Commands:
        overview   Show plugin/cop/fixture coverage from docs @example blocks.
        oracle     Generate the compact ignored plugin oracle with pinned RuboCop.
        compare    Run FUZ_BIN check [--config YAML] --only COP --format json FILE for fixtures.
        selftest   Check extraction, lockfile pins, config isolation, and buckets (--live for RuboCop).

      Run `probe COMMAND --help` for command options.
    TEXT

    def run(argv)
      args = argv.dup
      command = args.shift
      case command
      when nil, "-h", "--help"
        puts USAGE
        0
      when "--version", "-V"
        puts "plugin-probes 1 (RuboCop #{Paths::RUBOCOP_VERSION}, target Ruby #{Paths::TARGET_RUBY})"
        0
      when "overview" then run_overview(args)
      when "oracle", "build" then run_oracle(args)
      when "compare" then run_compare(args)
      when "selftest" then SelfTest.run(args)
      else
        warn "plugin-probe: unknown command #{command.inspect}\n#{USAGE}"
        2
      end
    rescue OptionParser::ParseError, Probes::SelectionError, Probes::CompareError,
           Probes::OracleError, Probes::CorpusError, ManifestError, RuntimeError => e
      warn "plugin-probe: #{e.message}"
      2
    rescue Interrupt
      warn "plugin-probe: interrupted"
      130
    rescue StandardError => e
      warn "plugin-probe: internal error: #{e.class}: #{e.message}"
      warn e.backtrace.first(12).join("\n") if ENV["PROBE_DEBUG"]
      2
    end

    def run_overview(argv)
      opts = { only: [], dept: [], json: false }
      parser = OptionParser.new do |o|
        o.banner = "Usage: probe overview [--only COPS] [--dept DEPTS] [--json]"
        o.on("--only LIST", "Comma-separated plugin cop or department names (repeatable)") { |value| opts[:only] << value }
        o.on("--dept LIST", "Comma-separated plugin department names (repeatable)") { |value| opts[:dept] << value }
        o.on("--json", "Print machine-readable JSON") { opts[:json] = true }
        o.on("-h", "--help", "Show this help") { puts o; exit 0 }
      end
      parser.parse!(argv)
      raise OptionParser::InvalidArgument, "unexpected arguments: #{argv.join(' ')}" unless argv.empty?

      corpus = PluginProbes.build_corpus
      filtered = !opts[:only].empty? || !opts[:dept].empty?
      fixtures = filtered ? corpus.selection(only: opts[:only], dept: opts[:dept]) : corpus.fixtures
      overview = corpus.overview(fixtures: fixtures)
      overview = overview.merge("selection" => { "only" => opts[:only], "dept" => opts[:dept] }) if filtered
      if opts[:json]
        puts JSON.pretty_generate(overview)
      else
        print_overview(overview, filtered: filtered)
      end
      0
    end

    def run_oracle(argv)
      opts = { only: [], dept: [], output: nil, json: false, progress: true, jobs: 4 }
      parser = OptionParser.new do |o|
        o.banner = "Usage: probe oracle [--only COPS] [--dept DEPTS] [--output PATH] [--jobs N] [--no-progress] [--json]"
        o.on("--only LIST", "Comma-separated plugin cop or department names (repeatable)") { |value| opts[:only] << value }
        o.on("--dept LIST", "Comma-separated plugin department names (repeatable)") { |value| opts[:dept] << value }
        o.on("--output PATH", "Oracle output path (default: .generated/oracle.json)") { |value| opts[:output] = value }
        o.on("--jobs N", Integer, "Concurrent plugin workers (default: 4)") { |value| opts[:jobs] = value }
        o.on("--no-progress", "Do not print progress to stderr") { opts[:progress] = false }
        o.on("--json", "Print machine-readable JSON") { opts[:json] = true }
        o.on("-h", "--help", "Show this help") { puts o; exit 0 }
      end
      parser.parse!(argv)
      raise OptionParser::InvalidArgument, "unexpected arguments: #{argv.join(' ')}" unless argv.empty?
      raise OptionParser::InvalidArgument, "--jobs must be positive" unless opts[:jobs].positive?

      corpus = PluginProbes.build_corpus
      filtered = !opts[:only].empty? || !opts[:dept].empty?
      fixtures = filtered ? corpus.selection(only: opts[:only], dept: opts[:dept]) : corpus.fixtures
      output = if opts[:output]
                 File.expand_path(opts[:output])
               elsif filtered
                 key = Digest::SHA256.hexdigest(JSON.generate([opts[:only], opts[:dept]]))[0, 12]
                 File.join(Paths::GENERATED_DIR, "oracles", "#{key}.json")
               else
                 Paths::ORACLE_PATH
               end
      filters = filtered ? { "only" => opts[:only], "dept" => opts[:dept] } : nil
      oracle = PluginOracle.build(
        corpus: corpus, fixtures: fixtures, output: output, filters: filters,
        progress: opts[:progress], jobs: opts[:jobs]
      )
      result = {
        "path" => relative_path(output),
        "filters" => filters,
        "corpus_sha256" => oracle.metadata["corpus_sha256"],
        "fixture_set_sha256" => oracle.metadata["fixture_set_sha256"],
        "plugin_manifest" => oracle.metadata["plugin_manifest"],
        "summary" => oracle.metadata["summary"]
      }
      if opts[:json]
        puts JSON.pretty_generate(result)
      else
        summary = result["summary"]
        puts "Wrote #{result['path']} (#{summary['fixtures']} fixtures, #{summary['cops']} cops; " \
             "valid=#{summary['valid']}, invalid=#{summary['invalid']}, offenses=#{summary['offenses']}, " \
             "with_fix=#{summary['with_fix']})"
      end
      0
    end

    def run_compare(argv)
      opts = {
        fuz_bin: nil, only: [], dept: [], oracle: nil, json: false,
        results: nil, max_samples: 10, jobs: 1, no_build: false, progress: true,
        use_config: true, check_fixes: false
      }
      parser = OptionParser.new do |o|
        o.banner = "Usage: probe compare [--fuz-bin PATH] [--only COPS] [--dept DEPTS] [--oracle PATH] " \
                   "[--json] [--results PATH] [--max-samples N] [--jobs N] [--no-config] " \
                   "[--check-fixes] [--no-build] [--no-progress]"
        o.on("--fuz-bin PATH", "Fuz executable (defaults to FUZ_BIN or ./fuz)") { |value| opts[:fuz_bin] = value }
        o.on("--only LIST", "Comma-separated plugin cop or department names (repeatable)") { |value| opts[:only] << value }
        o.on("--dept LIST", "Comma-separated plugin department names (repeatable)") { |value| opts[:dept] << value }
        o.on("--oracle PATH", "Oracle path (default: .generated/oracle.json)") { |value| opts[:oracle] = value }
        o.on("--json", "Print machine-readable summary JSON") { opts[:json] = true }
        o.on("--results PATH", "Write full per-fixture results JSON to PATH") { |value| opts[:results] = value }
        o.on("--max-samples N", Integer, "Samples to include/show (default: 10)") { |value| opts[:max_samples] = value }
        o.on("--jobs N", Integer, "Concurrent Fuz processes (default: 1)") { |value| opts[:jobs] = value }
        o.on("--no-config", "Do not pass generated per-fixture config to Fuz") do
          opts[:use_config] = false
        end
        o.on("--check-fixes", "Also compare --fix/-A autocorrection on disposable copies") { opts[:check_fixes] = true }
        o.on("--no-build", "Do not generate or refresh an oracle when missing/stale") { opts[:no_build] = true }
        o.on("--no-progress", "Do not print oracle build progress") { opts[:progress] = false }
        o.on("-h", "--help", "Show this help") { puts o; exit 0 }
      end
      parser.parse!(argv)
      raise OptionParser::InvalidArgument, "unexpected arguments: #{argv.join(' ')}" unless argv.empty?
      raise OptionParser::InvalidArgument, "--max-samples must be positive" unless opts[:max_samples].positive?
      raise OptionParser::InvalidArgument, "--jobs must be positive" unless opts[:jobs].positive?

      corpus = PluginProbes.build_corpus
      selected = corpus.selection(only: opts[:only], dept: opts[:dept])
      oracle_path = File.expand_path(opts[:oracle] || Paths::ORACLE_PATH)
      oracle_doc = ensure_oracle(
        corpus: corpus, selected: selected, oracle_path: oracle_path,
        no_build: opts[:no_build], progress: opts[:progress]
      )
      compare = PluginCompare.new(
        corpus: corpus, oracle_doc: oracle_doc, fuz_bin: opts[:fuz_bin],
        only: opts[:only], dept: opts[:dept], max_samples: opts[:max_samples],
        jobs: opts[:jobs], oracle_path: oracle_path,
        use_config: opts[:use_config], check_fixes: opts[:check_fixes]
      ).run
      summary = compare.summary
      fix_summary = opts[:check_fixes] ? compare.fix_summary : nil
      overall_pass = summary["pass"]
      overall_pass &&= fix_summary["pass"] if fix_summary
      report = {
        "schema" => 1,
        "reference_ruby" => oracle_doc.fetch("ruby"),
        "rubocop_version" => oracle_doc["rubocop_version"],
        "target_ruby" => oracle_doc["target_ruby"],
        "fuz_bin" => compare.fuz_bin,
        "config_mode" => compare.config_mode,
        "overall_pass" => overall_pass,
        "selection" => { "only" => opts[:only], "dept" => opts[:dept] },
        "plugin_manifest" => oracle_doc["plugin_manifest"],
        "oracle" => {
          "path" => relative_path(oracle_path),
          "corpus_sha256" => oracle_doc["corpus_sha256"],
          "fixture_set_sha256" => oracle_doc["fixture_set_sha256"],
          "filtered" => !oracle_doc["filters"].nil?,
          "filters" => oracle_doc["filters"],
          "generated_utc" => oracle_doc["generated_utc"]
        },
        "summary" => summary
      }
      report["fixes"] = { "summary" => fix_summary } if fix_summary
      if opts[:results]
        results_path = File.expand_path(opts[:results])
        FileUtils.mkdir_p(File.dirname(results_path))
        tmp = "#{results_path}.tmp.#{Process.pid}.#{rand(1_000_000)}"
        payload = report.merge("results" => compare.results)
        payload["fix_results"] = compare.fix_results if fix_summary
        File.write(tmp, JSON.pretty_generate(payload))
        File.rename(tmp, results_path)
        report["results_path"] = relative_path(results_path)
      end

      if opts[:json]
        puts JSON.pretty_generate(report)
      else
        Probes::CLI.print_compare_human(report, selected.size)
      end
      overall_pass ? 0 : 1
    end

    def ensure_oracle(corpus:, selected:, oracle_path:, no_build:, progress:)
      selected_ids = selected.map(&:id)
      stale_reason = nil
      doc = nil
      if File.file?(oracle_path)
        begin
          doc = PluginOracle.load(oracle_path)
          if doc["corpus_sha256"] != corpus.digest
            stale_reason = "oracle corpus digest changed"
          elsif selected_ids.any? { |id| !doc["fixtures"].key?(id) }
            stale_reason = "oracle lacks selected fixtures"
          end
        rescue Probes::OracleError => e
          stale_reason = e.message
        end
      else
        stale_reason = "oracle not found"
      end
      return doc if doc && stale_reason.nil?

      if no_build
        raise Probes::CompareError, "#{stale_reason}; run `./probe oracle` or omit --no-build"
      end

      warn "plugin-probe: #{stale_reason}; building full plugin oracle at #{relative_path(oracle_path)} (no Fuz required)"
      PluginOracle.build(
        corpus: corpus, fixtures: corpus.fixtures, output: oracle_path,
        filters: nil, progress: progress
      )
      PluginOracle.load(oracle_path)
    end

    def print_overview(overview, filtered:)
      puts "RuboCop #{overview['rubocop_version']} plugin #{Paths::SPEC_ARCHIVES ? "spec" : "@example"} corpus (TargetRubyVersion #{overview['target_ruby']})"
      puts "Selection: #{filtered ? 'filtered' : 'all plugin cops'}"
      manifest = overview["plugin_manifest"] || {}
      puts "Plugins: #{manifest.map { |dept, row| "#{dept}=#{row['version']}" }.join(', ')}"
      puts "Cops: #{overview['cops_total']} in #{overview['departments'].size} departments | " \
           "example blocks: #{overview['example_blocks']} | fixtures: #{overview['fixtures']}"
      puts "Origin: #{overview['by_origin'].map { |key, value| "#{key}=#{value}" }.join(', ')}"
      puts "Kind: #{overview['by_kind'].map { |key, value| "#{key}=#{value}" }.join(', ')}"
      uncovered = overview["uncovered_cops"]
      puts "Coverage: #{overview['cops_covered']}/#{overview['cops_total']} cops" \
           "#{uncovered.empty? ? '' : " | uncovered: #{uncovered.join(', ')}"}"
      no_examples = overview["cops_without_examples"]
      puts "Cops without extracted examples: #{no_examples.join(', ')}" unless no_examples.empty?
      puts "Departments:"
      overview["departments"].each do |department, row|
        puts format("  %-12s cops=%3d fixtures=%4d", department, row["cops"], row["fixtures"])
      end
      ignored = overview["ignored_headers"]
      unless ignored.empty?
        sample = ignored.first(3).map { |header| header.length > 72 ? "#{header[0, 69]}..." : header }
        puts "Ignored @example headers: #{ignored.size} (#{sample.join(' | ')})"
      end
    end

    def relative_path(path)
      base = "#{Paths::REPO_ROOT}/"
      absolute = File.expand_path(path)
      absolute.start_with?(base) ? absolute.delete_prefix(base) : absolute
    end
  end
end

exit(PluginProbes::CLI.run(ARGV)) if $PROGRAM_NAME == __FILE__
