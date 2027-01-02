# frozen_string_literal: true

class FuzSafeFixesTest
  def test_layout_heredoc_before_definitions
    code = "Layout/EmptyLineBetweenDefs"
    source = "p(<<~TEXT); def first; end\n  word\nTEXT\ndef second\nend\n"
    assert_correction(code, source, source.sub("TEXT\ndef", "TEXT\n\ndef"), output: %Q{"word\\n"\n})

    source = "p(<<~TEXT); def first = 1; def second = 2\n  word\nTEXT\np second\n"
    assert_untouched(code, source, output: %Q{"word\\n"\n2\n})
  end

  def test_layout_heredoc_inside_default_argument
    source = "def note(value = <<~TEXT)\n\n  hello\nTEXT\n\n  value\nend\np note\n"
    assert_correction("Layout/EmptyLinesAroundMethodBody", source, source.sub("TEXT\n\n  value", "TEXT\n  value"),
                      output: %Q{"\\nhello\\n"\n})
  end

  def test_layout_heredoc_before_block_semicolon
    source = "1.times do\n  p(<<TEXT)\n    hello\nTEXT\n; end\n"
    assert_untouched("Layout/BlockEndNewline", source, output: %Q{"    hello\\n"\n})
  end

  def test_gemspec_deprecated_assignment_preserves_siblings_and_calls
    @path = File.join(@dir, "sample.gemspec")
    # RubyGems is disabled by the test runner. Observe the surrounding
    # assignment, callback and constructor without loading a real gemspec.
    prefix = <<~RUBY
      module Gem
        class Specification
          attr_accessor :name, :test_files
          def initialize
            @test_files = []
            yield self
            p name
          end
        end
      end
    RUBY
    {
      "do |s|\n  s.test_files = []; s.name = 'demo'\nend" => %Q{"demo"\n},
      "do |s|\n  s.name = 'demo'; s.test_files += [] # keep\nend" => %Q{"demo"\n},
      "{ |s| s.test_files = [] }" => "nil\n",
      "do |s|\n  p(s.test_files = [])\nend" => "[]\nnil\n",
      "do |s|\n  s.test_files = [<<~TEXT]; s.name = 'demo'\n    test.rb\n  TEXT\nend" => %Q{"demo"\n}
    }.each do |block, output|
      assert_unsafe_only("Gemspec/DeprecatedAttributeAssignment", "#{prefix}Gem::Specification.new #{block}\n", output)
    end
  end
end
