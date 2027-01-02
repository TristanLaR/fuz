# frozen_string_literal: true

# Correct generated programs and run each before and after. This finds wrong
# fixes in combinations of branches, loops and handlers nobody would write by
# hand, and in rules that are only wrong together.
#
#   ruby script/random_programs.rb [COUNT] [SEED]
#
# With no SEED, run the original COUNT cases at seed 1 plus a fresh
# quarter-sized batch. An explicit SEED runs just that seed. Both include
# extension probes unless RULES restricts the run to selected core rules.
# A seed always gives the same programs. Failing ones are kept, with their
# correction, in the directory printed at the end. Set RULES to a list of rules
# to narrow a failure down. Needs a built ./fuz (or FUZ_BIN).
require_relative "random_extensions"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"

module RandomPrograms
  RULES = ENV.fetch("RULES", "Lint,Style,Naming,Layout,Security")
  CONFIG = "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: enable\n  SuggestExtensions: false\n"
  WORKERS = Integer(ENV.fetch("JOBS", 4))

  # t flips a repeatable coin, l records a value and g stops a loop.
  PROGRAM = <<~'RUBY'
    $log = []
    def sample(k)
      n = 0
      i = 0
      t = -> { k = (k * 1103515245 + 12345) & 0x7fffffff; (k >> 16).odd? }
      l = ->(z) { $log << z; z }
      g = -> { (n += 1) < 12 }
      x = nil
      y = 1
    %s
      l.(x)
    rescue StandardError => e
      $log << e.class
    end
  RUBY
  RUN = <<~'RUBY'
    30.times do |k|
      $log = []
      begin
        sample(k * 7919 + 3)
      rescue StandardError => e
        $log << e.class
      end
      p $log
    end
  RUBY
  # Ruby 3.4 cannot compile some valid programs, such as a break in a loop
  # condition. That says nothing about Fuz.
  CRASH = /raw disasm|\[BUG\]/

  class Generator
    LEAVES = 9
    FORMS = 36

    def initialize(random) = @random = random

    def program = format(PROGRAM, body(4, false))

    private

    def pick(list) = list[@random.rand(list.size)]
    def name = pick(%w[x y])
    def value = pick(["#{@random.rand(4)}", "nil", name, "i", "l.(#{name})"])

    def test
      pick(["t.()", "t.()", "t.()", "#{name} == #{@random.rand(3)}", name, "t.() && #{name}", "!#{name}", "(#{name} = t.())"])
    end

    def body(depth, looped) = Array.new(1 + @random.rand(3)) { statement(depth, looped) }.join("\n")

    def statement(depth, looped)
      inner = -> { body(depth - 1, looped) }
      repeated = -> { body(depth - 1, true) }
      case @random.rand(depth.zero? ? LEAVES : FORMS)
      when 0..2 then "#{name} = #{value}"
      when 3 then "l.(#{name})"
      when 4 then "l.(#{name}) if #{test}"
      when 5 then looped ? pick(["next if t.()", "break if t.()", "i += 1"]) : "#{name} = #{value} if #{test}"
      when 6 then "t.() && (#{name} = #{value})"
      when 7 then "l.(\"\#{#{name} = #{value}}\")"
      when 8 then "return l.(#{name}) if t.()"
      when 9..11 then "if #{test}\n#{inner.()}\nelse\n#{inner.()}\nend"
      when 12 then "if #{test}\n#{inner.()}\nend"
      when 13 then "unless #{test}\n#{inner.()}\nend"
      when 14 then "if #{test}\n#{inner.()}\nelsif #{test}\n#{inner.()}\nelse\n#{inner.()}\nend"
      when 15 then "if (#{name} = t.()) || (#{name} = #{value})\n#{inner.()}\nend"
      when 16 then "case #{value}\nwhen 0, nil\n#{inner.()}\nwhen 1\n#{inner.()}\nelse\n#{inner.()}\nend"
      when 17 then "case #{value}\nwhen (#{name} = #{value})\n#{inner.()}\nwhen (#{name} = t.()), 1\n#{inner.()}\nend"
      when 18 then "case #{name} = #{value}\nwhen nil\n#{inner.()}\nelse\n#{inner.()}\nend"
      when 19
        "case [#{value}, #{value}]\nin [0, #{name}] if #{test}\n#{inner.()}\nin [#{name}, nil]\n#{inner.()}\nelse\n#{inner.()}\nend"
      when 20, 21 then "begin\n#{inner.()}\nend"
      when 22 then "begin\n#{inner.()}\nraise 'e' if t.()\n#{inner.()}\nrescue\n#{inner.()}\nend"
      when 23 then "begin\n#{inner.()}\nraise 'e' if t.()\nrescue => #{name}\n#{inner.()}\nelse\n#{inner.()}\nend"
      when 24 then "begin\n#{inner.()}\nraise 'e' if t.()\n#{inner.()}\nrescue\n#{inner.()}\nretry if g.()\nend"
      when 25
        "begin\n#{inner.()}\nraise 'e' if t.()\n#{inner.()}\nrescue\n#{inner.()}\nensure\n#{body(depth - 1, false)}\nend"
      when 26, 27 then "while g.()\n#{repeated.()}\nend"
      when 28 then "while g.() && (#{name} = t.())\n#{repeated.()}\nend"
      when 29 then "until !g.() || (#{name} = t.())\n#{repeated.()}\nend"
      when 30 then "begin\n#{repeated.()}\nend while g.()"
      when 31 then "for #{name} in [1, nil]\n#{repeated.()}\nend"
      when 32 then "2.times do\n#{repeated.()}\nend"
      when 33 then "[1, 2].each { |z|\n#{repeated.()}\n}"
      when 34 then "#{name} ||= #{value}\nx, y = #{value}, #{value}"
      when 35 then "#{name} = t.() ? #{value} : #{value}"
      end
    end
  end

  module_function

  def execute(source, extension: false, parser: [])
    output, status = Open3.capture2e("/usr/bin/perl", "-e", "alarm 10; exec @ARGV", RbConfig.ruby, "--disable=gems", "-W0", *parser, "-",
                    stdin_data: extension ? source : source + RUN)
    [output, status.exitstatus, status.termsig]
  end

  def correct(binary, dir, paths, rules, extension:)
    out, err, = Open3.capture3(binary, "rubocop", "-a", "--only", rules.join(","), "--cache", "false", "--format", "json", *paths, chdir: dir)
    files = JSON.parse(out).fetch("files")
    abort "Fuz did not finish\n#{err}" unless files.size == paths.size
    abort "Fuz skipped corrections\n#{err}" if err.match?(/^fuz: /)
    return unless extension
    files.each do |file|
      corrected = file.fetch("offenses").select { |o| o["corrected"] }.map { |o| o.fetch("cop_name") }
      missing = rules - corrected
      abort "#{file.fetch('path')}: missing corrections #{missing.join(', ')}" unless missing.empty?
    end
  end

  # Ruby 3.4 can parse both programs but fail during bytecode generation
  # for only one (seed 1755034619, case 627). Require both parse.y runs to
  # agree with every successful default run. Other failures still fail.
  def stack_underflow?(result)
    output, status, = result
    status == 1 && output.include?("-- raw disasm") &&
      output.match?(/argument stack underflow \(-?\d+\) \(SyntaxError\)\s*\z/)
  end

  def compare(pairs, extension:)
    queue = Queue.new
    pairs.each { |pair| queue << pair }
    skipped = Queue.new
    failed = Queue.new
    Array.new(WORKERS) do
      Thread.new do
        while (pair = queue.pop(true) rescue nil)
          before, after = pair.last(2)
          if before == after
            failed << pair if extension
            next
          end
          results = [before, after].map { |source| execute(source, extension: extension) }
          # A working input must still run on the same compiler. An alternate
          # parser cannot excuse a failure introduced by safe correction.
          if !extension && stack_underflow?(results.first)
            warn "Ruby compiler stack underflow in #{pair.first}, cross-checking with parse.y"
            alternate = [before, after].map { |source| execute(source, parser: ["--parser=parse.y"]) }
            # Neither compiler can execute either version. There is no
            # behavior to compare (seed 1, cases 2921 and 3620).
            if (results + alternate).all? { |result| stack_underflow?(result) }
              skipped << pair.first
              next
            end
            results.reject! { |result| stack_underflow?(result) }
            results.concat(alternate)
          elsif !extension && results.first.first.match?(CRASH)
            skipped << pair.first
            next
          end
          failed << pair if results.uniq.size != 1 || results.any? { |_, status,| status != 0 }
        end
      end
    end.each(&:value)
    warn "Skipped #{skipped.size} original Ruby compiler crashes" unless skipped.empty?
    Array.new(failed.size) { failed.pop }
  end

  def batch(binary, count, seed, suite)
    extension = suite != :core
    rules = RandomExtensions::RULES.fetch(suite, [RULES])
    random = Random.new(seed)
    pairs = Dir.mktmpdir("fuz-random-") do |dir|
      config = extension ? CONFIG + "plugins: [rubocop-#{suite}]\n" : CONFIG
      File.write(File.join(dir, ".rubocop.yml"), config)
      sources = Array.new(count) do |i|
        source = extension ? RandomExtensions.public_send(suite, random) : Generator.new(random).program
        ["#{suite}-#{seed}-#{i}#{'_spec' if suite == :rspec}.rb", source]
      end
      sources.each { |path, source| File.write(File.join(dir, path), source) }
      sources.each_slice(200) { |group| correct(binary, dir, group.map(&:first), rules, extension: extension) }
      sources.map { |path, source| [path, source, File.read(File.join(dir, path))] }
    end
    failed = compare(pairs, extension: extension)
    puts "#{suite} seed=#{seed}: #{count} programs, #{pairs.count { |_, before, after| before != after }} corrected, #{failed.size} mismatches or execution errors"
    return if failed.empty?

    kept = Dir.mktmpdir("fuz-random-failures-")
    failed.each do |path, before, after|
      File.write(File.join(kept, path), before)
      File.write(File.join(kept, path.sub(".rb", ".fixed.rb")), after)
    end
    abort "See #{kept}"
  end

  def main(argv)
    count = Integer(argv.fetch(0, 400))
    abort "COUNT and JOBS must be positive" unless count.positive? && WORKERS.positive?
    binary = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
    batches = [[count, Integer(argv.fetch(1, 1))]]
    batches << [[count / 4, 1].max, Random.rand(2...2**31)] unless argv[1]
    batches.each do |size, seed|
      $stdout.flush
      warn "Replay with ruby script/random_programs.rb #{size} #{seed}"
      batch(binary, size, seed, :core)
      next if ENV.key?("RULES")
      RandomExtensions::RULES.each_key { |suite| batch(binary, (size + 19) / 20, seed, suite) }
    end
  end
end

RandomPrograms.main(ARGV.dup) if $PROGRAM_NAME == __FILE__
