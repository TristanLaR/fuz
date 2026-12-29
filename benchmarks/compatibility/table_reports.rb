# frozen_string_literal: true

# From the repository root, export SWEEP_BIN and run:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/table_reports.rb)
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

sources = {
  "clean.rb" => "puts 1\n",
  "finding.rb" => "x=1  \nputs x \n",
  "é,100%.rb" => "puts '世界'  \n",
  "many.rb" => "puts [1,2,3,4,5,6,7,8,9,10,11]\n"
}
formats = %w[offenses worst tap]
cops = "Layout/TrailingWhitespace,Layout/SpaceAroundOperators,Layout/SpaceAfterComma"
cases = [
  %w[clean.rb],
  %w[finding.rb],
  sources.keys,
  %w[é,100%.rb],
  %w[--display-cop-names finding.rb],
  %w[--no-display-cop-names finding.rb],
  %w[-a finding.rb é,100%.rb],
  %w[--display-only-failed clean.rb finding.rb]
]
failures = 0
Dir.mktmpdir do |dir|
  Dir.chdir(dir) do
    File.write(".rubocop.yml", "AllCops:\n  NewCops: disable\n  SuggestExtensions: false\n")
    cases << [File.expand_path("finding.rb")]
    formats.product(cases).each do |format, args|
      flags = ["-f", format, "--cache", "false"]
      options = [*flags, "--only", cops, *args]
      expected = report(reference, options, sources)
      actual = report([sweep, "rubocop"], options, sources)
      valid = args.include?("--display-only-failed") ? [2] : [0, 1]
      next if expected == actual && valid.include?(expected.first)

      failures += 1
      warn "#{options.join(' ')}\n  expected #{expected.inspect}\n  actual   #{actual.inspect}"
    end
  end
end
total = formats.size * cases.size
puts "#{total - failures}/#{total} table report cases matched"
exit 1 unless failures.zero?
