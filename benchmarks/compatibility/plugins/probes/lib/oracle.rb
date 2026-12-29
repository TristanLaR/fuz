# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "thread"
require "time"
require_relative "../../../probes/lib/oracle"
require_relative "corpus"
require_relative "runtime"

module PluginProbes
  OracleResult = Struct.new(:records, :metadata, :output, keyword_init: true)

  # Extends the core RuboCop API oracle to one locked plugin per worker
  # process. Fixture extraction, isolated per-fixture config merging, offense
  # normalization (code, severity, message, start/end, corrections, safe),
  # multi-pass fix metadata, and the oracle JSON schema are inherited from the
  # shared core probes.
  class PluginOracle < Probes::Oracle
    class << self
      def build(corpus:, fixtures: nil, output: Paths::ORACLE_PATH, filters: nil, progress: false,
                jobs: 4)
        selected = Array(fixtures || corpus.fixtures)
        raise Probes::OracleError, "no fixtures selected" if selected.empty?

        started = Time.now.utc
        departments = selected.map(&:department).uniq.sort
        chunks = {}
        if departments.size <= 1 || jobs <= 1
          departments.each do |department|
            department_fixtures = selected.select { |fixture| fixture.department == department }
            chunks[department] = run_oracle_worker(department, department_fixtures, progress: progress)
          end
        else
          queue = Queue.new
          departments.each { |department| queue << department }
          workers = Array.new([jobs, departments.size].min) do
            Thread.new do
              rows = {}
              loop do
                department = begin
                  queue.pop(true)
                rescue ThreadError
                  break
                end
                department_fixtures = selected.select { |fixture| fixture.department == department }
                rows[department] = run_oracle_worker(department, department_fixtures, progress: progress)
              end
              rows
            end
          end
          workers.each { |worker| chunks.merge!(worker.value) }
        end
        records = {}
        departments.each { |department| records.merge!(chunks.fetch(department).fetch("fixtures")) }
        records = records.sort.to_h
        metadata = build_oracle_metadata(
          corpus: corpus, selected: selected, records: records, filters: filters, started: started
        )
        document = metadata.merge("fixtures" => records)
        write_document!(output, document)
        OracleResult.new(records: records, metadata: metadata, output: File.expand_path(output))
      end

      def load(path = Paths::ORACLE_PATH)
        raise Probes::OracleError, "oracle not found: #{path}" unless File.file?(path)

        doc = JSON.parse(File.read(path))
        Probes::Oracle.validate_oracle_document!(doc, path)
        doc
      rescue JSON::ParserError => e
        raise Probes::OracleError, "invalid oracle JSON #{path}: #{e.message}"
      end

      def multipass_fix_expectation(corpus:, fixture:, record:)
        request = {
          "plugin" => fixture.department,
          "fixture_id" => fixture.id,
          "record" => record
        }
        result = run_worker_request("multipass", request)
        result.fetch("result")
      rescue KeyError => e
        raise Probes::OracleError, "worker returned no multipass result: #{e.message}"
      end

      private

      def run_oracle_worker(department, fixtures, progress:)
        request = { "plugin" => department, "fixture_ids" => fixtures.map(&:id) }
        if progress
          warn "oracle: #{department} (#{fixtures.size} fixtures)"
        end
        run_worker_request("oracle", request)
      end

      def run_worker_request(mode, request)
        work_root = File.join(
          Paths::GENERATED_DIR, "oracle-work", "#{mode}-#{Process.pid}-#{rand(1_000_000)}"
        )
        FileUtils.mkdir_p(work_root)
        request_path = File.join(work_root, "request.json")
        output_path = File.join(work_root, "output.json")
        File.write(request_path, JSON.pretty_generate(request))
        worker = File.join(Paths::LIB_DIR, "oracle_worker.rb")
        command = [
          RbConfig.ruby, worker, "--mode", mode,
          "--request", request_path, "--output", output_path
        ]
        stdout, stderr, status = Open3.capture3(*command)
        unless status.success? && File.file?(output_path)
          detail = [stderr.to_s.strip, stdout.to_s.strip].reject(&:empty?).join("\n")
          raise Probes::OracleError, "plugin oracle worker failed (exit #{status.exitstatus.inspect}): #{detail}"
        end
        JSON.parse(File.read(output_path))
      rescue JSON::ParserError => e
        raise Probes::OracleError, "invalid plugin oracle worker output: #{e.message}"
      ensure
        FileUtils.rm_rf(work_root) if work_root && Dir.exist?(work_root)
      end

      def build_oracle_metadata(corpus:, selected:, records:, filters:, started:)
        values = records.values
        fixture_set = Digest::SHA256.hexdigest(
          JSON.generate(selected.map { |fixture| fixture.metadata.merge("id" => fixture.id) })
        )
        departments = selected.map(&:department).uniq.sort
        {
          "schema" => Probes::Oracle::SCHEMA,
          "generated_utc" => started.iso8601,
          "ruby" => RUBY_DESCRIPTION,
          "rubocop_version" => Paths::RUBOCOP_VERSION,
          "rubocop_path" => Paths.relative_to_repo(Paths::CORE_GEM_PATH),
          "target_ruby" => Paths::TARGET_RUBY,
          "corpus_sha256" => corpus.digest,
          "fixture_set_sha256" => fixture_set,
          "filters" => filters,
          "plugin_manifest" => departments.to_h { |department| [department, Manifest.plugin_metadata(department)] },
          "summary" => {
            "fixtures" => values.size,
            "cops" => values.map { |record| record["cop"] }.uniq.size,
            "valid" => values.count { |record| record["valid"] == true },
            "invalid" => values.count { |record| record["valid"] == false },
            "offenses" => values.sum { |record| Array(record["offenses"]).size },
            "with_fix" => values.count { |record| record.key?("fix") },
            "by_kind" => values.map { |record| record["kind"] }.tally.sort.to_h,
            "by_origin" => values.map { |record| record["origin"] }.tally.sort.to_h
          }
        }
      end

      def write_document!(path, document)
        expanded = File.expand_path(path)
        FileUtils.mkdir_p(File.dirname(expanded))
        tmp = "#{expanded}.tmp.#{Process.pid}.#{rand(1_000_000)}"
        File.open(tmp, "w") do |file|
          file.write(JSON.generate(document))
          file.write("\n")
        end
        File.rename(tmp, expanded)
      rescue StandardError
        File.delete(tmp) if tmp && File.exist?(tmp)
        raise
      end
    end

    def initialize(corpus:, fixtures: nil, output: Paths::ORACLE_PATH, filters: nil, progress: false,
                   plugin_dept: nil)
      super(corpus: corpus, fixtures: fixtures, output: output, filters: filters, progress: progress)
      departments = @selected_ids.map { |id| @fixtures_by_id.fetch(id).department }.uniq
      @plugin_dept = plugin_dept || (departments.size == 1 ? departments.first : nil)
      if @plugin_dept.nil?
        raise Probes::OracleError, "plugin oracle requires fixtures from exactly one plugin department (got #{departments.join(', ')})"
      end
      unless departments.all? { |department| department == @plugin_dept }
        raise Probes::OracleError, "plugin oracle for #{@plugin_dept} received fixtures from #{departments.join(', ')}"
      end
      extra_cops = @selected_ids.map { |id| @fixtures_by_id.fetch(id).cop }.uniq - corpus.cop_names
      unless extra_cops.empty?
        raise Probes::OracleError, "fixtures reference cops missing from plugin corpus: #{extra_cops.join(', ')}"
      end
    end

    def build_metadata(started, selected_fixtures)
      metadata = super
      departments = selected_fixtures.map(&:department).uniq.sort
      metadata["plugin_manifest"] = departments.to_h do |department|
        [department, Manifest.plugin_metadata(department)]
      end
      metadata
    end

    private

    def working_directory
      Paths::GENERATED_DIR
    end

    def ensure_rubocop!
      runtime = Runtime.activate!(@plugin_dept)
      ruby_spec = Gem.loaded_specs["rubocop"]
      unless ruby_spec && ruby_spec.version.to_s == Manifest.rubocop_version
        raise Probes::OracleError, "loaded RuboCop #{ruby_spec&.version}, expected #{Manifest.rubocop_version}"
      end

      expected_names = corpus.cops
                              .select { |cop| cop.department == @plugin_dept }
                              .map(&:name)
                              .sort
      registered = runtime.fetch("registered_cops")
      unless registered == expected_names
        raise Probes::OracleError,
              "#{@plugin_dept} registered #{registered.size} cops, expected #{expected_names.size}: " \
              "#{(registered - expected_names).first(3).inspect} extra, " \
              "#{(expected_names - registered).first(3).inspect} missing"
      end

      @registry_global = RuboCop::Cop::Registry.global
      @options = Probes::Oracle::TEAM_OPTIONS.dup
      @fix_options = Probes::Oracle::FIX_TEAM_OPTIONS.dup
    rescue RuntimeError, ManifestError => e
      raise Probes::OracleError, e.message
    end

    # Isolated config merging is identical to the core oracle, except the
    # config path lives in this probe's own .generated/fixtures directory so
    # plugin Include/Exclude paths resolve against plugin fixtures.
    def build_context(cop_name, info, cop_overrides, all_overrides, fallback:)
      hash = {
        "AllCops" => Probes::Oracle::BASE_ALL_COPS.merge(all_overrides),
        cop_name => { "Enabled" => true }.merge(cop_overrides)
      }
      config = RuboCop::ConfigLoader.merge_with_default(
        RuboCop::Config.create(hash, Paths::CONFIG_PATH), Paths::CONFIG_PATH
      )
      unless config.target_ruby_version == 3.4
        raise Probes::OracleError, "#{cop_name}: isolated config target Ruby is #{config.target_ruby_version.inspect}"
      end

      klass = @registry_global.find_by_cop_name(cop_name)
      raise Probes::OracleError, "RuboCop does not know cop #{cop_name}" unless klass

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
  end
end
