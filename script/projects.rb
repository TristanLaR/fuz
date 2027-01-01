# frozen_string_literal: true

# Correct real projects, then run their own tests. This finds wrong fixes in
# code nobody thought to write an example for. Run it on macOS before a
# release with ruby script/projects.rb [--update] [NAME...].
#
# Each project is tested unchanged, then again after `fuz rubocop -a lib` with
# the default rules. The run fails if Fuz cannot finish, skips a correction,
# writes invalid Ruby or breaks a test that projects.json does not list as
# known. RuboCop breaks the known tests too. Review every change to that list.
#
# This runs other people's code. Everything but the download happens in a
# sandbox that cannot read /Users or write outside the work directory, and the
# tests have no network. Work is kept in /private/tmp/fuz-projects, which
# must be outside /Users. Set PROJECTS_DIR to move it.
require "fileutils"
require "json"
require "open3"
require "rbconfig"

module Projects
  ROOT = File.expand_path("..", __dir__)
  LIST = File.join(__dir__, "projects.json")
  SANDBOX = "/usr/bin/sandbox-exec"
  LIMIT = 600
  CONFIG = "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: enable\n  SuggestExtensions: false\n"
  # For projects without a Gemfile. Some gems need system libraries.
  GEMS = %w[minitest-hooks minitest-global_expectations rexml rouge rack tilt erubi bigdecimal].freeze
  UNAVAILABLE = /^.*\b(idn-ruby|sqlite3)\b.*$/

  # Load each test file, leaving out helpers and runners.
  LOADER = <<~'RUBY'
    Dir[ENV.fetch("PROJECT_TESTS")].sort.each do |file|
      require File.expand_path(file) unless file.match?(/test_helper|run_tests/)
    end
  RUBY
  module_function

  def profile(work, network)
    rules = ['(version 1) (allow default) (deny file-read* (subpath "/Users")) (deny file-write*)']
    rules << %{(allow file-write* (subpath "#{work}") (literal "/dev/null") (literal "/dev/tty"))}
    unless network
      rules << %{(deny network*) (allow network* (local ip "localhost:*")) (allow network* (remote unix-socket))}
      rules << %{(allow network-outbound (remote ip "localhost:*"))}
    end
    rules.join
  end

  def sandbox(work, dir, *command, network: false, env: {})
    home = File.join(work, "home")
    FileUtils.mkdir_p([home, File.join(work, "tmp")])
    base = { "HOME" => home, "TMPDIR" => File.join(work, "tmp"), "LANG" => "en_US.UTF-8",
             "PATH" => "#{RbConfig::CONFIG['bindir']}:/usr/bin:/bin:/usr/sbin:/sbin",
             "GEM_HOME" => File.join(work, "gems"), "GEM_PATH" => "#{work}/gems:#{Gem.default_dir}",
             "DEVELOPER_DIR" => "/Library/Developer/CommandLineTools", "GIT_CONFIG_GLOBAL" => File::NULL }
    base["SDKROOT"] = ENV["SDKROOT"] if ENV["SDKROOT"]
    Open3.popen2e(base.merge(env), SANDBOX, "-p", profile(work, network), *command,
                  chdir: dir, unsetenv_others: true, pgroup: true) do |input, out, thread|
      input.close
      reader = Thread.new { out.read }
      Process.kill("KILL", -thread.pid) unless thread.join(LIMIT)
      [thread.value.success?, (reader.join(10)&.value || "").scrub]
    end
  end

  def download(work, name, pin)
    target = File.join(work, "#{name}-#{pin.fetch('commit')[0, 12]}")
    return target if File.exist?("#{target}.ready")

    FileUtils.rm_rf(target)
    FileUtils.mkdir_p(target)
    archive = "#{target}.tar.gz"
    url = "https://codeload.github.com/#{pin.fetch('repository')}/tar.gz/#{pin.fetch('commit')}"
    system("curl", "-fsSL", "--proto", "=https", "--retry", "3", "-o", archive, url, exception: true)
    system("tar", "-xzf", archive, "-C", target, "--strip-components", "1", exception: true)
    # Some gemspecs list their files with git.
    git = ["git", "-c", "user.name=fuz", "-c", "user.email=fuz@localhost", "-c", "core.hooksPath=/dev/null"]
    [%w[init -q], %w[add -A], %w[commit -qm import]].each { |args| system(*git, *args, chdir: target, exception: true) }
    gemfile = File.join(target, "Gemfile")
    source = File.exist?(gemfile) ? File.read(gemfile).gsub(UNAVAILABLE, "") :
             "source 'https://rubygems.org'\ngem 'minitest', '~> 5'\n#{GEMS.map { |gem| "gem '#{gem}'\n" }.join}"
    File.write(gemfile, source)
    passed, out = sandbox(work, target, "bundle", "install", "--quiet", network: true)
    raise "#{name}: bundle install failed\n#{out[-2000..] || out}" unless passed

    FileUtils.touch("#{target}.ready")
    target
  end

  # Returns the number of tests and the names of those that failed.
  def test(work, dir, pin)
    _, out = if pin["tests"]
               sandbox(work, dir, "bundle", "exec", "ruby", "-W0", "-Ilib", "-Itest", "-Ispec", "-I.", "-e", LOADER,
                       env: { "PROJECT_TESTS" => pin["tests"], "SEED" => "1", "TESTOPTS" => "--seed=1" })
             else
               sandbox(work, dir, "bundle", "exec", "rspec", "--seed", "1", "--no-color", "--format", "progress")
             end
    out = out.gsub(/\e\[[\d;]*m/, "").gsub("#{dir}/", "")
    count = out.scan(/^(\d+) (?:runs|tests|examples?),/).flatten.last.to_i
    names = out.scan(/^(\S.*?#test_\S.*?)(?: \[.*\])?:$/) + out.scan(/^rspec (\S+ # .*)$/) +
            out.scan(/^(?:Failure|Error): (test_\S+?\(\w+\))/)
    loaded = out[/(\d+) errors? occurred outside of examples/, 1]
    names << ["#{loaded} files did not load"] if loaded
    [count, names.flatten.map { |name| name.sub(/:\d+ #/, " #") }.uniq.sort, out]
  end

  def invalid(dir, paths)
    paths.reject { |path| Open3.capture2e(RbConfig.ruby, "--disable=gems", "-c", path, chdir: dir).last.success? }
  end

  def correct(binary, base, dir, config)
    out, err, = Open3.capture3(binary, "rubocop", "-a", "--cache", "false", "--config", config,
                               "--format", "json", "lib", chdir: dir)
    files = JSON.parse(out).fetch("files")
    problems = err.lines.grep(/\Afuz: /).map(&:strip)
    files.each do |file|
      file.fetch("offenses").each do |offense|
        next unless %w[error fatal].include?(offense.fetch("severity"))
        problems << "#{file.fetch('path')}: #{offense.fetch('message').lines.first.strip}"
      end
    end
    paths = files.map { |file| file.fetch("path") }
    (invalid(dir, paths) - invalid(base, paths)).each { |path| problems << "#{path}: invalid Ruby was written" }
    [files.sum { |file| file.fetch("offenses").count { |offense| offense["corrected"] } }, problems]
  end

  def check(work, binary, name, pin)
    base = download(work, name, pin)
    fixed = File.join(work, "#{name}-fixed")
    FileUtils.rm_rf(fixed)
    FileUtils.cp_r(base, fixed)
    Dir.glob("#{fixed}/**/.rubocop*", File::FNM_DOTMATCH).each { |path| FileUtils.rm_rf(path) }
    config = File.join(work, "rubocop.yml")
    File.write(config, CONFIG)
    count, before, log = test(work, base, pin)
    raise "#{name}: no tests ran\n#{log[-2000..] || log}" if count.zero?

    corrections, problems = correct(binary, base, fixed, config)
    after_count, after, log = test(work, fixed, pin)
    File.write(File.join(work, "#{name}.log"), log)
    after |= ["No tests ran"] if after_count.zero?
    { count:, corrections:, problems:, broken: after - before }
  end

  def main(argv)
    update = argv.delete("--update")
    pins = JSON.parse(File.read(LIST))
    abort "Unknown projects: #{(argv - pins.keys).join(', ')}" if (argv - pins.keys).any?
    abort "This check needs the macOS sandbox" unless File.executable?(SANDBOX)
    abort "Use Ruby 3.4 or later" if RUBY_VERSION.to_f < 3.4
    binary = File.realpath(ENV.fetch("FUZ_BIN", File.join(ROOT, "fuz")))
    work = File.realpath(ENV.fetch("PROJECTS_DIR") { FileUtils.mkdir_p("/private/tmp/fuz-projects").first })
    abort "Set PROJECTS_DIR to a directory outside /Users" if work.start_with?("/Users/")

    failed = (argv.empty? ? pins.keys : argv).reject do |name|
      pin = pins.fetch(name)
      result = check(work, binary, name, pin)
      added = result[:broken] - pin.fetch("known")
      missing = pin.fetch("known") - result[:broken]
      puts "#{name}: #{result[:corrections]} corrections, #{result[:count]} tests, " \
           "#{result[:broken].size} broken (#{added.size} new, #{missing.size} no longer broken)"
      (result[:problems] + added.first(20).map { |test| "new failure: #{test}" } +
        missing.first(20).map { |test| "remove from the known list: #{test}" }).each { |line| puts "  #{line}" }
      $stdout.flush
      pin["known"] = result[:broken] if update
      result[:problems].empty? && (update || (added.empty? && missing.empty?))
    end
    File.write(LIST, "#{JSON.pretty_generate(pins)}\n") if update
    abort "Failed: #{failed.join(', ')}" if failed.any?
  end
end

Projects.main(ARGV.dup) if $PROGRAM_NAME == __FILE__
