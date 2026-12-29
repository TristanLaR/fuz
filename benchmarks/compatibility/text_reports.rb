# frozen_string_literal: true

# From the repository root, export SWEEP_BIN and run:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/text_reports.rb)
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
sweep = File.realpath(ENV.fetch("SWEEP_BIN"))
reference = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"]

def report(command, args, sources)
  sources.each { |path, text| File.write(path, text) }
  out, err, status = Open3.capture3(*command, *args)
  [status.exitstatus, out, err, sources.keys.map { |path| File.read(path) }]
end

sources = { "clean.rb" => "puts 1\n", "finding.rb" => "puts 2  \nputs 3 \n",
            "é,100%.rb" => "puts '世界'  \n" }
formats = [nil, *%w[progress clang simple emacs files quiet github]]
cases = [
  %w[clean.rb],
  %w[finding.rb],
  %w[clean.rb finding.rb],
  %w[é,100%.rb],
  %w[--display-cop-names finding.rb],
  %w[--no-display-cop-names finding.rb],
  %w[-a finding.rb]
]
failures = 0
Dir.mktmpdir do |dir|
  Dir.chdir(dir) do
    File.write(".rubocop.yml", "AllCops:\n  NewCops: disable\n  SuggestExtensions: false\n")
    cases << [File.expand_path("finding.rb")]
    formats.product(cases).each do |format, args|
      flags = format ? ["-f", format] : []
      options = [*flags, "--only", "Layout/TrailingWhitespace", *args]
      expected = report(reference, options, sources)
      actual = report([sweep, "rubocop"], options, sources)
      next if expected == actual && [0, 1].include?(expected.first)

      failures += 1
      warn "#{options.join(' ')}\n  expected #{expected.inspect}\n  actual   #{actual.inspect}"
    end
  end
end
total = formats.size * cases.size
puts "#{total - failures}/#{total} text report cases matched"
exit 1 unless failures.zero?
