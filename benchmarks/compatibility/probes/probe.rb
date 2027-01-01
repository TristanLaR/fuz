#!/usr/bin/env ruby
# frozen_string_literal: true

begin
  require "bundler/setup" if ENV["BUNDLE_GEMFILE"]
rescue LoadError
  # The launcher provides Bundler. Stdlib-only commands can still run directly.
end

require "digest"
require "fileutils"
require "json"
require "optparse"
if ARGV.first == "specs" && $PROGRAM_NAME == __FILE__
  ARGV.shift
  ENV["FUZ_PROBE_SPEC_ARCHIVE"] = ARGV.shift || ""
end
require_relative "lib/corpus"
require_relative "lib/spec_corpus" if Probes::Paths::SPEC_ARCHIVE
require_relative "lib/oracle"
require_relative "lib/compare"
require_relative "lib/selftest"

module Probes
  module CLI
    module_function

    USAGE = <<~TEXT
      Usage: probe COMMAND [OPTIONS]
             probe specs RUBOCOP_1_93_0_TAR_GZ {overview|oracle|compare} [OPTIONS]

      Commands:
        overview   Show corpus coverage and per-department/per-cop fixture counts.
        oracle     Generate the compact ignored oracle with pinned RuboCop (no Fuz needed).
        compare    Run FUZ_BIN check [--config YAML] --only COP --format json FILE for selected fixtures.
        selftest   Check corpus extraction, contract parsing, and bucket classification.

      Run `probe COMMAND --help` for command options.
    TEXT

    def build_corpus
      Paths::SPEC_ARCHIVE ? SpecCorpus.build : Corpus.build
    end

    def run(argv)
      args = argv.dup
      command = args.shift
      case command
      when nil, "-h", "--help"
        puts USAGE
        0
      when "--version", "-V"
        puts "probes 1 (RuboCop #{Paths::RUBOCOP_VERSION}, target Ruby #{Paths::TARGET_RUBY})"
        0
      when "overview" then run_overview(args)
      when "oracle", "build" then run_oracle(args)
      when "compare" then run_compare(args)
      when "selftest" then SelfTest.run(args)
      else
        warn "probe: unknown command #{command.inspect}\n#{USAGE}"
        2
      end
    rescue OptionParser::ParseError, SelectionError, CompareError, OracleError, CorpusError => e
      warn "probe: #{e.message}"
      2
    rescue Interrupt
      warn "probe: interrupted"
      130
    rescue StandardError => e
      warn "probe: internal error: #{e.class}: #{e.message}"
      warn e.backtrace.first(12).join("\n") if ENV["PROBE_DEBUG"]
      2
    end

    def run_overview(argv)
      opts = { only: [], dept: [], json: false }
      parser = OptionParser.new do |o|
        o.banner = "Usage: probe overview [--only COPS] [--dept DEPTS] [--json]"
        o.on("--only LIST", "Comma-separated cop or department names (repeatable)") { |value| opts[:only] << value }
        o.on("--dept LIST", "Comma-separated department names (repeatable)") { |value| opts[:dept] << value }
        o.on("--json", "Print machine-readable JSON") { opts[:json] = true }
        o.on("-h", "--help", "Show this help") { puts o; exit 0 }
      end
      parser.parse!(argv)
      raise OptionParser::InvalidArgument, "unexpected arguments: #{argv.join(' ')}" unless argv.empty?

      corpus = build_corpus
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
      opts = { only: [], dept: [], output: nil, json: false, progress: true }
      parser = OptionParser.new do |o|
        o.banner = "Usage: probe oracle [--only COPS] [--dept DEPTS] [--output PATH] [--no-progress] [--json]"
        o.on("--only LIST", "Comma-separated cop or department names (repeatable)") { |value| opts[:only] << value }
        o.on("--dept LIST", "Comma-separated department names (repeatable)") { |value| opts[:dept] << value }
        o.on("--output PATH", "Oracle output path (default: .generated/oracle.json)") { |value| opts[:output] = value }
        o.on("--no-progress", "Do not print progress to stderr") { opts[:progress] = false }
        o.on("--json", "Print machine-readable JSON") { opts[:json] = true }
        o.on("-h", "--help", "Show this help") { puts o; exit 0 }
      end
      parser.parse!(argv)
      raise OptionParser::InvalidArgument, "unexpected arguments: #{argv.join(' ')}" unless argv.empty?

      corpus = build_corpus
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
      oracle = Oracle.build(
        corpus: corpus, fixtures: fixtures, output: output, filters: filters, progress: opts[:progress]
      )
      result = {
        "path" => relative_path(output),
        "filters" => filters,
        "corpus_sha256" => oracle.metadata["corpus_sha256"],
        "fixture_set_sha256" => oracle.metadata["fixture_set_sha256"],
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
        o.on("--only LIST", "Comma-separated cop or department names (repeatable)") { |value| opts[:only] << value }
        o.on("--dept LIST", "Comma-separated department names (repeatable)") { |value| opts[:dept] << value }
        o.on("--oracle PATH", "Oracle path (default: .generated/oracle.json)") { |value| opts[:oracle] = value }
        o.on("--json", "Print machine-readable summary JSON") { opts[:json] = true }
        o.on("--results PATH", "Write full per-fixture results JSON to PATH") { |value| opts[:results] = value }
        o.on("--max-samples N", Integer, "Samples to include/show (default: 10)") { |value| opts[:max_samples] = value }
        o.on("--jobs N", Integer, "Concurrent Fuz processes (default: 1)") { |value| opts[:jobs] = value }
        o.on("--no-config", "Do not pass generated per-fixture config to Fuz (legacy optionless comparison)") do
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

      corpus = build_corpus
      selected = corpus.selection(only: opts[:only], dept: opts[:dept])
      oracle_path = File.expand_path(opts[:oracle] || Paths::ORACLE_PATH)
      oracle_doc = ensure_oracle(
        corpus: corpus, selected: selected, oracle_path: oracle_path,
        no_build: opts[:no_build], progress: opts[:progress]
      )
      compare = Compare.new(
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
        print_compare_human(report, selected.size)
      end
      overall_pass ? 0 : 1
    end

    def ensure_oracle(corpus:, selected:, oracle_path:, no_build:, progress:)
      selected_ids = selected.map(&:id)
      stale_reason = nil
      doc = nil
      if File.file?(oracle_path)
        begin
          doc = Oracle.load(oracle_path)
          if doc["corpus_sha256"] != corpus.digest
            stale_reason = "oracle corpus digest changed"
          elsif selected_ids.any? { |id| !doc["fixtures"].key?(id) }
            stale_reason = "oracle lacks selected fixtures"
          elsif selected.any? { |fixture| Oracle.stale_path?(fixture, doc["fixtures"].fetch(fixture.id)) }
            stale_reason = "oracle messages refer to another checkout"
          end
        rescue OracleError => e
          stale_reason = e.message
        end
      else
        stale_reason = "oracle not found"
      end
      return doc if doc && stale_reason.nil?

      if no_build
        raise CompareError, "#{stale_reason}; run `./probe oracle` or omit --no-build"
      end

      warn "probe: #{stale_reason}; building full oracle at #{relative_path(oracle_path)} (no Fuz required)"
      Oracle.build(
        corpus: corpus, fixtures: corpus.fixtures, output: oracle_path,
        filters: nil, progress: progress
      )
      Oracle.load(oracle_path)
    end

    def print_overview(overview, filtered:)
      puts "RuboCop #{overview['rubocop_version']} #{Paths::SPEC_ARCHIVE ? "spec" : "@example"} corpus (TargetRubyVersion #{overview['target_ruby']})"
      puts "Selection: #{filtered ? 'filtered' : 'all cops'}"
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

    def print_compare_human(report, _fixture_count)
      summary = report["summary"]
      puts "Fuz differential probe — RuboCop #{report['rubocop_version']} (TargetRubyVersion #{report['target_ruby']})"
      puts "Oracle: #{report['oracle']['path']} | Fuz: #{report['fuz_bin']}"
      config_text = if report["config_mode"] == "optionless"
                      "optionless legacy (no --config)"
                    else
                      "generated per-fixture YAML (--config)"
                    end
      puts "Config: #{config_text}"
      selection = report["selection"]
      filter_text = if selection["only"].empty? && selection["dept"].empty?
                      "all cops"
                    else
                      "only=#{selection['only'].join('|')} dept=#{selection['dept'].join('|')}"
                    end
      puts "Selection: #{filter_text} | fixtures: #{summary['fixtures']} across #{summary['cops']} cops"
      buckets = summary["buckets"]
      puts "Buckets: match=#{buckets['match']} mismatch=#{buckets['mismatch']} " \
           "unsupported=#{buckets['unsupported']} invalid=#{buckets['invalid']} rejected=#{buckets['rejected']}"
      puts "Result: #{summary['pass'] ? 'PASS' : 'NOT A PASS'} | verified cops: " \
           "#{summary['cops_fully_matched']}/#{summary['cops']} | expected offenses: #{summary['expected_offenses']} | " \
           "Fuz diagnostics: #{summary['actual_offenses']}"
      puts "Departments:"
      summary["by_department"].each do |department, row|
        puts format("  %-12s fixtures=%4d match=%4d mismatch=%4d unsupported=%4d invalid=%4d rejected=%4d",
                    department, row["fixtures"], row["match"], row["mismatch"], row["unsupported"], row["invalid"], row["rejected"])
      end

      limits = 25
      by_cop = summary["by_cop"]
      mismatch_cops = by_cop.select { |_, row| row["mismatch"].positive? }
      invalid_cops = by_cop.select { |_, row| row["invalid"].positive? }
      unsupported_only = by_cop.select { |_, row| row["unsupported"].positive? && row["mismatch"].zero? && row["invalid"].zero? }

      unless mismatch_cops.empty?
        puts "Mismatched cops (#{mismatch_cops.size}):"
        mismatch_cops.sort.first(limits).each do |cop, row|
          puts "  #{cop}: match=#{row['match']}/#{row['fixtures']} mismatch=#{row['mismatch']} " \
               "unsupported=#{row['unsupported']} invalid=#{row['invalid']}"
        end
        puts "  ... #{mismatch_cops.size - limits} more (use --json for all per-cop counts)" if mismatch_cops.size > limits
      end
      unless invalid_cops.empty?
        puts "Cops with invalid fixtures/results (#{invalid_cops.size}):"
        invalid_cops.sort.first(limits).each do |cop, row|
          puts "  #{cop}: match=#{row['match']}/#{row['fixtures']} invalid=#{row['invalid']} " \
               "mismatch=#{row['mismatch']} unsupported=#{row['unsupported']}"
        end
        puts "  ... #{invalid_cops.size - limits} more (use --json for all per-cop counts)" if invalid_cops.size > limits
      end
      unless unsupported_only.empty?
        puts "Unsupported-only cops (#{unsupported_only.size}); top counts:"
        unsupported_only.sort_by { |cop, row| [-row["fixtures"], cop] }.first(limits).each do |cop, row|
          puts "  #{cop}: fixtures=#{row['fixtures']} unsupported=#{row['unsupported']}"
        end
        puts "  ... #{unsupported_only.size - limits} more (use --json for all per-cop counts)" if unsupported_only.size > limits
      end
      if mismatch_cops.empty? && invalid_cops.empty? && unsupported_only.empty?
        puts "All selected cops fully matched."
      end

      samples = summary["samples"]
      if samples.any?
        puts "Samples (up to #{samples.size}; use --json/--results for full details):"
        samples.each { |sample| print_sample(sample) }
      elsif !summary["pass"]
        puts "Samples: none selected (try a larger --max-samples)."
      end
      print_fix_human(report["fixes"]["summary"]) if report["fixes"]
      puts "Full results: #{report['results_path']}" if report["results_path"]
    end

    def print_fix_human(fix)
      buckets = fix["buckets"]
      puts "Fix comparison (--check-fixes): #{fix['pass'] ? 'PASS' : 'NOT A PASS'} | " \
           "applicable: #{fix['applicable_fixtures']} | skipped (no oracle fix): #{fix['skipped_fixtures']} | " \
           "cops: #{fix['cops']} | fully matched: #{fix['cops_fully_matched']}/#{fix['cops']}"
      puts "Fix buckets: match=#{buckets['match']} mismatch=#{buckets['mismatch']} " \
           "unsupported=#{buckets['unsupported']} invalid=#{buckets['invalid']}"
      puts "Fix verification: #{fix['verification']}"
      puts "Fix flag mapping: #{fix['flag_mapping']}"
      fix["by_department"].each do |department, row|
        puts format("  %-12s fixtures=%4d match=%4d mismatch=%4d unsupported=%4d invalid=%4d",
                    department, row["fixtures"], row["match"], row["mismatch"], row["unsupported"], row["invalid"])
      end
      samples = fix["samples"]
      unless samples.empty?
        puts "Fix samples (up to #{samples.size}; use --json/--results for full details):"
        samples.each { |sample| print_fix_sample(sample) }
      end
    end

    def print_fix_sample(sample)
      puts "  [#{sample['bucket']}] #{sample['fixture']} (#{sample['cop']} #{sample['kind']})"
      puts "    path: #{sample['path']}"
      puts "    flag=#{sample['fix_flag']} config=#{sample['config'] || '(none)'} safe=#{sample['safe'].inspect}"
      puts "    reason: #{sample['reason']}" if sample["reason"]
      puts "    status=#{sample['status'].inspect} complete=#{sample['complete'].inspect} " \
           "expected_count=#{sample['expected_count']} actual_count=#{sample['actual_count']} " \
           "expected_sha=#{sample['expected_sha256'].to_s[0, 12]} actual_sha=#{sample['actual_sha256'].to_s[0, 12]} " \
           "basis=#{sample['expected_basis'].inspect}"
      if sample["source"]
        puts "    source:"
        sample["source"].lines.first(8).each { |line| puts "      #{line.chomp.gsub("\r", '\\r')}" }
      end
      if sample["fixed_source"]
        puts "    fixed_source:"
        sample["fixed_source"].lines.first(8).each { |line| puts "      #{line.chomp.gsub("\r", '\\r')}" }
      end
    end

    def print_sample(sample)
      puts "  [#{sample['bucket']}] #{sample['fixture']} (#{sample['cop']} #{sample['kind']})"
      puts "    path: #{sample['path']}"
      puts "    reason: #{sample['reason']}" if sample["reason"]
      puts "    status=#{sample['status'].inspect} complete=#{sample['complete'].inspect} " \
           "expected_status=#{sample['expected_status'].inspect} expected=#{sample['expected_count']} " \
           "actual=#{sample['actual_count']}"
      unless Array(sample["missing"]).empty?
        puts "    missing: #{compact_diagnostics(sample['missing'])}"
      end
      unless Array(sample["extra"]).empty?
        puts "    extra: #{compact_diagnostics(sample['extra'])}"
      end
      return unless sample["source"]

      puts "    source:"
      sample["source"].lines.first(8).each do |line|
        puts "      #{line.chomp.gsub("\r", '\\r')}"
      end
    end

    def compact_diagnostics(diagnostics)
      rows = Array(diagnostics).first(4).map do |row|
        "#{row['code']} #{row['severity']} #{row['start']}..#{row['end']} #{row['message'].to_s[0, 80].inspect}"
      end
      rows << "..." if Array(diagnostics).size > 4
      rows.join("; ")
    end

    def relative_path(path)
      base = "#{Paths::REPO_ROOT}/"
      path.start_with?(base) ? path.delete_prefix(base) : path
    end
  end
end

exit(Probes::CLI.run(ARGV)) if $PROGRAM_NAME == __FILE__
