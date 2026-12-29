# frozen_string_literal: true

require "tmpdir"
require_relative "spec_expansion"
require_relative "spec_corpus"

module Probes
  module SpecExpansionSelfTest
    module_function

    def run
      checks = []
      check = lambda do |name, &block|
        begin
          value = block.call
          checks << [name, value ? true : false, value ? nil : "returned #{value.inspect}"]
        rescue StandardError => e
          checks << [name, false, "#{e.class}: #{e.message}"]
        end
      end

      reader = Class.new(SpecCorpus) do
        private

        def read_spec_archive(files, _checksum, _prefix)
          files
        end
      end

      dir = Dir.mktmpdir("spec-expansion-selftest-")
      specs = build_specs(dir)
      corpus = reader.build(archive: specs)
      by_cop = corpus.fixtures.group_by(&:cop)

      check.call("literal array .each expands block variables and interpolation") do
        fixtures = by_cop.fetch("Style/AndOr", [])
        good = fixtures.select { |row| row.kind == "good" }.map(&:source).sort
        good == [
          "test if a && b\n", "test if a || b\n",
          "x = a + b and return x\n", "x = a + b or return x\n"
        ]
      end
      check.call("literal hash .each expands two block variables and template replacements") do
        fixtures = by_cop.fetch("Style/AndOr", []).select { |row| row.kind == "bad" }
        sources = fixtures.map(&:source).sort
        sources == [
          "if a and b\n  do_something\nend\n",
          "if a or b\n  do_something\nend\n"
        ]
      end
      check.call("literal local cop_config and let(:cop_config) { cop_config } resolve") do
        fixtures = by_cop.fetch("Style/AndOr", [])
        fixtures.size == 6 &&
          fixtures.all? { |row| row.config == { "EnforcedStyle" => "conditionals" } }
      end
      check.call("multiple variants per call use deterministic unique suffixes") do
        fixtures = by_cop.fetch("Style/AndOr", [])
        ids = fixtures.map(&:id)
        bases = ids.grep(/\Astyle__and_or__spec_\d+_\d+\z/)
        suffixes = ids.grep(/\Astyle__and_or__spec_\d+_\d+__v2\z/)
        ids.uniq.size == ids.size && bases.size == 3 && suffixes.size == 3
      end
      check.call("hash lookup through local config expands preferred methods") do
        fixtures = by_cop.fetch("Style/CollectionMethods", [])
        fixtures.map(&:source).sort == [
          "[1].collect { |e| e }\n", "[1].inject { |e| e }\n"
        ] &&
          fixtures.all? do |row|
            row.config == {
              "PreferredMethods" => { "collect" => "map", "inject" => "reduce" }
            }
          end
      end
      check.call("hash lookup through let(:cop_config) in an example resolves") do
        fixtures = by_cop.fetch("Style/CommentAnnotation", [])
        fixtures.map(&:kind).uniq == ["bad"] &&
          fixtures.map(&:source).sort == ["# FIXME blah\n", "# TODO blah\n"] &&
          fixtures.all? { |row| row.config == { "Keywords" => ["TODO", "FIXME"] } }
      end
      check.call("expect_offense chomp option trims the final newline") do
        fixtures = by_cop.fetch("Layout/TrailingEmptyLines", [])
        fixtures.size == 1 && fixtures.first.source == "foo\n" && fixtures.first.kind == "bad"
      end
      check.call("literal freeze and array addition feed a simple .each") do
        fixtures = by_cop.fetch("Lint/Void", [])
        fixtures.map(&:source).sort == ["!b\n", "+b\n", "-b\n", "~b\n"] &&
          fixtures.map(&:config).uniq == [{}]
      end
      check.call("nested literal .each expands in deterministic cartesian order") do
        fixtures = by_cop.fetch("Lint/DuplicateHashKey", []).select do |row|
          row.source.start_with?("x = ")
        end
        fixtures.map(&:source).sort == [
          "x = if a\n", "x = if b\n", "x = unless a\n", "x = unless b\n"
        ] && fixtures.map(&:id).grep(/__v[234]\z/).size == 3
      end
      check.call("unknown .each receiver falls back once and preserves the legacy id") do
        fixtures = by_cop.fetch("Lint/DuplicateHashKey", []).select do |row|
          row.source == "fallback static"
        end
        fixtures.size == 1 && fixtures.first.id.match?(/\Alint__duplicate_hash_key__spec_\d+_\d+\z/)
      end
      check.call("dynamic block variables shadow outer literals and unknown commands stay unsupported") do
        fixtures = by_cop.fetch("Lint/DuplicateHashKey", [])
        fixtures.none? { |row| row.source.start_with?("v = ") } &&
          fixtures.none? { |row| row.source.include?("marker =") } &&
          fixtures.none? { |row| row.source == "A" }
      end
      check.call("dynamic blocks never execute receiver or interpolation commands") do
        !File.exist?(specs.fetch(:marker_path))
      end
      check.call("path traversal and dynamic unsafe filenames are rejected") do
        fixtures = by_cop.fetch("Lint/DuplicateHashKey", [])
        fixtures.any? { |row| row.filename == "lib/outside.rb" } &&
          fixtures.none? do |row|
            row.filename.include?("..") || row.filename.start_with?("/") ||
              row.filename.include?("\\")
          end &&
          fixtures.none? { |row| row.source == "bound filename" }
      end
      check.call("cop config keeps only known keys and rejects dynamic config values") do
        fixtures = by_cop.fetch("Layout/LineLength", [])
        known = fixtures.find { |row| row.source == "long line" }
        dynamic = fixtures.find { |row| row.source == "dynamic config source" }
        known && known.config == { "Max" => 5, "AllowedPatterns" => ["ok"] } &&
          dynamic && dynamic.config == {}
      end
      check.call("oversized literal .each receiver falls back to one static example") do
        fixtures = by_cop.fetch("Style/StringLiterals", []).select do |row|
          row.source == "bounded loop"
        end
        fixtures.size == 1 && fixtures.first.id.match?(/\Astyle__string_literals__spec_\d+_\d+\z/)
      end
      check.call("excessive nested .each depth and combination product stay bounded") do
        fixtures = by_cop.fetch("Style/StringLiterals", [])
        fixtures.none? { |row| row.source.start_with?("deep = ", "wide = ") }
      end
      check.call("literal resolver caps array sizes and literal depth") do
        too_many = Prism.parse("[#{Array.new(SpecExpansion::MAX_LITERAL_ITEMS + 1, "0").join(', ')}]")
                        .value.statements.body.first
        too_deep = Prism.parse("#{'[' * (SpecExpansion::MAX_LITERAL_DEPTH + 2)}#{']' * (SpecExpansion::MAX_LITERAL_DEPTH + 2)}")
                        .value.statements.body.first
        SpecExpansion.resolve(too_many, SpecExpansion::Scope.new).equal?(SpecExpansion::DYNAMIC) &&
          SpecExpansion.resolve(too_deep, SpecExpansion::Scope.new).equal?(SpecExpansion::DYNAMIC)
      end
      check.call("unknown commands are never resolved statically") do
        node = Prism.parse('Kernel.system("true")').value.statements.body.first
        SpecExpansion.resolve(node, SpecExpansion::Scope.new).equal?(SpecExpansion::DYNAMIC)
      end
      check.call("expansion and fixture ids are deterministic in memory") do
        first = reader.build(archive: specs).fixtures.map do |row|
          [row.id, row.cop, row.kind, row.source, row.filename, row.config]
        end
        second = reader.build(archive: specs).fixtures.map do |row|
          [row.id, row.cop, row.kind, row.source, row.filename, row.config]
        end
        first == second
      end
      check.call("all extracted fixture ids are unique and paths stay inside fixtures/") do
        corpus.fixture_by_id.size == corpus.fixtures.size &&
          corpus.fixtures.all? do |fixture|
            fixture.path.start_with?("fixtures/") && !fixture.path.split("/").include?("..")
          end
      end

      check.call("nested expectations survive unsupported calls and uncertain writes stay dynamic") do
        input = <<~'SPEC'
          expect_offense(dynamic) { expect_no_offenses("nested") }
          value = "initial"
          value = "maybe" if unknown
          expect_no_offenses("conditional: #{value}")
          other = "start"
          other += dynamic
          expect_no_offenses("modified: #{other}")
          [].each { expect_no_offenses("never") }
          let(:cycle) { cycle }
          expect_no_offenses("#{cycle}")
        SPEC
        reader.build(archive: { "lint/void_spec.rb" => input }).fixtures.map(&:source) == ["nested"]
      end

      check.call("literal iteration guards suppress excluded variants only") do
        input = <<~'SPEC'
          %i[and or if unless].each do |op|
            unless %i[and or].include?(op)
              expect_no_offenses("#{op} x; end")
            end
            next if op == :and
            expect_no_offenses("foo #{op} bar")
          end
        SPEC
        rows = reader.build(archive: { "lint/void_spec.rb" => input }).fixtures
        rows.map(&:source).sort == ["foo if bar", "foo or bar", "foo unless bar", "if x; end", "unless x; end"]
      end

      check.call("shared examples inherit inclusion settings and preserve literal fixture ids") do
        input = <<~'SPEC'
          shared_examples "operator" do |op|
            expect_no_offenses("a #{op} b")
          end
          context "configured" do
            let(:cop_config) { { "EnforcedStyle" => "conditionals" } }
            it_behaves_like "operator", "and"
            include_examples "operator", "or"
            expect_no_offenses("a and b")
          end
        SPEC
        rows = reader.build(archive: { "style/and_or_spec.rb" => input }).fixtures
        rows.map(&:source).sort == ["a and b", "a or b"] &&
          rows.all? { |row| row.config == { "EnforcedStyle" => "conditionals" } } &&
          rows.find { |row| row.source == "a and b" }.id.end_with?("__spec_8_2")
      end

      check.call("ambiguous, dynamic, recursive and cross-file includes cannot generate variants") do
        input = <<~'SPEC'
          shared_examples("dup") { |v| expect_no_offenses(v) }
          shared_examples("dup") { |v| expect_no_offenses(v) }
          include_examples "dup", "bad"
          shared_examples "safe" do |v|
            expect_no_offenses(v)
            include_examples "safe", "nested"
          end
          include_examples "safe", arbitrary_call()
          include_examples "safe", "extra", 1
          include_examples("safe", "custom") { let(:x) { 1 } }
          include_examples "safe", "once"
        SPEC
        files = { "lint/void_spec.rb" => input, "style/and_or_spec.rb" => 'include_examples "safe", "other"' }
        reader.build(archive: files).fixtures.map(&:source) == ["once"]
      end

      check.call("bounded caret arithmetic cannot repeat arbitrary strings or oversized counts") do
        input = <<~'SPEC'
          text = "abc"
          expect_offense("#{text}\n#{' ' * (text.size - 3)}#{'^' * (text.length + 1)} message\n")
          expect_no_offenses("x" * 2)
          expect_no_offenses("^" * 4097)
          expect_no_offenses(" " * -1)
          expect_no_offenses("^" * unknown)
        SPEC
        reader.build(archive: { "lint/void_spec.rb" => input }).fixtures.map(&:source) == ["abc\n"]
      end

      check.call("shared expansion has a per-file inclusion budget") do
        input = +'shared_examples("case") { |v| expect_no_offenses(v) }' << "\n"
        limit = SpecExpansion::MAX_BINDING_COMBINATIONS
        (limit + 1).times { |i| input << "include_examples 'case', '#{i}'\n" }
        reader.build(archive: { "lint/void_spec.rb" => input }).fixtures.size == limit
      end

      check.call("split conditional files keep distinct ids and literal per-cop settings") do
        files = %w[assign_in_condition assign_to_condition].to_h do |variant|
          style = variant == "assign_in_condition" ? "assign_inside_condition" : variant
          ["style/conditional_assignment_#{variant}_spec.rb", <<~SPEC]
            let(:config) do
              RuboCop::Config.new("Style/ConditionalAssignment" => { "EnforcedStyle" => "#{style}" },
                                  "Layout/EndAlignment" => dynamic)
            end
            expect_no_offenses("foo")
          SPEC
        end
        rows = reader.build(archive: files).fixtures
        rows.map(&:id).uniq.size == 2 &&
          rows.map { |row| row.config["EnforcedStyle"] }.sort == %w[assign_inside_condition assign_to_condition]
      end

      failures = checks.reject { |_, ok, _| ok }
      checks.each do |name, ok, detail|
        puts "#{ok ? 'ok  ' : 'FAIL'} #{name}#{" (#{detail})" unless detail.nil?}"
      end
      puts "spec_expansion selftest: #{checks.size - failures.size}/#{checks.size} passed"
      failures.empty? ? 0 : 1
    ensure
      FileUtils.remove_entry(dir) if dir
    end

    def build_specs(dir)
      marker = File.join(dir, "must-not-exist")
      specs = {}
      specs[:marker_path] = marker
      specs["style/and_or_spec.rb"] = <<~'SPEC'
        RSpec.describe RuboCop::Cop::Style::AndOr, :config do
          context 'when style is conditionals' do
            cop_config = { 'EnforcedStyle' => 'conditionals' }

            let(:cop_config) { cop_config }

            { 'and' => '&&', 'or' => '||' }.each do |operator, prefer|
              it "accepts #{operator}" do
                expect_no_offenses(<<~RUBY)
                  x = a + b #{operator} return x
                RUBY
              end

              it "registers an offense for #{operator}" do
                expect_offense(<<~RUBY, operator: operator)
                  if a %{operator} b
                       ^{operator} Use `#{prefer}` instead of `#{operator}`.
                    do_something
                  end
                RUBY
              end
            end

            %w[&& ||].each do |operator|
              it "accepts #{operator} in a condition" do
                expect_no_offenses(<<~RUBY)
                  test if a #{operator} b
                RUBY
              end
            end
          end
        end
      SPEC
      specs["style/collection_methods_spec.rb"] = <<~'SPEC'
        RSpec.describe RuboCop::Cop::Style::CollectionMethods, :config do
          cop_config = { 'PreferredMethods' => { 'collect' => 'map', 'inject' => 'reduce' } }

          let(:cop_config) { cop_config }

          cop_config['PreferredMethods'].each do |method, preferred_method|
            it 'registers an offense' do
              expect_offense(<<~RUBY, method: method)
                [1].%{method} { |e| e }
                     ^{method} Prefer `#{preferred_method}` over `#{method}`.
              RUBY
            end
          end
        end
      SPEC
      specs["style/comment_annotation_spec.rb"] = <<~'SPEC'
        RSpec.describe RuboCop::Cop::Style::CommentAnnotation, :config do
          context 'with keywords' do
            let(:cop_config) { { 'Keywords' => ['TODO', 'FIXME'] } }

            it 'registers an offense for each keyword' do
              cop_config['Keywords'].each do |keyword|
                expect_offense(<<~RUBY, keyword: keyword)
                  # #{keyword} blah
                    ^{keyword}^ Annotation.
                RUBY
              end
            end
          end
        end
      SPEC
      specs["layout/trailing_empty_lines_spec.rb"] = <<~'SPEC'
        RSpec.describe RuboCop::Cop::Layout::TrailingEmptyLines, :config do
          it 'chomps the input' do
            expect_offense(<<~RUBY, chomp: true)
              foo

              ^ Trailing blank lines.
            RUBY
          end
        end
      SPEC
      specs["lint/void_spec.rb"] = <<~'SPEC'
        RSpec.describe RuboCop::Cop::Lint::Void, :config do
          sign_operators = %i[+ -].freeze
          other_operators = %i[~ !]
          (sign_operators + other_operators).each do |op|
            it 'reports a void operator' do
              expect_offense(<<~RUBY, op: op)
                %{op}b
                ^{op} Used `#{op}`.
              RUBY
            end
          end
        end
      SPEC
      specs["lint/duplicate_hash_key_spec.rb"] = <<~'SPEC'.gsub("__MARKER__") { marker.inspect }
        RSpec.describe RuboCop::Cop::Lint::DuplicateHashKey, :config do
          %w[if unless].each do |keyword|
            %i[a b].each do |name|
              it 'handles a nested binding' do
                expect_no_offenses("x = #{keyword} #{name}\n")
              end
            end
          end

          unknown.each do |item|
            expect_no_offenses('fallback static')
          end

          outer = 'outer'
          unknown.each do |outer|
            it 'does not resolve a shadowed variable' do
              expect_no_offenses("v = #{outer}")
            end
          end

          %w[a].each do |x|
            it 'does not resolve an unknown command' do
              expect_no_offenses("#{x.upcase}")
            end
          end

          ['../outside.rb'].each do |path|
            it 'rejects a dynamic traversal filename' do
              expect_no_offenses('bound filename', path)
            end
          end

          it 'checks literal filenames' do
            expect_offense(<<~RUBY, '../outside.rb')
              x
              ^ Offense.
            RUBY
            expect_offense(<<~RUBY, '/tmp/outside.rb')
              x
              ^ Offense.
            RUBY
            expect_offense(<<~RUBY, 'a/../b.rb')
              x
              ^ Offense.
            RUBY
            expect_offense(<<~RUBY, 'lib/outside.rb')
              x
              ^ Offense.
            RUBY
          end

          it 'never evaluates dynamic commands' do
            File.write(__MARKER__, 'x').each do |item|
              expect_no_offenses("marker = #{item}")
            end
            expect_no_offenses("marker = #{Kernel.system('touch __MARKER__')}")
          end
        end
      SPEC
      specs["layout/line_length_spec.rb"] = <<~'SPEC'
        RSpec.describe RuboCop::Cop::Layout::LineLength, :config do
          context 'known settings' do
            let(:cop_config) do
              {
                'Max' => 5,
                'AllowedPatterns' => ['ok'],
                'Enabled' => false,
                'Include' => ['x.rb'],
                'Exclude' => ['y.rb'],
                'Severity' => 'error',
                'UnknownOption' => 1
              }
            end

            it 'keeps only known cop settings' do
              expect_no_offenses('long line')
            end
          end

          context 'dynamic setting' do
            let(:cop_config) { { 'Max' => computed_limit } }

            it 'falls back to an empty config' do
              expect_no_offenses('dynamic config source')
            end
          end
        end
      SPEC
      big_array = "%w[#{Array.new(SpecExpansion::MAX_EACH_ITEMS + 1) { |i| "word#{i}" }.join(' ')}]"
      words5 = "%w[#{Array.new(5) { |i| "v#{i}" }.join(' ')}]"
      words2 = "%w[w0 w1]"
      specs["style/string_literals_spec.rb"] = <<~SPEC
        RSpec.describe RuboCop::Cop::Style::StringLiterals, :config do
          #{big_array}.each do |x|
            expect_no_offenses('bounded loop')
          end

          %w[a b].each do |a1|
            %w[a b].each do |a2|
              %w[a b].each do |a3|
                %w[a b].each do |a4|
                  %w[a b].each do |a5|
                    %w[a b].each do |a6|
                      %w[a b].each do |a7|
                        %w[a b].each do |a8|
                          %w[a b].each do |a9|
                            expect_no_offenses("deep = \#{a9}")
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          end

          #{words5}.each do |c1|
            #{words5}.each do |c2|
              #{words5}.each do |c3|
                #{words5}.each do |c4|
                  #{words2}.each do |c5|
                    expect_no_offenses("wide = \#{c5}")
                  end
                end
              end
            end
          end
        end
      SPEC
      specs
    end
  end
end

exit Probes::SpecExpansionSelfTest.run if $PROGRAM_NAME == __FILE__
