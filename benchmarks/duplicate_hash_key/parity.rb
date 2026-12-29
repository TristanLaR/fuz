#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "cases"

options = {}
OptionParser.new do |opts|
  opts.banner = "Usage: parity [--json] [--reference-only | --sweep-bin PATH]"
  opts.on("--json", "Include normalized tool output for each fixture") { options[:json] = true }
  opts.on("--reference-only", "Run just the pinned reference tools") { options[:reference_only] = true }
  opts.on("--sweep-bin PATH", "Sweep executable (defaults to SWEEP_BIN or ./sweep)") { |s| options[:sweep_bin] = s }
end.parse!
abort "Unexpected arguments #{ARGV.inspect}" unless ARGV.empty?

sweep = DuplicateHashKey.binary(options)
checks = DuplicateHashKey.parity(sweep)
valid = DuplicateHashKey::FIXTURES.values.reject { |f| f.key?("syntax_ranges") }
eligible = checks.count { |_, result| !result.key?("excluded") }
summary = {
  "fixtures" => checks.size, "valid" => valid.size,
  "findings" => valid.sum { |f| f.fetch("ranges").size },
  "clean" => valid.count { |f| f.fetch("ranges").empty? },
  "malformed" => checks.size - valid.size, "timed_eligible" => eligible
}
if options[:json]
  puts JSON.pretty_generate(DuplicateHashKey.metadata(sweep).merge("summary" => summary, "fixtures" => checks))
else
  puts "Verified #{checks.size} fixtures with #{checks.values.first.fetch("tools").keys.join(", ")}"
  puts "#{valid.size} valid, #{summary['findings']} findings, #{summary['clean']} clean, #{summary['malformed']} malformed"
  puts "#{eligible} eligible for timing. NitroCop differences excluded below."
  checks.each do |name, check|
    puts "  #{name}  #{check['excluded']}" if check["excluded"]
  end
end
