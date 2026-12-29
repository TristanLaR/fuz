# frozen_string_literal: true

# From the checkout root with SWEEP_BIN exported:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/todo_matrix.rb)
# Only synthetic projects are inspected. Never feed arbitrary TODO headers to
# --regenerate-todo, since RuboCop parses the embedded command as CLI options.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
CONFIG = ".rubocop.yml"
TODO = ".rubocop_todo.yml"
BASE = <<~YAML
  AllCops:
    DisabledByDefault: true
    NewCops: disable
    UseCache: false
    SuggestExtensions: false
  Layout/TrailingWhitespace:
    Enabled: true
YAML
DIRTY = "puts 1  \nputs 2  \n"
FILES = { "one.rb" => DIRTY, "lib/two.rb" => "puts 3 \n", "clean.rb" => "puts 4\n" }.freeze
INHERIT = "inherit_from: .rubocop_todo.yml\n"
MANUAL = "# Keep this note\nLayout/TrailingWhitespace:\n  Exclude:\n    - clean.rb\n    - one.rb\n"
GENERATE = %w[--auto-gen-config].freeze
REPORT = %w[--report-unused-todo-entries].freeze
REGEN = %w[--regenerate-todo].freeze

def yaml(path)
  return :missing unless File.file?(path)

  YAML.safe_load_file(path)
rescue Psych::Exception => e
  { invalid: e.message, raw: File.read(path) }
end

def counts
  pending = nil
  File.readlines(TODO).filter_map do |line|
    if line =~ /^# Offense count: (.*)$/
      pending = Regexp.last_match(1)
      next
    elsif pending && line =~ %r{^([\w/]+):}
      [Regexp.last_match(1), pending].tap { pending = nil }
    end
  end.sort
end

def run(command, args)
  out, err, status = Open3.capture3(*command, "--no-parallel", *args)
  raise "Unexpected status #{status}: #{err}" unless [0, 1, 2].include?(status.exitstatus)

  [status.exitstatus, out.gsub(Dir.pwd, "<project>"), err.gsub(Dir.pwd, "<project>")]
end

def inspect_again(command)
  code, out, err = run(command, %w[--format json])
  report = begin
    JSON.parse(out).except("metadata")
  rescue JSON::ParserError
    out
  end
  [code, report, err]
end

def result(command, args, config: BASE, files: FILES, todo: nil, generate_first: false, modify: false)
  Dir.mkdir("project")
  Dir.chdir("project") do
    File.write(CONFIG, (todo ? INHERIT : "") + config)
    File.write(TODO, todo) if todo
    files.each do |path, contents|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, contents)
    end
    if generate_first
      seed = run(command, GENERATE + %w[--no-offense-counts])
      raise "Generation failed: #{seed.inspect}" unless seed.first.zero? && File.file?(TODO)
      File.open(TODO, "a") { |f| f.puts "# Local edit" } if modify
      File.write("new.rb", DIRTY)
      files = files.merge("new.rb" => DIRTY)
    end
    before = [CONFIG, TODO].map { |path| File.read(path) if File.file?(path) }
    code, out, err = run(command, args)
    after = [CONFIG, TODO].map { |path| File.read(path) if File.file?(path) }
    data = { exit: code, stdout: out, stderr: err, config: yaml(CONFIG), todo: yaml(TODO),
             counts: File.file?(TODO) ? counts : [] }
    data[:unchanged] = before.zip(after).map { |a, b| a == b }
    data[:reinspection] = inspect_again(command)
    files.each { |path, contents| raise "Modified #{path}" unless File.binread(path) == contents }
    raise "Report modified configuration" if args == REPORT && before != after
    raise "Reinspection modified configuration" unless after == [CONFIG, TODO].map { |p| File.read(p) if File.file?(p) }

    data
  end
ensure
  FileUtils.remove_entry("project") if Dir.exist?("project")
end

style = { config: BASE + "Style/StringLiterals:\n  Enabled: true\n",
          files: { "style.rb" => "puts \"hello\"\n" } }
line_config = BASE + "Layout/LineLength:\n  Enabled: true\n"
long = "# " + "x" * 150 + "\n"
dependency = { config: line_config + "Style/IfUnlessModifier:\n  Enabled: true\n",
               files: { "long.rb" => long, "condition.rb" => "if foo\n  puts '" + "a" * 110 + "'\nend\n" } }
