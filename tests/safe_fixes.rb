# frozen_string_literal: true

# Behavior tests of safe corrections. Every snippet is authored here,
# deterministic, and executed before and after `check --fix`.
require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"

class FuzSafeFixesTest < Minitest::Test
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
  ASSIGNMENT = "Lint/UselessAssignment"
  METHOD_ARGUMENT = "Lint/UnusedMethodArgument"
  BLOCK_ARGUMENT = "Lint/UnusedBlockArgument"
  CONFIG = "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n  SuggestExtensions: false\n"

  # Both operands take a truthy and a falsy value, so each snippet runs every
  # outcome of its branches.
  CALLS = "[1, nil].product([2, nil]).each { |a, b| p sample(a, b) }\n"
  MUST = "module T\n  def self.must(value) = value\nend\n"

  def setup
    @dir = File.realpath(Dir.mktmpdir("fuz-safe-fixes-"))
    @path = File.join(@dir, "sample.rb")
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def check(cop, *flags)
    out, err, status = Open3.capture3(BINARY, "check", *flags, "--no-cache", "--format", "json",
                                      "--only", cop, File.basename(@path), chdir: @dir)
    assert_includes [0, 1], status.exitstatus, "#{out}\n#{err}"
    report = JSON.parse(out)
    assert report.fetch("complete"), out
    report.fetch("diagnostics")
  end

  def execute(source)
    out, err, status = Open3.capture3(RbConfig.ruby, "--disable=gems", "-W0", "-", chdir: @dir, stdin_data: source)
    assert status.success?, "Ruby failed on:\n#{source}\n#{err}"
    out
  end

  # Only run a rewrite after matching it to the authored fixture.
  def assert_correction(cop, source, expected, output: nil)
    original = execute(source)
    refute_match(/Error/, original, "The snippet itself must run")
    assert_equal output, original if output

    File.binwrite(@path, source)
    findings = check(cop)
    check(cop, "--fix")
    fixed = File.binread(@path).force_encoding(Encoding::UTF_8)
    assert_equal expected, fixed
    assert_equal original, execute(fixed), "The correction changed behavior:\n#{fixed}"
    assert_equal source != expected, findings.any?, findings.inspect

    check(cop, "--fix")
    assert_equal expected.b, File.binread(@path), "A second correction must change nothing"
    assert_empty check(cop)
  end

  def assert_untouched(cop, source, output: nil)
    assert_correction(cop, source, source, output: output)
  end

  def test_lambda_in_memoized_endless_method
    source = <<~RUBY
      def build = @build ||= begin
        lambda { |x| x * 2 }
      end
      p build.call(3), build.equal?(build)
    RUBY
    assert_correction("Style/Lambda", source, source.sub("lambda { |x|", "->(x) {"), output: "6\ntrue\n")
  end

  def test_random_offset_precedence
    cop = "Style/RandomWithOffset"
    assert_untouched(cop, "p(10 * rand(1) + 2)\np(2 + rand(1) * 10)\np(rand(1..1) + 2 * 3)\n",
                     output: "2\n2\n7\n")
    assert_correction(cop, "p(10 * (rand(1) + 2))\n", "p(10 * (rand(2..2)))\n", output: "20\n")
  end

  def test_minmax_slice
    assert_untouched("Style/MinMax", <<~RUBY, output: "[20, 30]\n")
      data = [10, 20, 30]
      limits = [1, 2]
      result = data[limits.min, limits.max]
      p result
    RUBY
  end

  def test_minmax_repeated_calls
    ["[batch.min, batch.max]", "return batch.min, batch.max"].each do |expression|
      assert_unsafe_only("Style/MinMax", <<~RUBY, "[[1, 9], []]\n")
        @batches = [[1, 2], [8, 9]]
        def batch
          @batches.shift
        end
        def bounds
          #{expression}
        end
        p [bounds, @batches]
      RUBY
    end
  end

  def test_minmax_adjacent_return
    source = "def bounds(x)\n  return[x.min, x.max]\nend\np bounds([2, 1])\n"
    fixed = "def bounds(x)\n  return x.minmax\nend\np bounds([2, 1])\n"
    assert_correction("Style/MinMax", source, fixed, output: "[1, 2]\n")
  end

  def test_minmax_local
    source = "values = [3, 1, 2]\nbounds = [values.min, values.max]\np bounds\n"
    fixed = "values = [3, 1, 2]\nbounds = values.minmax\np bounds\n"
    assert_correction("Style/MinMax", source, fixed, output: "[1, 3]\n")
  end

  def test_empty_literal_preserves_binary_buffers
    source = <<~RUBY
      # frozen_string_literal: false
      buffer = String.new
      buffer << 128 << 255
      p [buffer.encoding.name, buffer.bytes]
    RUBY
    { "single_quotes" => "''.b", "double_quotes" => '"".b' }.each do |style, literal|
      File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "Style/StringLiterals:\n  EnforcedStyle: #{style}\n")
      assert_correction("Style/EmptyLiteral", source, source.sub("String.new", literal),
                        output: %(["ASCII-8BIT", [128, 255]]\n))
    end
  end

  def test_array_join_requires_complete_literal_operands
    assert_untouched("Style/ArrayJoin", "p(%w(a b) * ', '.strip)\n", output: %Q{"a,b"\n})
    assert_untouched("Style/ArrayJoin", "p(%w(a b) * '-'.length)\n", output: %Q{["a", "b"]\n})
    assert_untouched("Style/ArrayJoin", "p(%w(a b).reverse * '-')\n")
    assert_correction("Style/ArrayJoin", "p((%w(a b) * ', ').strip)\n",
                      "p((%w(a b).join(', ')).strip)\n", output: %Q{"a, b"\n})
  end

  def test_sample_preserves_negative_slice_lengths
    assert_untouched("Style/Sample", "p([1, 2].shuffle.slice(0, -1))\n", output: "nil\n")
    assert_untouched("Style/Sample", "p([1, 2].shuffle[0, -1])\n", output: "nil\n")
  end

  def test_sample_preserves_count_evaluation_order
    %w[first last].each do |method|
      source = "items = [1]\np(items.shuffle.#{method}(items.pop))\np items\n"
      assert_equal "[1]\n[]\n", execute(source)
      assert_preserves_behavior("Style/Sample", source)
      assert_equal source, File.read(@path)
    end
    assert_correction("Style/Sample", "p([1].shuffle.first(1))\n", "p([1].sample(1))\n")
  end

  def test_even_odd_keeps_non_integer_modulo_checks
    ["4.0 % 2 == 0", "3.5 % 2 != 1", "value.to_f % 2 == 1", "value.to_f % 2 != 0",
     "3r % 2 == 1", "3.5r % 2 != 1", "value.to_r % 2 == 1", "Rational(3) % 2 == 1"].each do |condition|
      source = "value = '3'\nif #{condition}\n  puts 'yes'\nend\n"
      assert_equal "yes\n", execute(source)
      assert_preserves_behavior("Style/EvenOdd", source)
      assert_equal source, File.read(@path)
    end
    assert_correction("Style/EvenOdd", "if 4 % 2 == 0\n  puts 'yes'\nend\n",
                      "if 4.even?\n  puts 'yes'\nend\n")
  end

  def sample(body)
    "def sample(a, b)\n#{body.gsub(/^(?=.)/, '  ')}end\n#{CALLS}"
  end

  def assert_live(body, output: nil)
    assert_untouched(ASSIGNMENT, sample(body), output: output)
  end

  def assert_dead(body, fixed)
    assert_correction(ASSIGNMENT, sample(body), sample(fixed))
  end

  # Defines one test per snippet, so one unsafe form cannot hide another.
  def self.live_assignments(group, bodies)
    bodies.each { |name, body| define_method(:"test_#{group}_#{name}") { assert_live(body) } }
  end

  def test_conditional_assignment_evaluates_condition_before_target
    cop = "Style/ConditionalAssignment"
    assert_unsafe_only(cop, <<~RUBY, "[7, [2]]\n[10, [2]]\n")
      [7, false].each do |cached|
        queue = [1, 2]
        if queue.shift
          cached ||= 10
        else
          cached ||= 20
        end
        p [cached, queue]
      end
    RUBY
    assert_unsafe_only(cop, <<~RUBY, "[[2, 10]]\n")
      queue = [1, 2]
      out = {}
      if queue.shift
        out[queue.shift] = 10
      else
        out[queue.shift] = 20
      end
      p out.to_a
    RUBY
    assert_correction(cop, "if true\n  x = 1\nelse\n  x = 2\nend\np x\n",
                      "x = if true\n  1\nelse\n  2\n    end\np x\n", output: "1\n")
  end

  def test_conditional_assignment_preserves_interpolated_name_resolution
    cop = "Style/ConditionalAssignment"
    assert_unsafe_only(cop, <<~'RUBY', "1\n")
      def x = "method"
      if "#{x}" == "method"
        x = 1
      else
        x = 2
      end
      p x
    RUBY
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "#{cop}:\n  EnforcedStyle: assign_inside_condition\n")
    assert_unsafe_only(cop, <<~'RUBY', "2\n")
      def x = "method"
      x = if "#{x}" == "method"
            1
          else
            2
          end
      p x
    RUBY
  end

  def test_conditional_assignment_preserves_implicit_nil
    cop = "Style/ConditionalAssignment"
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "#{cop}:\n  EnforcedStyle: assign_inside_condition\n")
    assert_unsafe_only(cop, <<~RUBY, "nil\n")
      x = 7
      x = if false
            1
          elsif false
            2
          end
      p x
    RUBY
  end

  def test_each_with_object_preserves_replacement_accumulators
    %w[reduce inject].each do |method|
      assert_untouched("Style/EachWithObject", <<~RUBY, output: "[1, 2]\n")
        result = [1, 2].#{method}([]) do |acc, item|
          next acc + [item] if item == 1
          acc << item
          acc
        end
        p result
      RUBY
      assert_untouched("Style/EachWithObject", <<~RUBY, output: "[[2], false]\n")
        seed = []
        result = [1, 2].#{method}(seed) do |acc, item|
          next acc.dup if item == 1
          acc << item
          acc
        end
        p [result, result.equal?(seed)]
      RUBY
    end
  end

  def test_each_with_object_keeps_in_place_mutations
    ["", "  next acc if item == 1\n", "  [item].each { |x| next x + 1 }\n"].each do |guard|
      source = "result = [1, 2].reduce([]) do |acc, item|\n#{guard}  acc << item\n  acc\nend\np result\n"
      fixed = "result = [1, 2].each_with_object([]) do |item, acc|\n#{guard}  acc << item\nend\np result\n"
      assert_correction("Style/EachWithObject", source, fixed)
    end
  end

  def test_multiline_or_keeps_the_first_assignment
    assert_live("(v = a) ||\n  (v = b)\nv\n", output: "1\n1\n2\nnil\n")
  end

  def test_fallback_lookup_in_a_multiline_condition
    assert_untouched(ASSIGNMENT, <<~'RUBY', output: "\"found 1\"\n\"found 2\"\n\"missing\"\n")
      def pick(json, tag)
        if (value = json[tag.to_s]) ||
           (value = json[tag.to_sym])
          return "found #{value}"
        end
        "missing"
      end
      p pick({ "x" => 1 }, :x), pick({ x: 2 }, :x), pick({}, :x)
    RUBY
  end

  live_assignments :short_circuit, {
    and: "(v = a) &&\n  (v = b)\nv\n",
    word_or: "(v = a) or\n  (v = b)\nv\n",
    same_line: "(v = a) || (v = b)\nv\n",
    comments: "(v = a) || # first (v = 0)\n  # v = 0\n  (v = b)\nv\n",
    line_continuation: "(v = a) \\\n  || (v = b)\nv\n",
    nested: "((v = a) || (a.nil? &&\n  (v = b)))\nv\n",
    negated: "!(v = a) ||\n  (v = b)\nv\n",
    modifier: "p :found if (v = a) ||\n            (v = b)\nv\n",
    ternary: "v = a\nb ?\n  (v = 3) :\n  nil\nv\n",
    operator_assignment: "w = a\nv = 1\nw ||=\n  (v = b)\n[v, w]\n",
    attribute_assignment: "h = Struct.new(:k).new(a)\nv = 1\nh.k ||=\n  (v = b)\n[v, h.k]\n",
    index_assignment: "h = { k: a }\nv = 1\nh[:k] ||=\n  (v = b)\n[v, h]\n"
  }

  # The later write may be skipped without any logical operator.
  live_assignments :skipped_write, {
    rescue_modifier: "v = a\n(Integer(b); v = 3) rescue nil\nv\n",
    grouped_while: "v = a\n(v = 2) while b && v != 2\nv\n",
    grouped_until: "v = a\n(v = 2) until b.nil? || v == 2\nv\n",
    pattern_test: "v = a\nb in Integer => v\nv\n",
    nested_pattern_test: "v = a\n{ k: b } in { k: Integer => v }\nv\n",
    lambda_default: "v = a\ng = ->(x = (v = 9)) { x }\nb ? g.call(1) : g.call\nv\n",
    one_branch: "v = a\nif b\n  v = 1\nend\nv\n",
    raised_error: "v = a\nbegin\n  Integer(b)\n  v = 3\nrescue TypeError\n  nil\nend\nv\n",
    loop_break: "v = nil\nloop do\n  v = a\n  break if b\n\n  v = 5\n  break\nend\nv\n",
    early_return: "v = a\nreturn v if b\n\nv = 2\nv\n"
  }

  def test_assigned_value_of_a_pattern_test
    assert_live("x = b in Integer => v\n[a, x, v]\n")
  end

  def test_overwritten_operands_are_still_corrected
    assert_dead("(v = a) ||\n  (v = b)\nv = 3\nv\n", "(a) ||\n  (b)\nv = 3\nv\n")
  end

  def test_unread_operands_are_still_corrected
    assert_dead("(v = a) || # keep\n  (v = b)\nnil\n", "(a) || # keep\n  (b)\nnil\n")
  end

  def test_unconditional_overwrite_is_still_corrected
    assert_dead("v = a\nv = b\nv\n", "a\nv = b\nv\n")
  end

  def test_only_the_dead_assignment_around_a_guarded_write_is_corrected
    assert_dead("v = a\nw = b\nb && (v = 2)\nv\n", "v = a\nb\nb && (v = 2)\nv\n")
  end

  def test_overwrite_within_one_guarded_operand_is_still_corrected
    assert_dead("b && begin\n  v = 1\n  v = a\nend\nv\n", "b && begin\n  1\n  v = a\nend\nv\n")
  end

  def test_correction_keeps_side_effects_in_order
    assert_dead("v = [a, b].each { |i| p i }\np(:next)\n", "[a, b].each { |i| p i }\np(:next)\n")
  end

  def endless(definition, call)
    body = definition.gsub(/^(?=.)/, "  ")
    "#{MUST}class A\n  def self.name = \"Xa\"\n  def name = \"Xb\"\n\n#{body}end\np #{call}\n"
  end

  # An argument of the body call is not a parameter of the definition.
  {
    instance: ["def dev? = T.must(name).start_with?('X')\n", "A.new.dev?"],
    singleton: ["def self.dev? = T.must(name).start_with?('X')\n", "A.dev?"],
    singleton_class: ["class << self\n  def dev? = T.must(name).start_with?('X')\nend\n", "A.dev?"],
    constant_receiver: ["def A.dev? = T.must(name).start_with?('X')\n", "A.dev?"],
    multiline: ["def dev? =\n  T.must(name).start_with?('X')\n", "A.new.dev?"],
    comment: ["def dev? = # why (name)\n  T.must(name).start_with?('X')\n", "A.new.dev?"],
    empty_parentheses: ["def dev?() = T.must(name).start_with?('X')\n", "A.new.dev?"],
    conditional: ["def dev = if T.must(name) then 1 else 2 end\n", "A.new.dev"],
    grouped_receiver: ["def dev? = (name).start_with?('X')\n", "A.new.dev?"],
    nested_calls: ["def dev = T.must(T.must(name))\n", "A.new.dev"],
    interpolation: ["def dev = \"\#{T.must(name)}\"\n", "A.new.dev"],
    used_parameter: ["def dev(tag) = T.must(name) + \"\#{[1].map { |i| \"\#{tag}\#{i}\" }.join}\"\n", "A.new.dev('t')"]
  }.each do |name, (definition, call)|
    define_method(:"test_endless_method_#{name}") do
      assert_untouched(METHOD_ARGUMENT, endless(definition, call))
    end
  end

  def test_endless_method_with_an_unused_parameter
    before = "def ok?(status) = T.must(name).start_with?('X')\n"
    after = "def ok?(_status) = T.must(name).start_with?('X')\n"
    assert_correction(METHOD_ARGUMENT, endless(before, "A.new.ok?(1)"), endless(after, "A.new.ok?(1)"))
  end

  def test_singleton_endless_method_with_an_unused_parameter
    before = "def self.ok?(status) =\n  T.must(name).start_with?('X')\n"
    after = "def self.ok?(_status) =\n  T.must(name).start_with?('X')\n"
    assert_correction(METHOD_ARGUMENT, endless(before, "A.ok?(1)"), endless(after, "A.ok?(1)"))
  end

  def test_unused_block_argument_in_interpolation
    assert_correction(BLOCK_ARGUMENT, <<~'RUBY', <<~'RUBY', output: "total: 1, 3\n")
      list = [[1, 2], [3, 4]]
      puts "total: #{list.map { |a, b| a }.join(', ')}"
    RUBY
      list = [[1, 2], [3, 4]]
      puts "total: #{list.map { |a, _b| a }.join(', ')}"
    RUBY
  end

  def test_unused_block_argument_after_multibyte_text_and_escapes
    assert_correction(BLOCK_ARGUMENT, <<~'RUBY', <<~'RUBY', output: "a\"é 1\n  é 2\n")
      list = [[1, 2]]
      puts "a\"é #{list.map { |a, b| a }.join("\"")}"
      puts <<~TEXT.prepend("  ")
        é #{list.map { |a, b| b }.join}
      TEXT
    RUBY
      list = [[1, 2]]
      puts "a\"é #{list.map { |a, _b| a }.join("\"")}"
      puts <<~TEXT.prepend("  ")
        é #{list.map { |_a, b| b }.join}
      TEXT
    RUBY
  end

  def test_unused_block_argument_in_symbol_regexp_and_word_list
    assert_correction(BLOCK_ARGUMENT, <<~'RUBY', <<~'RUBY', output: ":q1\n/2/\n[\"1\"]\n")
      list = [[1, 2]]
      p :"q#{list.map { |a, b| a }.join}", /#{list.map { |a, b| b }.join}/, %W[#{list.map { |a, b| a }.join}]
    RUBY
      list = [[1, 2]]
      p :"q#{list.map { |a, _b| a }.join}", /#{list.map { |_a, b| b }.join}/, %W[#{list.map { |a, _b| a }.join}]
    RUBY
  end

  def test_block_argument_read_from_a_nested_interpolation
    assert_untouched(BLOCK_ARGUMENT, <<~'RUBY', output: "t: 12\n")
      list = [[1, 2]]
      puts "t: #{list.map { |a, b| "#{a}#{b}" }.join}"
    RUBY
  end

  def test_block_argument_read_from_a_heredoc_opened_in_interpolation
    assert_correction(BLOCK_ARGUMENT, <<~'RUBY', <<~'RUBY', output: "2\n")
      list = [[1, 2]]
      puts "#{list.map { |a, b| <<~TEXT }.join}"
        #{b}
      TEXT
    RUBY
      list = [[1, 2]]
      puts "#{list.map { |_a, b| <<~TEXT }.join}"
        #{b}
      TEXT
    RUBY
  end

  def test_nested_interpolations_correct_only_the_unused_arguments
    assert_correction(BLOCK_ARGUMENT, <<~'RUBY', <<~'RUBY', output: "t: 12\n")
      list = [[1, 2]]
      puts "t: #{list.map { |a, b| "#{list.map { |c, d| "#{a}#{d}" }.join}" }.join}"
    RUBY
      list = [[1, 2]]
      puts "t: #{list.map { |a, _b| "#{list.map { |_c, d| "#{a}#{d}" }.join}" }.join}"
    RUBY
  end

  def test_outer_block_argument_read_inside_an_interpolated_block
    assert_correction(BLOCK_ARGUMENT, <<~'RUBY', <<~'RUBY', output: "1\n")
      [1].each { |o| puts "#{[2].map { |i| o }.join}" }
    RUBY
      [1].each { |o| puts "#{[2].map { |_i| o }.join}" }
    RUBY
  end

  def test_postfix_conditions_run_before_the_assignment
    assert_live("v = a if b; v\n")
    assert_live("v = a if (v = b)\nv\n")
  end

  def test_interpolations_share_live_writes_with_the_enclosing_method
    assert_live(<<~'RUBY')
      v = a
      "#{v = b if b; v}"
    RUBY
    assert_live(<<~'RUBY')
      "#{v = a}"
      "#{v} #{v = b}"
      v
    RUBY
    assert_live(<<~'RUBY')
      [<<~TEXT, v]
        #{v = a}
      TEXT
    RUBY
  end

  def test_interpolated_dead_write_preserves_the_rhs_and_its_side_effects
    source = <<~'RUBY'
      puts "é #{discard = p(a)} #{v = b}"
      v
    RUBY
    assert_dead(source, source.sub("discard = ", ""))
  end

  def test_interpolated_method_names_keep_evaluation_order_and_side_effects
    source = <<~'RUBY'
      class Methods
        def original = "called"
        def unused = "unused"
        alias :"#{name = :copy}" :"#{old = p(:original)}"
        undef :"#{discard = p(:unused)}"
        p new.public_send(name)
      end
    RUBY
    fixed = source.sub("old = ", "").sub("discard = ", "")
    assert_correction(ASSIGNMENT, source, fixed, output: ":original\n:unused\n\"called\"\n")
  end

  def test_interpolated_pattern_keeps_the_assignment_read_by_the_guard
    source = <<~'RUBY'
      case ["abc", "xyz"]
      in ["#{prefix = 'abc'}", "#{discard = p('xyz')}"] if prefix.size == 3
        p prefix
      end
    RUBY
    assert_correction(ASSIGNMENT, source, source.sub("discard = ", ""), output: "\"xyz\"\n\"abc\"\n")
  end

  def test_a_failed_match_can_write_a_value_used_in_the_else_branch
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "2\n")
      value = 1
      case "miss"
      in "#{value = 2}"
        p :matched
      else
        p value
      end
    RUBY
  end

  def test_a_missed_when_clause_and_a_failed_guard_can_change_live_locals
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "2\n")
      value = 1
      case 0
      when (value = 2) then p :matched
      else p value
      end
    RUBY
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "2\n")
      value = 1
      case 0
      in Integer if (value = 2) == 1 then p :matched
      else p value
      end
    RUBY
  end

  def test_an_unexecuted_branch_still_declares_a_local_for_its_sibling
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "nil\n")
      def value = :method
      if false
        value = 2
      else
        p value
      end
    RUBY
    body = "v = a\nif b\n  v = 2\nelse\n  p v\nend\n"
    assert_dead(body, body.sub("v = 2", "2"))
  end

  def test_a_successful_first_alternative_skips_the_next_write
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "1\n")
      v = 1
      case "a"
      in "a" | "#{v = 2}" then p v
      end
    RUBY
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "1\n")
      v = 1
      case 1
      when 1, (v = 2) then p v
      end
    RUBY
  end

  def test_interpolated_shorthand_uses_live_values
    assert_untouched(ASSIGNMENT, <<~'RUBY', output: "1\n")
      def fetch(value:) = value
      value = 1
      puts "#{fetch(value:)}"
    RUBY
    assert_untouched(METHOD_ARGUMENT, <<~'RUBY', output: "2\n")
      def fetch(value:) = value
      def sample(value)
        "#{fetch(value:)}"
      end
      puts sample(2)
    RUBY
    assert_untouched(BLOCK_ARGUMENT, <<~'RUBY', output: "3\n")
      def fetch(value:) = value
      puts "#{[3].map { |value| "#{fetch(value:)}" }.join}"
    RUBY
  end

  def test_block_reads_previous_value_if_reassignment_raises
    assert_untouched(ASSIGNMENT, <<~'RUBY', output: "fallback\n")
      [1].each do
        v = 'fallback'
        v = raise('expected')
      rescue RuntimeError
        puts v
      end
    RUBY
  end

  def test_nested_interpolation_sees_binding_and_compound_reads
    assert_untouched(BLOCK_ARGUMENT, <<~'RUBY', output: "2\n")
      puts "#{[2].map { |x| "#{binding.local_variable_get(:x)}" }.join}"
    RUBY
    assert_untouched(BLOCK_ARGUMENT, <<~'RUBY', output: "4\n")
      puts "#{[3].map { |x| "#{x += 1}" }.join}"
    RUBY
    assert_untouched(BLOCK_ARGUMENT, <<~'RUBY', output: "4\n")
      puts "#{[4].map { |x| <<~TEXT }.join}"
        #{binding.local_variable_get(:x)}
      TEXT
    RUBY
  end

  def test_block_argument_read_through_a_binding_in_interpolation
    assert_untouched(BLOCK_ARGUMENT, <<~'RUBY', output: "1\n")
      [1].each { |o| puts "#{binding.local_variable_get(:o)}" }
    RUBY
  end

  # RuboCop 1.93.0 applies these edits even in safe mode. Preserve the
  # diagnostic and require an explicit request for unsafe correction.
  def assert_unsafe_only(cop, source, expected)
    assert_equal expected, execute(source)
    File.write(@path, source)
    findings = check(cop)
    refute_empty findings
    assert_equal [cop], findings.map { |d| d.fetch("code") }.uniq
    2.times do
      assert_equal findings, check(cop, "--fix")
      assert_equal source, File.read(@path)
      assert_equal expected, execute(File.read(@path))
    end

    # The RuboCop-compatible entry point must keep the same safety decision.
    out, err, status = Open3.capture3(BINARY, "rubocop", "-a", "--cache", "false", "--format", "json",
                                      "--only", cop, File.basename(@path), chdir: @dir)
    assert_equal 1, status.exitstatus, "#{out}\n#{err}"
    offenses = JSON.parse(out).fetch("files").first.fetch("offenses")
    assert_equal findings.size, offenses.size
    offenses.each do |offense|
      assert_equal cop, offense.fetch("cop_name")
      refute offense.fetch("corrected")
      refute offense.dig("correction", "safe") if offense.key?("correction")
    end
    assert_equal source, File.read(@path)
    assert_equal expected, execute(File.read(@path))
  end

  def test_rename_would_capture_a_different_name
    assert_unsafe_only(METHOD_ARGUMENT, "def _x = 2\ndef sample(x) = _x\np sample(1)\n", "2\n")
    assert_unsafe_only(METHOD_ARGUMENT, "def sample(x, _x) = _x\np sample(1, 2)\n", "2\n")
    assert_unsafe_only(METHOD_ARGUMENT, "def _x = 2\ndef sample(x, y = _x) = y\np sample(1)\n", "2\n")
    assert_unsafe_only(BLOCK_ARGUMENT, "_x = 2\n[1].each { |x| p _x }\n", "2\n")
    assert_unsafe_only(BLOCK_ARGUMENT, <<~'RUBY', "2\n")
      _x = 2
      puts "#{[1].map { |x| "#{"#{_x}"}" }.join}"
    RUBY
  end

  def test_overwrite_can_be_skipped
    ["a&.foo((v = 2))", "a&.k = (v = 2)", "defined?(v = 2)"].each do |guard|
      assert_unsafe_only(ASSIGNMENT, "def f(a)\n  v = 1\n  #{guard}\n  v\nend\np f(nil)\n", "1\n")
    end
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "[1, 2]\n")
      def f(a)
        case a
        when (v = 1), (v = 2)
          v
        end
      end
      p [f(1), f(2)]
    RUBY
  end

  def test_guard_before_the_reading_branch_skips_both_write_and_read
    method = <<~'RUBY'
      def sample(stop, flag)
        v = 1
        return if stop
        if flag
          v = 2
          p v
        end
      end
      sample(true, true)
      sample(false, true)
    RUBY
    block = <<~'RUBY'
      [nil, true].each do |flag|
        v = 1
        next if flag.nil?
        if flag
          v = 2
          p v
        end
      end
    RUBY
    [method, block].each do |source|
      assert_correction(ASSIGNMENT, source, source.sub("v = 1", "1"), output: "2\n")
    end
  end

  def test_next_can_carry_an_assignment_to_an_earlier_read
    source = <<~'RUBY'
      xs = [:skip, :read]
      v = 0
      while (x = xs.shift)
        p v
        v = 1
        next if x == :skip
        v = 2
      end
    RUBY
    assert_unsafe_only(ASSIGNMENT, source, "0\n1\n")
    dead = source.sub("v = 0\n", "").sub("  p v\n", "").sub("  v = 2", "  v = 2\n  p v")
    assert_correction(ASSIGNMENT, dead, dead.sub("v = 1", "1"), output: "2\n")
  end

  def test_break_in_the_overwrite_rhs_can_leave_the_old_value_live
    source = <<~'RUBY'
      def sample(stop)
        while true
          v = 1
          v = (break if stop; 2)
          break
        end
        v
      end
      p [sample(true), sample(false)]
    RUBY
    assert_unsafe_only(ASSIGNMENT, source, "[1, 2]\n")
    dead = source.sub("    break\n  end\n  v", "    break v\n  end")
    assert_correction(ASSIGNMENT, dead, dead.sub("v = 1", "1"), output: "[nil, 2]\n")
  end

  def test_a_skipped_write_in_the_reading_branch_keeps_the_fallback
    source = <<~'RUBY'
      def sample(receiver, flag)
        v = 1
        if flag
          receiver&.call((v = 2))
          p v
        end
      end
      sample(nil, true)
      sample(->(x) { x }, true)
      sample(nil, false)
    RUBY
    assert_unsafe_only(ASSIGNMENT, source, "1\n2\n")
  end

  def test_break_can_skip_the_overwrite_and_the_only_read
    [true, false].each do |read_after_loop|
      source = <<~RUBY
        def sample(stop)
          while true
            v = 1
            if stop
              break
            end
            v = 2
            #{read_after_loop ? "break" : "break v"}
          end
          #{read_after_loop ? "v" : ""}
        end
        p [sample(true), sample(false)]
      RUBY
      edited = source.sub("v = 1", "1")
      if read_after_loop
        assert_unsafe_only(ASSIGNMENT, source, "[1, 2]\n")
      else
        assert_correction(ASSIGNMENT, source, edited, output: "[nil, 2]\n")
      end

      File.write(@path, source)
      2.times do
        out, err, status = Open3.capture3(BINARY, "rubocop", "-A", "--cache", "false",
                                         "--only", ASSIGNMENT, "sample.rb", chdir: @dir)
        assert status.success?, "#{out}\n#{err}"
        assert_equal edited, File.read(@path)
      end
    end
  end

  def test_loop_control_can_skip_the_later_write
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "[1, 2]\n")
      def f(b)
        while true
          v = 1
          break if b
          v = 2
          break
        end
        v
      end
      p [f(true), f(false)]
    RUBY
    assert_unsafe_only(ASSIGNMENT, <<~'RUBY', "1\n")
      def f
        i = 0
        while (i += 1) < 2
          v = 1
          next if i.odd?
          v = 2
        end
        v
      end
      p f
    RUBY
  end

  def test_behavior_preserves_non_offenses
    assert_untouched("Style/SelfAssignment", "z = 3\nz = z + 1, 2\np z\n")
    assert_untouched("Style/RedundantBegin", "p [begin; 2; 3; end]\n")
    assert_untouched("Layout/SpaceAfterNot", "x = true\np x.!\np false\n")
  end

  def test_splat_expansion_keeps_argument_order_and_stops_at_an_exception
    source = <<~'RUBY'
      def record(value)
        puts value
        raise "stop" if value == :fail
        value
      end
      [:ok, :fail].each do |middle|
        begin
          p(*[record(:first), record(middle), record(:last)])
        rescue RuntimeError => error
          puts error.message
        ensure
          puts :done
        end
      end
    RUBY
    expected = source.sub("p(*[", "p(").sub("])", ")")
    assert_correction("Lint/RedundantSplatExpansion", source, expected,
                      output: "first\nok\nlast\n:first\n:ok\n:last\ndone\nfirst\nfail\nstop\ndone\n")
  end

  def test_redundant_return_keeps_short_circuit_and_result
    source = <<~'RUBY'
      def choose(value)
        return value || p(:fallback)
      end
      p [choose(:first), choose(nil)]
    RUBY
    assert_correction("Style/RedundantReturn", source, source.sub("return ", ""),
                      output: ":fallback\n[:first, :fallback]\n")
  end

  def test_combined_corrections_keep_effects_return_values_and_comments
    source = <<~'RUBY'
      def sample(unused)
        dropped = puts("café")  # preserve
        return 42
      end
      p sample(nil)
    RUBY
    expected = <<~'RUBY'
      def sample(_unused)
        puts("café")  # preserve
        42
      end
      p sample(nil)
    RUBY
    rules = [ASSIGNMENT, METHOD_ARGUMENT, "Style/RedundantReturn"]
    # A correction normalizes the source buffer to LF, including across passes.
    [rules, rules.reverse].each do |order|
      assert_correction(order.join(","), source.gsub("\n", "\r\n"), expected, output: "café\n42\n")
    end
  end

  def rubocop_autocorrect(cop)
    out, err, status = Open3.capture3(BINARY, "rubocop", "-a", "--cache", "false", "--format", "json",
                                     "--only", cop, File.basename(@path), chdir: @dir)
    assert_includes [0, 1], status.exitstatus, "#{out}\n#{err}"
    assert_equal 1, JSON.parse(out).dig("summary", "inspected_file_count")
  end

  # Some of these edits can be made safe by grouping an expression. Others
  # must be withheld. Either way the program must still run, produce the same
  # output and reach a fixed point with both safe entry points.
  def assert_preserves_behavior(cop, source)
    File.write(@path, source)
    original = execute(source)
    refute_empty check(cop), "No diagnostic for #{cop} in #{source}"
    check(cop, "--fix")
    fixed = File.read(@path)
    assert_equal original, execute(fixed), "#{cop} changed behavior:\n#{fixed}"
    check(cop, "--fix")
    assert_equal fixed, File.read(@path), "A second check --fix changed the result"

    # Exercise the compatibility entry point independently on the original input.
    File.write(@path, source)
    rubocop_autocorrect(cop)
    assert_equal fixed, File.read(@path), "rubocop -a and check --fix disagreed"
    rubocop_autocorrect(cop)
    assert_equal fixed, File.read(@path), "A second rubocop -a changed the result"
  end

  {
    positional_hash: ["Lint/RedundantSplatExpansion", <<~'RUBY'],
      def f(*args, **kwargs)
        p [args, kwargs]
      end
      f(*[a: 1])
    RUBY
    regex_escape: ["Style/RedundantRegexpCharacterClass", <<~'RUBY'],
      p /(a)\1[1]/.match?("aa1")
    RUBY
    octal_boundary: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p "\1#{2}".bytes
    RUBY
    octal_two_edits: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p "\1#{nil}#{2}".bytes
    RUBY
    heredoc_indent: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p <<~A
        #{"  foo"}
      A
    RUBY
    heredoc_terminator: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p <<A
      #{'A'}
      text
      A
    RUBY
    signed_power: ["Style/OperatorMethodCall", "p(-2.**(2))\n"],
    operator_not: ["Style/OperatorMethodCall", "x = 3\np !x.==(3)\n"],
    operator_argument: ["Style/OperatorMethodCall", "x = 3\ny = x.* 1 + 2\np y\n"],
    implicit_block: ["Style/ExplicitBlockArgument", <<~'RUBY'],
      def emit
        [1].each { |v| yield v }
      end
      begin
        p emit.class
      rescue LocalJumpError
        puts :no_block
      end
    RUBY
    many_yields: ["Style/ExplicitBlockArgument", <<~'RUBY'],
      def pairs
        yield 1, 2
      end
      def emit
        pairs { |v| yield v }
      end
      emit { |*items| p items }
    RUBY
    underscore_use: [ASSIGNMENT, "def f\n  _ = :keep\n  a, b = 1, 2\n  p [_, b]\nend\nf\n"],
    exception_observes_assignment: ["Style/ParallelAssignment", <<~'RUBY'],
      def sample
        a = 1
        a, b = 2, Integer("bad")
        p [a, b]
      rescue ArgumentError
        p a
      end
      sample
    RUBY
    parallel_reader: ["Style/ParallelAssignment", "def x = @x\n@x = 1\n@x, b = 6, x\np b\n"],
    block_local_separator: ["Style/Semicolon", "[1].each { |x; y| y = x; p y }\n"],
    keyword_precedence: ["Style/TernaryParentheses", "a = b = true\np((a and b) ? 1 : 2)\n"],
    list_result: ["Style/RedundantAssignment", "def sample\n  x = 1, 2\n  x\nend\np sample\n"],
    return_splat: ["Style/RedundantAssignment", "def sample\n  x = *nil\n  x\nend\np sample\n"],
    lambda_no_parameters: ["Style/Lambda", "p lambda { || 1 }.call\n"],
    joined_heredocs: ["Layout/HeredocIndentation", <<~'RUBY'],
      p <<~A + <<~'B'
        first
      A
      second
      B
    RUBY
    rescue_names: ["Naming/RescuedExceptionsVariableName", <<~'RUBY'],
      def sample
        a = begin
          raise 'first'
        rescue => ex
          ex.message
        end
        b = begin
          raise 'second'
        rescue => ex
          ex.message
        end
        p [a, b]
      end
      sample
    RUBY
    rescue_instance: ["Naming/RescuedExceptionsVariableName", "begin\n  raise 'failure'\nrescue => @err\n  p @err.message\nend\n"],
    lhs_dependency: ["Style/ParallelAssignment", "i = 0\nx = []\ni, x[i] = 1, 9\np [i, x]\n"],
    interpolated_dependency: ["Style/ParallelAssignment", <<~'RUBY'],
      a = 1
      a, c = 5, "#{a}"
      p [a, c]
    RUBY
    assignment_value: ["Style/ParallelAssignment", "def sample\n  a, b = 1, 2\nend\np sample\n"],
    renamed_index: [ASSIGNMENT, "def sample\n  k = :a\n  h = {}\n  k, h[k] = 1, 2\n  h\nend\np sample\n"],
    rescue_command: ["Style/RescueModifier", "p Integer('x'), 2 rescue p :caught\n"],
    rescue_ternary: ["Style/RescueModifier", "p true ? Integer('x') : 2 rescue p :caught\n"],
    removed_local: ["Lint/LiteralAsCondition", "a = 1 if false\np a\n"],
    branch_value: ["Lint/LiteralAsCondition", "x = if true\n  p :first\n  :second\nend\np x\n"],
    evaluated_condition: ["Lint/LiteralAsCondition", "[p(1)] && p(2)\n"],
    ternary_guard: ["Style/SoleNestedConditional", "a = b = true\nc = d = false\nif a ? b : c\n  p :wrong if d\nend\n"],
    operator_order: ["Style/OperatorMethodCall", "x = 3\np x.+(1) * 2\n"],
    block_arity: ["Style/ExplicitBlockArgument", "def sample\n  [1].each { yield }\nend\nsample { |v| p v }\n"],
    block_destructure: ["Style/ExplicitBlockArgument", <<~'RUBY'],
      def sample
        { a: 1 }.each { |k, v| yield k, v }
      end
      sample { |*args| p args }
    RUBY
    numbered_parameter: ["Style/EachForSimpleLoop", "(1..3).each { p _1 }\n"],
    loop_return: ["Style/EachForSimpleLoop", "def sample\n  (1..3).each { p :x }\nend\np sample\n"],
    implicit_local: ["Style/RedundantSelf", "def v = :method\n/(?<v>.)/ =~ 'a'\np self.v\n"],
    toplevel_accessor: ["Style/TrivialAccessors", "def v = @v\n@v = 3\np v\n"],
    return_value: ["Lint/TopLevelReturnWithArgument", "return (p 6)\n"],
    literal_array: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p "values: #{[1,2]}"
    RUBY
    literal_rational: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p "rational: #{1r}"
    RUBY
    literal_regex: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p /a#{'\.'}b/.match?('acb')
    RUBY
    regexp_delimiters: ["Lint/LiteralInInterpolation", <<~'RUBY'],
      p /a#{'\/'}b/.source
      p /a#{'\\\\/'}b/.source
      p /a#{'\\\\\\/'}b/.source
    RUBY
    regexp_assertion: ["Style/RedundantRegexpCharacterClass", "p /[\\A]/.match?('x')\n"],
    splat_assignment: ["Lint/RedundantSplatExpansion", "a, b = *[1], 2\np [a, b]\n"],
    grouped_assignment: ["Style/RedundantCondition", "a = nil\nx = if a then a else b, c = 1, 2 end\np x\n"]
  }.each do |name, (cop, source)|
    define_method("test_behavior_#{name}") { assert_preserves_behavior(cop, source) }
  end

  def test_multiple_comparison_preserves_equality_receiver
    assert_unsafe_only("Style/MultipleComparison", <<~RUBY, "true\n")
      x = Object.new
      def x.==(other)
        other == 'a'
      end
      matched = x == 'a' || x == 'b'
      p matched
    RUBY
  end

  def test_multiple_comparison_preserves_reads
    ["queue.shift == 1 || queue.shift == 2", "1 == queue.shift || 2 == queue.shift"].each do |comparison|
      assert_unsafe_only("Style/MultipleComparison", <<~RUBY, "[true, []]\n[true, [2]]\n")
        [[0, 2], [1, 2]].each do |queue|
          matched = #{comparison}
          p [matched, queue]
        end
      RUBY
    end
    assert_unsafe_only("Style/MultipleComparison", <<~RUBY, "[true, 2]\n")
      def take
        @calls += 1
      end
      @calls = 0
      matched = take == 0 || take == 2
      p [matched, @calls]
    RUBY
  end

  def test_or_assignment_keeps_fallback_statements_together
    assert_unsafe_only("Style/OrAssignment", <<~RUBY, "[:cached, []]\n[42, [:miss, :load]]\n")
      [:cached, nil].each do |value|
        events = []
        value = if value
                  value
                else
                  events << :miss
                  events << :load
                  42
                end
        p [value, events]
      end
    RUBY
  end

  def test_or_assignment_preserves_keyword_and
    assert_unsafe_only("Style/OrAssignment", <<~RUBY, "[:cached, []]\n[42, [:miss, :load]]\n")
      [:cached, nil].each do |value|
        events = []
        miss = -> { events << :miss }
        load_it = -> { events << :load; 42 }
        value = if value
                  value
                else
                  miss.call and load_it.call
                end
        p [value, events]
      end
    RUBY
  end

  def test_or_assignment_preserves_guard_results
    ["value = 42 unless value", "unless value\n  value = 42\nend"].each do |guard|
      assert_unsafe_only("Style/OrAssignment", <<~RUBY, "[nil, 42]\n")
        def configure(value)
          #{guard}
        end
        p [configure(7), configure(nil)]
      RUBY
      assert_unsafe_only("Style/OrAssignment", <<~RUBY, "[nil, 42]\n")
        results = [7, nil].map do |value|
          #{guard}
        end
        p results
      RUBY
    end
  end

  def test_not_keeps_relational_comparisons_with_nan
    %w[< > <= >=].each do |operator|
      assert_unsafe_only("Style/Not", "x = Float::NAN\np((not x #{operator} 1.0))\n", "true\n")
    end
    assert_correction("Style/Not", "x = 1\np((not x == 2))\n", "x = 1\np((x != 2))\n", output: "true\n")
    assert_correction("Style/Not", "x = nil\np((not x))\n", "x = nil\np((!x))\n", output: "true\n")
  end

  def test_operator_parameter_is_not_renamed_over_another_name
    cop = "Naming/BinaryOperatorParameterName"
    [["other = 5\n    x + other", ""], ["x + other", "  def other = 5\n"],
     ["x + \"\#{other}\".to_i", "  def other = 5\n"], ["[5].sum { |other| x + other }", ""]].each do |body, extra|
      assert_unsafe_only(cop, "class Box\n#{extra}  def +(x)\n    #{body}\n  end\nend\np Box.new + 1\n", "6\n")
    end
    assert_correction(cop, "class Box\n  def +(x) = x.other + x\nend\nclass Integer\n  def other = 5\nend\np Box.new + 1\n",
                      "class Box\n  def +(other) = other.other + other\nend\nclass Integer\n  def other = 5\nend\np Box.new + 1\n",
                      output: "6\n")
  end

  def test_regexp_escape_cannot_form_a_class_intersection
    cop = "Style/RedundantRegexpEscape"
    ['[a&\&b]', '[a\&&b]'].each do |pattern|
      assert_unsafe_only(cop, "p '&'.match?(/#{pattern}/)\n", "true\n")
    end
    assert_correction(cop, "p '&'.match?(/[a\\&b]/)\n", "p '&'.match?(/[a&b]/)\n", output: "true\n")
  end

  def test_trailing_underscore_is_kept_while_something_reads_it
    cop = "Style/TrailingUnderscoreVariable"
    ["p [a, _]", "p [a, \"\#{_}\".to_i]", "[1].each { p [a, _] }"].each do |read|
      assert_unsafe_only(cop, "a, _ = 1, 2\n#{read}\n", "[1, 2]\n")
    end
    assert_correction(cop, "a, _ = [1, 2]\np a\n", "a, = [1, 2]\np a\n", output: "1\n")
  end

  def test_self_assignment_branch_keeps_a_used_value
    cop = "Style/RedundantSelfAssignmentBranch"
    ["x = c ? x : 5", "x = c ? 5 : x", "x = if c\n    x\n  else\n    5\n  end"].each do |body|
      source = "def sample(x, c)\n  #{body}\nend\np [sample(1, true), sample(1, false)]\n"
      assert_unsafe_only(cop, source, execute(source))
    end
    assert_correction(cop, "def sample(x, c)\n  x = c ? x : 5\n  x\nend\np [sample(1, true), sample(1, false)]\n",
                      "def sample(x, c)\n  x = 5 unless c\n  x\nend\np [sample(1, true), sample(1, false)]\n",
                      output: "[1, 5]\n")
  end

  def test_keyword_order_keeps_defaults_that_name_a_later_parameter
    cop = "Style/KeywordParametersOrder"
    ["b", "[b].first", "\"\#{b}\".to_i"].each do |default|
      assert_unsafe_only(cop, "def b = 9\ndef sample(a: #{default}, b:) = [a, b]\np sample(b: 1)\n", "[9, 1]\n")
    end
    assert_correction(cop, "def sample(a: 9, b:) = [a, b]\np sample(b: 1)\n",
                      "def sample(b:, a: 9) = [a, b]\np sample(b: 1)\n", output: "[9, 1]\n")
  end

  def test_reverse_each_keeps_a_used_result
    cop = "Performance/ReverseEach"
    File.write(File.join(@dir, ".rubocop.yml"), "plugins: rubocop-performance\n#{CONFIG}")
    ["def sample = [1, 2].reverse.each { |x| x }\n", "def sample\n  [1, 2].reverse.each { |x| x }\nend\n"].each do |body|
      assert_unsafe_only(cop, "#{body}p sample\n", "[2, 1]\n")
    end
    assert_correction(cop, "def sample\n  [1, 2].reverse.each { |x| p x }\n  nil\nend\nsample\n",
                      "def sample\n  [1, 2].reverse_each { |x| p x }\n  nil\nend\nsample\n", output: "2\n1\n")
  end

  def test_empty_parentheses_call_a_method_shadowed_outside_an_interpolation
    cop = "Style/MethodCallWithoutArgsParentheses"
    assert_untouched(cop, "def t = 3\nt = 1\np \"\#{t()}\"\n", output: "\"3\"\n")
    assert_untouched(cop, "def t = 3\nt = 1\nputs <<~TEXT\n  \#{[0].map { t() }}\nTEXT\n", output: "[3]\n")
    assert_correction(cop, "def t = 3\np \"\#{t()}\"\n", "def t = 3\np \"\#{t}\"\n", output: "\"3\"\n")
  end

  # The cases below come from public projects whose tests failed after a fix.
  def test_anonymous_forwarding_adds_parentheses
    cop = "Style/ArgumentsForwarding"
    head = "def show(*values) = p(values)\n"
    assert_correction(cop, "#{head}def sample(first, *args)\n  if first\n    show first, *args\n  end\nend\nsample(1, 2, 3)\n",
                      "#{head}def sample(first, *)\n  if first\n    show(first, *)\n  end\nend\nsample(1, 2, 3)\n",
                      output: "[1, 2, 3]\n")
    # A bare `*` here would take the next line as its operand.
    assert_correction(cop, "#{head}def sample(*args)\n  show 0, *args\n  [9]\nend\nsample(1)\n",
                      "#{head}def sample(*)\n  show(0, *)\n  [9]\nend\nsample(1)\n", output: "[0, 1]\n")
  end

  def test_block_forwarding_follows_the_parameter_everywhere
    cop = "Naming/BlockForwarding"
    assert_correction(cop, "def run = yield\ndef sample(&block)\n  \"<\#{run(&block)}>\"\nend\np sample { 1 }\n",
                      "def run = yield\ndef sample(&)\n  \"<\#{run(&)}>\"\nend\np sample { 1 }\n", output: "\"<1>\"\n")
    assert_untouched(cop, "def run = yield\ndef sample(&block)\n  run(&block.itself)\nend\np sample { 1 }\n", output: "1\n")
  end

  def test_block_forwarding_leaves_a_shadowing_parameter
    source = "def run = yield\ndef sample(&block)\n  ->(&block) { run(&block) }.call { 2 }\nend\np sample { 1 }\n"
    assert_equal "2\n", execute(source)
    File.write(@path, source)
    check("Naming/BlockForwarding", "--fix")
    assert_equal "2\n", execute(File.read(@path))
  end

  def test_parentheses_around_several_statements_are_kept
    cop = "Style/RedundantParentheses"
    ["; ", "\n "].each do |separator|
      assert_untouched(cop, "a = []\nstop = true\n(a.push(1.abs)#{separator}a.push(2)) unless stop\np a\n", output: "[]\n")
      assert_untouched(cop, "def sample(n: (p(1.abs)#{separator}2.abs)) = n\np sample\n", output: "1\n2\n")
    end
  end

  def test_redundant_line_break_keeps_separate_statements
    cop = "Layout/RedundantLineBreak"
    File.write(File.join(@dir, ".rubocop.yml"), "#{CONFIG}#{cop}:\n  Enabled: true\n")
    assert_untouched(cop, "MAP = { 1 => 2 }\nkey = 1\nvalue = MAP[key]\n\n::Kernel.p(value)\n", output: "2\n")
    assert_untouched(cop, "def id(x = 7) = x\na = 1\np a if a && (b = id\n           id 3\n           b)\np b\n", output: "1\n7\n")
  end

  def test_top_level_return_ignores_parameter_defaults
    assert_untouched("Lint/TopLevelReturnWithArgument",
                     "def sample(value = nil || (return 5)) = value\np [sample, sample(1)]\n", output: "[5, 1]\n")
  end

  # The cases below were cut down from programs that script/random_programs.rb
  # generated. Each one lost or moved a value under a safe correction.
  def assert_kept(cop, source)
    original = execute(source)
    File.write(@path, source)
    check(cop, "--fix")
    assert_equal original, execute(File.read(@path)), File.read(@path)
  end

  def test_assignment_survives_an_overwrite_in_another_branch
    assert_kept(ASSIGNMENT, <<~RUBY)
      def sample(codes)
        start = nil
        found = []
        codes.each_with_index do |code, at|
          case code
          when 1
            start = at
          when 2
            begin
              found << start if start
              start = nil
            end
          end
        end
        while (code = codes.shift)
          if code == 1
            start = code
          else
            begin
              found << start if start
              start = nil
            end
          end
        end
        found
      end
      p sample([1, 2, 1, 2])
    RUBY
  end

  def test_assignment_in_a_condition_survives_a_skipped_body
    assert_kept(ASSIGNMENT, "def sample(a)\n  if (x = a)\n    begin\n      x = 0\n    end\n  end\n  x\nend\np sample(false), sample(1)\n")
    assert_kept(ASSIGNMENT, "def sample(a)\n  if a == 1\n    2\n  elsif (x = a)\n    x, z = 0, 1\n    p z\n  end\n  x\nend\np sample(false), sample(3)\n")
    assert_kept(ASSIGNMENT, "def sample(a)\n  case 1\n  when (x = a)\n    x = 0\n  end\n  x\nend\np sample(1), sample(2)\n")
    assert_kept(ASSIGNMENT, "def sample(a)\n  while (x = a.shift)\n    x = 0\n  end\n  x\nend\np sample([1, false])\n")
  end

  def test_assignment_survives_an_overwrite_that_fails_or_is_skipped
    assert_kept(ASSIGNMENT, "def sample\n  y = 1\n  if (y = Integer('x'))\n    2\n  end\nrescue ArgumentError\n  y\nend\np sample\n")
    assert_kept(ASSIGNMENT, "def sample(list)\n  y = 1\n  begin\n    for y in list\n    end\n  rescue NoMethodError\n    y\n  end\nend\np sample(5)\n")
    assert_kept(ASSIGNMENT, "def sample(list)\n  x = 9\n  until list.empty?\n    next unless (x = list.shift)\n\n    x = 7\n  end\n  x\nend\np sample([1, nil])\n")
  end

  # RuboCop swaps the branches and turns else into elsif in the same pass.
  def test_branch_swap_keeps_each_condition_with_its_branch
    source = "def sample(a, b)\n  if !a\n    :first\n  else\n    :second if b\n  end\nend\n#{CALLS}p sample(nil, nil)\n"
    assert_kept("Style/NegatedIfElseCondition,Style/IfInsideElse", source)
  end

  def test_pattern_guard_does_not_swallow_an_end
    guard = "case [a, 1]\n  in [Integer, 1] if b\n    p :matched\n  else\n    p :other\n  end"
    assert_kept("Style/UnlessElse", "def sample(a, b)\n  if a\n  unless b\n  #{guard}\n  end\n  else\n    :none\n  end\nend\n#{CALLS}")
    assert_kept("Style/Next", "def sample(a, b)\n  [1].each do\n  #{guard}\n  end\n  if a\n    p 1\n    p 2\n    p 3\n  end\nend\n#{CALLS}")
  end

  def test_next_does_not_discard_a_return_in_progress
    assert_kept("Style/Next", "def sample\n  [1].each do\n    return 5\n  ensure\n    unless false\n      p 1\n      p 2\n      p 3\n    end\n  end\nend\np sample\n")
  end

  def test_renames_keep_a_shorthand_hash_key
    assert_correction("Naming/BinaryOperatorParameterName",
                      "class Box\n  def +(x) = { x: }\nend\np Box.new + 1\n",
                      "class Box\n  def +(other) = { x: other }\nend\np Box.new + 1\n")
    File.write(File.join(@dir, ".rubocop.yml"), "#{CONFIG}Style/SingleLineBlockParams:\n  Enabled: true\n")
    assert_kept("Style/SingleLineBlockParams", "p [1, 2].reduce { |x, y| p({ x:, y: }); x + y }\n")
    assert_kept("Style/SingleLineBlockParams", "acc = 5\np [1, 2].reduce { |x, y| acc + y }, acc\n")
  end

  def test_renames_keep_code_that_reads_locals_by_name
    assert_kept("Naming/BinaryOperatorParameterName", "class Box\n  def +(x) = eval('x')\nend\np Box.new + 1\n")
    assert_kept(METHOD_ARGUMENT, "def sample(x) = eval('x')\np sample(1)\n")
    assert_kept(BLOCK_ARGUMENT, "_x = 2\n[1].each { |x| _x = 5 }\np _x\n")
    assert_kept("Style/TrailingUnderscoreVariable", "a, _ = 1, 2\np a, eval('_')\n")
    assert_kept("Style/ArgumentsForwarding", "def show(*a) = p(a)\ndef sample(*args)\n  p binding.local_variables\n  show(*args)\nend\nsample(1)\n")
    assert_kept("Naming/BlockForwarding", "def run = yield\ndef sample(&block)\n  p eval('block').call\n  run(&block)\nend\np sample { 1 }\n")
  end

  def test_forwarding_inside_an_interpolation
    assert_correction("Style/ArgumentsForwarding", "def show(*a) = a.sum\ndef sample(*args) = \"<\#{show(*args)}>\"\np sample(1, 2)\n",
                      "def show(*a) = a.sum\ndef sample(*) = \"<\#{show(*)}>\"\np sample(1, 2)\n", output: "\"<3>\"\n")
  end

  def test_empty_literal_keeps_a_class_defined_in_the_file
    assert_kept("Style/EmptyLiteral", "module Box\n  class Hash\n    def initialize = p(:built)\n  end\n  Hash.new\nend\n")
  end
