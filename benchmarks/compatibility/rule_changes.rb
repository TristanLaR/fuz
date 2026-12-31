# frozen_string_literal: true

# Exercise repeated config changes without clearing Fuz's results between runs.
# From the project root, with the pinned benchmark gems installed:
# (export FUZ_BIN="$PWD/fuz"; HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/rule_changes.rb)
# Set SEED and STEPS to replay a failure. Only generates trusted local fixtures.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"

abort "Usage: rule_changes.rb" unless ARGV.empty?

module RuleChanges
  REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--", "--no-server"].freeze
  FUZ = [File.realpath(ENV.fetch("FUZ_BIN")), "rubocop"].freeze
  FILES = {
    "lib/hash.rb" => "settings = { timeout: 5, timeout: 30, n: {a: 1, a: 5} }  \nputs  settings\nputs({ :old => 1 })\n",
    "lib/user.rb" => "def findUser(someID, unused)\n  item=\"guest\"\n  return item if someID\n  return nil\nend\n",
    "lib/flow.rb" => "def run(flag)\n  if flag\n    return 1\n  end\n  puts 'done'; puts 2\nend\n",
    "lib/list.rb" => "def items\n  ignored = 3\n  x = [1,2,3]\n  return x\n  puts 4\nend\n",
    "lib/debug.rb" => "def self.debug_me(value) = puts(value)\nbinding.pry\n\n\nputs \"next\"  \n",
    "spec/app_spec.rb" => "# rubocop:disable Style/StringLiterals\nputs \"hello\"  \n# rubocop:enable Style/StringLiterals\nputs \"ok\"\n",
    "spec/setup.rb" => "puts({ key: 1, key: 2 }) # rubocop:todo Lint/DuplicateHashKey\nputs 2; puts 3  \n",
    "spec/clean.rb" => "# frozen_string_literal: true\n\nputs 42\n"
  }.freeze
  COPS = %w[
    Lint/DuplicateHashKey Lint/Debugger Lint/UnreachableCode Lint/UselessAssignment
    Lint/UnusedMethodArgument Naming/MethodName Naming/VariableName
    Layout/TrailingWhitespace Layout/EmptyLines Layout/ExtraSpacing Layout/LineLength
    Layout/SpaceAroundOperators Layout/SpaceAfterComma Layout/SpaceInsideHashLiteralBraces
    Style/RedundantReturn Style/FrozenStringLiteralComment Style/IfUnlessModifier
    Style/Semicolon Style/StringLiterals Style/HashSyntax Metrics/MethodLength
  ].freeze
  BASE = <<~YAML
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      DisabledByDefault: true
      SuggestExtensions: false
      UseProjectIndex: false
  YAML
  CHANGES = %i[add disable configure remove reenable].freeze
  module_function

  def settings(rng, cop)
    values = { "Enabled" => true }
    values["Severity"] = %w[convention warning error].sample(random: rng) if rng.rand(4).zero?
    values["Exclude"] = ["spec/**/*.rb"] if rng.rand(4).zero?
    case cop
    when "Layout/LineLength" then values["Max"] = [25, 40, 80].sample(random: rng)
    when "Metrics/MethodLength" then values["Max"] = [2, 3, 5].sample(random: rng)
    when "Style/StringLiterals" then values["EnforcedStyle"] = %w[single_quotes double_quotes].sample(random: rng)
    end
    values
  end

  def config(options)
    options.reduce(BASE.dup) do |yaml, (cop, values)|
      yaml << "#{cop}:\n"
      values.each { |key, value| yaml << "  #{key}: #{JSON.generate(value)}\n" }
      yaml
    end
  end

  # Each cycle restores the initial number of enabled and disabled cops.
  # Choose only eligible cops so every step changes the configuration.
  def change(options, action, rng)
    active, inactive = options.keys.partition { |name| options.fetch(name).fetch("Enabled") }
    case action
    when :add, :reenable
      cop = (action == :add ? COPS - options.keys : inactive).sample(random: rng)
      options[cop] = settings(rng, cop)
    when :disable
      options[active.sample(random: rng)] = { "Enabled" => false }
    when :remove
      options.delete(active.sample(random: rng))
    when :configure
      values = options.fetch(active.sample(random: rng))
      values["Severity"] = (%w[convention warning error] - [values["Severity"]]).sample(random: rng)
    end
  end

  def flags(rng)
    case rng.rand(8)
    when 0 then ["--only", COPS.sample(3, random: rng).join(",")]
    when 1 then ["--except", COPS.sample(3, random: rng).join(",")]
    when 2 then ["--lint"]
    else []
    end
  end

  def run(command, args, cache:)
    out, err, status = Open3.capture3(*command, "--cache", cache.to_s, "--format", "json", *args, ".")
    raise "#{command.first}: #{status} #{err[0, 400]}" unless [0, 1].include?(status.exitstatus)
    data = JSON.parse(out)
    raise "Incomplete result" if data["complete"] == false || data.dig("skipped", "total").to_i.positive?
    paths = data.fetch("files").map { |f| f.fetch("path") }
    raise "Unexpected files: #{paths}" unless paths.sort == FILES.keys.sort
    files = data.fetch("files").to_h { |f| [f.fetch("path"), f.fetch("offenses")] }
    { status: status.exitstatus, summary: data.fetch("summary"), files: }
  end

  # Debug mode prefixes messages with the cop name. Probe it separately
  # so normal responses (including correction edits and order) compare as-is.
  def cache_hits(args, expected)
    _, err, status = Open3.capture3(*FUZ, "--debug", "--cache", "true", "--format", "json", *args, ".")
    hits = err.lines.grep(/^Cache hit: /).size
    raise "No cache reuse: #{err[0, 450]}" unless status.exitstatus == expected && hits.positive?
    hits
  end

  def warning_result(command, path, cache)
    out, err, status = Open3.capture3(*command, "--cache", cache.to_s, "--format", "json", path)
    raise "#{command.first}: #{status} #{err[0, 400]}" unless [0, 1].include?(status.exitstatus)
    doc = JSON.parse(out)
    raise "Skipped #{path}" unless doc.fetch("files").map { |file| file.fetch("path") } == [path]
    raise "Incomplete result" if doc["complete"] == false || doc.dig("skipped", "total").to_i.positive?
    [status.exitstatus, err, doc.fetch("files"), doc.fetch("summary")]
  end

  # For recoverable mistakes compare the actual warning and every reported
  # offense, both on and off the cache. Malformed settings must still fail.
  def broken_inputs
    active = "Layout/TrailingWhitespace:\n  Enabled: true\n"
    warnings = {
      namespace: active.sub("Layout", "Style"),
      option: active + "  Bogus: true\n",
      combined: active.sub("Layout", "Style") + "  Bogus: true\n  Severity: error\n",
      severity: active + "  Severity: banana\n",
      lint: "Lint/DuplicateHashKey:\n  Enabled: true\n  Severity: banana\n",
      empty: active + "  Severity: ''\n",
      quoted_false: active + "  Severity: 'false'\n",
      unset: active + "  Severity: false\n",
      null: active + "  Severity: null\n",
      override: active + "  Severity: error\n"
    }
    warnings.each do |label, yaml|
      File.write(".rubocop.yml", BASE + yaml)
      %w[lib/hash.rb spec/clean.rb].each do |path|
        ref = warning_result(REFERENCE, path, false)
        dirty = path == "lib/hash.rb"
        raise "Unexpected reference status for #{label}" unless ref.first == (dirty ? 1 : 0)
        warns = %i[namespace option combined].include?(label) ||
                (dirty && %i[severity lint empty quoted_false].include?(label))
        raise "Unexpected warning for #{label}" unless ref[1].empty? == !warns
        if dirty
          level = { lint: "warning", combined: "error", override: "error" }.fetch(label, "convention")
          levels = ref[2].first.fetch("offenses").map { |o| o.fetch("severity") }.uniq
          raise "Unexpected severity for #{label}" unless levels == [level]
        end
        [true, true, false].each do |cache|
          actual = warning_result(FUZ, path, cache)
          abort JSON.pretty_generate(label:, path:, cache:, ref:, actual:) unless actual == ref
        end
      end
    end
    errors = {
      typo: active.sub("Whitespace", "Whitespce"),
      unknown: active + "Imaginary/Unknown:\n  Enabled: true\n",
      enabled: active.sub("true", "banana"),
      removed: active + "Style/MethodMissing:\n  Enabled: true\n",
      extension: active + "require: fuz_nonexistent_test_extension\n",
      yaml: active + "  Exclude: [\n",
      selector: active
    }
    errors.each do |label, yaml|
      File.write(".rubocop.yml", BASE + yaml)
      args = label == :selector ? %w[--only Layout/TrailingWhitespce] : []
      ref, fuz = [REFERENCE, FUZ].map do |command|
        _, _, status = Open3.capture3(*command, "--cache", (command == FUZ).to_s,
                                     "--format", "json", *args, "lib/hash.rb")
        status.exitstatus
      end
      raise "Unexpected exit for #{label}: RuboCop #{ref.inspect}, Fuz #{fuz.inspect}" unless ref == 2 && fuz == 2
    end
    { matching_warning_cases: warnings.size, matching_error_exits: errors.size }
  end

  def test(seed, steps)
    abort "STEPS must be positive" unless steps.positive?
    rng = Random.new(seed)
    options = COPS.sample(8, random: rng).to_h { |cop| [cop, settings(rng, cop)] }
    FILES.each do |name, source|
      FileUtils.mkdir_p(File.dirname(name))
      File.write(name, source)
    end
    hits = 0
    reported = {}
    steps.times do |step|
      change(options, CHANGES[step % CHANGES.size], rng)
      args = flags(rng)
      File.write(".rubocop.yml", config(options))
      # Even timestamp-preserving edits must invalidate stale results.
      File.utime(1_700_000_000, 1_700_000_000, ".rubocop.yml")
      expected = run(REFERENCE, args, cache: false)
      expected[:files].each_value { |rows| rows.each { |o| reported[o.fetch("cop_name")] = true } }
      [true, true, false].each_with_index do |cache, index|
        actual = run(FUZ, args, cache:)
        next if expected == actual
        abort JSON.pretty_generate(seed:, step:, args:, config: options, run: %w[changed repeat fresh][index],
                                   expected:, actual:)
      end
      hits += cache_hits(args, expected.fetch(:status))
    rescue StandardError => e
      abort "Seed #{seed}, step #{step}, arguments #{args.inspect}: #{e.message}"
    end
    puts JSON.generate(seed:, steps:, files: FILES.size, pool: COPS.size, reporting_cops: reported.size,
                       hits:, broken: broken_inputs)
  end
end

Dir.mktmpdir("fuz-changes-") do |tmp|
  # Use an absolute, symlink-free cache path even when /var is a link.
  root = File.realpath(tmp)
  ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
  ENV["HOME"] = ENV["XDG_CONFIG_HOME"] = root
  ENV["XDG_CACHE_HOME"] = File.join(root, "cache")
  Dir.mkdir(File.join(root, "project"))
  Dir.chdir(File.join(root, "project")) do
    RuleChanges.test(Integer(ENV.fetch("SEED", "20261230")), Integer(ENV.fetch("STEPS", "100")))
  end
end
