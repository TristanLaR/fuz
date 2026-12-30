# frozen_string_literal: true

# Development only. Compare diagnostics and edits separately from behavior.
# This runs only the literal programs below and their known single deletions.
require "digest"
require "json"
require "open3"
require "rubocop"
require "tmpdir"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: match_safety.rb" unless ARGV.empty?
BINARY = File.realpath(ENV.fetch("SWEEP_BIN"))
COP = "Lint/UselessAssignment"
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze

def examples
  cases = {}
  headers = {
    literal: %q{in "#{v = 2}"}, regexp: %q{in /#{v = 2}/}, value: "when (v = 2)",
    array: %q{in ["#{v = 2}"]}, guard: "in _ if (v = 2) == 1", pin: "in ^(v = 2)",
    string: %q{when "#{v = 2}"}, alternative: %q{in "skip" | "#{v = 2}"},
    guarded_literal: %q{in "#{v = 2}" if false}, in_body: "in \"x\"\n  v = 2"
  }
  headers.each do |name, header|
    ["", "v = 1\n"].product(["else", header.start_with?("when") ? 'when "y"' : 'in "y"']).each do |prior, other|
      key = [name, prior.empty? ? "declares" : "overwrites", other == "else" ? "else" : "next"].join("_")
      cases[key] = "#{prior}case \"y\"\n#{header}\n  true\n#{other}\n  p v\nend"
    end
  end
  cases.merge!(
    earlier_match: %q{v = 1; case "a"; in "a" | "#{v = 2}" then p v; end},
    earlier_when: "v = 1; case 1; when 1, (v = 2) then p v; end",
    when_header: "case 1; when v = 2; :ok; else; p v; end",
    when_body: "case 1; when 2; v = 2; else; p v; end",
    if_header: "v = 1; if (v = 2) == 1; :ok; else; p v; end",
    if_body: "v = 1; if false; v = 2; else; p v; end",
    implicit_local: "def v = :method; if false; v = 2; else; p v; end"
  )
  cases.to_h { |name, code| ["#{name}.rb", "#{code}\n"] }
end

def run(dir, sources, command, *flags)
  sources.each { |path, code| File.write(File.join(dir, path), code) }
  out, err, status = Open3.capture3(*command, "--no-parallel", "--cache", "false",
                                    "--format", "json", "--only", COP, *flags, ".", chdir: dir)
  raise "Check failed (#{status}): #{err}" unless [0, 1].include?(status.exitstatus) && err.empty?
  doc = JSON.parse(out)
  files = doc.fetch("files")
  raise "Unexpected inspected paths" unless files.map { |f| f.fetch("path") }.sort == sources.keys.sort
  files.each do |f|
    f.fetch("offenses").each do |o|
      raise "Unexpected offense: #{o}" unless o.fetch("cop_name") == COP
      # Deliberate policy difference. Compare the edit and safety separately.
      o["correction"]&.delete("safe")
    end
  end
  bytes = sources.keys.to_h { |path| [path, File.read(File.join(dir, path))] }
  [files, bytes]
end

def observed(dir, original, code)
  allowed = [original, original.sub("v = 2", "2"), original.sub("v = 1", "1")]
  raise "Unexpected rewrite, refusing to execute" unless allowed.include?(code)
  out, err, status = Open3.capture3(RbConfig.ruby, "--disable-gems", "-W0", "-", chdir: dir,
                                   unsetenv_others: true, stdin_data: code)
  [status.exitstatus, out, err]
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
Dir.mktmpdir("sweep-match-safety-") do |dir|
  File.write(File.join(dir, ".rubocop.yml"), "AllCops:\n  NewCops: enable\n  TargetRubyVersion: 3.4\n")
  inputs = examples
  sweep = [BINARY, "rubocop"]
  expected, unmodified = run(dir, inputs, REFERENCE)
  actual, checked = run(dir, inputs, sweep)
  raise "Check rewrote files" unless checked == inputs && unmodified == inputs
  raise "Diagnostic mismatch" unless expected == actual
  _, reference = run(dir, inputs, REFERENCE, "-a")
  _, reference_all = run(dir, inputs, REFERENCE, "-A")
  _, safe = run(dir, inputs, sweep, "-a")
  _, aggressive = run(dir, inputs, sweep, "-A")
  _, again = run(dir, safe, sweep, "-a")
  raise "Safe correction was not idempotent" unless again == safe

  outcomes = inputs.to_h do |path, code|
    before = observed(dir, code, code)
    raise "Invalid example: #{path}" unless before.first.zero?
    [path, { reference_changed: observed(dir, code, reference.fetch(path)) != before,
             sweep_changed: observed(dir, code, safe.fetch(path)) != before,
             identical_safe_edit: safe.fetch(path) == reference.fetch(path) }]
  end
  result = { rubocop: RuboCop::Version::STRING, ruby: RUBY_VERSION, sweep_sha256: Digest::SHA256.file(BINARY).hexdigest,
             cases: inputs.size, changed_by_rubocop: outcomes.count { |_, o| o[:reference_changed] },
             changed_by_sweep: outcomes.count { |_, o| o[:sweep_changed] },
             matching_safe_edits: outcomes.count { |_, o| o[:identical_safe_edit] },
             aggressive_matches_reference: aggressive == reference_all }
  puts JSON.pretty_generate(result.merge(outcomes: outcomes))
  warn result.inspect
  exit 1 unless result[:changed_by_sweep].zero? && result[:aggressive_matches_reference]
end
