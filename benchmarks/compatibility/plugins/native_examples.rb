# frozen_string_literal: true

# Run under the pinned plugin bundle. Only scratch files are corrected.
require "rubocop"
require "tmpdir"
require "fileutils"
require "json"

def compare(plugin, settings, examples)
  Dir.mktmpdir do |dir|
    Dir.chdir(dir) do
      File.write("Gemfile", "")
      RuboCop::ConfigFinder.instance_variable_set(:@project_root, Dir.pwd)
      File.write(".rubocop.yml", "plugins: [#{plugin}]\nAllCops:\n  NewCops: disable\n#{settings}")
      examples.each do |path, (before, _)|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, before)
      end
      args = ["--cache", "false", "--no-parallel", "--format", "json", "--out", "report.json", *examples.keys]
      status = RuboCop::CLI.new.run(args)
      raise status.inspect unless [0, 1].include?(status)
      JSON.parse(File.read("report.json")).fetch("files").each do |file|
        path = file.fetch("path")
        source, _, expected = examples.fetch(path)
        actual = file.fetch("offenses").filter_map do |offense|
          cop = offense.fetch("cop_name")
          next unless cop.start_with?("Packaging/", "I18n/")

          loc = offense.fetch("location")
          [cop, loc["start_line"], loc["start_column"], loc["length"], offense["message"], offense["correctable"]]
        end
        raise "#{path} #{actual.inspect}" unless actual == expected
      end
      RuboCop::CLI.new.run(["-a", "--only", examples.values.flat_map { |_, _, rows| rows.map(&:first) }.uniq.join(","), *args])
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
