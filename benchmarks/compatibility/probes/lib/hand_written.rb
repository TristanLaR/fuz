# frozen_string_literal: true

# Hand-authored fixtures for the eight rules in benchmarks/baseline.json, plus
# hard cases that exercise parser boundaries, directives, corrections, unicode,
# line endings, and the two cops without @example documentation.
module Probes
  module HandWritten
    BASELINE_COPS = %w[
      Lint/DuplicateHashKey
      Lint/UnreachableCode
      Lint/Debugger
      Layout/TrailingWhitespace
      Layout/SpaceAfterComma
      Layout/TrailingEmptyLines
      Style/RedundantReturn
      Style/StringLiterals
    ].freeze

    module_function

    def cases
      baseline_cases + hard_cases
    end

    def baseline_cases
      [
        # Lint/DuplicateHashKey
        {
          name: "bad-label", cop: "Lint/DuplicateHashKey", kind: "bad", group: "baseline",
          source: "settings = { timeout: 5, timeout: 30 }\n"
        },
        {
          name: "bad-string", cop: "Lint/DuplicateHashKey", kind: "bad", group: "baseline",
          source: "settings = { \"timeout\" => 5, \"timeout\" => 30 }\n"
        },
        {
          name: "bad-rocket-symbol", cop: "Lint/DuplicateHashKey", kind: "bad", group: "baseline",
          source: "settings = { :timeout => 5, :timeout => 30 }\n"
        },
        {
          name: "bad-mixed-label-symbol", cop: "Lint/DuplicateHashKey", kind: "bad", group: "baseline",
          source: "settings = { timeout: 5, :timeout => 30 }\n"
        },
        {
          name: "bad-primitives", cop: "Lint/DuplicateHashKey", kind: "bad", group: "baseline",
          source: "values = { 1 => :a, 1 => :b, true => :c, true => :d, nil => :e, nil => :f }\n"
        },
        {
          name: "bad-constants-nested", cop: "Lint/DuplicateHashKey", kind: "bad", group: "baseline",
          source: "values = { Foo::BAR => 1, nested: { Foo::BAR => 2 }, Foo::BAR => 3 }\n"
        },
        {
          name: "good-distinct", cop: "Lint/DuplicateHashKey", kind: "good", group: "baseline",
          source: "settings = { timeout: 5, retries: 30, label: \"x\", :other => true }\n"
        },
        {
          name: "good-suppressed", cop: "Lint/DuplicateHashKey", kind: "good", group: "baseline",
          source: "settings = { timeout: 5, timeout: 30 } # rubocop:disable Lint/DuplicateHashKey\n"
        },

        # Lint/UnreachableCode
        {
          name: "bad-after-return", cop: "Lint/UnreachableCode", kind: "bad", group: "baseline",
          source: "def fetch\n  return :done\n  puts :never\nend\n"
        },
        {
          name: "bad-after-raise", cop: "Lint/UnreachableCode", kind: "bad", group: "baseline",
          source: "def fail_now\n  raise \"boom\"\n  cleanup\nend\n"
        },
        {
          name: "good-conditional", cop: "Lint/UnreachableCode", kind: "good", group: "baseline",
          source: "def fetch(flag)\n  return :done if flag\n  puts :reachable\nend\n"
        },

        # Lint/Debugger
        {
          name: "bad-binding-pry", cop: "Lint/Debugger", kind: "bad", group: "baseline",
          source: "def run\n  binding.pry\nend\n"
        },
        {
          name: "bad-byebug", cop: "Lint/Debugger", kind: "bad", group: "baseline",
          source: "def run\n  byebug\nend\n"
        },
        {
          name: "good-logging", cop: "Lint/Debugger", kind: "good", group: "baseline",
          source: "def run\n  puts \"ready\"\nend\n"
        },

        # Layout/TrailingWhitespace
        {
          name: "bad-spaces", cop: "Layout/TrailingWhitespace", kind: "bad", group: "baseline",
          source: "x = 1  \ny = 2\n"
        },
        {
          name: "bad-tab", cop: "Layout/TrailingWhitespace", kind: "bad", group: "baseline",
          source: "x = 1\t\n"
        },
        {
          name: "good-clean", cop: "Layout/TrailingWhitespace", kind: "good", group: "baseline",
          source: "x = 1\ny = 2\n"
        },

        # Layout/SpaceAfterComma
        {
          name: "bad-call", cop: "Layout/SpaceAfterComma", kind: "bad", group: "baseline",
          source: "foo(1,2, 3)\n"
        },
        {
          name: "bad-array-hash", cop: "Layout/SpaceAfterComma", kind: "bad", group: "baseline",
          source: "values = [1,2, {a: 1,b: 2}]\n"
        },
        {
          name: "good-spaced", cop: "Layout/SpaceAfterComma", kind: "good", group: "baseline",
          source: "foo(1, 2, 3)\nvalues = [1, 2, { a: 1, b: 2 }]\n"
        },

        # Layout/TrailingEmptyLines
        {
          name: "bad-extra-blank", cop: "Layout/TrailingEmptyLines", kind: "bad", group: "baseline",
          source: "x = 1\n\n"
        },
        {
          name: "bad-no-final-newline", cop: "Layout/TrailingEmptyLines", kind: "bad", group: "baseline",
          source: "x = 1"
        },
        {
          name: "good-final-newline", cop: "Layout/TrailingEmptyLines", kind: "good", group: "baseline",
          source: "x = 1\n"
        },
        {
          name: "good-final-blank-line", cop: "Layout/TrailingEmptyLines", kind: "good", group: "baseline",
          config: { "EnforcedStyle" => "final_blank_line" },
          source: "x = 1\n\n"
        },
        {
          name: "bad-final-blank-line", cop: "Layout/TrailingEmptyLines", kind: "bad", group: "baseline",
          config: { "EnforcedStyle" => "final_blank_line" },
          source: "x = 1\n"
        },

        # Style/RedundantReturn
        {
          name: "bad-final-return", cop: "Style/RedundantReturn", kind: "bad", group: "baseline",
          source: "def value\n  return 1\nend\n"
        },
        {
          name: "bad-return-expression", cop: "Style/RedundantReturn", kind: "bad", group: "baseline",
          source: "def value(x)\n  return x + 1 if x\n  return 0\nend\n"
        },
        {
          name: "good-implicit", cop: "Style/RedundantReturn", kind: "good", group: "baseline",
          source: "def value(x)\n  return 0 unless x\n  x + 1\nend\n"
        },

        # Style/StringLiterals
        {
          name: "bad-double", cop: "Style/StringLiterals", kind: "bad", group: "baseline",
          source: "message = \"plain text\"\n"
        },
        {
          name: "good-single", cop: "Style/StringLiterals", kind: "good", group: "baseline",
          source: "message = 'plain text'\n"
        },
        {
          name: "good-interpolation", cop: "Style/StringLiterals", kind: "good", group: "baseline",
          source: "message = \"Hello, \#{name}!\"\n"
        },
        {
          name: "bad-double-quotes-style", cop: "Style/StringLiterals", kind: "bad", group: "baseline",
          config: { "EnforcedStyle" => "double_quotes" },
          source: "message = 'plain text'\n"
        },
        {
          name: "good-double-quotes-style", cop: "Style/StringLiterals", kind: "good", group: "baseline",
          config: { "EnforcedStyle" => "double_quotes" },
          source: "message = \"plain text\"\n"
        }
      ]
    end

    def hard_cases
      [
        {
          name: "unicode-before-duplicate", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "labels = { \"é\" => 1, \"étiquette\" => 2, \"étiquette\" => 3 }\n"
        },
        {
          name: "emoji-before-duplicate", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "labels = { \"😀\" => 1, key: 2, :key => 3 }\n"
        },
        {
          name: "disable-next-duplicate", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "labels = {\n  key: 1,\n  # rubocop:disable-next Lint/DuplicateHashKey\n  key: 2\n}\n"
        },
        {
          name: "todo-next-duplicate", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "labels = {\n  key: 1,\n  # rubocop:todo-next Lint/DuplicateHashKey\n  key: 2\n}\n"
        },
        {
          name: "interpolation-key", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "name = \"x\"\nlabels = { \"\#{name}\" => 1, \"\#{name}\" => 2 }\n"
        },
        {
          name: "heredoc-value", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "labels = { key: <<~TEXT, key: 2\n  value\nTEXT\n}\n"
        },
        {
          name: "deep-nesting", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "#{('{ a: ' * 28)}1#{(' }' * 28)}\n"
        },
        {
          name: "crlf-duplicate", cop: "Lint/DuplicateHashKey", kind: "hard", group: "hard",
          source: "labels = {\r\n  key: 1,\r\n  key: 2\r\n}\r\n"
        },
        {
          name: "invalid-syntax-other-cop", cop: "Lint/DuplicateHashKey", kind: "invalid", group: "hard",
          source: "labels = { key: 1,\n"
        },
        {
          name: "invalid-syntax-lint", cop: "Lint/Syntax", kind: "syntax", group: "coverage",
          source: "def broken(\n"
        },
        {
          name: "empty-file", cop: "Lint/EmptyFile", kind: "hard", group: "hard",
          source: ""
        },
        {
          name: "trailing-tab-heredoc", cop: "Layout/TrailingWhitespace", kind: "hard", group: "hard",
          config: { "AllowInHeredoc" => false },
          source: "text = <<~TEXT\n  hello  \nTEXT\n"
        },
        {
          name: "crlf-lf-style", cop: "Layout/EndOfLine", kind: "hard", group: "hard",
          config: { "EnforcedStyle" => "lf" },
          source: "x = 1\r\ny = 2\r\n"
        },
        {
          name: "lf-lf-style", cop: "Layout/EndOfLine", kind: "hard", group: "hard",
          config: { "EnforcedStyle" => "lf" },
          source: "x = 1\ny = 2\n"
        },
        {
          name: "tabs-indentation", cop: "Layout/IndentationStyle", kind: "hard", group: "hard",
          source: "def run\n\tputs :hi\nend\n"
        },
        {
          name: "regex-and-percent", cop: "Style/PercentLiteralDelimiters", kind: "hard", group: "hard",
          source: "pattern = %q(value)\nwords = %w[a b]\n"
        },
        {
          name: "copyright-missing", cop: "Style/Copyright", kind: "bad", group: "coverage",
          source: "class Example\nend\n"
        },
        {
          name: "copyright-present", cop: "Style/Copyright", kind: "good", group: "coverage",
          source: "# Copyright 2026 Acme Inc\nclass Example\nend\n"
        },
        {
          name: "empty-lines-double-blank", cop: "Layout/EmptyLines", kind: "hard", group: "hard",
          source: "first = 1\n\n\nsecond = 2\n"
        },
        {
          name: "empty-lines-good", cop: "Layout/EmptyLines", kind: "hard", group: "hard",
          source: "first = 1\n\nsecond = 2\n"
        },
        {
          name: "leading-empty-lines-bad", cop: "Layout/LeadingEmptyLines", kind: "hard", group: "hard",
          source: "\n\nfirst = 1\n"
        },
        {
          name: "leading-empty-lines-good", cop: "Layout/LeadingEmptyLines", kind: "hard", group: "hard",
          source: "first = 1\n"
        },
        {
          name: "line-length-config-bad", cop: "Layout/LineLength", kind: "hard", group: "hard",
          config: { "Max" => 20 },
          source: "this_line_is_much_longer_than_twenty\n"
        },
        {
          name: "line-length-config-good", cop: "Layout/LineLength", kind: "hard", group: "hard",
          config: { "Max" => 20 },
          source: "short_line = 1\n"
        },
        {
          name: "space-before-brackets-bad", cop: "Layout/SpaceBeforeBrackets", kind: "hard", group: "hard",
          source: "collection = [1, 2]\ncollection [0]\n"
        },
        {
          name: "space-before-brackets-good", cop: "Layout/SpaceBeforeBrackets", kind: "hard", group: "hard",
          source: "collection = [1, 2]\ncollection[0]\n"
        },
        {
          name: "collection-methods-bad", cop: "Style/CollectionMethods", kind: "hard", group: "hard",
          source: "items.collect { |item| item.to_s }\n"
        },
        {
          name: "collection-methods-good", cop: "Style/CollectionMethods", kind: "hard", group: "hard",
          source: "items.map { |item| item.to_s }\n"
        },
        {
          name: "preferred-hash-methods-bad", cop: "Style/PreferredHashMethods", kind: "hard", group: "hard",
          source: "values.has_key?(:timeout)\n"
        },
        {
          name: "preferred-hash-methods-good", cop: "Style/PreferredHashMethods", kind: "hard", group: "hard",
          source: "values.key?(:timeout)\n"
        },
        {
          name: "collection-literal-length-bad", cop: "Metrics/CollectionLiteralLength", kind: "hard", group: "hard",
          config: { "Max" => 2 },
          source: "values = [1, 2, 3, 4]\n"
        },
        {
          name: "collection-literal-length-good", cop: "Metrics/CollectionLiteralLength", kind: "hard", group: "hard",
          config: { "Max" => 2 },
          source: "values = [1]\n"
        },
        {
          name: "ordered-dependencies-bad", cop: "Gemspec/OrderedDependencies", kind: "hard", group: "hard",
          source: "Gem::Specification.new do |spec|\n  spec.add_dependency 'rubocop'\n  spec.add_dependency 'rspec'\nend\n"
        },
        {
          name: "ordered-dependencies-good", cop: "Gemspec/OrderedDependencies", kind: "hard", group: "hard",
          source: "Gem::Specification.new do |spec|\n  spec.add_dependency 'rspec'\n  spec.add_dependency 'rubocop'\nend\n"
        },
        {
          name: "file-name-bad", cop: "Naming/FileName", kind: "hard", group: "hard",
          filename: "layoutManager.rb",
          source: "class LayoutManager\nend\n"
        },
        {
          name: "file-name-good", cop: "Naming/FileName", kind: "hard", group: "hard",
          filename: "layout_manager.rb",
          source: "class LayoutManager\nend\n"
        }
      ]
    end
  end
end
