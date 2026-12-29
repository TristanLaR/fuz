# frozen_string_literal: true

# From the repository root, with SWEEP_BIN exported:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/cli_matrix.rb)
# Append --extended for the full suite. Exit 1 for scenario differences,
# 2 for usage errors. Flag inventory is informational.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
SWEEP = File.realpath(ENV.fetch("SWEEP_BIN"))
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
STOP = "--matrix-invalid-option"
COP = "Layout/TrailingWhitespace"
SOURCE = "x = 1  \n"
VALUES = {
  "--cache" => "false", "--cache-root" => "cache", "--format" => "json",
  "--fail-level" => "warning", "--config" => ".rubocop.yml", "--stdin" => "sample.rb",
  "--list-enabled-cops-for" => "sample.rb", "--max-offenses-per-cop" => "1",
  "--exclude-limit" => "2"
}.freeze

def expand(name)
  return [name] unless name.include?("[no-]")

  ["", "no-"].map { |prefix| name.sub("[no-]", prefix) }
end

def inventory
  parser = RuboCop::Options.new.send(:define_options)
  # OptionParser supplies help outside the top-level switch list.
  flags = { "-h" => "--help", "--help" => "--help" }
  parser.top.list.grep(OptionParser::Switch).each do |switch|
    (switch.short + switch.long).each do |name|
      expand(name).each { |flag| flags[flag] = expand(switch.long.first).first }
    end
  end
  flags
end

def invoke(*args, input: SOURCE)
  out, err, status = Open3.capture3(*args, stdin_data: input)
  raise "Unexpected process status #{status}: #{err}" unless [0, 1, 2].include?(status.exitstatus)

  [status.exitstatus, out, err]
end

def probe(flag, canonical)
  case flag
  when "--no-server" then nil # Explicitly suppresses server use.
  when /server/, "--no-detach", "--lsp", "--mcp" then return "skip-service"
  when "--plugin", "--require", "-r" then return "skip-loading"
  when "--init", "--auto-gen-config", "--regenerate-todo", "--out", "-o",
       "--disable-uncorrectable", "--profile", "--memory", "--changed",
       /correct\z/, /correct-all\z/, "-a", "-A", "-x", "--fix-layout"
    return "skip-effect"
  end
  value = VALUES[canonical]
  value = COP if %w[--only --except --show-cops --show-docs-url --explain].include?(canonical)
  # The first parse error wins. Stop before dispatch, even for listing modes.
  code, out, err = invoke(SWEEP, "rubocop", flag, *Array(value), STOP)
  return "yes" if code.zero? && %w[--version --verbose-version --help].include?(canonical) && !out.empty?
  err = out if err.empty?
  return "yes" if code == 2 && err.include?("invalid option: #{STOP}")
  return "no" if err.include?("invalid option: #{flag}")

  "inspect(#{err.strip})"
end

extended = ARGV.delete("--extended")
unless ARGV.empty?
  warn "Usage: cli_matrix.rb [--extended]"
  exit 2
end

CONFIG = "AllCops:\n  NewCops: disable\n  UseCache: false\n  SuggestExtensions: false\n"
FILES = { ".rubocop.yml" => CONFIG, "sample.rb" => SOURCE, "clean.rb" => "puts 1\n" }.freeze

def result(command, args, files: {}, input: SOURCE, opts: nil)
  # Recreate the same working path for each process, including correction targets.
  Dir.mkdir("project")
  Dir.chdir("project") do
    FILES.merge(files).each { |path, contents| File.binwrite(path, contents) }
    code, out, err = invoke({ "RUBOCOP_OPTS" => opts }, *command, "-f", "json", *args, input: input)
    # Compare the full report except runtime/version metadata. Preserve raw
    # command errors and mixed formatter output (e.g. corrected stdin).
    report = begin
      JSON.parse(out).except("metadata")
    rescue JSON::ParserError
      out
    end
    sources = Dir["*.rb"].sort.to_h { |path| [path, File.binread(path)] }
    { exit: code, stdout: report, stderr: err, sources: sources }
  end
ensure
  FileUtils.remove_entry("project")
end

