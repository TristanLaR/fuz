# frozen_string_literal: true

# Run with the benchmark bundle and SWEEP_BIN set.
require "json"
require "open3"
require "rubocop"
require "tmpdir"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: preview_matrix.rb" unless ARGV.empty?
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
SPACE = "Layout/TrailingWhitespace"
PENDING = "Lint/EmptyBlock"
SOURCES = {
  space: "puts 1  \n",
  metrics: "# frozen_string_literal: true\n\n# rubocop:disable Metrics\nputs 1\n# rubocop:enable Metrics\n",
  warning: "puts({ a: 1, a: 2 })\n",
  pending: "# frozen_string_literal: true\n\nitems.each {}\n"
}.freeze
CASES = {}

def add(name, flags, source: :space, only: SPACE, config: nil)
  args = flags.split
  args.push("--only", only) if only
  CASES[name] = [args, SOURCES.fetch(source), config]
end

# Leave the project unconfigured to exercise the bundled defaults.
{ "default" => "", "preview" => "--preview", "off" => "--no-preview" }.each do |name, flags|
  add(name, flags)
  add("#{name}-warning", flags, source: :warning, only: "Lint/DuplicateHashKey")
  %w[enable disable].each do |mode|
    args = "#{flags} --#{mode}-pending-cops"
    add("#{name}-#{mode}", args, source: :pending, only: nil)
    add("#{name}-#{mode}-only", args, source: :pending, only: PENDING)
  end
end
%w[refactor convention warning error autocorrect].each do |level|
  add("threshold-#{level}", "--preview --fail-level #{level}")
end
add("configured", "", config: { Preview: true })
add("opt-out", "--no-preview", config: { Preview: true })
add("opt-in", "--preview", config: { Preview: false })
add("configured-level", "--preview", config: { FailLevel: "convention" })
add("cli-level", "--preview --fail-level convention", config: { FailLevel: "error" })
add("pending-on", "--preview --enable-pending-cops", source: :pending, only: nil, config: { NewCops: "disable" })
add("pending-off", "--preview --disable-pending-cops", source: :pending, only: nil, config: { NewCops: "enable" })

# Preview disables all default Metrics cops. One pending cop can make
# the department observable again, even when the source has no offenses.
["", "--preview", "--preview --enable-pending-cops", "--preview --disable-pending-cops"].each_with_index do |flags, index|
  add("department-#{index}", flags, source: :metrics, only: nil)
  add("department-only-#{index}", flags, source: :metrics, only: "Lint")
end
add("department-configured", "", source: :metrics, only: nil, config: { Preview: true, NewCops: "enable" })
add("department-except", "--preview --enable-pending-cops --except Metrics/AbcSize", source: :metrics, only: nil)

def run(command, args, dir)
  out, err, status = Open3.capture3(*command, "--format", "json", "--cache", "false", "--no-parallel",
                                    *args, "app.rb", chdir: dir)
  result = { exit: status.exitstatus, signal: status.termsig, stderr: err }
  report = JSON.parse(out)
  result.merge(files: report.fetch("files"), summary: report.fetch("summary"))
rescue JSON::ParserError, KeyError, TypeError
  result.merge(invalid_output: out)
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
failures = {}
cases = {}
CASES.each do |name, (args, source, config)|
  Dir.mktmpdir("sweep-preview-") do |tmp|
    dir = File.realpath(tmp)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = dir }
    File.write("#{dir}/app.rb", source)
    File.write("#{dir}/.rubocop.yml", "AllCops:\n" + config.map { |k, v| "  #{k}: #{v}\n" }.join) if config
    reference = run(REFERENCE, args, dir)
    sweep = run(SWEEP, args, dir)
    cases[name] = [reference[:exit], sweep[:exit], reference.dig(:summary, "offense_count")]
    diff = (reference.keys | sweep.keys).reject { |key| reference[key] == sweep[key] }
    diff << :invalid_reference unless [0, 1].include?(reference[:exit]) && reference[:files]&.size == 1
    failures[name] = { diff:, reference:, sweep: } unless diff.empty?
  end
end
summary = { total: CASES.size, passed: CASES.size - failures.size, failed: failures.size }
warn summary.inspect
puts JSON.generate(rubocop: RuboCop::Version::STRING, summary:, cases:, failures:)
exit 1 unless failures.empty?