cases = {
  "defaults" => [GENERATE, { config: BASE.split("Layout/").first.sub("  DisabledByDefault: true\n", ""),
                             files: { "clean.rb" => "# frozen_string_literal: true\n\nputs 1\n" } }],
  "long" => [GENERATE, { config: line_config, files: { "long.rb" => long * 2, "other.rb" => "#" * 130 + "\n" } }],
  "dependent" => [GENERATE, dependency],
  "dependent-regenerate" => [REGEN, dependency.merge(generate_first: true)],
  "line-unlimited" => [GENERATE + %w[--no-exclude-limit], dependency],
  "line-disabled" => [GENERATE, { config: BASE + "Layout/LineLength:\n  Enabled: false\n", files: { "long.rb" => long } }],
  "line-override" => [GENERATE, { config: line_config + "  Max: 100\n", files: { "long.rb" => long } }],
  "only" => [GENERATE + %w[--only Layout/TrailingWhitespace], { config: line_config }],
  "only-exclude" => [GENERATE + %w[--auto-gen-only-exclude], dependency],
  "nested" => [GENERATE, {}],
  "limit" => [GENERATE + %w[--exclude-limit 1], {}],
  "unlimited" => [GENERATE + %w[--no-exclude-limit], { files: 16.times.to_h { |i| ["lib/f#{i}.rb", DIRTY] } }],
  "counts" => [GENERATE + %w[--offense-counts], {}],
  "no-counts" => [GENERATE + %w[--no-offense-counts], {}],
  "metrics" => [GENERATE, { config: BASE + "Metrics/MethodLength:\n  Enabled: true\n",
                            files: { "long.rb" => "def sample\n" + "  puts 1\n" * 12 + "end\n" } }],
  "style" => [GENERATE + %w[--auto-gen-enforced-style], style],
  "no-style" => [GENERATE + %w[--no-auto-gen-enforced-style], style],
  "include" => [GENERATE, { config: BASE + "  Include:\n    - 'lib/**/*.rb'\n" }],
  "explicit-file" => [GENERATE + %w[lib/two.rb], {}],
  "inherited" => [GENERATE, { todo: "" }],
  "clean" => [GENERATE, { files: { "clean.rb" => "puts 1\n" } }],
  "regenerate" => [REGEN, { generate_first: true }],
  "missing" => [REGEN, {}],
  "unused" => [REPORT, { todo: MANUAL }],
  "used" => [REPORT, { todo: MANUAL.sub("    - clean.rb\n", "") }],
  "no-todo" => [REPORT, {}]
}
# RuboCop can truncate handwritten files. Keep these destructive reference
# behaviors separate and visible even when Sweep deliberately refuses them.
safety = {
  "incomplete" => [GENERATE, { config: line_config, files: { "long.rb" => long, "bad.rb" => "def broken(\n" } }],
  "modified" => [REGEN, dependency.merge(generate_first: true, modify: true)],
  "manual-generate" => [GENERATE, { todo: MANUAL }],
  "manual" => [REGEN, { todo: MANUAL }],
  "unknown" => [GENERATE, { todo: "# Handwritten\nUnknown/MatrixCop:\n  Enabled: false\n" }]
}

$stdout.sync = true
differences = 0
Dir.mktmpdir("sweep-todo-") do |dir|
  Dir.chdir(dir) do
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME TMPDIR].each { |key| ENV[key] = Dir.pwd }
    ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
    { parity: cases, safety: safety }.each do |group, scenarios|
      scenarios.each do |name, (args, setup)|
        if group == :safety
          actual = result(SWEEP, args, **setup)
          raise "Unsafe #{name}: #{actual.inspect}" unless actual[:exit] == 2 && actual[:unchanged].all?

          puts "safety/#{name} PASS protected configuration"
          next
        end
        expected = result(REFERENCE, args, **setup)
        actual = result(SWEEP, args, **setup)
        keys = expected.keys.select { |key| expected[key] != actual[key] }
        puts "#{group}/#{name} #{keys.empty? ? 'PASS' : 'DIFF'} #{args.join(' ')}"
        differences += 1 unless keys.empty?
        keys.each do |key|
          puts "  #{key} RuboCop=#{expected[key].inspect} Sweep=#{actual[key].inspect}"
        end
      end
    end
  end
end
puts "#{differences} differences in #{cases.size + safety.size} scenarios"
exit(differences.zero? ? 0 : 1)
