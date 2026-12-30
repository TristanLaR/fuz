# frozen_string_literal: true

# Source benchmarks/duplicate_hash_key/_env.sh and export SWEEP_BIN before
# running bundle exec ruby benchmarks/compatibility/supplemental_matrix.rb.
require "json"
require "open3"
require "rubocop"
require "tmpdir"
require_relative "interpolation_cases"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Usage: supplemental_matrix.rb" unless ARGV.empty?
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze

MANIFESTS = %w[Gemfile Gemfile.lock gems.rb gems.locked other.rb].to_h { |path| [path, ""] }.freeze
ALIGNMENT = {
  "line.rb" => "memo ||= begin\n  read\nend\n",
  "keyword.rb" => "memo ||= begin\n  read\n         end\n",
  "rescue.rb" => "begin\n  fetch\nrescue\n  retry\n  end\n",
  "inline.rb" => "value = begin 42 end\n"
}.freeze
ASSIGNMENTS = {
  "operators.rb" => "amount =- delta\n@total =+ fee\nparts =* tokens\nready =! busy\n",
  "targets.rb" => "box.size =- count\nbox&.open =! closed\nslots[2] =+ step\n",
  "clean.rb" => "amount -= delta\nparts = *tokens\nready = !busy\ncount = +step\n"
}.freeze
SIGNED_COUNTS = ["-5", "+1", "0", "-0", "0x01", "-0x01", "1.0", "1r", "1i",
                 "3-1", "0+1", "1.foo", "-1.to_i", "- 1", "+ 1", "- 2", "- -1"].each_with_index.to_h do |n, i|
  ["count_#{i}.rb", "#{n}.times { work }\n#{n}.times { it }\n"]
