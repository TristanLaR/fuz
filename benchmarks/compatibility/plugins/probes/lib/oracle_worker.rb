#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "json"
require "optparse"
require_relative "paths"
require_relative "corpus"
require_relative "oracle"

options = { mode: "oracle" }
OptionParser.new do |parser|
  parser.banner = "Usage: oracle_worker.rb --mode MODE --request PATH --output PATH"
  parser.on("--mode MODE", %w[oracle multipass], "Worker mode") { |value| options[:mode] = value }
  parser.on("--request PATH", "Request JSON path") { |value| options[:request] = value }
  parser.on("--output PATH", "Output JSON path") { |value| options[:output] = value }
end.parse!(ARGV)
%i[request output].each do |key|
  abort "oracle_worker.rb: missing --#{key}" unless options[key]
end

request = JSON.parse(File.read(options[:request]))
department = request.fetch("plugin")
PluginProbes::Manifest.gem_for(department)

# Run from the generated tree so plugin relative path parameters resolve there
# and no repository-level RuboCop configuration is discovered.
FileUtils.mkdir_p(PluginProbes::Paths::GENERATED_DIR)
Dir.chdir(PluginProbes::Paths::GENERATED_DIR)

corpus = PluginProbes.build_corpus(plugins: [department])
if options[:mode] == "multipass"
  fixture = corpus.fixture_by_id.fetch(request.fetch("fixture_id"))
  oracle = PluginProbes::PluginOracle.new(
    corpus: corpus, fixtures: [fixture], output: options[:output], plugin_dept: department
  )
  result = oracle.multipass_fix_expectation(fixture, request.fetch("record"))
  File.write(options[:output], JSON.generate("result" => result))
else
  fixtures = request.fetch("fixture_ids").map { |id| corpus.fixture_by_id.fetch(id) }
  oracle = PluginProbes::PluginOracle.new(
    corpus: corpus, fixtures: fixtures, output: options[:output], plugin_dept: department
  )
  oracle.build!
end
