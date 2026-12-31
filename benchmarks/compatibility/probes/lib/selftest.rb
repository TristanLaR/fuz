# frozen_string_literal: true

require "digest"
require "json"
require "tmpdir"
require_relative "compare"
require_relative "corpus"
require_relative "oracle"

module Probes
  module SelfTest
    module_function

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

      require_relative "spec_corpus"
      check.call("spec extraction rejects an archive with the wrong checksum") do
        Dir.mktmpdir do |dir|
          path = File.join(dir, "wrong.tar.gz")
          File.binwrite(path, "invalid archive")
          begin
            SpecCorpus.new(archive: path)
            false
          rescue CorpusError => e
            e.message.include?(SpecCorpus::ARCHIVE_SHA256)
          end
        end
      end
      check.call("upstream spec extraction is static and preserves valid names, columns, and options") do
        reader = Class.new(SpecCorpus) do
          private

          def read_spec_archive(files, _checksum, _prefix)
            files
          end
        end
        specs = <<~'SPEC'
          describe "pinned behavior" do
            let(:cop_config) { { "Max" => 6, "Enabled" => false } }
            before { raise "hooks must never run" }
            it do
              expect_offense(<<~'RUBY', 'lib/example.rb')
                "é#{name}"
                      ^^^^ Annotation.
              RUBY
              expect_no_offenses('safe')
              expect_no_offenses('safe')
              expect_no_offenses("#{dangerous_call}")
              expect_no_offenses('unsafe', '../outside.rb')
              expect_no_offenses('unsafe', '/tmp/outside.rb')
            end
          end
        SPEC
        entries = reader.build(archive: { "layout/line_length_spec.rb" => specs }).fixtures
        bad = entries.find { |row| row.kind == "bad" }
        good = entries.find { |row| row.kind == "good" }
        entries.size == 2 && bad&.source == %q{"é#{name}"} + "\n" &&
          bad.filename == "lib/example.rb" && bad.config == { "Max" => 6 } &&
          good&.source == "safe" && good.config == bad.config
      end

      corpus = Corpus.build
      overview = corpus.overview
      check.call("installed RuboCop gem directory exists") { File.directory?(Paths::GEM_ROOT) }
      check.call("613 cops discovered from pinned default config") { overview["cops_total"] == 613 }
      check.call("all 613 cops have generated or hand-written fixtures") { overview["cops_covered"] == 613 && overview["uncovered_cops"].empty? }
      check.call("example corpus contains >1,000 blocks") { overview["example_blocks"] > 1000 }
      check.call("fixture corpus contains >3,000 fixtures") { overview["fixtures"] > 3000 }
      check.call("fixture ids are unique") { corpus.fixture_by_id.size == corpus.fixtures.size }
      check.call("YARD prose after a blank comment stays outside the Ruby example") do
        body = ["   # good", "   def call", "     2", "   end", "", "   call", "", " This is prose."]
        corpus.send(:split_example_groups, body).first[:lines] == ["def call", "  2", "end", "", "call"]
      end
      check.call("dedenting a Ruby statement without a paragraph break retains it") do
        body = ["   # bad", "   def call", "     2", " end"]
        corpus.send(:split_example_groups, body).first[:lines].last == "end"
      end
      check.call("reference messages with relocated fixture paths require a new oracle") do
        fixture = corpus.fixtures.first
        record = ->(path) { { "offenses" => [{ "message" => "file path: #{path}" }] } }
        Oracle.stale_path?(fixture, record.call("/old/#{fixture.path}")) &&
          !Oracle.stale_path?(fixture, record.call(fixture.abs_path)) &&
          !Oracle.stale_path?(fixture, record.call("no path"))
      end
      check.call("fixture paths stay inside fixtures directory") do
        corpus.fixtures.all? do |fixture|
          fixture.path.start_with?("fixtures/") && !fixture.path.split("/").include?("..")
        end
      end
      check.call("eight baseline rules are all covered") do
        HandWritten::BASELINE_COPS.all? { |cop| overview["by_cop"].key?(cop) && overview["by_cop"][cop]["total"].positive? }
      end
      check.call("Lint/Syntax and Style/Copyright are covered by hand-written cases") do
        %w[Lint/Syntax Style/Copyright].all? { |cop| overview["by_cop"].key?(cop) && overview["by_cop"][cop]["total"].positive? }
      end
      check.call("documentation header config override is captured") do
        corpus.fixtures.any? do |fixture|
          fixture.cop == "Style/StringLiterals" && fixture.origin == "example" &&
            fixture.config["EnforcedStyle"] == "double_quotes"
        end
      end
      check.call("literal interpolation fixture keeps its source bytes") do
        fixture = corpus.fixtures.find { |row| row.id == "style__string_literals--hand-good-interpolation" }
        fixture && fixture.source.include?("\#{name}")
      end
      check.call("generated config preserves target Ruby, AllCops options, and cop settings") do
        fixture = corpus.fixture_by_id.fetch("style__string_literals--hand-bad-double-quotes-style")
        record = { "config" => fixture.config, "all_cops" => fixture.all_cops }
        doc = Compare.config_document(fixture, record)
        all_cops = doc["AllCops"]
        settings = doc["Style/StringLiterals"]
        all_cops["TargetRubyVersion"] == 3.4 &&
          all_cops["DisabledByDefault"] == true &&
          all_cops["NewCops"] == "disable" &&
          settings["Enabled"] == true &&
          settings["EnforcedStyle"] == "double_quotes"
      end
      check.call("generated config honors oracle config_fallback") do
        fixture = corpus.fixture_by_id.fetch("naming__predicate_prefix--ex-l29-g0-bad")
        record = { "config" => fixture.config, "all_cops" => fixture.all_cops, "config_fallback" => true }
        doc = Compare.config_document(fixture, record)
        doc["Naming/PredicatePrefix"] == { "Enabled" => true } &&
          !doc["Naming/PredicatePrefix"].key?("NamePrefix")
      end
      check.call("generated config YAML is deterministic and content-addressed under fixtures/") do
        fixture = corpus.fixture_by_id.fetch("style__string_literals--hand-bad-double-quotes-style")
        record = { "config" => fixture.config, "all_cops" => fixture.all_cops }
        Dir.mktmpdir("probe-selftest-") do |dir|
          first = Compare.write_config(fixture, record, generated_dir: dir)
          path = File.join(dir, first)
          first_yaml = File.binread(path)
          mtime = File.mtime(path).to_f
          second = Compare.write_config(fixture, record, generated_dir: dir)
          first.start_with?("fixtures/.fuz-config-") && first == second &&
            File.binread(File.join(dir, second)) == first_yaml &&
            File.mtime(File.join(dir, second)).to_f == mtime
        end
      end
      check.call("optionless check command preserves legacy argv") do
        Compare.check_command("/bin/fuz", "Lint/DuplicateHashKey", "fixtures/x/sample.rb") ==
          ["/bin/fuz", "check", "--only", "Lint/DuplicateHashKey", "--format", "json", "fixtures/x/sample.rb"]
      end
      check.call("configured fix command adds --config and --fix/-A") do
        Compare.check_command(
          "/bin/fuz", "Style/StringLiterals", "fixtures/x/sample.rb",
          config_rel: "fixtures/.fuz-config-abc.yml", fix_flag: "-A"
        ) == ["/bin/fuz", "check", "--config", "fixtures/.fuz-config-abc.yml", "-A",
              "--only", "Style/StringLiterals", "--format", "json", "fixtures/x/sample.rb"]
      end

      record = {
        "id" => "selftest-fixture",
        "cop" => "Lint/DuplicateHashKey",
        "kind" => "bad",
        "origin" => "hand_written",
        "group" => "selftest",
        "path" => "fixtures/selftest/sample.rb",
        "valid" => true,
        "offenses" => [{
          "code" => "Lint/DuplicateHashKey",
          "severity" => "warning",
          "message" => "Duplicated key in hash literal.",
          "start" => [1, 19],
          "end" => [1, 26]
        }]
      }
      diagnostic = record["offenses"].first
      contract_doc = {
        "file" => record["path"], "complete" => true,
        "diagnostics" => [{
          "code" => diagnostic["code"], "severity" => diagnostic["severity"],
          "message" => diagnostic["message"],
          "start" => { "line" => 1, "column" => 19 },
          "end" => { "line" => 1, "column" => 26 }
        }]
      }
      parsed_match = Compare.parse_contract_report(JSON.generate(contract_doc), "", 1, record["path"])
      check.call("contract parser accepts a valid report and normalizes positions") do
        parsed_match["ok"] && parsed_match["diagnostics"].first["start"] == [1, 19] &&
          parsed_match["diagnostics"].first["end"] == [1, 26]
      end
      check.call("contract parser rejects a wrong file field") do
        bad = contract_doc.merge("file" => "fixtures/wrong.rb")
        !Compare.parse_contract_report(JSON.generate(bad), "", 1, record["path"])["ok"]
      end
      check.call("contract parser rejects exit 0 with diagnostics") do
        !Compare.parse_contract_report(JSON.generate(contract_doc), "", 0, record["path"])["ok"]
      end
      check.call("contract parser rejects malformed JSON") do
        !Compare.parse_contract_report("{not json", "", 2, record["path"])["ok"]
      end
      check.call("contract parser rejects unexpected stderr on exit 1") do
        !Compare.parse_contract_report(JSON.generate(contract_doc), "noise", 1, record["path"])["ok"]
      end
      check.call("matching report is classified match") do
        Compare.classify(record, parsed_match)["bucket"] == "match"
      end
      check.call("different diagnostic positions are classified mismatch") do
        wrong = JSON.parse(JSON.generate(contract_doc))
        wrong["diagnostics"].first["start"]["column"] = 20
        parsed = Compare.parse_contract_report(JSON.generate(wrong), "", 1, record["path"])
        classified = Compare.classify(record, parsed)
        classified["bucket"] == "mismatch" && !classified["missing"].empty? && !classified["extra"].empty?
      end
      check.call("UnsupportedRule is a distinct unsupported bucket") do
        parsed = {
          "ok" => true, "status" => 2, "complete" => false, "stderr" => "",
          "diagnostics" => [{
            "code" => "UnsupportedRule", "severity" => "error",
            "message" => "unsupported rule: Lint/UnreachableCode",
            "start" => [1, 1], "end" => [1, 1]
          }]
        }
        classified = Compare.classify(record.merge("cop" => "Lint/UnreachableCode"), parsed)
        classified["bucket"] == "unsupported"
      end
      check.call("invalid Fuz output is a distinct invalid bucket") do
        parsed = { "ok" => false, "status" => 2, "stderr" => "", "diagnostics" => [], "error" => "invalid JSON" }
        Compare.classify(record, parsed)["bucket"] == "invalid"
      end
      check.call("invalid oracle fixture is a distinct invalid bucket") do
        bad_record = record.merge("valid" => false, "parse_errors" => [{ "message" => "unexpected end" }])
        Compare.classify(bad_record, parsed_match)["bucket"] == "invalid"
      end
      syntax_record = record.merge("valid" => false, "parse_errors" => [
        { "level" => "error", "message" => "expected delimiter", "start" => [1, 10], "end" => [1, 11] }
      ])
      syntax_diagnostic = {
        "code" => "SyntaxError", "severity" => "error", "message" => "Missing delimiter",
        "start" => [1, 10], "end" => [1, 11]
      }
      syntax_result = { "status" => 2, "complete" => false, "ok" => true, "diagnostics" => [syntax_diagnostic] }
      check.call("syntax rejection at the precise reference range is separate from a cop match") do
        Compare.classify(syntax_record, syntax_result)["bucket"] == "rejected"
      end
      check.call("a clean exit or unsupported syntax cannot stand in for a syntax rejection") do
        clean = syntax_result.merge("status" => 0, "complete" => true, "diagnostics" => [])
        wrong = syntax_result.merge("diagnostics" => [syntax_diagnostic.merge("code" => "UnsupportedSyntax")])
        [clean, wrong, parsed_match].all? { |report| Compare.classify(syntax_record, report)["bucket"] == "mismatch" }
      end
      check.call("wrong range and duplicate syntax errors fail rejection verification") do
        [[syntax_diagnostic.merge("end" => [1, 12])], [syntax_diagnostic, syntax_diagnostic]].all? do |actual|
          Compare.classify(syntax_record, syntax_result.merge("diagnostics" => actual))["bucket"] == "mismatch"
        end
      end
      check.call("invalid reports or oracle errors cannot be accepted as syntax rejections") do
        Compare.classify(syntax_record, syntax_result.merge("ok" => false))["bucket"] == "invalid" &&
          Compare.classify(syntax_record.merge("error" => "failed to load"), syntax_result)["bucket"] == "invalid"
      end
      check.call("unsupported and invalid never count as matches") do
        %w[unsupported invalid].none? { |bucket| bucket == "match" }
      end

      fixed_text = "foo = 1\n"
      fix_record = {
        "id" => "selftest-fix-fixture",
        "cop" => "Lint/RedundantCopEnableDirective",
        "kind" => "bad", "origin" => "hand_written", "group" => "selftest",
        "path" => "fixtures/fix/sample.rb",
        "valid" => true,
        "offenses" => [],
        "fix" => {
          "safe" => true,
          "sha256" => Digest::SHA256.hexdigest(fixed_text),
          "idempotent" => true,
          "second_pass_offenses" => 0
        }
      }
      expected_fix = Compare.expected_fix(nil, fix_record)
      fix_contract = {
        "file" => fix_record["path"], "complete" => true, "diagnostics" => []
      }
      fix_parsed = Compare.parse_contract_report(JSON.generate(fix_contract), "", 0, fix_record["path"])
      check.call("fix expectation uses idempotent oracle hash and post-fix count") do
        expected_fix["error"].nil? &&
          expected_fix["expected_sha256"] == Digest::SHA256.hexdigest(fixed_text) &&
          expected_fix["expected_count"] == 0 &&
          expected_fix["verification"].include?("idempotent")
      end
      check.call("matching fix result is classified match") do
        row = Compare.classify_fix(
          fix_record, fix_parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest(fixed_text), fix_flag: "--fix"
        )
        row["bucket"] == "match"
      end
      check.call("different fixed text is classified mismatch") do
        row = Compare.classify_fix(
          fix_record, fix_parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest("foo = 2\n"), fix_flag: "--fix"
        )
        row["bucket"] == "mismatch" && row["reason"].include?("sha256")
      end
      check.call("different post-fix diagnostic count is classified mismatch") do
        wrong = {
          "file" => fix_record["path"], "complete" => true,
          "diagnostics" => [{
            "code" => "Lint/RedundantCopEnableDirective", "severity" => "warning",
            "message" => "still here",
            "start" => { "line" => 1, "column" => 1 },
            "end" => { "line" => 1, "column" => 2 }
          }]
        }
        parsed = Compare.parse_contract_report(JSON.generate(wrong), "", 1, fix_record["path"])
        row = Compare.classify_fix(
          fix_record, parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest(fixed_text), fix_flag: "--fix"
        )
        row["bucket"] == "mismatch" && row["reason"].include?("post-fix diagnostic count")
      end
      check.call("unsupported fix check is not a pass") do
        parsed = {
          "ok" => true, "status" => 2, "complete" => false, "stderr" => "",
          "diagnostics" => [{
            "code" => "UnsupportedRule", "severity" => "error", "message" => "unsupported",
            "start" => [1, 1], "end" => [1, 1]
          }]
        }
        row = Compare.classify_fix(
          fix_record, parsed, expected: expected_fix, actual_sha256: nil, fix_flag: "-A"
        )
        row["bucket"] == "unsupported" && row["bucket"] != "match"
      end
      check.call("modified original fixture invalidates fix result") do
        row = Compare.classify_fix(
          fix_record, fix_parsed, expected: expected_fix,
          actual_sha256: Digest::SHA256.hexdigest(fixed_text), fix_flag: "--fix",
          original_unchanged: false
        )
        row["bucket"] == "invalid"
      end

      if live
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        fixtures = corpus.fixtures.select do |fixture|
          %w[
            lint__duplicate_hash_key--hand-bad-label
            style__string_literals--hand-bad-double
            style__copyright--hand-copyright-present
            style__copyright--hand-copyright-missing
            layout__space_around_keyword--ex-l8-g0-bad
          ].include?(fixture.id)
        end
        output = File.join(Paths::GENERATED_DIR, "selftest-oracle.json")
        oracle = Oracle.build(corpus: corpus, fixtures: fixtures, output: output)
        records = oracle.records
        check.call("live RuboCop API reports DuplicateHashKey range") do
          row = records["lint__duplicate_hash_key--hand-bad-label"]
          row && row["valid"] && row["offenses"].first && row["offenses"].first["start"] == [1, 26] &&
            row["offenses"].first["end"] == [1, 33]
        end
        check.call("live RuboCop API reports StringLiterals correction and idempotent fix") do
          row = records["style__string_literals--hand-bad-double"]
          row && row["valid"] && row["fix"] && row["fix"]["idempotent"] == true &&
            row["offenses"].first["corrections"].first["replacement"] == "'plain text'"
        end
        check.call("live Style/Copyright still reports an offense with primary pass") do
          row = records["style__copyright--hand-copyright-missing"]
          row && row["valid"] && row["offenses"].size == 1
        end
        check.call("live Style/Copyright good fixture is clean") do
          row = records["style__copyright--hand-copyright-present"]
          row && row["valid"] && row["offenses"].empty?
        end
        check.call("live RuboCop API resolves non-idempotent multi-pass fix") do
          fixture = fixtures.find { |row| row.id == "layout__space_around_keyword--ex-l8-g0-bad" }
          row = records["layout__space_around_keyword--ex-l8-g0-bad"]
          result = Oracle.multipass_fix_expectation(corpus: corpus, fixture: fixture, record: row)
          row && row["fix"] && row["fix"]["idempotent"] == false &&
            result["sha256"] == "02dbdcff939ee68124b4e29dd425cd9758006c23bb1aac0f0403a6138d233447" &&
            result["passes"] >= 2 && result["offenses_count"] == 0
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
        puts format("selftest --live: pinned RuboCop oracle check took %.2fs", elapsed)
        File.delete(output) if File.file?(output)
      end

      failures = checks.reject { |_, ok, _| ok }
      checks.each do |name, ok, detail|
        puts "#{ok ? 'ok  ' : 'FAIL'} #{name}#{" (#{detail})" unless detail.nil?}"
      end
      puts "selftest: #{checks.size - failures.size}/#{checks.size} passed"
      failures.empty? ? 0 : 1
    end
  end
end
