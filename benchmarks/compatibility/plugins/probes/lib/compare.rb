# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "pathname"
require "thread"
require "yaml"
require_relative "../../../probes/lib/compare"
require_relative "corpus"
require_relative "oracle"

module PluginProbes
  # Reuses the core probe contract parser and match/mismatch/unsupported/invalid
  # classification. Paths are redirected to this probe's .generated/ tree and
  # the generated config names the single selected plugin plus the cop.
  class PluginCompare < Probes::Compare
    class << self
      # Isolated generated config: core AllCops defaults + TargetRubyVersion 3.4,
      # exactly the selected plugin, and exactly the selected cop enabled with
      # its documented overrides.
      def config_document(fixture, record)
        document = super
        document["plugins"] = [Manifest.gem_for(fixture.department)]
        document
      end

      def write_config(fixture, record, generated_dir: Paths::GENERATED_DIR)
        super(fixture, record, generated_dir: generated_dir)
      end

      # Keep correction edits and safe flags in expected rows for mismatch
      # samples/reports. Diagnostic matching still uses only code, severity,
      # message, and start/end positions (core diagnostic_signature).
      def normalize_expected_offenses(record)
        rows = Array(record["offenses"]).map do |offense|
          row = {
            "code" => offense.fetch("code"),
            "severity" => offense.fetch("severity"),
            "message" => offense.fetch("message"),
            "start" => offense.fetch("start").dup,
            "end" => offense.fetch("end").dup
          }
          if offense["corrections"].is_a?(Array)
            row["corrections"] = offense["corrections"]
            row["safe"] = offense["safe"]
          end
          row
        end
        rows.sort_by { |row| diagnostic_signature(row) }
      end

      def expected_fix(fixture, record, corpus: nil)
        fix = record["fix"]
        return { "error" => "oracle fix record missing" } unless fix.is_a?(Hash)
        return { "error" => fix["error"].to_s } unless fix["error"].to_s.empty?
        unless fix["sha256"].is_a?(String) && !fix["sha256"].empty?
          return { "error" => "oracle fix record lacks sha256" }
        end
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
          result = PluginOracle.multipass_fix_expectation(corpus: corpus, fixture: fixture, record: record)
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
    end

    def config_mode
      @use_config ? "generated" : "optionless"
    end

    private

    def validate_sweep_bin(path_or_nil)
      env_bin = ENV["SWEEP_BIN"]
      env_bin = nil if env_bin.to_s.empty?
      path = path_or_nil || env_bin || File.join(Paths::REPO_ROOT, "sweep")
      expanded = File.expand_path(path)
      unless File.file?(expanded) && File.executable?(expanded)
        raise Probes::CompareError,
              "Sweep executable not found or not executable: #{expanded} (use --sweep-bin or SWEEP_BIN)"
      end
      File.realpath(expanded)
    rescue Errno::ENOENT
      raise Probes::CompareError, "Sweep executable not found: #{path}"
    end

    def build_environment
      env = ENV.to_h.slice(*Probes::Compare::ENV_KEYS)
      home = File.join(Paths::GENERATED_DIR, "sweep-home")
      env["HOME"] = home
      env["XDG_CONFIG_HOME"] = File.join(home, "config")
      env["XDG_CACHE_HOME"] = File.join(home, "cache")
      [env["XDG_CONFIG_HOME"], env["XDG_CACHE_HOME"]].each { |path| FileUtils.mkdir_p(path) }
      env
    end

    def run_one(fixture, record)
      config_rel = @use_config ? @config_rel_by_fixture.fetch(fixture.id) : nil
      command = self.class.check_command(@sweep_bin, record.fetch("cop"), record.fetch("path"), config_rel: config_rel)
      begin
        stdout, stderr, status = Open3.capture3(
          @env, *command, chdir: Paths::GENERATED_DIR, unsetenv_others: true
        )
      rescue Errno::ENOENT => e
        parsed = { "ok" => false, "status" => nil, "stderr" => e.message, "diagnostics" => [],
                   "error" => "cannot execute Sweep: #{e.message}" }
        row = self.class.classify(record.merge("id" => fixture.id), parsed)
        row["config"] = config_rel if config_rel
        return row
      rescue StandardError => e
        parsed = { "ok" => false, "status" => nil, "stderr" => "", "diagnostics" => [],
                   "error" => "#{e.class}: #{e.message}" }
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

    def run_fix_one(fixture, record, run_root, expected)
      fix_flag = record.dig("fix", "safe") == true ? "--fix" : "-A"
      config_rel = @use_config ? @config_rel_by_fixture.fetch(fixture.id) : nil
      original_abs = fixture.abs_path(Paths::GENERATED_DIR)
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
                     Pathname.new(File.join(Paths::GENERATED_DIR, config_rel))
                             .relative_path_from(Pathname.new(work_root)).to_s
                   end
      command = self.class.check_command(
        @sweep_bin, record.fetch("cop"), copy_rel, config_rel: config_arg, fix_flag: fix_flag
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
            "error" => "cannot execute Sweep: #{e.message}"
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

    def source_excerpt(relative_path)
      path = File.join(Paths::GENERATED_DIR, relative_path)
      return nil unless File.file?(path)

      self.class.source_excerpt_from(File.binread(path))
    end
  end
end
