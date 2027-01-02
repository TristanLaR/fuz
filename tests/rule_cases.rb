# frozen_string_literal: true

# Short Ruby snippets, most of them cut down from public projects, with the
# findings and correction RuboCop gives for each. Fuz must give the same,
# except where "fuz" records a reviewed difference and "why" explains it.
#
# Add a case with just "rule" and "source" (and "config" if it needs one),
# then run ruby tests/rule_cases.rb --update. That needs the pinned RuboCop
# that script/parity installs, and refuses a difference without a "why".
require "json"
require "minitest"
require "open3"
require "rbconfig"
require "tmpdir"

module RuleCases
  ROOT = File.expand_path("..", __dir__)
  LIST = File.join(__dir__, "rule_cases.json")
  BINARY = File.realpath(ENV.fetch("FUZ_BIN", File.join(ROOT, "fuz")))
  CONFIG = "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: enable\n  SuggestExtensions: false\n"
  module_function

  def fuz(entry) = run([{}, BINARY, "rubocop"], entry)

  def rubocop(entry)
    vendor = File.join(ROOT, "benchmarks/vendor")
    env = { "GEM_HOME" => "#{vendor}/gems", "GEM_PATH" => ([vendor + "/gems"] + Gem.path).join(":") }
    if entry.fetch("config", "").include?("plugins:")
      env["GEM_PATH"] = "#{vendor}/plugins:#{env.fetch('GEM_PATH')}"
      env["BUNDLE_GEMFILE"] = File.join(ROOT, "benchmarks/compatibility/plugins/Gemfile")
      env["BUNDLE_FROZEN"] = "true"
      env["BUNDLE_IGNORE_CONFIG"] = "true"
      env["RUBYOPT"] = "-rbundler/setup"
    end
    run([env, RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--", "--no-server"], entry)
  end

  # Positions are start line, start column, last line and last column.
  def run(command, entry)
    Dir.mktmpdir("fuz-rule-case-") do |dir|
      dir = File.realpath(dir)
      filename = entry.fetch("filename", "sample.rb")
      raise "Invalid case filename" unless filename.match?(/\A[a-zA-Z0-9_]+\.rb\z/)
      path = File.join(dir, filename)
      File.write(File.join(dir, ".rubocop.yml"), CONFIG + entry.fetch("config", ""))
      File.write(path, entry.fetch("source"))
      check = ["--only", entry.fetch("rule"), "--cache", "false", "--format", "json", filename]
      out, err, = Open3.capture3(*command, *check, chdir: dir)
      offenses = JSON.parse(out).fetch("files").fetch(0).fetch("offenses")
      raise "Could not inspect #{entry}\n#{err}" if offenses.any? { |offense| offense["cop_name"] == "Lint/Syntax" }
      Open3.capture3(*command, "-a", *check, chdir: dir)
      findings = offenses.map do |offense|
        [*offense.fetch("location").values_at("start_line", "start_column", "last_line", "last_column"),
         offense.fetch("message").lines.first.strip]
      end
      fixed = File.read(path)
      { "findings" => findings, "corrected" => (fixed unless fixed == entry.fetch("source")) }.compact
    end
  end

  # Starting RuboCop takes most of the time.
  def each_result(entries)
    queue = Queue.new
    entries.each { |entry| queue << entry }
    results = {}.compare_by_identity
    Array.new(4) do
      Thread.new do
        while (entry = queue.pop(true) rescue nil)
          results[entry] = rubocop(entry)
        end
      end
    end.each(&:value)
    entries.map { |entry| yield entry, results.fetch(entry) }
  end

  def update
    entries = each_result(JSON.parse(File.read(LIST))) do |entry, expected|
      kept = entry.slice("rule", "source", "filename", "config", "project", "why")
      actual = fuz(entry)
      kept["rubocop"] = expected
      if actual != expected
        abort "Explain this difference with a \"why\":\n#{JSON.pretty_generate(kept.merge('fuz' => actual))}" unless kept["why"]
        kept["fuz"] = actual
      end
      kept.delete("why") if actual == expected
      kept
    end
    File.write(LIST, "[\n#{entries.map { |entry| "  #{JSON.generate(entry)}" }.join(",\n")}\n]\n")
  end
end

if ARGV.delete("--update")
  RuleCases.update
else
  class RuleCasesTest < Minitest::Test
    JSON.parse(File.read(RuleCases::LIST)).each_with_index do |entry, index|
      define_method("test_#{index}_#{entry.fetch('rule').tr('/', '_')}") do
        assert_equal entry["fuz"] || entry.fetch("rubocop"), RuleCases.fuz(entry), entry.fetch("source")
      end
    end
  end
  exit Minitest.run(ARGV)
end
