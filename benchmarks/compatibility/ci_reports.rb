# frozen_string_literal: true

# From the repository root, export SWEEP_BIN and run:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/ci_reports.rb)
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
sweep = File.realpath(ENV.fetch("SWEEP_BIN"))
reference = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"]

def reports(command, args)
  formats = args.include?("--display-only-failed") ? %w[-f junit] : %w[-f junit -f sarif]
  out, err, status = Open3.capture3(*command, *formats, *args)
  raise "#{command.first} failed: #{err}" unless [0, 1].include?(status.exitstatus)

  xml, separator, json = out.partition("</testsuites>\n")
  raise "Missing JUnit document: #{out}" if separator.empty?

  return [status.exitstatus, xml, nil] if formats.size == 2
  report = JSON.parse(json)
  driver = report.fetch("runs").first.fetch("tool").fetch("driver")
  %w[name version semanticVersion informationUri].each { |key| driver.delete(key) }
  [status.exitstatus, xml, report]
end

failures = 0
Dir.mktmpdir do |dir|
  Dir.chdir(dir) do
    File.write(".rubocop.yml", "AllCops:\n  NewCops: enable\n")
    Dir.mkdir("lib")
    File.write("lib/a&b.rb", "x = { a: 1, a: 2, a: 3 }\n" * 2)
    File.write("clean.rb", "x = 1\n")
    File.write("disabled.rb", <<~RUBY)
      x = { a: 1, a: 2 } # rubocop:disable Lint/DuplicateHashKey -- say "yes" & go
      x = { a: 1, a: 2 } # rubocop:disable Lint/DuplicateHashKey
    RUBY
    cases = [
      %w[--only DuplicateHashKey lib/a&b.rb clean.rb],
      %w[--only Lint/DuplicateHashKey --no-display-cop-names lib/a&b.rb],
      %w[--only Lint/DuplicateHashKey --display-only-failed clean.rb lib/a&b.rb],
      %w[--only Lint/DuplicateHashKey disabled.rb],
      %w[--only Lint/DuplicateHashKey --display-suppressed disabled.rb],
      %w[--only Lint/DuplicateHashKey --fail-level error --display-only-fail-level-offenses lib/a&b.rb],
      ["--only", "Lint/DuplicateHashKey", File.expand_path("lib/a&b.rb")]
    ]
    cases.each do |args|
      expected = reports(reference, args)
      actual = reports([sweep], args)
      next if expected == actual

      failures += 1
      differences = %w[status junit sarif].each_index.select { |i| expected[i] != actual[i] }
      warn "#{args.join(' ')} differs in #{differences.map { |i| %w[status junit sarif][i] }.join(', ')}"
    end
    puts "#{cases.size - failures}/#{cases.size} CI report cases matched"
  end
end
exit 1 unless failures.zero?
