# frozen_string_literal: true

# Under the c39fafb plugin bundle, set FUZ_BIN to an absolute executable and
# RACK_ROOT to rack/rack at 52941a02842fd956e3c5532147116354a0240149.
# NATIVE_EXAMPLES can point to a git-show export of the sibling fixture.
require "digest"
require "open3"
require "rubocop"
require "tmpdir"
require "fileutils"
require "json"
require_relative "../repository_sources"

FUZ = File.realpath(ENV.fetch("FUZ_BIN"))
SUITE = ARGV.shift || "all"
abort "usage: native_replay.rb [all|packaging|i18n|rack]" unless ARGV.empty? && %w[all packaging i18n rack].include?(SUITE)

def report(json, rack)
  files = JSON.parse(json).fetch("files")
  rows = files.map do |file|
    offenses = file.fetch("offenses").filter_map do |offense|
      cop = offense.fetch("cop_name")
      next unless rack || cop.start_with?("Packaging/", "I18n/")

      location = offense.fetch("location")
      [cop, offense.fetch("severity"), offense.fetch("message"), offense.fetch("correctable"), offense.fetch("corrected"),
       *%w[start_line start_column last_line last_column length].map { |key| location.fetch(key) }]
    end
    [file.fetch("path"), offenses]
  end
  rows.sort_by(&:first)
end

# Mirror each fixture invocation before RuboCop edits its scratch files.
module Replay
  def run(args)
    rack = args.last == "lib"
    Dir.mktmpdir do |copy|
      FileUtils.cp_r(Dir.children("."), copy)
      status = super
      raise "RuboCop exit #{status}" unless [0, 1].include?(status)
      expected = report(File.read("report.json"), rack)
      if rack
        raise "Rack baseline changed" unless expected.size == 49 && expected.sum { |_, rows| rows.size } == 19
      end

      native_args = args.dup
      native_args.slice!(native_args.index("--out"), 2)
      stdout, stderr, result = Open3.capture3(FUZ, *native_args, chdir: copy)
      warn stderr unless stderr.empty?
      raise "Fuz #{result} expected #{status}" unless result.exitstatus == status
      actual = report(stdout, rack)
      unless actual == expected
        index = (0...[expected.size, actual.size].max).find { |i| expected[i] != actual[i] }
        raise "report row #{index}: expected #{expected[index].inspect}, got #{actual[index].inspect}"
      end
      if args.include?("-a")
        expected.each do |path, _|
          raise "edit mismatch #{path}" unless File.binread(path) == File.binread(File.join(copy, path))
        end
      end
      warn "matched #{args.join(' ')} (#{expected.size} files, exit #{status})"
      status
    end
  end
end

if %w[all rack].include?(SUITE)
  Dir.chdir(ENV.fetch("RACK_ROOT")) do
    paths = Dir["lib/**/*.rb"].sort
    pin = RepositorySources::PINS.fetch("rack")
    raise "unexpected Rack sources" unless RepositorySources.source_digest(".", paths) == pin.fetch("source_sha256")
    digest = Digest::SHA256.file(".rubocop.yml").hexdigest
    raise "unexpected Rack config" unless digest == "a0c23eef98d190d048389373d96c8b277890ada09cefe0cfa8f6afdc51722caf"
  end
end

RuboCop::CLI.prepend(Replay)
unless SUITE == "rack"
  # The fixture calls compare at top level, once per independent project.
  module SelectExamples
    def compare(plugin, settings, examples)
      super if SUITE == "all" || plugin == "rubocop-#{SUITE}"
    end
  end
  singleton_class.prepend(SelectExamples)
  load File.realpath(ENV.fetch("NATIVE_EXAMPLES", File.join(__dir__, "native_examples.rb")))
end

exit unless %w[all rack].include?(SUITE)

Dir.chdir(ENV.fetch("RACK_ROOT")) do
  Dir.mktmpdir do |dir|
    FileUtils.cp_r(%w[lib .rubocop.yml], dir)
    Dir.chdir(dir) do
      RuboCop::CLI.new.run(%w[--cache false --no-parallel --format json --out report.json lib])
    end
  end
end
