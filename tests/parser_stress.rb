# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "timeout"
require "tmpdir"

# Expected results and columns were recorded from RuboCop 1.93.0 targeting
# Ruby 3.4. Sources are only passed on standard input, never executed.
class FuzParserStressTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  LIMIT = 20

  VALID = {
    embedded_minus: "a = 1; p \"\#{[1, a -1]}\"\n",
    embedded_index: "a = 1; p \"\#{[1, a [2]]}\"\n",
    embedded_divide: "a = 1; p \"\#{a /2} \#{a /3}\"\n",
    embedded_modulo: "a = 1; p \"\#{a %2}\"\n",
    embedded_shift: "a = 1; p \"\#{a <<2}\"\n",
    embedded_nested: "a = 1; p \"\#{x.map { |y| \"\#{[y -1, a -1]}\" }}\"\n",
    embedded_heredoc: "a = 1; p <<~X\n\#{[1, a -1]}\nX\n",
    embedded_parameter: "def m(a) = \"\#{[1, a -1]}\"\n",
    known_operand: "b = 1; a + b -1\n",
    destructured_lines: "def a((\nb, c\n)); end\n",
    prefix_line: "->(*\nc) { }\n",
    grouped_pipe: "a { |b = (1 | 2)| }\n",
    nested_pipe: "x { |y = a.b(1) { |z| z | 2 }| 1 }\n",
    grouped_undef: "(undef a)\n",
    grouped_alias: "(alias a b)\n",
    singleton_command: "class << a b; end\n",
    trailing_pattern: "case a\nin b, then 1 end\n",
    case_command: "case a b in 1 then 2 end\n"
  }.freeze

  # The line and column of the first syntax error.
  INVALID = {
    minus_argument: ["x && a -1\n", 1, 8],
    unknown_operand: ["a + b -1\n", 1, 7],
    range_command: ["1..a b\n", 1, 6],
    unary_command: ["-a b\n", 1, 4],
    splat_command: ["x = *a b\n", 1, 8],
    listed_command: ["a, b = 1, c d\n", 1, 13],
    super_element: ["[super a]\n", 1, 7],
    block_operand: ["a b do end + 1\n", 1, 12],
    block_message: ["a b do end.c + 1\n", 1, 14],
    command_predicate: ["p a in b\n", 1, 5],
    pipe_default: ["x { |y = a - 1| 1 }\n", 1, 11],
    unary_default: ["x { |y = !a| 1 }\n", 1, 10],
    when_command: ["case x when a b then 1 end\n", 1, 14],
    rescue_header: ["begin; x; rescue A end\n", 1, 19],
    endless_parameters: ["def a *b = 1\n", 1, 10],
    endless_block: ["def a = b c do end\n", 1, 13],
    jump_block: ["x { next &a }\n", 1, 10],
    embedded_hook: ["\"x\#{BEGIN { }}\"\n", 1, 5],
    multibyte_parameter: ["def x(É); end\n", 1, 7],
    multibyte_constant: ["def x; É = 1; end\n", 1, 8]
  }.freeze

  NESTED = {
    array_pattern: ->(n) { "case a\nin #{'[' * n}b#{']' * n}\nend\n" },
    hash_pattern: ->(n) { "a => #{'{a: ' * n}1#{'}' * n}\n" },
    grouped_pattern: ->(n) { "a => #{'(' * n}1#{')' * n}\n" },
    parameters: ->(n) { "def a(#{'(' * n}b#{')' * n}); end\n" },
    groups: ->(n) { "#{'(' * n}1#{')' * n}\n" },
    interpolations: ->(n) { "#{"\"\#{" * n}1#{'}"' * n}\n" }
  }.freeze

  def setup
    @dir = Dir.mktmpdir("fuz-parser-stress-")
    File.write(File.join(@dir, ".rubocop.yml"), "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def inspect_source(source, only = "Lint/Syntax")
    Open3.popen3({ "PATH" => "" }, BINARY, "--only", only, "--no-cache", "--format", "json",
                 "--stdin", "edit.rb", chdir: @dir, unsetenv_others: true) do |input, out, err, thread|
      readers = [out, err].map { |io| Thread.new { io.read } }
      input.write(source)
      input.close
      unless thread.join(LIMIT)
        Process.kill("KILL", thread.pid)
        flunk "Parser did not finish within #{LIMIT} seconds"
      end
      report, message = readers.map(&:value)
      assert thread.value.exited?, "Parser crashed: #{thread.value} #{message}"
      data = JSON.parse(report)
      [thread.value.exitstatus, data.fetch("files").first.fetch("offenses")]
    end
  end

  VALID.each do |name, source|
    define_method("test_accepts_#{name}") { assert_equal [0, []], inspect_source(source) }
  end

  INVALID.each do |name, (source, line, column)|
    define_method("test_rejects_#{name}") do
      status, offenses = inspect_source(source)
      assert_equal 1, status
      assert_equal ["Lint/Syntax"], offenses.map { |o| o.fetch("cop_name") }.uniq
      assert_equal [line, column], offenses.first.fetch("location").values_at("line", "column")
    end
  end

  NESTED.each do |name, build|
    define_method("test_nested_#{name}") do
      assert_equal [0, []], inspect_source(build.call(20))
      status, offenses = inspect_source(build.call(30_000))
      assert_equal 2, status
      assert_equal ["UnsupportedSyntax"], offenses.map { |o| o.fetch("cop_name") }.uniq
    end
  end

  def test_embedded_read_keeps_its_assignment
    source = "def m\n  a = foo\n  \"\#{a -1}\"\nend\n"
    assert_equal [0, []], inspect_source(source, "Lint/UselessAssignment")
  end
end