end

class FuzSafeFixesTest
  def test_splatted_returns_preserve_array_coercion
    source = "def a(x)\n  return *x\nend\np a(1), a(nil), a(1..2)\n"
    assert_correction("Style/RedundantReturn", source, source.sub("return *x", "[*x]"), output: "[1]\n[]\n[1, 2]\n")
  end

  def test_regexp_escape_keeps_literal_interpolation
    assert_unsafe_only("Style/RedundantRegexpEscape", <<~'RUBY', "true\nfalse\n")
      @_id = "other"
      pattern = /#@\_id/
      p pattern.match?('#@_id'), pattern.match?('other')
    RUBY
  end

  # A small executable DSL records matcher dispatch and hook order without
  # loading any project code or requiring the RSpec gem.
  def spec_file
    @path = File.join(@dir, "sample_spec.rb")
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "plugins: [rubocop-rspec]\n")
  end

  def test_compact_equality_keeps_argument
    spec_file
    source = <<~RUBY
      def it = yield
      def expect(x) = self
      def self.to(result) = p(result)
      def be = 42
      def eq(x) = (x == 42)
      it { expect(42).to be ==42 }
    RUBY
    assert_correction("RSpec/Eq", source, source.sub("be ==42", "eq(42)"), output: "true\n")
  end

  def test_be_match_keeps_predicate_dispatch
    spec_file
    assert_unsafe_only("RSpec/RedundantPredicateMatcher", <<~'RUBY', "false\n")
      def expect(x) = self
      def self.to(result) = p(result)
      def be_match(pattern) = 'foo'.match?(pattern)
      def match(pattern) = true
      expect('foo').to be_match('FOO')
    RUBY
  end

  def test_scattered_hooks_keep_eager_setup_order
    spec_file
    assert_unsafe_only("RSpec/ScatteredSetup", <<~'RUBY', ":a\n:user\n:touch\n")
      def describe(*) = yield
      def before = yield
      def let!(*) = yield
      describe 'setup' do
        before { p :a }
        let!(:user) { p :user }
        before { p :touch }
      end
    RUBY
  end

  def test_scattered_hooks_keep_heredoc_body
    spec_file
    assert_unsafe_only("RSpec/ScatteredSetup", <<~'RUBY', "first\nsecond\n")
      def describe(*) = yield
      def before = yield
      describe 'setup' do
        before do
          puts <<~TEXT
            first
          TEXT
        end
        before { puts 'second' }
      end
    RUBY
  end

  def test_splat_with_other_return_values
    source = "def a(ids)\n  return *ids, :ready\nend\np a([1, 2])\n"
    assert_correction("Style/RedundantReturn", source, source.sub("return *ids, :ready", "[*ids, :ready]"),
                      output: "[1, 2, :ready]\n")
  end

  def test_regexp_character_class_does_not_extend_variable
    assert_unsafe_only("Style/RedundantRegexpCharacterClass", <<~'RUBY', "true\nfalse\n")
      @bar = 'b'
      @bara = 'other'
      pattern = /#@bar[a]/
      p pattern.match?('ba'), pattern.match?('other')
    RUBY
  end

  def test_message_chain_preserves_quoted_symbol
    spec_file
    source = <<~'RUBY'
      def receive_message_chain(hash) = p(hash)
      def receive(name) = (@name = name; self)
      def self.and_return(value) = p({@name => value})
      receive_message_chain('bar-baz': 42)
    RUBY
    assert_correction("RSpec/SingleArgumentMessageChain", source,
                      source.sub("receive_message_chain('bar-baz': 42)", "receive(:'bar-baz').and_return(42)"))
  end

  def test_after_hooks_keep_reverse_order
    spec_file
    assert_unsafe_only("RSpec/ScatteredSetup", <<~'RUBY', "second\nfirst\n")
      def describe(*) = yield
      def after(&hook) = (@hooks ||= []).unshift(hook)
      describe 'cleanup' do
        after { puts 'first' }
        after { puts 'second' }
      end
      @hooks.each(&:call)
    RUBY
  end

  def test_preserve_assigned_alias_method
    assert_untouched("Style/Alias", <<~RUBY, output: ":ala\n:ala\n")
      class Example
        def original; end
        direct = alias_method :ala, :original
        p direct
        result = (alias_method :ala, :original)
        p result
      end
    RUBY
  end

  def test_preserve_defined_backref
    assert_untouched("Style/PerlBackrefs", <<~'RUBY', output: "nil\nnil\nnil\n")
      p defined?($1)
      p defined? $1
      puts "#{defined?(($1)).inspect}"
    RUBY
  end

  def test_preserve_block_heredoc
    assert_untouched("Layout/EmptyLinesAroundBlockBody", <<~'RUBY', output: "\"\\ntext\\n\"\n" * 2)
      [<<~TEXT].each do |text|

          text
        TEXT
        p text
      end
      1.times do; text = <<~TEXT

          text
        TEXT
        p text
      end
    RUBY
  end

  def test_redundant_conditional_receiver
    source = <<~RUBY
      def sample(left, right)
        if left == right
          true
        else
          false
        end.to_s
      end
      p sample(1, 1), sample(1, 2)
    RUBY
    expected = source.sub(/if left == right.*?end/m, "(left == right)")
    assert_correction("Style/RedundantConditional", source, expected, output: "\"true\"\n\"false\"\n")
  end

  def test_multiline_ternary_continued_return
    source = <<~'RUBY'
      def sample(flag)
        return \
          flag ? # choose
            1 :
            2
      end
      p sample(true), sample(false)
    RUBY
    expected = <<~'RUBY'
      def sample(flag)
      # choose
        return \
          flag ? 1 : 2
      end
      p sample(true), sample(false)
    RUBY
    assert_correction("Style/MultilineTernaryOperator", source, expected, output: "1\n2\n")
  end
