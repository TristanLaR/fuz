# frozen_string_literal: true

# Measure the method visibility walk without hiding slow files in a
# many-file average. A matching report is a prerequisite at each size.
ENV["RUNS"] ||= "24"
require_relative "../run"
require_relative "full_diagnostics"
require_relative "measurement"

module MethodScaling
  module_function

  RULE = "Style/DocumentationMethod"
  CONFIG = "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n  SuggestExtensions: false\n"

  def source(methods, shape)
    text = +"# frozen_string_literal: true\n\n# Examples for the documentation rule.\nclass Big\n"
    methods.times do |index|
      if shape == :short
        text << "  def m#{index}; end\n"
      else
        text << <<~RUBY.lines.map { |line| line == "\n" ? line : "  #{line}" }.join
          def m#{index}(a, b)
            x = a.map do |v|
              v + #{index}
            end
            y = { a: x, b: b }
            return nil unless y

            puts "v \#{y[:a]} \#{b}"
            y.fetch(:a).select { |z| z > 1 }.first
          end

        RUBY
      end
    end
    text << "end\n"
  end

  def sample(env, dir, tool, command, expected = nil)
    GC.start
    ms, out, status = measure(env, dir, command + ["--only", RULE, "--cache", "false", "-f", "json", "big.rb"])
    rows = FullDiagnostics.validate(tool, out, status, ["big.rb"])
    raise "Unexpected diagnostics from #{tool}" if expected && rows.tally != expected

    [ms, rows]
  end

  def compare(env, dir, commands, shape, methods)
    text = source(methods, shape)
    File.write(File.join(dir, "big.rb"), text)
    gold = sample(env, dir, :rubocop, commands.fetch(:rubocop)).last
    raise "Expected one finding per method" unless gold.size == methods && gold.all? { |row| row.first == RULE }
    expected = gold.tally
    commands.except(:rubocop).each { |tool, command| sample(env, dir, tool, command, expected) }
    samples = commands.keys.to_h { |tool| [tool, []] }
    1.upto(REPS) do |round|
      Measurement.order(commands.keys, round).each do |tool|
        samples.fetch(tool) << sample(env, dir, tool, commands.fetch(tool), expected).first
      end
    end
    stats = samples.transform_values { |values| summarize(values) }
    warn "#{shape}, #{methods} methods, median ms #{stats.transform_values { |stat| stat[:median_ms] }}"
    { methods: methods, lines: text.lines.size, findings: gold.size, source_sha256: Digest::SHA256.hexdigest(text),
      diagnostics_sha256: Digest::SHA256.hexdigest(JSON.generate(gold)), timings: stats }
  end

  def run(binaries)
    commands = { rubocop: %w[bundle exec rubocop --no-server] }.merge(
      binaries.transform_values { |bin| [bin, "rubocop"] }
    )
    sizes = ENV.fetch("SIZES", "125,250,500").split(",").map { |n| Integer(n) }
    raise "Use increasing method counts" unless sizes.all?(&:positive?) && sizes == sizes.sort.uniq
    env = { "BUNDLE_GEMFILE" => GEMFILE, "RUBOCOP_OPTS" => nil,
            "RUBOCOP_CACHE_ROOT" => nil, "RUBOCOP_TARGET_RUBY_VERSION" => nil }
    Dir.mktmpdir("sweep-scaling-") do |dir|
      dir = File.realpath(dir)
      File.write(File.join(dir, ".rubocop.yml"), CONFIG)
      %i[short multiline].to_h do |shape|
        [shape, sizes.map { |methods| compare(env, dir, commands, shape, methods) }]
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Set BASE_SWEEP_BIN and SWEEP_BIN" unless ENV["BASE_SWEEP_BIN"] && defined?(SWEEP)
  binaries = { base: File.realpath(ENV.fetch("BASE_SWEEP_BIN")), candidate: SWEEP }
  identity = -> { binaries.transform_values { |path| Digest::SHA256.file(path).hexdigest } }
  report = {
    started_utc: Time.now.utc.iso8601, rule: MethodScaling::RULE, cache: false, runs: REPS, warmups: 1,
    ruby: RUBY_DESCRIPTION, rubocop: Gem.loaded_specs.fetch("rubocop").version.to_s, target_ruby: "3.4",
    binaries: identity.call, runner_sha256: Digest::SHA256.file(__FILE__).hexdigest,
    measurement_sha256: Digest::SHA256.file(File.join(__dir__, "measurement.rb")).hexdigest,
    corpus_runner_sha256: Digest::SHA256.file(File.expand_path("../run.rb", __dir__)).hexdigest,
    validation_sha256: Digest::SHA256.file(File.join(__dir__, "full_diagnostics.rb")).hexdigest,
    lock_sha256: Digest::SHA256.file("#{GEMFILE}.lock").hexdigest,
    load_averages: { before: Measurement.load_averages },
    machine: Etc.uname.slice(:sysname, :release, :machine), logical_cpus: Etc.nprocessors
  }
  report[:shapes] = Bundler.with_unbundled_env { MethodScaling.run(binaries) }
  report[:load_averages][:after] = Measurement.load_averages
  abort "Binaries changed" unless identity.call == report[:binaries]
  puts JSON.pretty_generate(report.merge(finished_utc: Time.now.utc.iso8601))
end
