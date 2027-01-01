# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "pathname"
require "set"
require "thread"
require "yaml"
require_relative "corpus"
require_relative "oracle"

module Probes
  class CompareError < StandardError; end
  class StaleOracleError < CompareError; end

  # Compare one standalone Fuz process per fixture against the normalized
  # oracle. Unsupported and invalid responses are deliberately separate
  # buckets and are never counted as matches.
  class Compare
    SCHEMA = 1
    UNSUPPORTED_CODES = %w[UnsupportedRule UnsupportedSyntax UnsupportedConfig UnsupportedOption SyntaxError].freeze
    BUCKETS = %w[match mismatch unsupported invalid].freeze
    CHECK_BUCKETS = (BUCKETS + %w[rejected]).freeze
    VERIFIED = %w[match rejected].freeze
    ENV_KEYS = %w[PATH TMPDIR LANG LC_ALL LC_CTYPE].freeze
    CONFIG_PREFIX = ".fuz-config-"

    attr_reader :results, :fix_results, :fuz_bin, :oracle_path

    def self.canonicalize(value)
      case value
      when Hash
        value.sort_by { |key, _| key.to_s }.to_h { |key, item| [key, canonicalize(item)] }
      when Array
        value.map { |item| canonicalize(item) }
      else
        value
      end
    end

    # Rebuild exactly the isolated config used by Oracle: the same AllCops
    # defaults, documented AllCops header overrides, cop settings, and target
    # Ruby version. A fixture whose oracle record fell back to defaults must
    # not pass its rejected header settings to Fuz.
    def self.config_document(fixture, record)
      fallback = record["config_fallback"] == true
      # JSON loses Ruby symbol keys. The statically extracted spec has the
      # original YAML types and is tied to the oracle by the corpus digest.
      config = fixture.origin == "spec" ? fixture.config : record["config"]
      cop_overrides = fallback ? {} : (config || fixture.config || {})
      all_cops_overrides = fallback ? {} : (record["all_cops"] || fixture.all_cops || {})
      {
        "AllCops" => canonicalize(Oracle::BASE_ALL_COPS.merge(all_cops_overrides)),
        fixture.cop => canonicalize({ "Enabled" => true }.merge(cop_overrides))
      }
    end

    def self.config_yaml(fixture, record)
      YAML.dump(config_document(fixture, record))
    end

    # Write a content-addressed config under the fixtures tree so RuboCop's
    # config-relative path resolution has the same base directory as Oracle's
    # CONFIG_PATH (.generated/fixtures/.rubocop.yml). Repeating a run with the
    # same effective config does not rewrite the file.
    def self.write_config(fixture, record, generated_dir: Paths::GENERATED_DIR)
      yaml = config_yaml(fixture, record)
      digest = Digest::SHA256.hexdigest(yaml)
      relative = File.join("fixtures", "#{CONFIG_PREFIX}#{digest}.yml")
      absolute = File.join(generated_dir, relative)
      bytes = yaml.b
      unless File.file?(absolute) && File.binread(absolute).b == bytes
        FileUtils.mkdir_p(File.dirname(absolute))
        tmp = "#{absolute}.tmp.#{Process.pid}.#{Thread.current.object_id}.#{rand(1_000_000)}"
        begin
          File.binwrite(tmp, bytes)
          File.rename(tmp, absolute)
        rescue StandardError
          File.delete(tmp) if File.exist?(tmp)
          raise
        end
      end
      relative
    end

    def self.check_command(fuz_bin, cop, fixture_path, config_rel: nil, fix_flag: nil)
      command = [fuz_bin, "check"]
      command.push("--config", config_rel) if config_rel
      command.push(fix_flag) if fix_flag
      command.push("--only", cop, "--format", "json", fixture_path)
    end

    def self.expected_fix(fixture, record, corpus: nil)
      fix = record["fix"]
      return { "error" => "oracle fix record missing" } unless fix.is_a?(Hash)
      return { "error" => fix["error"].to_s } unless fix["error"].to_s.empty?
      return { "error" => "oracle fix record lacks sha256" } unless fix["sha256"].is_a?(String) && !fix["sha256"].empty?
      if fix["second_pass_valid_syntax"] == false
        return { "error" => "RuboCop autocorrect produced invalid syntax" }
      end

      if fix["idempotent"] == true && fix.key?("second_pass_offenses")
        return {
          "expected_sha256" => fix["sha256"],
          "expected_count" => fix["second_pass_offenses"].to_i,
          "expected_passes" => 1,
          "verification" => "oracle fix.sha256 (idempotent one-pass)"
        }
      end

      return { "error" => "resolving RuboCop multi-pass fix needs the corpus" } unless corpus

      begin
        result = Oracle.multipass_fix_expectation(corpus: corpus, fixture: fixture, record: record)
        {
          "expected_sha256" => result["sha256"],
          "expected_count" => result["offenses_count"].to_i,
          "expected_passes" => result["passes"],
          "verification" => "pinned RuboCop multi-pass API"
        }
      rescue StandardError => e
        { "error" => "cannot resolve RuboCop multi-pass fix: #{e.class}: #{e.message}" }
      end
    end

    def self.source_excerpt_from(text)
      return nil if text.nil?

      excerpt = text.dup.force_encoding(Encoding::UTF_8).scrub
      lines = excerpt.lines.first(12).join
      lines.length > 800 ? "#{lines[0, 800]}..." : lines
    end

    def self.unsupported_diagnostic?(diagnostic)
      code = diagnostic["code"].to_s
      code.start_with?("Unsupported") || UNSUPPORTED_CODES.include?(code)
    end

    def self.unsupported_diagnostics?(diagnostics)
      !diagnostics.empty? && diagnostics.all? { |diagnostic| unsupported_diagnostic?(diagnostic) }
    end

    def self.diagnostic_signature(diagnostic)
      [
        diagnostic["code"], diagnostic["severity"], diagnostic["message"],
        diagnostic["start"], diagnostic["end"]
      ]
    end

    def self.subtract_multiset(left, right)
      remaining = Hash.new(0)
      right.each { |item| remaining[diagnostic_signature(item)] += 1 }
      left.each_with_object([]) do |item, missing|
        signature = diagnostic_signature(item)
        if remaining[signature].positive?
          remaining[signature] -= 1
        else
          missing << item
        end
      end
    end

    def self.normalize_expected_offenses(record)
      Array(record["offenses"]).map do |offense|
        {
          "code" => offense.fetch("code"),
          "severity" => offense.fetch("severity"),
          "message" => offense.fetch("message"),
          "start" => offense.fetch("start").dup,
          "end" => offense.fetch("end").dup
        }
      end.sort_by { |row| diagnostic_signature(row) }
    end

    def self.parse_contract_report(stdout, stderr, status, fixture_path, work_dir: Paths::GENERATED_DIR)
      result = {
        "ok" => false,
        "status" => status,
        "stderr" => stderr.to_s,
        "diagnostics" => []
      }
      unless [0, 1, 2].include?(status)
        return result.merge("error" => "invalid exit status #{status.inspect}")
      end

      begin
        doc = JSON.parse(stdout)
      rescue JSON::ParserError => e
        return result.merge("error" => "invalid JSON: #{e.message.lines.first.to_s.strip[0, 160]}")
      end
      unless doc.is_a?(Hash)
        return result.merge("error" => "report must be a JSON object")
      end

      errors = []
      errors << "missing or non-string file" unless doc["file"].is_a?(String)
      errors << "complete must be boolean" unless doc["complete"] == true || doc["complete"] == false
      errors << "diagnostics must be an array" unless doc["diagnostics"].is_a?(Array)
      if errors.empty?
        expected_path = File.expand_path(fixture_path, work_dir)
        actual_path = File.expand_path(doc["file"], work_dir)
        errors << "file field #{doc['file'].inspect} does not match #{fixture_path.inspect}" unless actual_path == expected_path
      end

      diagnostics = []
      if errors.empty?
        doc["diagnostics"].each_with_index do |diagnostic, index|
          normalized, diagnostic_errors = normalize_contract_diagnostic(diagnostic)
          if diagnostic_errors.empty?
            diagnostics << normalized
          else
            errors << "diagnostic #{index}: #{diagnostic_errors.join(', ')}"
          end
        end
      end

      complete = doc["complete"]
      if errors.empty?
        if status == 0 && (!complete || !diagnostics.empty?)
          errors << "exit 0 requires complete true and no diagnostics"
        elsif status == 1 && (!complete || diagnostics.empty?)
          errors << "exit 1 requires complete true and at least one diagnostic"
        elsif status == 2 && complete
          errors << "exit 2 requires complete false"
        end
        if [0, 1].include?(status) && !stderr.to_s.empty?
          errors << "unexpected stderr on successful check: #{stderr.to_s.lines.first.to_s.strip[0, 120]}"
        end
      end

      unless errors.empty?
        return result.merge("error" => errors.join("; "), "raw" => doc)
      end

      result.merge(
        "ok" => true,
        "complete" => complete,
        "file" => doc["file"],
        "diagnostics" => diagnostics.sort_by { |row| diagnostic_signature(row) }
      )
    end

    def self.normalize_contract_diagnostic(diagnostic)
      errors = []
      return [nil, ["must be an object"]] unless diagnostic.is_a?(Hash)

      %w[code severity message].each do |key|
        value = diagnostic[key]
        errors << "#{key} must be a non-empty string" unless value.is_a?(String) && !value.empty?
      end
      start_pos, start_errors = normalize_position(diagnostic["start"], "start")
      end_pos, end_errors = normalize_position(diagnostic["end"], "end")
      errors.concat(start_errors)
      errors.concat(end_errors)
      if errors.empty? && (end_pos <=> start_pos).negative?
        errors << "end position precedes start position"
      end
      return [nil, errors] unless errors.empty?

      [{
        "code" => diagnostic["code"],
        "severity" => diagnostic["severity"],
        "message" => diagnostic["message"],
        "start" => start_pos,
        "end" => end_pos
      }, []]
    end

    def self.normalize_position(position, label)
      return [nil, ["#{label} must be an object"]] unless position.is_a?(Hash)

      errors = []
      line = position["line"]
      column = position["column"]
      errors << "#{label}.line must be a positive integer" unless line.is_a?(Integer) && line >= 1
      errors << "#{label}.column must be a positive integer" unless column.is_a?(Integer) && column >= 1
      [errors.empty? ? [line, column] : nil, errors]
    end

    # A parser rejection is a separate contract from a cop offense. Only a
    # pinned error with an exact source range can establish that contract.
    # Oracle exceptions and incomplete fixture metadata are still invalid.
    def self.rejection_ranges(record)
      return if record["error"] || record["valid"] != false

      errors = Array(record["parse_errors"])
      return if errors.empty?
      return unless errors.all? do |error|
        error.is_a?(Hash) && %w[error fatal].include?(error["level"]) &&
          %w[start end].all? do |key|
            pos = error[key]
            pos.is_a?(Array) && pos.size == 2 && pos.all? { |n| n.is_a?(Integer) && n.positive? }
          end && (error["start"] <=> error["end"]) <= 0
      end

      errors.map { |error| error.values_at("start", "end") }.sort
    end

    def self.classify_rejection(base, expected, parsed)
      diagnostics = parsed.fetch("diagnostics")
      ranges = diagnostics.map { |diagnostic| diagnostic.values_at("start", "end") }.sort
      rejected = parsed["status"] == 2 && parsed["complete"] == false &&
                 diagnostics.all? do |diagnostic|
                   diagnostic["code"] == "SyntaxError" && diagnostic["severity"] == "error" &&
                     !diagnostic["message"].to_s.strip.empty?
                 end
      verified = rejected && ranges == expected
      base.merge(
        "bucket" => verified ? "rejected" : "mismatch",
        "reason" => verified ? "syntax rejection at the reference range" : "expected syntax rejection at #{expected.inspect}",
        "expected_status" => 2, "expected_count" => 0, "actual_count" => verified ? 0 : diagnostics.size,
        "expected_errors" => expected, "diagnostics" => diagnostics
      )
    end

    def self.classify(fixture_record, parsed)
      base = {
        "fixture" => fixture_record.fetch("id"),
        "cop" => fixture_record.fetch("cop"),
        "kind" => fixture_record["kind"],
        "origin" => fixture_record["origin"],
        "group" => fixture_record["group"],
        "path" => fixture_record.fetch("path"),
        "status" => parsed["status"],
        "complete" => parsed["complete"],
        "stderr" => parsed["stderr"]
      }
      base.delete("stderr") if base["stderr"].to_s.empty?

      expected_status = nil
      if fixture_record["valid"] == false
        ranges = rejection_ranges(fixture_record)
        if ranges
          base["expected_sha256"] = Digest::SHA256.hexdigest(JSON.generate(["rejection", ranges]))
          return classify_rejection(base, ranges, parsed) if parsed["ok"]
        end

        detail = fixture_record["error"] || Array(fixture_record["parse_errors"]).map { |e| e["message"] }.join("; ")
        # Strip the absolute inspection path before truncation. The fixture
        # identity already records which input crashed the reference.
        detail = detail.to_s.lines.first.to_s.strip.sub(/ cop was inspecting .*/, " cop failed during inspection")
        base["expected_sha256"] ||= Digest::SHA256.hexdigest(JSON.generate(["invalid", detail]))
        return base.merge(
          "bucket" => "invalid",
          "reason" => "oracle fixture invalid#{" (#{detail[0, 180]})" unless detail.to_s.empty?}",
          "expected_count" => nil,
          "actual_count" => Array(parsed["diagnostics"]).size,
          "diagnostics" => parsed["diagnostics"]
        )
      end

      expected = normalize_expected_offenses(fixture_record)
      base["expected_sha256"] = Digest::SHA256.hexdigest(JSON.generate(["offenses", expected]))
      unless parsed["ok"]
        return base.merge(
          "bucket" => "invalid",
          "reason" => parsed["error"] || "invalid Fuz report",
          "expected_count" => Array(fixture_record["offenses"]).size,
          "actual_count" => Array(parsed["diagnostics"]).size,
          "diagnostics" => parsed["diagnostics"]
        )
      end

      actual = parsed["diagnostics"]
      expected_status = expected.empty? ? 0 : 1

      if parsed["status"] == 2 || parsed["complete"] == false
        codes = actual.map { |diagnostic| diagnostic["code"] }.uniq
        if unsupported_diagnostics?(actual)
          return base.merge(
            "bucket" => "unsupported",
            "reason" => "incomplete check: #{codes.join(', ')}",
            "expected_status" => expected_status,
            "expected_count" => expected.size,
            "actual_count" => actual.size,
            "expected" => expected,
            "actual" => actual,
            "missing" => expected,
            "extra" => actual
          )
        end
        reason = codes.empty? ? "incomplete check without error diagnostic" : "non-unsupported incomplete error: #{codes.join(', ')}"
        return base.merge(
          "bucket" => "invalid",
          "reason" => reason,
          "expected_status" => expected_status,
          "expected_count" => expected.size,
          "actual_count" => actual.size,
          "expected" => expected,
          "actual" => actual,
          "missing" => expected,
          "extra" => actual
        )
      end

      missing = subtract_multiset(expected, actual)
      extra = subtract_multiset(actual, expected)
      status_matches = parsed["status"] == expected_status
      if status_matches && missing.empty? && extra.empty?
        return base.merge(
          "bucket" => "match",
          "expected_status" => expected_status,
          "expected_count" => expected.size,
          "actual_count" => actual.size
        )
      end

      reasons = []
      reasons << "exit status #{parsed['status']} != expected #{expected_status}" unless status_matches
      reasons << "missing #{missing.size} diagnostic(s)" unless missing.empty?
      reasons << "extra #{extra.size} diagnostic(s)" unless extra.empty?
      base.merge(
        "bucket" => "mismatch",
        "reason" => reasons.join("; "),
        "expected_status" => expected_status,
        "expected_count" => expected.size,
        "actual_count" => actual.size,
        "expected" => expected,
        "actual" => actual,
        "missing" => missing,
        "extra" => extra
      )
    end

    def self.classify_fix(fixture_record, parsed, expected:, actual_sha256:, fix_flag:,
                          original_unchanged: true, fixed_source: nil, config_path: nil)
      base = {
        "fixture" => fixture_record.fetch("id"),
        "cop" => fixture_record.fetch("cop"),
        "kind" => fixture_record["kind"],
        "origin" => fixture_record["origin"],
        "group" => fixture_record["group"],
        "path" => fixture_record.fetch("path"),
        "fix_flag" => fix_flag,
        "safe" => fixture_record.dig("fix", "safe"),
        "expected_sha256" => expected["expected_sha256"],
        "actual_sha256" => actual_sha256,
        "expected_count" => expected["expected_count"],
        "actual_count" => Array(parsed["diagnostics"]).size,
        "expected_basis" => expected["verification"],
        "status" => parsed["status"],
        "complete" => parsed["complete"]
      }
      base["config"] = config_path if config_path
      base["stderr"] = parsed["stderr"] unless parsed["stderr"].to_s.empty?

      unless expected["error"].to_s.empty?
        return base.merge(
          "bucket" => "invalid",
          "reason" => "oracle fix expectation unavailable: #{expected['error']}",
          "diagnostics" => parsed["diagnostics"]
        )
      end
      unless original_unchanged
        return base.merge(
          "bucket" => "invalid",
          "reason" => "original fixture file changed during fix comparison",
          "diagnostics" => parsed["diagnostics"]
        )
      end

      unless parsed["ok"]
        return base.merge(
          "bucket" => "invalid",
          "reason" => parsed["error"] || "invalid Fuz fix report",
          "diagnostics" => parsed["diagnostics"]
        )
      end

      if parsed["status"] == 2 || parsed["complete"] == false
        codes = Array(parsed["diagnostics"]).map { |diagnostic| diagnostic["code"] }.uniq
        if unsupported_diagnostics?(parsed["diagnostics"])
          return base.merge(
            "bucket" => "unsupported",
            "reason" => "incomplete fix check: #{codes.join(', ')}",
            "diagnostics" => parsed["diagnostics"]
          )
        end
        reason = codes.empty? ? "incomplete fix check without error diagnostic" : "non-unsupported incomplete fix error: #{codes.join(', ')}"
        return base.merge(
          "bucket" => "invalid",
          "reason" => reason,
          "diagnostics" => parsed["diagnostics"]
        )
      end

      reasons = []
      if actual_sha256.to_s.empty?
        reasons << "fixed file was not readable"
      elsif actual_sha256 != expected["expected_sha256"]
        reasons << "fixed source sha256 #{actual_sha256[0, 12]} != expected #{expected['expected_sha256'].to_s[0, 12]}"
      end
      expected_count = expected["expected_count"].to_i
      actual_count = Array(parsed["diagnostics"]).size
      if actual_count != expected_count
        reasons << "post-fix diagnostic count #{actual_count} != expected #{expected_count}"
      end
      return base.merge("bucket" => "match") if reasons.empty?

      result = base.merge(
        "bucket" => "mismatch",
        "reason" => reasons.join("; "),
        "diagnostics" => parsed["diagnostics"]
      )
      result["fixed_source"] = fixed_source if fixed_source
      result
    end

    def initialize(corpus:, oracle_doc:, fuz_bin:, only: [], dept: [], max_samples: 10, jobs: 1,
                   oracle_path: nil, use_config: true, check_fixes: false)
      @corpus = corpus
      @oracle = oracle_doc
      @only = Array(only)
      @dept = Array(dept)
      @max_samples = Integer(max_samples)
      @jobs = Integer(jobs)
      raise CompareError, "--jobs must be positive" unless @jobs.positive?

      @fuz_bin = validate_fuz_bin(fuz_bin)
      @oracle_path = oracle_path
      @use_config = use_config ? true : false
      @check_fixes = check_fixes ? true : false
      @results = []
      @fix_results = []
      @fix_skipped = 0
      @selected_fixtures = []
      @selected_records = {}
      @config_rel_by_fixture = {}
    end

    def config_mode
      @use_config ? "generated" : "optionless"
    end

    def run
      prepare!
      if @jobs <= 1 || @selected_fixtures.size <= 1
        @selected_fixtures.each do |fixture|
          @results << run_one(fixture, @selected_records.fetch(fixture.id))
        end
      else
        queue = Queue.new
        @selected_fixtures.each { |fixture| queue << fixture }
        workers = Array.new([@jobs, @selected_fixtures.size].min) do
          Thread.new do
            rows = []
            loop do
              fixture = begin
                queue.pop(true)
              rescue ThreadError
                break
              end
              rows << run_one(fixture, @selected_records.fetch(fixture.id))
            end
            rows
          end
        end
        @results = workers.flat_map(&:value)
      end
      @results.sort_by! { |result| [result.fetch("cop"), result.fetch("fixture")] }
      run_fix_checks if @check_fixes
      self
    end

    def summary
      buckets = CHECK_BUCKETS.to_h { |bucket| [bucket, 0] }
      by_cop = Hash.new do |hash, cop|
        hash[cop] = {
          "fixtures" => 0, "match" => 0, "mismatch" => 0, "unsupported" => 0, "invalid" => 0, "rejected" => 0,
          "expected_offenses" => 0, "actual_offenses" => 0
        }
      end
      by_department = Hash.new do |hash, department|
        hash[department] = {
          "cops" => Set.new, "fixtures" => 0, "match" => 0, "mismatch" => 0,
          "unsupported" => 0, "invalid" => 0, "rejected" => 0, "expected_offenses" => 0
        }
      end

      @results.each do |result|
        bucket = result.fetch("bucket")
        buckets[bucket] += 1
        cop = result.fetch("cop")
        department = cop.split("/", 2).first
        cop_row = by_cop[cop]
        cop_row["fixtures"] += 1
        cop_row[bucket] += 1
        cop_row["expected_offenses"] += result["expected_count"].to_i
        cop_row["actual_offenses"] += result["actual_count"].to_i
        dept_row = by_department[department]
        dept_row["cops"] << cop
        dept_row["fixtures"] += 1
        dept_row[bucket] += 1
        dept_row["expected_offenses"] += result["expected_count"].to_i
      end

      by_cop = by_cop.sort.to_h
      department_rows = by_department.sort.to_h do |department, row|
        [department, row.merge("cops" => row["cops"].size, "problem_cops" => row["cops"].size)]
      end
      department_rows.each do |department, row|
        cops = by_cop.select { |cop, _| cop.start_with?("#{department}/") }
        row["problem_cops"] = cops.count { |_, values| values["match"] + values["rejected"] != values["fixtures"] }
      end

      problem_cops = by_cop.select { |_, values| values["match"] + values["rejected"] != values["fixtures"] }
      samples = select_samples
      {
        "fixtures" => @results.size,
        "cops" => by_cop.size,
        "cops_fully_matched" => by_cop.size - problem_cops.size,
        "problem_cops" => problem_cops.size,
        "buckets" => buckets,
        "expected_offenses" => @results.sum { |result| result["expected_count"].to_i },
        "actual_offenses" => @results.sum { |result| result["actual_count"].to_i },
        "pass" => @results.all? { |result| VERIFIED.include?(result["bucket"]) },
        "by_cop" => by_cop,
        "by_department" => department_rows,
        "samples" => samples
      }
    end

    def fix_summary
      buckets = BUCKETS.to_h { |bucket| [bucket, 0] }
      by_cop = Hash.new do |hash, cop|
        hash[cop] = { "fixtures" => 0, "match" => 0, "mismatch" => 0, "unsupported" => 0, "invalid" => 0 }
      end
      by_department = Hash.new do |hash, department|
        hash[department] = {
          "cops" => Set.new, "fixtures" => 0, "match" => 0, "mismatch" => 0,
          "unsupported" => 0, "invalid" => 0
        }
      end

      @fix_results.each do |result|
        bucket = result.fetch("bucket")
        buckets[bucket] += 1
        cop = result.fetch("cop")
        department = cop.split("/", 2).first
        cop_row = by_cop[cop]
        cop_row["fixtures"] += 1
        cop_row[bucket] += 1
        dept_row = by_department[department]
        dept_row["cops"] << cop
        dept_row["fixtures"] += 1
        dept_row[bucket] += 1
      end

      by_cop = by_cop.sort.to_h
      department_rows = by_department.sort.to_h do |department, row|
        cops = by_cop.select { |cop, _| cop.start_with?("#{department}/") }
        [department, row.merge(
          "cops" => row["cops"].size,
          "problem_cops" => cops.count { |_, values| values["match"] != values["fixtures"] }
        )]
      end
      problem_cops = by_cop.select { |_, values| values["match"] != values["fixtures"] }
      {
        "selected_fixtures" => @selected_fixtures.size,
        "applicable_fixtures" => @fix_results.size,
        "skipped_fixtures" => @fix_skipped,
        "cops" => by_cop.size,
        "cops_fully_matched" => by_cop.size - problem_cops.size,
        "problem_cops" => problem_cops.size,
        "buckets" => buckets,
        "pass" => @fix_results.all? { |result| result["bucket"] == "match" },
        "verification" => "final corrected bytes SHA-256 against RuboCop result " \
                          "(oracle fix.sha256 when idempotent; pinned RuboCop multi-pass API otherwise) " \
                          "plus post-fix diagnostic count",
        "flag_mapping" => "oracle safe fix -> --fix; oracle unsafe fix -> -A",
        "expected_bases" => @fix_results.map { |result| result["expected_basis"] }.compact.tally.sort.to_h,
        "by_cop" => by_cop,
        "by_department" => department_rows,
        "samples" => select_fix_samples
      }
    end

    private

    def validate_fuz_bin(path_or_nil)
      env_bin = ENV["FUZ_BIN"]
      env_bin = nil if env_bin.to_s.empty?
      path = path_or_nil || env_bin || File.expand_path("../../../fuz", Paths::PROBES_DIR)
      expanded = File.expand_path(path)
      unless File.file?(expanded) && File.executable?(expanded)
        raise CompareError, "Fuz executable not found or not executable: #{expanded} (use --fuz-bin or FUZ_BIN)"
      end
      File.realpath(expanded)
    rescue Errno::ENOENT
      raise CompareError, "Fuz executable not found: #{path}"
    end

    def prepare!
      @selected_fixtures = @corpus.selection(only: @only, dept: @dept)
      selected_ids = @selected_fixtures.map(&:id)
      oracle_fixtures = @oracle.fetch("fixtures")
      missing_ids = selected_ids.reject { |id| oracle_fixtures.key?(id) }
      unless missing_ids.empty?
        raise StaleOracleError, "oracle is missing #{missing_ids.size} selected fixture(s); regenerate it"
      end

      if @oracle["corpus_sha256"] != @corpus.digest
        raise StaleOracleError, "oracle corpus digest does not match current RuboCop @example corpus/hand-written cases"
      end

      @selected_fixtures.each do |fixture|
        record = oracle_fixtures.fetch(fixture.id)
        unless record["cop"] == fixture.cop && record["path"] == fixture.path && record["sha256"] == fixture.source_sha256
          raise StaleOracleError, "oracle record for #{fixture.id} does not match current fixture source/path/cop"
        end
        unless record["valid"] == true || record["valid"] == false
          raise StaleOracleError, "oracle record for #{fixture.id} has invalid valid flag"
        end
        unless record["valid"] == false || record["offenses"].is_a?(Array)
          raise StaleOracleError, "oracle record for #{fixture.id} has invalid offenses"
        end
        @selected_records[fixture.id] = record
      end

      @corpus.write_fixtures!(@selected_fixtures)
      if @use_config
        @selected_fixtures.each do |fixture|
          record = @selected_records.fetch(fixture.id)
          @config_rel_by_fixture[fixture.id] = self.class.write_config(fixture, record)
        end
      end
      @env = build_environment
    end

    def build_environment
      env = ENV.to_h.slice(*ENV_KEYS)
      home = File.join(Paths::GENERATED_DIR, "fuz-home")
      env["HOME"] = home
      env["XDG_CONFIG_HOME"] = File.join(home, "config")
      env["XDG_CACHE_HOME"] = File.join(home, "cache")
      [env["XDG_CONFIG_HOME"], env["XDG_CACHE_HOME"]].each { |path| FileUtils.mkdir_p(path) }
      env
    end

    def run_one(fixture, record)
      config_rel = @use_config ? @config_rel_by_fixture.fetch(fixture.id) : nil
      command = self.class.check_command(@fuz_bin, record.fetch("cop"), record.fetch("path"), config_rel: config_rel)
      begin
        stdout, stderr, status = Open3.capture3(
          @env, *command, chdir: Paths::GENERATED_DIR, unsetenv_others: true
        )
      rescue Errno::ENOENT => e
        parsed = { "ok" => false, "status" => nil, "stderr" => e.message, "diagnostics" => [], "error" => "cannot execute Fuz: #{e.message}" }
        row = self.class.classify(record.merge("id" => fixture.id), parsed)
        row["config"] = config_rel if config_rel
        return row
      rescue StandardError => e
        parsed = { "ok" => false, "status" => nil, "stderr" => "", "diagnostics" => [], "error" => "#{e.class}: #{e.message}" }
        row = self.class.classify(record.merge("id" => fixture.id), parsed)
        row["config"] = config_rel if config_rel
        return row
      end

      parsed = self.class.parse_contract_report(
        stdout, stderr, status.exitstatus, record.fetch("path"), work_dir: Paths::GENERATED_DIR
      )
      row = self.class.classify(record.merge("id" => fixture.id), parsed)
      row["config"] = config_rel if config_rel
      row
    end

    def run_fix_checks
      applicable = @selected_fixtures.select do |fixture|
        record = @selected_records.fetch(fixture.id)
        record["valid"] == true && record["fix"].is_a?(Hash)
      end
      @fix_skipped = @selected_fixtures.size - applicable.size
      @fix_results = []
      return if applicable.empty?

      expectations = {}
      applicable.each do |fixture|
        record = @selected_records.fetch(fixture.id)
        expectations[fixture.id] = self.class.expected_fix(fixture, record, corpus: @corpus)
      end

      run_root = File.join(Paths::GENERATED_DIR, "fix-runs",
                           "run-#{Process.pid}-#{Thread.current.object_id}-#{rand(1_000_000)}")
      FileUtils.mkdir_p(run_root)
      begin
        if @jobs <= 1 || applicable.size <= 1
          applicable.each do |fixture|
            @fix_results << run_fix_one(
              fixture, @selected_records.fetch(fixture.id), run_root, expectations.fetch(fixture.id)
            )
          end
        else
          queue = Queue.new
          applicable.each { |fixture| queue << fixture }
          workers = Array.new([@jobs, applicable.size].min) do
            Thread.new do
              rows = []
              loop do
                fixture = begin
                  queue.pop(true)
                rescue ThreadError
                  break
                end
                rows << run_fix_one(
                  fixture, @selected_records.fetch(fixture.id), run_root, expectations.fetch(fixture.id)
                )
              end
              rows
            end
          end
          @fix_results = workers.flat_map(&:value)
        end
      ensure
        FileUtils.rm_rf(run_root)
        parent = File.dirname(run_root)
        begin
          FileUtils.rmdir(parent) if Dir.exist?(parent) && Dir.children(parent).empty?
        rescue SystemCallError
          # Another concurrent fix run may still own a sibling directory.
        end
      end
      @fix_results.sort_by! { |result| [result.fetch("cop"), result.fetch("fixture")] }
    end

    def fix_fixture_dir
      Paths::GENERATED_DIR
    end

    def run_fix_one(fixture, record, run_root, expected)
      flag = record.dig("fix", "safe") == true ? "--fix" : "-A"
      result = compare_fix_copy(fixture, record, run_root, expected, flag)
      # A conservative safe fix still counts as a mismatch. On a separate
      # disposable copy check whether the requested rewrite requires opt-in.
      if flag == "--fix" && result.fetch("bucket") == "mismatch"
        retry_result = compare_fix_copy(fixture, record, run_root, expected, "-A")
        result["source_preserved"] = result.fetch("actual_sha256") == record.fetch("sha256")
        result["unsafe_recheck"] = retry_result.fetch("bucket")
      end
      # The reference requires opt-in here. A safe run must not write.
      if flag == "-A" && result.fetch("bucket") == "match"
        safe_result = compare_fix_copy(fixture, record, run_root, expected, "--fix")
        unless safe_result.fetch("actual_sha256") == record.fetch("sha256")
          result["bucket"] = "mismatch"
          result["reason"] = "--fix applied a correction that the reference marks unsafe"
        end
      end
      result
    end

    def compare_fix_copy(fixture, record, run_root, expected, fix_flag)
      config_rel = @use_config ? @config_rel_by_fixture.fetch(fixture.id) : nil
      original_abs = fixture.abs_path(fix_fixture_dir)
      original_bytes = File.binread(original_abs)
      unless Digest::SHA256.hexdigest(original_bytes) == record["sha256"]
        parsed = {
          "ok" => false, "status" => nil, "stderr" => "", "diagnostics" => [],
          "error" => "original fixture bytes do not match oracle digest"
        }
        return self.class.classify_fix(
          record.merge("id" => fixture.id), parsed, expected: expected, actual_sha256: nil,
          fix_flag: fix_flag, config_path: config_rel
        )
      end

      work_root = File.join(run_root, fixture.id)
      copy_rel = fixture.path
      copy_abs = File.join(work_root, copy_rel)
      FileUtils.mkdir_p(File.dirname(copy_abs))
      File.binwrite(copy_abs, original_bytes)
      config_arg = if config_rel
                     Pathname.new(File.join(fix_fixture_dir, config_rel))
                             .relative_path_from(Pathname.new(work_root)).to_s
                   end
      command = self.class.check_command(
        @fuz_bin, record.fetch("cop"), copy_rel, config_rel: config_arg, fix_flag: fix_flag
      )

      parsed = nil
      actual_sha = nil
      fixed_source = nil
      begin
        begin
          stdout, stderr, status = Open3.capture3(
            @env, *command, chdir: work_root, unsetenv_others: true
          )
          parsed = self.class.parse_contract_report(
            stdout, stderr, status.exitstatus, copy_rel, work_dir: work_root
          )
        rescue Errno::ENOENT => e
          parsed = {
            "ok" => false, "status" => nil, "stderr" => e.message, "diagnostics" => [],
            "error" => "cannot execute Fuz: #{e.message}"
          }
        rescue StandardError => e
          parsed = {
            "ok" => false, "status" => nil, "stderr" => "", "diagnostics" => [],
            "error" => "#{e.class}: #{e.message}"
          }
        end

        if File.file?(copy_abs)
          final_bytes = File.binread(copy_abs)
          actual_sha = Digest::SHA256.hexdigest(final_bytes)
          fixed_source = self.class.source_excerpt_from(final_bytes)
        end
        original_unchanged = File.file?(original_abs) &&
                             Digest::SHA256.hexdigest(File.binread(original_abs)) == record["sha256"]
        self.class.classify_fix(
          record.merge("id" => fixture.id), parsed, expected: expected, actual_sha256: actual_sha,
          fix_flag: fix_flag, original_unchanged: original_unchanged,
          fixed_source: fixed_source, config_path: config_rel
        )
      ensure
        FileUtils.rm_rf(work_root)
      end
    rescue StandardError => e
      parsed = {
        "ok" => false, "status" => nil, "stderr" => "", "diagnostics" => [],
        "error" => "#{e.class}: #{e.message}"
      }
      self.class.classify_fix(
        record.merge("id" => fixture.id), parsed, expected: expected, actual_sha256: nil,
        fix_flag: fix_flag, config_path: config_rel
      )
    end

    def select_samples
      problem = @results.reject { |result| VERIFIED.include?(result["bucket"]) }
      priority = { "mismatch" => 0, "invalid" => 1, "unsupported" => 2 }
      ordered = problem.sort_by do |result|
        [priority.fetch(result["bucket"], 9), result.fetch("cop"), result.fetch("fixture")]
      end
      ordered.first(@max_samples).map do |result|
        sample = result.dup
        sample["source"] = source_excerpt(result.fetch("path"))
        sample
      end
    end

    def select_fix_samples
      problem = @fix_results.reject { |result| result["bucket"] == "match" }
      priority = { "mismatch" => 0, "invalid" => 1, "unsupported" => 2 }
      ordered = problem.sort_by do |result|
        [priority.fetch(result["bucket"], 9), result.fetch("cop"), result.fetch("fixture")]
      end
      ordered.first(@max_samples).map do |result|
        sample = result.dup
        sample["source"] = source_excerpt(result.fetch("path"))
        sample
      end
    end

    def source_excerpt(relative_path)
      path = File.join(Paths::GENERATED_DIR, relative_path)
      return nil unless File.file?(path)

      self.class.source_excerpt_from(File.binread(path))
    end
  end
end
