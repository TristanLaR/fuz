# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "time"
require_relative "corpus"

module Probes
  class OracleError < StandardError; end

  # Run the pinned RuboCop release through its Ruby API in one process. Every
  # fixture gets an isolated configuration with TargetRubyVersion 3.4 and only
  # the cop under test enabled. Source is parsed as data; no project code is
  # loaded or executed.
  class Oracle
    SCHEMA = 1
    CONFIG_PATH = File.join(Paths::GENERATED_DIR, "fixtures", ".rubocop.yml")
    BASE_ALL_COPS = {
      "TargetRubyVersion" => 3.4,
      "NewCops" => "disable",
      "DisabledByDefault" => true,
      "SuggestExtensions" => false,
      "DisplayCopNames" => false,
      "UseCache" => false,
      "UseProjectIndex" => false,
      "ProjectIndexIncludesGems" => false
    }.freeze
    TEAM_OPTIONS = {
      format: "json",
      display_cop_names: false,
      autocorrect: false,
      debug: false,
      raise_cop_error: false
    }.freeze
    FIX_TEAM_OPTIONS = TEAM_OPTIONS.merge(autocorrect: true).freeze

    attr_reader :corpus, :records, :metadata

    def self.build(corpus:, fixtures: nil, output: Paths::ORACLE_PATH, filters: nil, progress: false)
      oracle = new(corpus: corpus, fixtures: fixtures, output: output, filters: filters, progress: progress)
      oracle.build!
      oracle
    end

    # Resolve the converged RuboCop autocorrect result for a fixture whose
    # recorded one-pass fix is not idempotent. Loads pinned RuboCop only when
    # called and never writes an oracle file.
    def self.multipass_fix_expectation(corpus:, fixture:, record:)
      oracle = new(corpus: corpus, fixtures: [fixture], output: Paths::ORACLE_PATH)
      oracle.multipass_fix_expectation(fixture, record)
    end

    # Some reference messages embed the absolute path even though fixture IDs
    # and source hashes remain stable when a checkout moves.
    def self.stale_path?(fixture, record)
      Array(record["offenses"]).any? do |offense|
        message = offense.fetch("message")
        message.include?("/#{fixture.path}") && !message.include?(fixture.abs_path)
      end
    end

    def self.load(path = Paths::ORACLE_PATH)
      raise OracleError, "oracle not found: #{path}" unless File.file?(path)

      doc = JSON.parse(File.read(path))
      validate_oracle_document!(doc, path)
      doc
    rescue JSON::ParserError => e
      raise OracleError, "invalid oracle JSON #{path}: #{e.message}"
    end

    def self.validate_oracle_document!(doc, path = "oracle")
      unless doc.is_a?(Hash) && doc["schema"] == SCHEMA
        raise OracleError, "#{path}: unsupported oracle schema #{doc.is_a?(Hash) ? doc['schema'].inspect : doc.class}"
      end
      unless doc["rubocop_version"] == Paths::RUBOCOP_VERSION
        raise OracleError, "#{path}: oracle is for RuboCop #{doc['rubocop_version'].inspect}, expected #{Paths::RUBOCOP_VERSION}"
      end
      unless doc["target_ruby"] == Paths::TARGET_RUBY
        raise OracleError, "#{path}: oracle target Ruby is #{doc['target_ruby'].inspect}, expected #{Paths::TARGET_RUBY}"
      end
      unless doc["fixtures"].is_a?(Hash)
        raise OracleError, "#{path}: oracle fixtures must be an object"
      end
      true
    end

    def initialize(corpus:, fixtures: nil, output: Paths::ORACLE_PATH, filters: nil, progress: false)
      @corpus = corpus
      @selected_ids = Array(fixtures || corpus.fixtures).map(&:id)
      @fixtures_by_id = corpus.fixtures.to_h { |fixture| [fixture.id, fixture] }
      @output = File.expand_path(output)
      @filters = filters
      @progress = progress
      @records = {}
      @contexts = {}
      @cop_info = corpus.cops.to_h { |cop| [cop.name, cop] }
      @metadata = {}
    end

    def build!
      ensure_rubocop!
      selected_fixtures = @selected_ids.map { |id| @fixtures_by_id.fetch(id) }
      # RuboCop evaluates the in-memory source and only needs the path for
      # filename-sensitive cops. Avoid reading every existing fixture on each
      # oracle rebuild; compare verifies/hashes the selected files it runs.
      corpus.write_fixtures!(selected_fixtures, only_missing: true)
      started = Time.now.utc
      total = selected_fixtures.size
      # Some messages include paths relative to the process working directory.
      # Use the same root as the standalone Fuz checks, independent of where
      # the user invoked the probe. RuboCop caches its working directory.
      Dir.chdir(working_directory) do
        RuboCop::PathUtil.reset_pwd
        selected_fixtures.each_with_index do |fixture, index|
          @records[fixture.id] = evaluate(fixture)
          report_progress(index + 1, total) if @progress && ((index + 1) % 250).zero?
        end
      ensure
        RuboCop::PathUtil.reset_pwd
      end
      @records = @records.sort.to_h
      @metadata = build_metadata(started, selected_fixtures)
      write_oracle!
      self
    end

    def document
      @metadata.merge("fixtures" => @records)
    end

    def write_oracle!
      FileUtils.mkdir_p(File.dirname(@output))
      tmp = "#{@output}.tmp.#{Process.pid}.#{rand(1_000_000)}"
      File.open(tmp, "w") do |file|
        file.write(JSON.generate(document))
        file.write("\n")
      end
      File.rename(tmp, @output)
    rescue StandardError
      File.delete(tmp) if tmp && File.exist?(tmp)
      raise
    end

    def multipass_fix_expectation(fixture, record)
      ensure_rubocop!
      fallback = record["config_fallback"] == true
      overrides = fallback ? {} : (record["config"] || fixture.config || {})
      all_overrides = fallback ? {} : (record["all_cops"] || fixture.all_cops || {})
      key = [fixture.cop, "multipass", canonical(overrides), canonical(all_overrides), fallback]
      context = @contexts[key] ||= begin
        info = @cop_info.fetch(fixture.cop)
        build_context(fixture.cop, info, overrides, all_overrides, fallback: fallback)
      end

      source = fixture.source
      team = fix_team_for(context)
      passes = 0
      loop do
        ps = processed_source(source, fixture, context)
        unless fixture.cop == "Lint/Syntax" || ps.valid_syntax?
          raise OracleError, "#{fixture.id}: invalid source while applying multi-pass fix"
        end
        team.investigate(ps)
        errors = team.errors
        unless errors.empty?
          raise OracleError, "#{fixture.id}: RuboCop multi-pass fix error: #{errors.first(3).join('; ')}"
        end
        updated = team.updated_source
        break if updated.nil? || updated == source

        source = updated
        passes += 1
        if passes > 20
          raise OracleError, "#{fixture.id}: RuboCop multi-pass fix did not converge after 20 passes"
        end
      end

      final_ps = processed_source(source, fixture, context)
      unless fixture.cop == "Lint/Syntax" || final_ps.valid_syntax?
        raise OracleError, "#{fixture.id}: RuboCop multi-pass fix produced invalid syntax"
      end
      report = context[:team].investigate(final_ps)
      errors = context[:team].errors
      unless errors.empty?
        raise OracleError, "#{fixture.id}: RuboCop final investigation error: #{errors.first(3).join('; ')}"
      end
      {
        "sha256" => Digest::SHA256.hexdigest(source),
        "offenses_count" => report.offenses.reject(&:disabled?).size,
        "passes" => passes
      }
    end

    private

    def report_progress(done, total)
      warn "oracle: #{done}/#{total} fixtures"
    end

    def working_directory
      Paths::GENERATED_DIR
    end

    def ensure_rubocop!
      require "rubocop"
      spec = Gem.loaded_specs["rubocop"]
      raise OracleError, "rubocop gem is not loaded through Bundler" unless spec

      unless spec.version.to_s == Paths::RUBOCOP_VERSION
        raise OracleError, "loaded RuboCop #{spec.version}, expected #{Paths::RUBOCOP_VERSION}"
      end

      expected = File.realpath(Paths::GEM_ROOT)
      actual = File.realpath(spec.full_gem_path)
      unless actual == expected
        raise OracleError, "loaded RuboCop from #{actual}, expected #{expected}"
      end

      RuboCop::ConfigLoader.clear_options
      @registry_global = RuboCop::Cop::Registry.global
      @options = TEAM_OPTIONS.dup
      @fix_options = FIX_TEAM_OPTIONS.dup
    rescue LoadError => e
      raise OracleError, "cannot load pinned RuboCop #{Paths::RUBOCOP_VERSION}: #{e.message}"
    end

    def evaluate(fixture)
      context = context_for(fixture)
      source = fixture.source
      ps = processed_source(source, fixture, context)
      base = {
        "cop" => fixture.cop,
        "kind" => fixture.kind,
        "origin" => fixture.origin,
        "group" => fixture.group,
        "path" => fixture.path,
        "sha256" => fixture.source_sha256
      }
      base["config"] = canonical(fixture.config) unless fixture.config.nil? || fixture.config.empty?
      base["all_cops"] = canonical(fixture.all_cops) unless fixture.all_cops.nil? || fixture.all_cops.empty?
      base["config_fallback"] = true if context[:fallback]

      if fixture.cop != "Lint/Syntax" && !ps.valid_syntax?
        return base.merge(
          "valid" => false,
          "parse_errors" => parse_errors(ps)
        )
      end

      report = context[:team].investigate(ps)
      errors = context[:team].errors
      unless errors.empty?
        return base.merge(
          "valid" => false,
          "error" => errors.first(3).join("\n")
        )
      end

      # Team#investigate exposes locally suppressed offenses with status
      # :disabled/:todo. RuboCop's JSON formatter omits them unless
      # --display-suppressed is requested, so the oracle does too.
      active_offenses = report.offenses.reject(&:disabled?)
      offenses = normalize_offenses(active_offenses)
      record = base.merge(
        "valid" => true,
        "offenses" => offenses
      )
      if active_offenses.any? { |offense| !offense.corrections.empty? }
        fix = evaluate_fix(fixture, context, source, active_offenses)
        record["fix"] = fix if fix
      end
      record["syntax_error"] = true if fixture.cop == "Lint/Syntax" && !ps.valid_syntax?
      record
    rescue StandardError => e
      {
        "cop" => fixture.cop, "kind" => fixture.kind, "origin" => fixture.origin,
        "group" => fixture.group, "path" => fixture.path, "sha256" => fixture.source_sha256,
        "valid" => false, "error" => "#{e.class}: #{e.message}"
      }
    end

    def evaluate_fix(fixture, context, source, original_offenses)
      team = fix_team_for(context)
      ps = processed_source(source, fixture, context)
      team.investigate(ps)
      errors = team.errors
      unless errors.empty?
        return { "error" => errors.first(3).join("\n") }
      end

      fixed_source = team.updated_source
      return nil if fixed_source.nil? || fixed_source == source

      second_ps = processed_source(fixed_source, fixture, context)
      unless second_ps.valid_syntax?
        return {
          "sha256" => Digest::SHA256.hexdigest(fixed_source),
          "second_pass_offenses" => nil,
          "second_pass_valid_syntax" => false,
          "idempotent" => false,
          "safe" => original_offenses.all? { |offense| offense.corrections.empty? || offense.correction_safe }
        }
      end

      report = team.investigate(second_ps)
      second_errors = team.errors
      unless second_errors.empty?
        return {
          "sha256" => Digest::SHA256.hexdigest(fixed_source),
          "second_pass_offenses" => nil,
          "second_pass_valid_syntax" => true,
          "idempotent" => false,
          "safe" => original_offenses.all? { |offense| offense.corrections.empty? || offense.correction_safe },
          "error" => second_errors.first(3).join("\n")
        }
      end

      second_source = team.updated_source
      {
        "sha256" => Digest::SHA256.hexdigest(fixed_source),
        "second_pass_offenses" => report.offenses.reject(&:disabled?).size,
        "second_pass_valid_syntax" => true,
        "idempotent" => (second_source.nil? || second_source == fixed_source),
        "safe" => original_offenses.all? { |offense| offense.corrections.empty? || offense.correction_safe }
      }
    end

    def fix_team_for(context)
      context[:fix_team] ||= begin
        team = RuboCop::Cop::Team.mobilize([context[:klass]], context[:config], @fix_options)
        team.defer_corrections = true
        team
      end
    end

    def processed_source(source, fixture, context)
      ps = RuboCop::ProcessedSource.new(
        source, 3.4, fixture.abs_path,
        parser_engine: context[:config].parser_engine
      )
      ps.config = context[:config]
      ps.registry = context[:registry]
      ps
    end

    def context_for(fixture)
      key = [fixture.cop, canonical(fixture.config), canonical(fixture.all_cops)]
      return @contexts[key] if @contexts.key?(key)

      info = @cop_info.fetch(fixture.cop)
      begin
        @contexts[key] = build_context(fixture.cop, info, fixture.config || {}, fixture.all_cops || {}, fallback: false)
      rescue StandardError => e
        # An odd documentation header must not abort the whole oracle. Re-run
        # with the cop's default config and keep the fallback in metadata.
        warn "oracle: config fallback for #{fixture.cop} (#{fixture.id}): #{e.class}: #{e.message.lines.first.to_s.strip}"
        @contexts[key] = build_context(fixture.cop, info, {}, {}, fallback: true)
      end
    end

    def build_context(cop_name, info, cop_overrides, all_overrides, fallback:)
      hash = {
        "AllCops" => BASE_ALL_COPS.merge(all_overrides),
        cop_name => { "Enabled" => true }.merge(cop_overrides)
      }
      config = RuboCop::ConfigLoader.merge_with_default(
        RuboCop::Config.create(hash, CONFIG_PATH), CONFIG_PATH
      )
      unless config.target_ruby_version == 3.4
        raise OracleError, "#{cop_name}: isolated config target Ruby is #{config.target_ruby_version.inspect}"
      end

      klass = @registry_global.find_by_cop_name(cop_name)
      raise OracleError, "RuboCop does not know cop #{cop_name}" unless klass

      registry = RuboCop::Cop::Registry.new([klass], @options)
      team = RuboCop::Cop::Team.mobilize([klass], config, @options)
      {
        config: config,
        registry: registry,
        team: team,
        fallback: fallback,
        klass: klass
      }
    end

    def normalize_offenses(offenses)
      rows = offenses.map do |offense|
        loc = offense.location
        row = {
          "code" => offense.cop_name,
          "severity" => offense.severity.name.to_s,
          "message" => offense.message,
          "start" => [loc.line, loc.column + 1],
          "end" => [loc.last_line, loc.last_column + 1]
        }
        unless offense.corrections.empty?
          row["corrections"] = offense.corrections.map do |correction|
            range = ::Parser::Source::Range.new(loc.source_buffer, correction.begin_pos, correction.end_pos)
            {
              "start" => [range.line, range.column + 1],
              "end" => [range.last_line, range.last_column + 1],
              "replacement" => correction.replacement
            }
          end
          row["safe"] = offense.correction_safe
        end
        row
      end
      rows.sort_by do |row|
        [row["code"], row["start"][0], row["start"][1], row["end"][0], row["end"][1],
         row["severity"], row["message"]]
      end
    end

    def parse_errors(ps)
      ps.diagnostics.filter_map do |diagnostic|
        next unless %i[error fatal].include?(diagnostic.level)

        location = diagnostic.location
        row = {
          "level" => diagnostic.level.to_s,
          "message" => diagnostic.message
        }
        if location
          row["start"] = [location.line, location.column + 1]
          row["end"] = [location.last_line, location.last_column + 1]
        end
        row
      end
    end

    def canonical(value)
      case value
      when Hash
        value.sort_by { |key, _| key.to_s }.to_h { |key, item| [key, canonical(item)] }
      when Array
        value.map { |item| canonical(item) }
      when Float
        return value if value.finite?

        value.nan? ? ".nan" : (value.positive? ? ".inf" : "-.inf")
      else
        value
      end
    end

    def build_metadata(started, selected_fixtures)
      records = @records.values
      fixture_set = Digest::SHA256.hexdigest(
        JSON.generate(selected_fixtures.map { |fixture| fixture.metadata.merge("id" => fixture.id) })
      )
      {
        "schema" => SCHEMA,
        "generated_utc" => started.iso8601,
        "ruby" => RUBY_DESCRIPTION,
        "rubocop_version" => Paths::RUBOCOP_VERSION,
        "rubocop_path" => relative_to_repo(Paths::GEM_ROOT),
        "target_ruby" => Paths::TARGET_RUBY,
        "corpus_sha256" => corpus.digest,
        "fixture_set_sha256" => fixture_set,
        "filters" => @filters,
        "summary" => {
          "fixtures" => records.size,
          "cops" => records.map { |record| record["cop"] }.uniq.size,
          "valid" => records.count { |record| record["valid"] == true },
          "invalid" => records.count { |record| record["valid"] == false },
          "offenses" => records.sum { |record| Array(record["offenses"]).size },
          "with_fix" => records.count { |record| record.key?("fix") },
          "by_kind" => records.map { |record| record["kind"] }.tally.sort.to_h,
          "by_origin" => records.map { |record| record["origin"] }.tally.sort.to_h
        }
      }
    end

    def relative_to_repo(path)
      base = "#{Paths::REPO_ROOT}/"
      path.start_with?(base) ? path.delete_prefix(base) : path
    end
  end
end
