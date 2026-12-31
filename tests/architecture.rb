# frozen_string_literal: true

require "minitest/autorun"
require_relative "../script/architecture"

class ArchitectureTest < Minitest::Test
  RULE = "src/rules/example.blood"
  SYNTAX = "src/mainspring/example.blood"

  def test_shared_queries_and_fixture_data
    source = <<~'BLOOD'
      namespace fuz
      // fuz.mainspring.parse_ruby(example)
      let example = r#"std.sys.Fs.read_text("file")"#
      let predicate = ctx.syntax.predicate_at(start)
      let id = fuz.mainspring.fragment_at(ctx.fragments, span)
    BLOOD
    assert_empty Architecture.errors(RULE, source)
    assert_empty Architecture.errors("src/rules/example_tests.blood", "parse_ruby(source)")
    assert_empty Architecture.errors(SYNTAX, "namespace fuz.mainspring")
  end

  def test_new_parser_calls_report_source_line
    %w[parse_ruby parse_versioned parse_literal_view fragments bound_fragments].each do |name|
      errors = Architecture.errors(RULE, "namespace fuz\nlet x = fuz.mainspring.#{name}\n(source)")
      assert_match(/example.blood:2: reuse document syntax/, errors.fetch(0))
    end
  end

  def test_exception_is_specific_to_path_function_input_and_count
    path = "src/rules/lint/strings/lintstrings_lex.blood"
    call = "fuz.mainspring.parse_ruby(source)"
    source = "namespace fuz\npriv fn lintstrings_lex_scan(source: str) { #{call} }"
    assert_empty Architecture.errors(path, source)
    assert_match(/stale parser exception/, Architecture.errors(path, "namespace fuz").fetch(0))
    assert Architecture.missing_exceptions([]).any? { |error| error.include?(path) }
    refute_empty Architecture.errors(RULE, source)
    refute_empty Architecture.errors(path, source.sub("lex_scan", "other"))
    refute_empty Architecture.errors(path, source.sub("(source)", "(ctx.source)"))
    refute_empty Architecture.errors(path, source.sub(call, "#{call} #{call}"))
  end

  def test_interpolated_expressions_are_code
    source = <<~'BLOOD'
      namespace fuz
      "${fuz.mainspring.parse_ruby(s).tokens.len()}"
      "${std.sys.Fs.read_text(p)}"
      "${f("it's")}"
      fuz.mainspring.parse_ruby(s)
    BLOOD
    errors = Architecture.errors(RULE, source)
    assert_equal [2, 3, 5], errors.map { |error| error.split(":")[1].to_i }.sort
  end

  def test_dependencies
    assert_match(/expected namespace/, Architecture.errors(SYNTAX, "namespace fuz\nrun_groups()").fetch(0))
    refute_empty Architecture.errors(SYNTAX, "namespace fuz.mainspring\nlet d = Diagnostic.new()")
    refute_empty Architecture.errors(SYNTAX, "namespace fuz.mainspring\nfuz.rules.check(ctx)")
    refute_empty Architecture.errors(RULE, "namespace fuz\nfuz.cli.write()")
    refute_empty Architecture.errors(RULE, "namespace fuz\nstore_source(file)")
    refute_empty Architecture.errors(RULE, "namespace fuz\nstd.sys.Fs.read_text(path)")
    refute_empty Architecture.errors(SYNTAX, "namespace fuz.mainspring\nstd.sys.Fs.read_text(path)")
  end
end