differences = 0
Dir.mktmpdir("sweep-cli-") do |dir|
  Dir.chdir(dir) do
    %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME TMPDIR].each { |key| ENV[key] = Dir.pwd }
    ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
    FILES.each { |path, contents| File.binwrite(path, contents) }
    flags = inventory
    help = invoke(SWEEP, "--help")[1]
    shown = help.scan(/(?<![\w-])--?(?:\[no-\])?[a-zA-Z][\w-]*/).flat_map { |s| expand(s) }.uniq
    puts "flag\thelp\tparser"
    flags.each { |flag, name| puts [flag, shown.include?(flag) ? "yes" : "no", probe(flag, name)].join("\t") }
    puts "Sweep-only help: #{(shown - flags.keys).join(' ')}"

    cases = [
      %w[sample.rb], %w[--disable-all-cops sample.rb], %w[--lint sample.rb],
      %w[--enable-pending-cops --disable-pending-cops sample.rb],
      %w[--enable-all-cops --disable-all-cops sample.rb],
      %W[--only #{COP} --except #{COP} sample.rb],
      %W[--only #{COP} -s sample.rb], %W[--only #{COP} --stdin sample.rb clean.rb],
      %W[--only #{COP} --fail-level warning sample.rb],
      %W[--only #{COP} --fail-level warning --display-only-fail-level-offenses sample.rb],
      %W[--only #{COP} -F sample.rb clean.rb], %W[--only #{COP} -P -F sample.rb clean.rb],
      %W[--only #{COP} -Cfalse --no-parallel sample.rb],
      %W[--only #{COP} --display-only-correctable --display-only-safe-correctable sample.rb],
      %W[--only #{COP} --max-offenses-per-cop 0 sample.rb],
      %w[--except Lint/Syntax sample.rb], %w[--only Lint/RedundantCopDisableDirective sample.rb],
      %w[--display-only-failed sample.rb], %w[--no-offense-counts sample.rb],
      %w[--exclude-limit 2 sample.rb], %w[--cache yes sample.rb],
      %w[--force-default-config -c .rubocop.yml sample.rb]
    ]
    scenarios = cases.map { |args| [args, {}] }
    scenarios.concat([
      [%W[--only #{COP} clean.rb sample.rb], {}],
      [%w[--only TrailingWhitespace sample.rb], {}],
      [%w[--only Layout sample.rb], {}],
      [%w[--only Unknown/MatrixCop sample.rb], {}],
      [%w[--fail-level invalid sample.rb], {}],
      [%W[--only #{COP} --stdin empty.rb], { input: "" }],
      [%W[--only #{COP} -a sample.rb], {}]
    ])

    if extended
      excluded = { "custom.yml" => CONFIG + "  Exclude:\n    - sample.rb\n" }
      unsafe = "Style/FrozenStringLiteralComment"
      options = { ".rubocop" => "--only #{COP}\n" }
      scenarios.concat([
        [%W[--only=#{COP} --fail-level=warn sample.rb], {}],
        [%W[--only #{COP} --fail-level c sample.rb], {}],
        [%W[--only #{COP} -FECfalse -ssample.rb], {}],
        [%W[-l --only #{COP} sample.rb], {}],
        [%W[--only #{COP} -l sample.rb], {}],
        [%w[--show-cops --show-docs-url], {}],
        [%w[--show-cops=Layout --explain Lint], {}],
        [%w[--fail-level=], {}],
        [%w[--fail-level=invalid sample.rb], {}],
        [%w[--max-offenses-per-cop=0 sample.rb], {}],
        [%w[--exclude-limit=x], {}],
        [%w[--exclude-limit x], {}],
        [%w[--no-color=true], {}],
        [%w[-Cfalse --cache-root cache sample.rb], {}],
        [%W[--only #{COP} -D sample.rb], {}],
        [%W[--only #{COP} -D --no-display-cop-names sample.rb], {}],
        [%W[--only #{COP} -D -a sample.rb], {}],
        [%w[--changed --stdin sample.rb], {}],
        [%w[--auto-gen-config --diff], {}],
        [%W[--only #{COP} sample.rb clean.rb sample.rb], {}],
        [%W[--only #{COP} -c ./custom.yml .], { files: excluded }],
        [%W[--only #{COP} -c custom.yml sample.rb], { files: excluded }],
        [%W[--only #{COP} --force-exclusion -c custom.yml sample.rb], { files: excluded }],
        [%W[--only #{COP} -c missing.yml sample.rb], {}],
        [%w[--config], {}], [%w[--only], {}], [%w[missing.rb], {}],
        [%w[--matrix-invalid-option], {}],
        [%W[--only #{COP} --stdin one.rb], { input: "1  \n" }],
        [%W[--only #{COP} -a --stdin one.rb], { input: "1  \n" }],
        [%W[--only #{unsafe} -a clean.rb], {}],
        [%W[--only #{unsafe} -A clean.rb], {}],
        [%W[--only #{COP},#{unsafe} -A sample.rb clean.rb], {}],
        [%w[sample.rb], { files: options }],
        [%w[sample.rb], { opts: "--only #{COP}" }],
        [%w[--fail-level convention sample.rb], { files: options, opts: "--fail-level warning" }],
        [%w[--only Layout --except Layout/TrailingWhitespace sample.rb], {}],
        [%w[--only Layout/TrailingWhitespace,Lint/UselessAssignment sample.rb], {}],
        [%w[--except Layout sample.rb], {}],
        [%W[--only #{COP} --fail-level convention sample.rb], {}],
        [%W[--only #{COP} --fail-level autocorrect sample.rb], {}],
        [%W[--only #{COP} -a --fail-level warning sample.rb], {}]
      ])
    end

    scenarios.each do |args, settings|
      ref = result(REFERENCE, args, **settings)
      actual = result([SWEEP, "rubocop"], args, **settings)
      puts "#{ref == actual ? 'same' : 'diff'} #{args.join(' ')} #{settings.inspect} (exit #{ref[:exit]}/#{actual[:exit]})"
      next if ref == actual

      differences += 1
      # Call out a sole extra field without dumping identical offense lists.
      if ref[:stdout].is_a?(Hash) && actual[:stdout].is_a?(Hash) &&
         !ref[:stdout].key?("complete") && actual[:stdout].key?("complete") &&
         ref == actual.merge(stdout: actual[:stdout].except("complete"))
        puts "  Sweep alone emitted stdout.complete=#{actual[:stdout].fetch('complete').inspect}"
        next
      end

      ref.each do |key, value|
        next if value == actual[key]

        puts "  RuboCop #{key} #{value.inspect}\n  Sweep   #{key} #{actual[key].inspect}"
      end
    end
    puts "#{scenarios.size} scenarios, #{scenarios.size - differences} matched, #{differences} differed"
    puts "Extended scenarios omitted (use --extended)" unless extended
  end
end
exit 1 if differences.positive?
