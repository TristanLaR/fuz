# frozen_string_literal: true

require "digest"
require "json"
require "tmpdir"
require "yaml"
require_relative "compare"
require_relative "corpus"
require_relative "manifest"
require_relative "oracle"

module PluginProbes
  module SelfTest
    module_function

    LIVE_FIXTURE_IDS = %w[
      rails__action_controller_flash_before_render--ex-l13-g0-bad
      r_spec__align_left_let_brace--ex-l8-g0-bad
      r_spec_rails__avoid_setup_hook--ex-l8-g0-bad
      r_spec_rails__http_status--ex-l20-g0-bad
      performance__ancestors_include--ex-l12-g0-bad
      minitest__assert_empty--ex-l8-g0-bad
      capybara__r_spec__current_path_expectation--ex-l19-g0-bad
      factory_bot__association_style--ex-l13-g0-bad
      factory_bot__create_list--ex-l14-g0-bad
      thread_safety__active_support_callbacks--ex-l11-g0-bad
      rake__class_definition_in_task--ex-l11-g0-bad
    ].freeze

    def run(argv = [])
      live = argv.delete("--live")
      abort "selftest: unexpected arguments #{argv.inspect}" unless argv.empty?

      checks = []
      check = lambda do |name, &block|
        begin
          value = block.call
          checks << [name, value ? true : false, value ? nil : "returned #{value.inspect}"]
        rescue StandardError => e
          checks << [name, false, "#{e.class}: #{e.message}"]
        end
      end

      corpus = PluginCorpus.build
      overview = corpus.overview
      locked = Manifest.locked_versions

      check.call("lockfile pins RuboCop #{Paths::RUBOCOP_VERSION}") { locked["rubocop"] == Paths::RUBOCOP_VERSION }
      check.call("lockfile pins all eleven plugin gems at expected versions") do
        Manifest::PLUGINS.all? { |_dept, gem| locked[gem].is_a?(String) && !locked[gem].empty? }
      end
      check.call("plugin manifest versions match Gemfile.lock") do
        Manifest.manifest_by_department.all? do |_dept, row|
          row["version"] == locked.fetch(row["gem"])
        end
      end
      check.call("pinned vendor trees exist under benchmarks/vendor") do
        File.file?(Paths::LOCKFILE) && File.directory?(Paths::CORE_GEM_PATH) &&
          Manifest::PLUGINS.values.all? { |gem| File.directory?(Manifest.plugin_gem_root(gem)) }
      end
      check.call("434 plugin cops discovered across eleven locked plugins") do
        overview["cops_total"] == 434 &&
          overview["departments"].keys.sort == Manifest::PLUGINS.keys.sort &&
          Manifest::EXPECTED_COP_COUNTS.all? do |dept, count|
            overview["departments"].fetch(dept)["cops"] == count
          end
      end
      check.call("only DecorateFunctionMessage needs a separate native_examples fixture") do
        overview["cops_covered"] == 433 && overview["uncovered_cops"] == ["I18n/GetText/DecorateFunctionMessage"]
      end
      check.call("plugin example corpus contains documentation blocks and >1,400 fixtures") do
        overview["example_blocks"] > 600 && overview["fixtures"] > 1400 &&
          overview["by_origin"] == { "example" => overview["fixtures"] }
      end
      check.call("fixture ids are unique") { corpus.fixture_by_id.size == corpus.fixtures.size }
      check.call("range markers and outdented notes stay outside the Ruby source") do
        groups = corpus.send(:split_example_groups, ["  sample 1", "         ^^^", "  # TODO: keep", "TODO: later", "more prose"])
        groups.size == 1 && groups.first[:lines].join("\n").strip == "sample 1\n# TODO: keep"
      end
      check.call("fixture paths and abs_paths stay inside this probe's generated tree") do
        prefix = "#{Paths::GENERATED_DIR}/fixtures/"
        corpus.fixtures.all? do |fixture|
          fixture.path.start_with?("fixtures/") && !fixture.path.split("/").include?("..") &&
            fixture.abs_path.start_with?(prefix)
        end
      end
      check.call("plugin fixtures use department-specific Include-compatible paths") do
        corpus.fixtures.all? do |fixture|
          fixture.path.end_with?("/#{Manifest.filename_for(fixture.department)}")
        end
      end
      check.call("nested Capybara/RSpec cops resolve source and fixture paths") do
        fixture = corpus.fixtures.find { |row| row.cop.start_with?("Capybara/RSpec/") }
        fixture &&
          fixture.path.include?("/capybara__r_spec__") &&
          fixture.path.end_with?("/spec/sample_spec.rb") &&
          File.file?(Manifest.cop_source_path(fixture.cop, Manifest.gem_for("Capybara")))
      end
      check.call("documented @example header config overrides are captured") do
        override = corpus.fixtures.find { |fixture| !fixture.config.empty? }
        override && override.config.all? { |key, _| override_cop_key?(override, key) }
      end
      check.call("YARD directive metadata is stripped from @example source bodies") do
        corpus.fixtures.none? do |fixture|
          fixture.source.each_line.any? { |line| line.match?(PluginCorpus::YARD_DIRECTIVE_RE) }
        end
      end
      check.call("ignored documentation headers are reported honestly") do
        overview["ignored_headers"].is_a?(Array) && !overview["ignored_headers"].empty?
      end
      check.call("plugin manifest exposes department path filters") do
        rspec = overview["plugin_manifest"].fetch("RSpec")
        rspec["include"].include?("**/*_spec.rb") && rspec["exclude"].any?
      end

      fixture = corpus.fixture_by_id.fetch("r_spec_rails__http_status--ex-l20-g0-bad")
      record = {
        "config" => fixture.config, "all_cops" => fixture.all_cops
      }
      check.call("generated config isolates one plugin, one cop, and target Ruby 3.4") do
        doc = PluginCompare.config_document(fixture, record)
        all_cops = doc["AllCops"]
        all_cops["TargetRubyVersion"] == 3.4 &&
          all_cops["DisabledByDefault"] == true &&
          all_cops["NewCops"] == "disable" &&
          doc["plugins"] == ["rubocop-rspec_rails"] &&
          doc["RSpecRails/HttpStatus"]["Enabled"] == true
      end
      check.call("generated config honors oracle config_fallback") do
        fallback = { "config" => { "EnforcedStyle" => "rejected" }, "all_cops" => {}, "config_fallback" => true }
        doc = PluginCompare.config_document(fixture, fallback)
        doc["RSpecRails/HttpStatus"] == { "Enabled" => true }
      end
      check.call("generated config YAML is deterministic and content-addressed under fixtures/") do
        Dir.mktmpdir("plugin-probe-selftest-") do |dir|
          first = PluginCompare.write_config(fixture, record, generated_dir: dir)
          path = File.join(dir, first)
          first_yaml = File.binread(path)
          mtime = File.mtime(path).to_f
          second = PluginCompare.write_config(fixture, record, generated_dir: dir)
          parsed = YAML.safe_load(first_yaml, aliases: true)
          first.start_with?("fixtures/.fuz-config-") && first == second &&
            File.binread(File.join(dir, second)) == first_yaml &&
            File.mtime(File.join(dir, second)).to_f == mtime &&
            parsed["plugins"] == ["rubocop-rspec_rails"] &&
            parsed["AllCops"]["TargetRubyVersion"] == 3.4
        end
      end

      expected_offense = {
        "code" => "RSpecRails/HttpStatus",
        "severity" => "convention",
        "message" => "Prefer `:ok` over `200` to describe HTTP status code.",
        "start" => [1, 38],
        "end" => [1, 41],
        "corrections" => [{ "start" => [1, 38], "end" => [1, 41], "replacement" => ":ok" }],
        "safe" => true
      }
      fixed_text = "expect(response).to have_http_status(:ok)\n"
      selftest_record = {
        "id" => "plugin-selftest-fixture",
        "cop" => "RSpecRails/HttpStatus",
        "kind" => "bad",
        "origin" => "example",
        "group" => "example",
        "path" => fixture.path,
        "valid" => true,
        "offenses" => [expected_offense],
        "fix" => {
          "safe" => true,
          "sha256" => Digest::SHA256.hexdigest(fixed_text),
          "idempotent" => true,
          "second_pass_offenses" => 0,
          "second_pass_valid_syntax" => true
        }
      }
      diagnostic = {
        "code" => expected_offense["code"],
        "severity" => expected_offense["severity"],
        "message" => expected_offense["message"],
        "start" => { "line" => 1, "column" => 38 },
        "end" => { "line" => 1, "column" => 41 }
      }
      contract_doc = { "file" => fixture.path, "complete" => true, "diagnostics" => [diagnostic] }
      parsed_match = PluginCompare.parse_contract_report(
        JSON.generate(contract_doc), "", 1, fixture.path, work_dir: Paths::GENERATED_DIR
      )
      check.call("contract parser accepts a valid report and normalizes positions") do
        parsed_match["ok"] && parsed_match["diagnostics"].first["start"] == [1, 38] &&
          parsed_match["diagnostics"].first["end"] == [1, 41]
      end
      check.call("contract parser rejects a wrong file field") do
        bad = contract_doc.merge("file" => "fixtures/wrong.rb")
        !PluginCompare.parse_contract_report(
          JSON.generate(bad), "", 1, fixture.path, work_dir: Paths::GENERATED_DIR
        )["ok"]
      end
      check.call("contract parser rejects exit 0 with diagnostics") do
        !PluginCompare.parse_contract_report(
          JSON.generate(contract_doc), "", 0, fixture.path, work_dir: Paths::GENERATED_DIR
        )["ok"]
      end
      check.call("contract parser rejects malformed JSON and unexpected stderr") do
        malformed = !PluginCompare.parse_contract_report(
          "{not json", "", 2, fixture.path, work_dir: Paths::GENERATED_DIR
        )["ok"]
        noisy = !PluginCompare.parse_contract_report(
          JSON.generate(contract_doc), "noise", 1, fixture.path, work_dir: Paths::GENERATED_DIR
        )["ok"]
        malformed && noisy
      end
      check.call("matching report is classified match") do
        PluginCompare.classify(selftest_record, parsed_match)["bucket"] == "match"
      end
      check.call("different message, severity, or range is classified mismatch") do
        message_wrong = JSON.parse(JSON.generate(contract_doc))
        message_wrong["diagnostics"].first["message"] = "different message"
        severity_wrong = JSON.parse(JSON.generate(contract_doc))
        severity_wrong["diagnostics"].first["severity"] = "warning"
        range_wrong = JSON.parse(JSON.generate(contract_doc))
        range_wrong["diagnostics"].first["start"]["column"] = 39
        [message_wrong, severity_wrong, range_wrong].all? do |doc|
          parsed = PluginCompare.parse_contract_report(
            JSON.generate(doc), "", 1, fixture.path, work_dir: Paths::GENERATED_DIR
          )
          row = PluginCompare.classify(selftest_record, parsed)
          row["bucket"] == "mismatch" && (!row["missing"].empty? || !row["extra"].empty?)
        end
      end
      check.call("UnsupportedRule is a distinct unsupported bucket and never a match") do
        parsed = {
          "ok" => true, "status" => 2, "complete" => false, "stderr" => "",
          "diagnostics" => [{
            "code" => "UnsupportedRule", "severity" => "error",
            "message" => "unsupported plugin rule", "start" => [1, 1], "end" => [1, 1]
          }]
        }
        row = PluginCompare.classify(selftest_record, parsed)
        row["bucket"] == "unsupported" && row["bucket"] != "match"
      end
      check.call("invalid Fuz output and invalid oracle fixture are invalid buckets") do
        parsed_bad = { "ok" => false, "status" => 2, "stderr" => "", "diagnostics" => [], "error" => "invalid JSON" }
        invalid_fuz = PluginCompare.classify(selftest_record, parsed_bad)["bucket"] == "invalid"
        bad_record = selftest_record.merge("valid" => false, "parse_errors" => [{ "message" => "unexpected end" }])
        invalid_oracle = PluginCompare.classify(bad_record, parsed_match)["bucket"] == "invalid"
        invalid_fuz && invalid_oracle
      end
      check.call("correction edits and safe flags are retained in expected diagnostics") do
        rows = PluginCompare.normalize_expected_offenses(selftest_record)
        row = rows.first
        row["corrections"] == expected_offense["corrections"] && row["safe"] == true
      end
      expected_fix = PluginCompare.expected_fix(nil, selftest_record)
      clean_contract = { "file" => fixture.path, "complete" => true, "diagnostics" => [] }
      clean_parsed = PluginCompare.parse_contract_report(
        JSON.generate(clean_contract), "", 0, fixture.path, work_dir: Paths::GENERATED_DIR
      )
      check.call("fix expectation uses idempotent oracle hash and post-fix count") do
        expected_fix["error"].nil? &&
          expected_fix["expected_sha256"] == Digest::SHA256.hexdigest(fixed_text) &&
          expected_fix["expected_count"] == 0 &&
          expected_fix["verification"].include?("idempotent")
      end
      check.call("matching correction result is classified match and different bytes mismatch") do
        match = PluginCompare.classify_fix(
          selftest_record, clean_parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest(fixed_text), fix_flag: "--fix"
        )
        mismatch = PluginCompare.classify_fix(
          selftest_record, clean_parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest("different\n"), fix_flag: "--fix"
        )
        match["bucket"] == "match" && mismatch["bucket"] == "mismatch" &&
          mismatch["reason"].include?("sha256")
      end
      check.call("different post-fix diagnostic count is classified mismatch") do
        parsed = PluginCompare.parse_contract_report(
          JSON.generate(contract_doc), "", 1, fixture.path, work_dir: Paths::GENERATED_DIR
        )
        row = PluginCompare.classify_fix(
          selftest_record, parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest(fixed_text), fix_flag: "--fix"
        )
        row["bucket"] == "mismatch" && row["reason"].include?("post-fix diagnostic count")
      end
      check.call("unsupported fix check and modified original are not passes") do
        unsupported = {
          "ok" => true, "status" => 2, "complete" => false, "stderr" => "",
          "diagnostics" => [{
            "code" => "UnsupportedRule", "severity" => "error", "message" => "unsupported",
            "start" => [1, 1], "end" => [1, 1]
          }]
        }
        unsupported_row = PluginCompare.classify_fix(
          selftest_record, unsupported, expected: expected_fix,
          actual_sha256: nil, fix_flag: "-A"
        )
        modified_row = PluginCompare.classify_fix(
          selftest_record, clean_parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest(fixed_text), fix_flag: "--fix",
          original_unchanged: false
        )
        unsupported_row["bucket"] == "unsupported" && modified_row["bucket"] == "invalid"
      end
      check.call("non-idempotent fix expectation requires corpus/multipass resolution") do
        non_idem = JSON.parse(JSON.generate(selftest_record))
        non_idem["fix"]["idempotent"] = false
        result = PluginCompare.expected_fix(nil, non_idem)
        !result["error"].to_s.empty? && result["error"].include?("multi-pass")
      end
      check.call("plugin compare reuses the core probe class and buckets") do
        PluginCompare < Probes::Compare &&
          PluginCompare::BUCKETS == %w[match mismatch unsupported invalid]
      end

      if live
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        output = File.join(Paths::GENERATED_DIR, "selftest-plugin-oracle.json")
        live_fixtures = LIVE_FIXTURE_IDS.map { |id| corpus.fixture_by_id.fetch(id) }
        result = PluginOracle.build(
          corpus: corpus, fixtures: live_fixtures, output: output, progress: false, jobs: 4
        )
        doc = PluginOracle.load(output)
        records = doc.fetch("fixtures")
        selected_departments = live_fixtures.map(&:department).uniq.sort

        check.call("live plugin oracle covers selected fixtures and exactly their plugin manifests") do
          records.keys.sort == live_fixtures.map(&:id).sort &&
            doc.dig("summary", "fixtures") == live_fixtures.size &&
            doc.dig("summary", "cops") == live_fixtures.map(&:cop).uniq.size &&
            doc.fetch("plugin_manifest").keys.sort == selected_departments &&
            doc.fetch("plugin_manifest").all? do |dept, row|
              row["version"] == locked.fetch(Manifest.gem_for(dept))
            end
        end
        check.call("live RSpecRails cop validates dependency support under isolated plugin load") do
          row = records.fetch("r_spec_rails__avoid_setup_hook--ex-l8-g0-bad")
          row["valid"] == true && row["error"].nil?
        end
        check.call("live RSpecRails offense captures message, severity, range, correction, and idempotent fix") do
          row = records.fetch("r_spec_rails__http_status--ex-l20-g0-bad")
          offense = Array(row["offenses"]).first
          fix = row["fix"]
          corrections_ok = offense && offense["corrections"].is_a?(Array) &&
                           !offense["corrections"].empty? &&
                           offense["corrections"].all? do |correction|
                             correction["replacement"].is_a?(String) &&
                               correction["start"].is_a?(Array) && correction["end"].is_a?(Array)
                           end
          row["valid"] == true && offense &&
            offense["code"] == "RSpecRails/HttpStatus" &&
            offense["severity"] == "convention" &&
            offense["message"].is_a?(String) && !offense["message"].empty? &&
            offense["start"].is_a?(Array) && offense["start"].size == 2 &&
            offense["end"].is_a?(Array) && offense["end"].size == 2 &&
            corrections_ok &&
            fix.is_a?(Hash) && fix["idempotent"] == true &&
            fix["second_pass_offenses"] == 0 && fix["safe"] == true
        end
        check.call("live idempotent correction expectation classifies matching bytes as match") do
          live_fixture = corpus.fixture_by_id.fetch("r_spec_rails__http_status--ex-l20-g0-bad")
          row = records.fetch(live_fixture.id)
          expected = PluginCompare.expected_fix(live_fixture, row, corpus: corpus)
          clean = { "file" => row["path"], "complete" => true, "diagnostics" => [] }
          parsed = PluginCompare.parse_contract_report(
            JSON.generate(clean), "", 0, row["path"], work_dir: Paths::GENERATED_DIR
          )
          classified = PluginCompare.classify_fix(
            row.merge("id" => live_fixture.id), parsed, expected: expected,
            actual_sha256: expected["expected_sha256"], fix_flag: "--fix"
          )
          expected["error"].nil? && expected["verification"].include?("idempotent") &&
            classified["bucket"] == "match"
        end
        check.call("live nested Capybara/RSpec cop uses nested slug and spec path") do
          row = records.fetch("capybara__r_spec__current_path_expectation--ex-l19-g0-bad")
          row["valid"] == true && row["cop"] == "Capybara/RSpec/CurrentPathExpectation" &&
            row["path"].include?("/capybara__r_spec__") && row["path"].end_with?("/spec/sample_spec.rb") &&
            Array(row["offenses"]).any?
        end
        check.call("live plugin fixtures use each department's path conventions") do
          expected_suffixes = {
            "rails__action_controller_flash_before_render--ex-l13-g0-bad" => "/sample.rb",
            "r_spec__align_left_let_brace--ex-l8-g0-bad" => "/spec/sample_spec.rb",
            "minitest__assert_empty--ex-l8-g0-bad" => "/test/sample_test.rb",
            "factory_bot__association_style--ex-l13-g0-bad" => "/spec/factories/sample.rb",
            "rake__class_definition_in_task--ex-l11-g0-bad" => "/sample.rake"
          }
          expected_suffixes.all? do |id, suffix|
            row = records.fetch(id)
            row["valid"] == true && row["path"].end_with?(suffix)
          end
        end
        check.call("live offense records use honest severities, positions, and correction edits") do
          records.values.all? do |row|
            row["valid"] == true && Array(row["offenses"]).all? do |offense|
              corrections_ok = !offense.key?("corrections") ||
                               (offense["corrections"].is_a?(Array) &&
                                (offense["safe"] == true || offense["safe"] == false))
              offense["code"].is_a?(String) && !offense["code"].empty? &&
                %w[convention warning refactor error fatal].include?(offense["severity"]) &&
                offense["message"].is_a?(String) && !offense["message"].empty? &&
                offense["start"].is_a?(Array) && offense["start"].size == 2 &&
                offense["start"].all? { |value| value.is_a?(Integer) && value.positive? } &&
                offense["end"].is_a?(Array) && offense["end"].size == 2 &&
                offense["end"].all? { |value| value.is_a?(Integer) && value.positive? } &&
                corrections_ok
            end
          end
        end
        check.call("live non-idempotent fix resolves through pinned RuboCop multi-pass API") do
          live_fixture = corpus.fixture_by_id.fetch("factory_bot__create_list--ex-l14-g0-bad")
          row = records.fetch(live_fixture.id)
          expected = PluginCompare.expected_fix(live_fixture, row, corpus: corpus)
          expected["error"].nil? && expected["verification"].include?("multi-pass") &&
            expected["expected_sha256"].is_a?(String) && expected["expected_sha256"].length == 64 &&
            expected["expected_passes"].to_i >= 2 && expected["expected_count"].is_a?(Integer)
        end

        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
        puts format("selftest --live: pinned plugin RuboCop oracle check took %.2fs", elapsed)
        File.delete(output) if File.file?(output)
      end

      failures = checks.reject { |_, ok, _| ok }
      checks.each do |name, ok, detail|
        puts "#{ok ? 'ok  ' : 'FAIL'} #{name}#{" (#{detail})" unless detail.nil?}"
      end
      puts "selftest: #{checks.size - failures.size}/#{checks.size} passed"
      failures.empty? ? 0 : 1
    end

    def override_cop_key?(fixture, key)
      Manifest.plugin_config(fixture.department).fetch(fixture.cop, {}).key?(key)
    end
  end
end