end.freeze
INTERPOLATED_WRITES = {
  "plain" => %q{"#{v = a}"},
  "regexp" => %q{/#{v = a}/},
  "words" => %q{%W[é#{v = a} b]},
  "command" => %q{`#{v = a}`},
  "symbol" => %q{:"a#{v = a}"},
  "key" => %q{{ "é#{v = a}": b }},
  "nested" => %q{"#{"#{v = a}"}"},
  "later_read" => %q{"#{v = a} #{v}"},
  "subsequent_line" => %q{"#{v = a}"; v},
  "cross_write" => %q{v = a; "#{v = b}#{v}"},
  "shadow" => %q{v = nil; "#{[a].map { |v| v ||= b }}"},
  "compound" => %q{v = a; "#{v += b}"},
  "branch" => %q{v = a; "#{v = b if b; v}"},
  "predicate" => %q{"#{v = a if (v = b)}"; v},
  "two_values" => %q{"#{v = 1, "é#{a}"}"},
  "rescue" => %q{"#{begin; go; rescue => err; a; end}"},
  "heredoc" => "puts <<~TEXT\n    é \#{v = a}\n  TEXT",
  "ordered" => "show(<<~TEXT, v)\n    \#{v = a}\n  TEXT",
  "comment" => %q{"#{v = a}" # rubocop:disable Lint/UselessAssignment}
}.to_h { |name, body| ["#{name}.rb", "def example(a, b)\n  #{body}\nend\n"] }.freeze
NESTED_WRITES = [
  "x = [y = 1]", "x = 1, y = 2", "x = [@foo = 1]", "x = [foo(y = 1)]",
  "x = [[y = 1]]", "x = [3, y = p(a)]; y", "x = [y = 1]; x", "x = [y ||= 1]",
  "x = foo(y = 1)", "x = foo(y = 1); x", "x = foo(y = 1).bar", "x = y = 1",
  "x = (y = 1)", "x = foo { y = 1; a }", "x = 1, 2", "x = [1], 2", "x = *a",
  "x = *[1, 2]", "x = run(a, 2)", "x = run a, 2", %q{x = ["#{y = 2}"]},
  %q{"#{x = [y = a]}"}, %q{"#{x = foo(y = a)}"}
].each_with_index.to_h { |s, i| ["nested_#{i}.rb", "def example(a); #{s}; end\n"] }.freeze
SYNTAX = {
  "valid.rb" => "def label\n  :ok\nend\n",
  "endless.rb" => "def label = :ok\n",
  "missing.rb" => "if active\n  run\n",
  "unexpected.rb" => "puts )\n",
  "string.rb" => "title = 'unfinished\n"
}.freeze
COLLECTIONS = {
  "below.rb" => "p [1, 2], { a: 1, b: 2 }, Set[1, 2]\n",
  "array.rb" => "items = [1,\n         2,\n         3]\n",
  "hash.rb" => "p({ a: 1, b: 2, c: 3, d: 4 })\n",
  "sets.rb" => "Set[1, 2, 3]\n::Set[1, 2, 3]\n",
  "index.rb" => "cache[1, 2, 3]\nLocal::Set[1, 2, 3]\n"
}.freeze
BOUNDARY = [249, 250, 251].to_h { |n| ["size#{n}.rb", "p [#{(1..n).to_a.join(', ')}]\n"] }.freeze

# Contrast a block attached to an array element with the same block used
# inside an argument list. Only the command owns an argument after the comma.
BLOCK_ARGUMENTS = begin
  files = {}
  blocks = ["seq.map { |x| x }", "seq.map { 1 }", "seq.each { |x| x }",
            "lambda { |x| x }", "seq.map { |x| bar(x) }"]
  blocks.product([0, 2, 4, 5, 6]).each_with_index do |(block, width), index|
    pad = " " * width
    files["array_#{index}.rb"] = "rows = [\n  #{block},\n#{pad}seq.each { |y| y },\n]\n"
    files["first_#{index}.rb"] = "wrap #{block},\n#{pad}another\n"
    files["middle_#{index}.rb"] = "wrap key,\n#{pad}#{block},\n#{pad}another\n"
  end
  files.freeze
end

COMMAND_CHAINS = begin
  files = {}
  receivers = ["runner\n  .send ", "runner(a)\n  &.send ", "runner.send ", "runner\n  .send arg,\n        "]
  receivers.product([0, 2, 4]).each do |prefix, width|
    pad = " " * width
    # Ruby requires parentheses on the nested command after a comma.
    nested = prefix.include?(",") ? "other(build(x))" : "other build(x)"
    ["build(x)", nested, "params.make(:y)"].product([".", "&."]).each do |arg, op|
      files["leading_#{files.size}.rb"] = "#{prefix}#{arg}\n#{pad}#{op}run(z)\n#{pad}#{op}finish\n"
    end
    ["build(x)", nested].each do |arg|
      files["trailing_#{files.size}.rb"] = "#{prefix}#{arg}.\n#{pad}run(z).\n#{pad}finish\n"
    end
  end
  ["a.\nclass", "a.\n  class", "task = a.\n  class", "task = a.\n    class",
   "array.map { |t| t }.\n  class"].each_with_index { |src, n| files["selector_#{n}.rb"] = "#{src}\n" }
  files.freeze
end

def run(command, dir, sources, args)
  sources.each { |path, bytes| File.binwrite(File.join(dir, path), bytes) }
  out, err, status = Open3.capture3(*command, "--format", "json", "--cache", "false",
                                    "--no-parallel", *args, *sources.keys.sort, chdir: dir)
  result = { exit: status.exitstatus, signal: status.termsig, stderr: err }
  if args.include?("-a") || args.include?("-A")
    result[:bytes] = sources.keys.to_h { |path| [path, File.binread(File.join(dir, path)).force_encoding(Encoding::UTF_8)] }
  end
  report = JSON.parse(out)
  result.merge(files: report.fetch("files"), summary: report.fetch("summary"))
rescue JSON::ParserError, KeyError, TypeError
  result.merge(invalid_output: out)
end

ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
cases = {}
failures = {}
groups = [
  ["gemfile", "Bundler/GemFilename", MANIFESTS, nil],
  ["gems", "Bundler/GemFilename", MANIFESTS, "EnforcedStyle: gems.rb"],
  ["line", "Layout/BeginEndAlignment", ALIGNMENT, nil],
  ["block-arguments", "Layout/ArgumentAlignment", BLOCK_ARGUMENTS, nil],
  ["keyword", "Layout/BeginEndAlignment", ALIGNMENT, "EnforcedStyleAlignWith: begin"],
  ["assignment", "Lint/AmbiguousAssignment", ASSIGNMENTS, nil],
  ["severity", "Lint/AmbiguousAssignment", ASSIGNMENTS, "Severity: error"],
  ["writes", "Lint/UselessAssignment", INTERPOLATED_WRITES, nil],
  ["literal-writes", "Lint/UselessAssignment", LITERAL_WRITES, nil],
  ["shadowed", "Lint/ShadowedArgument", ARGUMENT_WRITES, nil],
  ["shadowed-explicit", "Lint/ShadowedArgument", ARGUMENT_WRITES, "IgnoreImplicitReferences: true"],
  ["nested-writes", "Lint/UselessAssignment", NESTED_WRITES, nil],
  ["signed-counts", "Lint/UselessTimes", SIGNED_COUNTS, nil],
  ["legacy-counts", "Lint/UselessTimes", SIGNED_COUNTS, nil, "3.2"],
  ["modern", "Lint/Syntax", SYNTAX, nil],
  ["legacy", "Lint/Syntax", SYNTAX, nil, "2.7"],
  ["default-max", "Metrics/CollectionLiteralLength", BOUNDARY, nil],
  ["small-max", "Metrics/CollectionLiteralLength", COLLECTIONS, "Max: 3"]
]
%w[aligned indented indented_relative_to_receiver].each do |style|
  groups << ["chain-#{style}", "Layout/MultilineMethodCallIndentation", COMMAND_CHAINS, "EnforcedStyle: #{style}"]
end
{ "Array" => "align_brackets", "Hash" => "align_braces" }.each do |kind, alignment|
  sources = interpolated_collections(kind)
  ["special_inside_parentheses", "consistent", alignment].each do |style|
    groups << ["#{kind}-#{style}", "Layout/First#{kind}ElementIndentation", sources, "EnforcedStyle: #{style}"]
  end
end

groups.each do |name, cop, sources, setting, version|
  Dir.mktmpdir("sweep-supplemental-") do |tmp|
    dir = File.realpath(tmp)
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = dir }
    config = "AllCops:\n  NewCops: enable\n  TargetRubyVersion: #{version || '3.4'}\n"
    config << "#{cop}:\n  #{setting}\n" if setting
    File.write(File.join(dir, ".rubocop.yml"), config)
    modes = case cop
            when "Layout/BeginEndAlignment" then [nil, "-a", "-A"]
            when "Lint/UselessTimes" then [nil, "-A"]
            when "Layout/FirstArrayElementIndentation", "Layout/FirstHashElementIndentation",
                 "Layout/ArgumentAlignment", "Layout/MultilineMethodCallIndentation",
                 "Lint/UselessAssignment" then [nil, "-a"]
            else [nil]
            end
    modes.each do |mode|
      key = "#{name}#{mode}"
      args = ["--only", cop, mode].compact
      reference = run(REFERENCE, dir, sources, args)
      sweep = run(SWEEP, dir, sources, args)
      cases[key] = [reference[:exit], sweep[:exit], reference.dig(:summary, "offense_count")]
      diff = (reference.keys | sweep.keys).reject { |field| reference[field] == sweep[field] }
      valid = [0, 1].include?(reference[:exit]) && reference[:files]&.size == sources.size
      if valid && cop != "Lint/Syntax"
        findings = reference.fetch(:files).flat_map { |file| file.fetch("offenses") }
        valid = findings.all? { |offense| offense.fetch("cop_name") == cop }
      end
      diff << :invalid_reference unless valid
      failures[key] = { diff:, reference:, sweep: } unless diff.empty?
    end
  end
end
summary = { total: cases.size, passed: cases.size - failures.size, failed: failures.size }
warn summary.inspect
puts JSON.generate(rubocop: RuboCop::Version::STRING, summary:, cases:, failures:)
exit 1 unless failures.empty?
