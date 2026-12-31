# frozen_string_literal: true

# Run under the pinned plugin bundle. Only scratch files are corrected.
gem "rubocop", "1.93.0"
gem "rubocop-packaging", "0.6.0"
gem "rubocop-i18n", "3.3.0"
require "rubocop"
require "tmpdir"
require "fileutils"
require "json"

# RuboCop caches its project root and loaded plugins across CLI calls.
def compare(plugin, settings, examples)
  pid = fork { run_examples(plugin, settings, examples) }
  raise "fixture failed" unless Process.wait2(pid).last.success?
end

def run_examples(plugin, settings, examples)
  Dir.mktmpdir do |dir|
    Dir.chdir(dir) do
      File.write("Gemfile", "")
      File.write(".rubocop.yml", "plugins: [#{plugin}]\nAllCops:\n  NewCops: disable\n#{settings}")
      examples.each do |path, (before, _)|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, before)
      end
      args = ["--cache", "false", "--no-parallel", "--format", "json", "--out", "report.json", *examples.keys]
      status = RuboCop::CLI.new.run(args)
      raise status.inspect unless [0, 1].include?(status)
      files = JSON.parse(File.read("report.json")).fetch("files")
      raise "file selection changed" unless files.map { |file| file.fetch("path") }.sort == examples.keys.sort
      files.each do |file|
        path = file.fetch("path")
        _, _, expected = examples.fetch(path)
        actual = file.fetch("offenses").filter_map do |offense|
          cop = offense.fetch("cop_name")
          next unless cop.start_with?("Packaging/", "I18n/")

          loc = offense.fetch("location")
          [cop, loc["start_line"], loc["start_column"], loc["length"], offense["message"], offense["correctable"]]
        end
        raise "#{path} #{actual.inspect}" unless actual == expected
      end
      next if examples.values.all? { |_, _, rows| rows.empty? }
      cops = examples.values.flat_map { |_, _, rows| rows.map(&:first) }.uniq
      status = RuboCop::CLI.new.run(["-a", "--only", cops.join(","), *args])
      raise status.inspect unless [0, 1].include?(status)
      examples.each { |path, (_, after, _)| raise "#{path} #{File.read(path).inspect}" unless File.read(path) == after }
    end
  end
end

compare("rubocop-packaging", "", {
  "test/setup.rb" => ["require 'bundler/setup'\n", "", [
    ["Packaging/BundlerSetupInTests", 1, 1, 23, "Using `bundler/setup` in tests is redundant. Consider removing it.", true]
  ]],
  "spec/helper.rb" => ["require '../lib/foo'\n", "require \"foo\"\n", [
    ["Packaging/RequireHardcodingLib", 1, 1, 20, "Avoid using `require` with relative path to `lib/`. Use `require` with absolute path instead.", true]
  ]],
  "test/foo.rb" => ["require_relative '../lib/foo'\n", "require \"foo\"\n", [
    ["Packaging/RequireRelativeHardcodingLib", 1, 1, 29, "Avoid using `require_relative` with relative path to lib. Use `require` with absolute path instead.", true]
  ]],
  "foo.gemspec" => [git = "Gem::Specification.new do |s|\n  s.files = `git ls-files`\nend\n", git, [
    ["Packaging/GemspecGit", 2, 13, 14, "Avoid using git to produce lists of files. Downstreams often need to build your package in an environment that does not have git (on purpose). Use some pure Ruby alternative, like `Dir` or `Dir.glob`.", false]
  ]],
  "lib/foo.rb" => [clean = "require 'bundler/setup'\nrequire 'foo'\nrequire_relative 'bar'\n`git status`\n", clean, []]
})

sentence = "decorator is missing around sentence"
rails = [
  ["I18n/RailsI18n/DecorateString", 1, 1, 14, sentence, false],
  ["I18n/RailsI18n/DecorateStringFormattingUsingInterpolation", 5, 8, 12, "'t' function, message key string should not contain \#{} formatting", false]
]
gettext = [
  ["I18n/GetText/DecorateString", 1, 1, 14, sentence, false],
  ["I18n/GetText/DecorateFunctionMessage", 2, 7, 11, "'raise' function, \\nmessage string should be decorated. ", true],
  ["I18n/GetText/DecorateStringFormattingUsingInterpolation", 3, 3, 12, "'_' function, message string should not contain \#{} formatting", false],
  ["I18n/GetText/DecorateStringFormattingUsingPercent", 4, 3, 6, "'_' function, message string should not contain sprintf style formatting (ie %s)", false]
]
source = %q{"Hello there."
raise "Bad input"
_("Hi #{name}")
_("%03d")
I18n.t("user.#{id}")
}
all = [gettext.first, rails.first, *gettext.drop(1), rails.last]
path = "app/services/sample.rb"
compare("rubocop-i18n", "", { path => [source, source.sub('"Bad input"', '_("Bad input")'), all] })
compare("rubocop-i18n", "I18n/GetText:\n  Enabled: false\nI18n/RailsI18n:\n  Enabled: true\n",
        { path => [source, source, rails] })
compare("rubocop-i18n", "I18n/GetText:\n  Enabled: false\nI18n/RailsI18n:\n  Enabled: false\n",
        { path => [source, source, []] })
compare("rubocop-i18n", <<~YAML, { path => [clean = "raise 'Something failed.'\nI18n.t('Hello there.')\n", clean, []] })
  I18n/GetText:
    Enabled: false
  I18n/RailsI18n:
    Enabled: true
  I18n/RailsI18n/DecorateString:
    IgnoreExceptions: true
YAML
compare("rubocop-i18n", <<~YAML, { path => ["'Hello there.'\n", "_('Hello there.')\n", [[gettext.first.first, 1, 1, 14, sentence, true]]] })
  I18n/RailsI18n:
    Enabled: false
  I18n/GetText/DecorateString:
    AutoCorrect: true
YAML

edges = <<~'SOURCE'
  /Hello there./
  %r{Hello there.}
  "Hello there. "
  _("Hello there." " More.")
  "Hello there." " More."
  <<~TEXT
    Hello there.
  TEXT
SOURCE
compare("rubocop-i18n", "I18n/RailsI18n:\n  Enabled: false\n", {
  path => [edges, edges, [
    [gettext.first.first, 5, 1, 23, sentence, false],
    [gettext.first.first, 6, 1, 7, sentence, false]
  ]]
})
