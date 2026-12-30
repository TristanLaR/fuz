# frozen_string_literal: true

# Development only. Compare commands, jumps and assignments nested in operand positions.
# Export FUZ_BIN and source benchmarks/duplicate_hash_key/_env.sh with HERE
# set to its directory. Run bundle exec ruby benchmarks/compatibility/operand_matrix.rb > report.json
# Fails on any false acceptance, false rejection, unsupported source or failed batch, retried or not.
# Other diagnostic differences are reported in full but do not fail the run.
require_relative "parser_harness"

module OperandMatrix
  # Each family places every operand at the ~ in every template.
  FAMILIES = {
    definition: [
      ["def f = ~", "def f(a) = ~", "def f() = ~", "def f = a rescue ~", "def f = foo 1 rescue ~",
       "def f = (~)", "def f; ~; end"],
      ["a", "a = foo 1", "!foo 1", "not foo 1", "foo 1", "foo(1)", "super 1", "yield 1", "return", "return 1",
       "a or b", "a && b", "!foo(1)", "a rescue foo 1", "a = *b", "foo() rescue bar 1", "foo 1 and b",
       "foo 1 rescue foo 2", "foo x do end", "x = 1, 2", "a = b or c", "a = b and c", "a in b", "a => b",
       "foo(bar 1)"]
    ],
    negation: [
      ["not(~)", "not (~)", "if not(~)\nend", "x = not(~)", "x = not (~)"],
      ["", "a", "a and b", "a || b", "a if b", "a rescue b", "a; b", "a;", ";a", "a\n", "\na\n", "a\nb",
       "a,b = 1, 2", "a = *b", "a = foo 1", "a = 1, 2", "foo 1", "return", "return 1", "a || return",
       "a and return 1", "(b; c)", "a and return", "a, b", "a => b", "a in b", "alias a b", "undef a"]
    ],
    jump: [
      ["a || ~", "a && ~", "a and ~", "a or ~", "[a && ~, 1]", "foo(a || ~, 2)", "a ? b : ~", "b rescue ~",
       "a = foo 1 rescue ~", "x = y rescue ~", "a || (b && ~)", "a || !~", "a && x = ~", "x ? a : b || ~"],
      ["return", "return 1", "return + 1", "return +1", "return *q", "return && b", "return || b", "return or b",
       "return and b", "return if c", "return 1 if c", "return(1)", "return()", "return.foo", "return.foo(1)",
       "return [1]", "return[1]", "return nil", "return a ? b : c", "(return)", "(return 1)", "not return",
       "not (return 1)", "not(return)", "!return", "!return 1", "(return 1) and b", "break", "next", "next x",
       "redo", "b || return", "foo { return 1 }"]
    ],
    jump_context: [
      ["~", "(~)", "foo(~)", "foo(~, 1)", "foo ~", "[~]", "[~, :x]", "x = ~", "x, y = ~", "def foo = ~",
       "if ~\nend", "a + ~", "a ? ~ : b", "x || ~", "a || !~", "a && x = ~", "a and ~", "a and !~",
       "a or x = ~", "x = a rescue ~", "defined?(~)", "not ~", "not(~)", "!~", "a ? b : ~", "a ? b : x = ~",
       "a ? b : !~"],
      ["return", "return 1", "return 1, 2", "return +1", "return + 1", "return - 1", "return && b", "return || b",
       "return or b", "return and b", "return /a/", "return x", "return [1]", "return.foo", "return&.foo",
       "return()", "return(1)", "return, a", "next 1", "break 1", "redo", "retry"]
    ],
    class_header: [
      ["class << ~ end", "class << ~; end", "class Foo < ~ end", "class Foo < ~;end"],
      ["b", "b 1", "self", "a.b", "a && b", "foo()", "b() do end", "B", "::B"]
    ],
    # Combinations outside the products above.
    single: [
      ["~"],
      ["def f() = a rescue return 1", "def f = a and b", "def f = (a rescue foo 1)", "def f = x and foo 1",
       "def f = !a && b", "def f = a rescue b rescue c", "def f = foo rescue bar 1 if cond",
       "def f = x rescue return", "def f = a ? b : foo 1",
       "not(b; c)", "not (b; c)", "not(b;)", "not (a = *b)", "not(b and c)", "not(x if y)", "not(\na\nb\n)",
       "not (\na\nb\n)", "not((a;b))",
       "class X end", "class X < Foo end", "module A end",
       "a and not return", "not return", "a and not break", "a and not (return 1)",
       "a = foo 1 rescue return 1 and b", "a = foo 1 rescue return and b",
       "[a || return, 1]", "foo(a || return, 1)", "a && return && b", "a && return || b", "a && return + 1",
       "a && return +1", "a && return if b", "a && return and b", "a && (return 1) && b",
       "a rescue (return 1)", "a = b rescue (return 1)", "a rescue return 1", "a rescue return 1 and b",
       "a = b rescue return 1", "a && return, b", "x || return.foo", "x || return(1)", "a && b || return",
       "a ? return : b", "a || return 1, 2",
       "x = a = *b", "[a = *b]", "[super 1]", "[super *a]", "[super -1]", "[super [1]]", "[super ::A]",
       "foo(a = bar 1)"]
    ]
  }.freeze

  module_function

  def sources
    FAMILIES.flat_map do |family, (templates, operands)|
      bodies = templates.product(operands).map { |template, operand| template.sub("~") { operand } }
      bodies.each_with_index.map { |body, index| [format("%s_%03d.rb", family, index), "#{body}\n"] }
    end.uniq(&:last).to_h
  end

  # Fail on validity or driver errors. Retain the complete diagnostics so
  # wording, locations and follow-up errors can also be compared.
  def guard(failed)
    failed.all? do |row|
      row[:failures].empty? && row[:differences].values.all? do |reasons|
        (reasons - ParserHarness::FIELDS - ["count"]).empty?
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  ParserHarness.run_sources(OperandMatrix.sources, guard: OperandMatrix.method(:guard))
end
