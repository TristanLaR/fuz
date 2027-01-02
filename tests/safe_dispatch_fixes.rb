# frozen_string_literal: true

class FuzSafeFixesTest
  def test_capture_does_not_replace_operator_argument
    assert_unsafe_only("Naming/BinaryOperatorParameterName", <<~'RUBY', ":argument\n")
      class Box
        def -(value)
          /(?<other>bar)/ =~ "bar"
          value
        end
      end
      p Box.new - :argument
    RUBY
  end

  def test_alias_value_in_compound_expression
    assert_untouched("Style/Alias", <<~'RUBY', output: ":copy\ncopy2\n")
      class Box
        def original; end
        name = begin
          alias_method :copy, :original
        end
        p name
        puts "#{alias_method(:copy2, :original)}"
      end
    RUBY
  end

  def test_braces_remain_bound_to_inner_command
    ["*build", "**build", "value = build"].each do |argument|
      assert_untouched("Style/BlockDelimiters", <<~RUBY, output: "inner\nfalse\n")
        def outer(*args, **opts) = p(block_given?)
        def build
          yield if block_given?
          {}
        end
        outer 1, #{argument} {
          puts :inner
        }
      RUBY
    end
  end

  def test_lambda_in_command_remains_an_argument
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "Style/Lambda:\n  EnforcedStyle: lambda\n")
    source = "def invoke(fn) = p(fn.call(3))\ninvoke ->(x) do\n  x + 1\nend\n"
    assert_correction("Style/Lambda", source, source.sub("->(x) do", "lambda { |x|").sub("end\n", "}\n"), output: "4\n")
  end

  def test_class_method_does_not_move_past_execution
    assert_unsafe_only("Style/ClassMethodsDefinitions", <<~'RUBY', "true\n")
      class Box
        class << self
          def first; end
          p method_defined?(:first)
        end
      end
    RUBY
  end

  def test_empty_hash_argument_cannot_turn_into_block
    source = "def self.+(arg) = p(arg)\nself.+Hash.new\n"
    assert_correction("Style/EmptyLiteral", source, source.sub("+Hash.new", "+({})"), output: "{}\n")
  end

  def test_zero_argument_merge_keeps_dispatch
    assert_untouched("Style/KeywordArgumentsMerging", <<~'RUBY', output: "{key: 2}\n")
      def show(**opts) = p(opts)
      options = { key: 1 }
      def options.merge = { key: 2 }
      show(**options.merge)
    RUBY
  end

  def test_percent_arrays_still_expand
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "Style/FormatString:\n  EnforcedStyle: format\n")
    assert_unsafe_only("Style/FormatString", "x = '%s%s'\nputs x % %w[a b]\n", "ab\n")
  end

  def test_regexp_class_keeps_escaped_interpolation_marker
    assert_unsafe_only("Style/RedundantRegexpEscape", <<~'RUBY', "true\n")
      p /[a#\{}]/.match?('{')
    RUBY
  end

  def test_perl_capture_under_defined_array
    assert_untouched("Style/PerlBackrefs", "p defined?([$1])\n", output: "nil\n")
  end

  def test_rspec_equality_preserves_comments_and_hashes
    spec_file
    source = <<~'RUBY'
      def it = yield
      def expect(x) = self
      def self.to(result) = p(result)
      def be = 42
      def eq(x) = (x == 42)
      it { expect(42).to be == # keep
        42 }
      it { expect(42).to be == { a: 1 } }
    RUBY
    expected = source.sub("be == # keep\n  42", "eq( # keep\n  42)").sub("be == { a: 1 }", "eq({ a: 1 })")
    assert_correction("RSpec/Eq", source, expected, output: "true\nfalse\n")
  end

  def test_rspec_chain_keys_keep_their_type
    spec_file
    assert_untouched("RSpec/SingleArgumentMessageChain", <<~'RUBY', output: "[1]\n[2]\n[:one]\n")
      def allow(x) = self
      def self.to(*) = nil
      def receive_message_chain(x) = p(x.is_a?(Hash) ? x.values : x)
      chain = 'foo.bar'
      allow(self).to receive_message_chain('foo.bar' => 1)
      allow(self).to receive_message_chain(chain => 2)
      allow(self).to receive_message_chain([:one])
    RUBY
  end

  def test_rspec_docstring_does_not_introduce_interpolation
    spec_file
    assert_unsafe_only("RSpec/ExcessiveDocstringSpacing", <<~'RUBY', "  item \#{danger}\n")
      def it(name) = puts(name)
      it "  item #" \
        "{danger}" do; end
    RUBY
  end
end

class FuzSafeFixesTest
  def test_option_global_remains_literal_in_regexp
    assert_unsafe_only("Style/RedundantRegexpEscape", <<~'RUBY', "true\n")
      p /#$-\_not_gvar/.source.start_with?('#$-')
    RUBY
  end

  def test_endless_definition_as_a_hash_value
    File.write(File.join(@dir, ".rubocop.yml"), CONFIG + "Style/EndlessMethod:\n  EnforcedStyle: require_always\n")
    assert_untouched("Style/EndlessMethod", <<~'RUBY', output: ":calculate\n")
      methods = { key: def calculate
        a&.baz&. - 1
      end }
      p methods[:key]
    RUBY
  end

  def test_super_inside_a_command_argument
    assert_untouched("Style/SuperWithArgsParentheses", <<~'RUBY', output: "[:sent, 3]\n")
      class Parent
        def run(x) = yield(x)
      end
      class Child < Parent
        def emit(*args) = p(args)
        def run(x)
          emit :sent, if x
            super x do |n|
              n + 1
            end
          end
        end
      end
      Child.new.run(2)
    RUBY
  end

  def test_comments_inside_replaced_ranges_survive
    assert_untouched("Style/DefWithParentheses", "def answer(\n  # keep\n)\n  42\nend\np answer\n", output: "42\n")
    assert_unsafe_only("Style/FileRead", <<~'RUBY', "true\n")
      def read_note(filename)
        File.open(filename) do |file|
          # keep
          file.read
        end
      end
      p respond_to?(:read_note, true)
    RUBY
  end
end

class FuzSafeFixesTest
  def test_an_unrelated_binding_call_does_not_hide_runtime_parameter_lookup
    assert_unsafe_only("Naming/BinaryOperatorParameterName", <<~'RUBY', ":argument\n")
      class Box
        def self.binding(value) = value
        def +(value)
          Box.binding(1)
          binding.local_variable_get(:value)
        end
      end
      p Box.new + :argument
    RUBY
  end

  def test_regexp_capture_does_not_overwrite_renamed_accumulator
    assert_unsafe_only("Style/SingleLineBlockParams", <<~'RUBY', "3\n")
      p [1, 2].reduce { |sum, item| /(?<acc>x)/ =~ "x"; sum + item }
    RUBY
  end
end

class FuzSafeFixesTest
  def test_rescue_rename_does_not_let_a_named_capture_replace_the_exception
    assert_unsafe_only("Naming/RescuedExceptionsVariableName", <<~'RUBY', "failure\n")
      begin
        raise "failure"
      rescue => err
        /(?<e>x)/ =~ "x"
        puts err.message
      end
    RUBY
  end
end

class FuzSafeFixesTest
  # Reduced from script/random_programs.rb seed 1755034619, program 627.
  # Ruby 3.4 accepts the rewritten syntax but fails generating bytecode.
  def test_conditional_return_crossing_ensure_in_rescue_else
    source = <<~'RUBY'
      def sample(y)
        begin
          nil
        rescue
          nil
        else
          begin
            unless !y
              return 1 if y
            end
          rescue
            nil
          ensure
            nil
          end
        end
        nil
      end
      p sample(true), sample(false)
    RUBY
    %w[Style/NegatedUnless Style/SoleNestedConditional].each do |cop|
      assert_unsafe_only(cop, source, "1\nnil\n")
    end
    assert_kept("Lint,Style,Naming,Layout,Security", source)
  end
end
