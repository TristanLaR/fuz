# frozen_string_literal: true

# From this directory: bundle exec ruby run.rb > results.json
require "bundler/setup"
require "digest"
require "etc"
require "fileutils"
require "json"
require "open3"
require "time"
require "tmpdir"

RULES = %w[
  Lint/DuplicateHashKey Lint/UnreachableCode Lint/Debugger
  Layout/TrailingWhitespace Layout/SpaceAfterComma Layout/TrailingEmptyLines
  Style/RedundantReturn Style/StringLiterals
].freeze
SOURCES = %w[rubocop rack].to_h { |name| [name, Gem.loaded_specs.fetch(name).full_gem_path] }
# Keep the original comparison reproducible without loading a third engine
# for the standard Sweep and RuboCop runs.
def nitrocop_executable
  require "nitrocop"
  Nitrocop.executable or abort "No NitroCop binary for this platform"
end

GEMFILE = File.expand_path("Gemfile", __dir__)
REPS = Integer(ENV.fetch("RUNS", "5"))
abort "RUNS must be positive" unless REPS.positive?
SWEEP = File.realpath(ENV["SWEEP_BIN"]) if ENV["SWEEP_BIN"]

def install_corpus(dir, single:)
  unless single
    SOURCES.each do |gem, source|
      Dir.glob("lib/**/*.rb", base: source).sort.each do |file|
        dest = File.join(dir, gem, file)
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.cp(File.join(source, file), dest)
      end
    end
  end
  File.write(File.join(dir, ".rubocop.yml"), <<~YAML + RULES.map { |name| "#{name}:\n  Enabled: true\n" }.join)
    AllCops:
      TargetRubyVersion: 3.4
      NewCops: disable
      DisabledByDefault: true
  YAML
end