end

class FuzSafeFixesTest
  def test_conditional_review_preserves_assigned_jumps
    source = <<~'RUBY'
      def sample
        x = begin
          return :early if true
        ensure
          puts :cleanup
        end
      end
      p sample
    RUBY
    assert_unsafe_only("Lint/LiteralAsCondition", source, "cleanup\n:early\n")
  end

  def test_conditional_review_keeps_endless_method_defined
    source = <<~'RUBY'
      def sample(flag) = if true
        :ready if flag
      end
      p sample(false), sample(true)
    RUBY
    expected = source.sub(/if true.*?end/m, "(:ready if flag)")
    assert_correction("Lint/LiteralAsCondition", source, expected, output: "nil\n:ready\n")
  end

  def test_conditional_review_keeps_heredoc_out_of_else_rewrite
    source = <<~'RUBY'
      def matches?(text)
        p text
        true
      end
      if false
        puts :first
      else
        if matches?(<<~TEXT)
          key
        TEXT
          puts :found
        end
      end
    RUBY
    assert_unsafe_only("Style/IfInsideElse", source, "\"key\\n\"\nfound\n")
  end

  def test_conditional_review_keeps_symbol_bytes
    source = "items = [\n  :'foo\n  bar'\n] if true\np items.first.to_s\n"
    expected = "if true\n  items = [\n    :'foo\n  bar'\n  ]\nend\np items.first.to_s\n"
    assert_correction("Style/MultilineIfModifier", source, expected, output: "\"foo\\n  bar\"\n")
  end

  def test_conditional_review_preserves_negated_comments
    %w[if unless while].each do |keyword|
      source = "count = 0\ncount += 1 #{keyword} (! # keep\n  count.positive?)\np count\n"
      expected = keyword == "unless" ? "0\n" : "1\n"
      assert_unsafe_only("Style/Negated#{keyword.capitalize}", source, expected)
    end
  end

  def test_conditional_review_does_not_activate_magic_comment
    source = "s = true ? # frozen_string_literal: true\n  'yes' : 'no'\np s << '!'\n"
    assert_unsafe_only("Style/MultilineTernaryOperator", source, "\"yes!\"\n")
  end

  def test_conditional_review_keeps_comments_exactly_once
    source = "p(true ? # keep\n  [1, # keep\n   2] : [])\n"
    expected = "# keep\np(true ? [1, # keep\n   2] : [])\n"
    assert_correction("Style/MultilineTernaryOperator", source, expected, output: "[1, 2]\n")
  end

  def test_conditional_review_appends_boolean_results
    source = <<~'RUBY'
      flags = []
      [1, 2].each do |n|
        flags << if n == 1 then true else false end
      end
      p flags
    RUBY
    expected = source.sub("if n == 1 then true else false end", "(n == 1)")
    assert_correction("Style/RedundantConditional", source, expected, output: "[true, false]\n")
  end
end

require_relative "safe_layout_fixes"
require_relative "safe_dispatch_fixes"