def edit_probe(dir, revision)
  # Shift all the reported lines on each edit. Stale results cannot pass the check.
  text = <<~SOURCE
    # frozen_string_literal: true
    #{"\n" * revision}
    def demo
      binding.pry
      a = { foo: #{revision + 10},foo: 2 }
      return a
    end

    def unreachable
      return "unconditional"
      forgotten\s\s
    end

  SOURCE
  File.write(File.join(dir, "probe.rb"), text)
end

def validate(raw, status, paths, revision)
  doc = JSON.parse(raw)
  raise "Skipped rules: #{doc['skipped']}" if doc.dig("skipped", "total").to_i.positive?
  if doc.key?("files")
    seen = doc.fetch("files").map { |f| f.fetch("path").delete_prefix("./") }.sort
    raise "Different file list" unless seen == paths
    count = doc.fetch("summary").fetch("inspected_file_count")
    rows = doc.fetch("files").flat_map do |f|
      f.fetch("offenses").map do |o|
        loc = o.fetch("location")
        [f.fetch("path"), o.fetch("cop_name"), loc.fetch("start_line"),
         loc.fetch("start_column"), o.fetch("severity")[0].upcase]
      end
    end
    offenses = doc.fetch("summary").fetch("offense_count")
  else
    count = doc.fetch("metadata").fetch("files_inspected")
    offenses = doc.fetch("metadata").fetch("offense_count")
    rows = doc.fetch("offenses").map do |o|
      # This NitroCop release reports zero-based columns.
      [o.fetch("path"), o.fetch("cop_name"), o.fetch("line"), o.fetch("column") + 1, o.fetch("severity")]
    end
  end
  raise "Inspected #{count} of #{paths.size} files" unless count == paths.size
  raise "Inconsistent offense count" unless rows.size == offenses
  raise "Wrong exit status #{status}" unless status == (rows.empty? ? 0 : 1)
  rows.each do |row|
    row[0] = row[0].delete_prefix("./")
    row[2] -= revision if row[0] == "probe.rb"
  end
  probes = rows.select { |row| row[0] == "probe.rb" }.map { |row| row[1] }
  raise "Probe mismatch: #{probes.inspect}" unless probes.sort == RULES.sort
  rows.sort
end

def tools
  rubocop = %w[bundle exec rubocop]
  commands = {
    "rubocop" => rubocop + ["--no-server"],
    "rubocop_server" => rubocop + ["--server"]
  }
  if ENV["WITH_NITROCOP"] == "1"
    commands["nitrocop_gem"] = %w[bundle exec nitrocop]
    commands["nitrocop_native"] = [nitrocop_executable]
  end
  commands["sweep_native"] = [SWEEP, "check"] if defined?(SWEEP)
  commands
end

def measure(env, dir, argv, acceptable: [0, 1])
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  out, err, status = Open3.capture3(env, *argv, chdir: dir)
  ms = 1000 * (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start)
  # NitroCop's untimed manifest lookup logs the Bundler resolution time.
  err = err.lines.reject { |line| line.start_with?("debug: bundle info --path rubocop:") }.join if argv.include?("-L")
  unless acceptable.include?(status.exitstatus) && err.empty?
    raise "#{argv.join(' ')} (#{status.inspect})\n#{err[0, 800]}\n#{out[0, 200]}"
  end
  [ms.round(3), out, status.exitstatus]
end

def prepare(env, dir, name)
  cmd = case name
        when "rubocop_server" then %w[bundle exec rubocop --start-server]
        when /^nitrocop/ then [nitrocop_executable, "--init"]
        else return
        end
  # Daemons can inherit pipes, so avoid capture3 for initialization.
  system(env, *cmd, chdir: dir, out: File::NULL, err: File::NULL, exception: true)
end

def summarize(values)
  sorted = values.sort
  midpoint = sorted.size / 2
  median = (sorted[midpoint] + sorted[(sorted.size - 1) / 2]) / 2.0
  stats = { median_ms: median.round(3), samples_ms: values }
  stats[:p95_ms] = sorted[(0.95 * sorted.size).ceil - 1] if sorted.size >= 20
  stats
end

def scenario(kind)
  cold = kind == "empty_cache"
  single = kind == "one_file"
  commands = tools
  commands.delete("rubocop_server") if cold
  observations = commands.keys.to_h { |k| [k, []] }
  Dir.mktmpdir("sweep-") do |tmp|
    root = File.realpath(tmp)
    dir = File.join(root, "project")
    Dir.mkdir(dir)
    install_corpus(dir, single: single)
    edit_probe(dir, 0)
    paths = Dir.glob("**/*.rb", base: dir).sort
    envs = commands.keys.to_h do |name|
      cache = File.join(root, name)
      Dir.mkdir(cache)
      [name, { "XDG_CACHE_HOME" => cache, "BUNDLE_GEMFILE" => GEMFILE,
               "RUBOCOP_OPTS" => nil, "RUBOCOP_CACHE_ROOT" => nil,
               "RUBOCOP_SERVER_HOST" => "127.0.0.1", "RUBOCOP_SERVER_PORT" => nil }]
    end
    reference = nil
    begin
      envs.each { |name, env| prepare(env, dir, name) }
      if envs.key?("nitrocop_native")
        # Its JSON only lists files with violations. Check discovery separately.
        manifest = measure(envs.fetch("nitrocop_native"), dir, [nitrocop_executable, "-L", "."], acceptable: [0])[1]
        found = manifest.lines.map { |path| path.strip.delete_prefix("./") }.sort
        raise "NitroCop file list differs" unless paths == found
      end

      (0..REPS).each do |round|
        revision = %w[one_file edit_one].include?(kind) ? round : 0
        edit_probe(dir, revision) if revision.positive?
        commands.keys.rotate(round).each do |name|
          env = envs.fetch(name)
          if cold
            # Empty only this tool's disposable results. Preserve default parallelism.
            cache = env.fetch("XDG_CACHE_HOME")
            FileUtils.remove_entry(cache)
            Dir.mkdir(cache)
            prepare(env, dir, name)
          end
          cmd = commands.fetch(name) + ["--format", "json", "--only", RULES.join(","), "."]
          ms, raw, status = measure(env, dir, cmd)
          rows = validate(raw, status, paths, revision)
          reference ||= rows
          unless reference == rows
            raise "#{kind} / #{name} differed from RuboCop. Missing #{(reference - rows).first(3)}. Extra #{(rows - reference).first(3)}"
          end
          observations.fetch(name) << ms if round.positive?
        end
        warn "#{kind} #{round}/#{REPS} verified" if round.zero? || round == REPS || (round % 5).zero?
      end
    ensure
      if envs.key?("rubocop_server")
        system(envs.fetch("rubocop_server"), "bundle", "exec", "rubocop", "--stop-server",
               chdir: dir, out: File::NULL, err: File::NULL, exception: true)
      end
    end
    {
      files: paths.size, findings: reference.size, by_rule: reference.map { |row| row[1] }.tally,
      finding_digest: Digest::SHA256.hexdigest(JSON.generate(reference)),
      tools: observations.transform_values { |v| summarize(v) }
    }
  end
end

if $PROGRAM_NAME == __FILE__
  gems = %w[rubocop prism rack bundler]
  gems << "nitrocop" if ENV["WITH_NITROCOP"] == "1"
  report = {
    started_utc: Time.now.utc.iso8601, ruby: RUBY_DESCRIPTION, logical_cpus: Etc.nprocessors,
    machine: RUBY_PLATFORM.include?("darwin") ? `sysctl -n machdep.cpu.brand_string`.strip : RUBY_PLATFORM,
    runs: REPS, rules: RULES, warmups: 1, target_ruby: "3.4",
    versions: gems.to_h { |n| [n, Gem.loaded_specs.fetch(n).version.to_s] },
    lock_sha256: Digest::SHA256.file("#{GEMFILE}.lock").hexdigest,
    runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
    scenarios: {}
  }
  report[:sweep_sha256] = Digest::SHA256.file(SWEEP).hexdigest if defined?(SWEEP)
  Bundler.with_unbundled_env do
    %w[one_file edit_one unchanged empty_cache].each { |kind| report[:scenarios][kind] = scenario(kind) }
  end
  puts JSON.pretty_generate(report)
end
