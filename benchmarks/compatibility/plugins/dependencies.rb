# frozen_string_literal: true

require "digest"
require_relative "corpus"

module DependencyCorpus
  extend self

  GEMS = %w[activesupport concurrent-ruby connection_pool i18n tzinfo].freeze
  CONFIG = PluginCorpus::CONFIG[/AllCops:.*/m].freeze

  def install(dir, sources, rails)
    paths = sources.flat_map do |name, root|
      files = Dir.glob("lib/**/*.rb", base: root)
      raise "No library sources for #{name}" if files.empty?

      files.map do |file|
        path = File.join(name, file)
        dest = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.cp(File.join(root, file), dest, preserve: true)
        path
      end
    end.sort
    File.write(File.join(dir, ".rubocop.yml"), (rails ? "plugins:\n  - rubocop-rails\n" : "") + CONFIG)
    paths
  end

  def fingerprint(dir, paths)
    digest = Digest::SHA256.new
    digest << RUBY_DESCRIPTION << File.binread(File.join(__dir__, "Gemfile.lock"))
    [".rubocop.yml", *paths].each do |path|
      file = File.join(dir, path)
      digest << JSON.generate([path, File.stat(file).mode, Digest::SHA256.file(file).hexdigest])
    end
    digest.hexdigest
  end

  def scan_report(dir, cache, sources, rails, samples, reuse, commands, options: [])
    if reuse
      saved = JSON.parse(File.read(cache))
      paths = saved.fetch("paths")
      raise "Reference options changed" unless saved.fetch("options", []) == options
      raise "Reference inputs changed" unless saved.fetch("rails") == rails &&
        saved.fetch("digest") == fingerprint(dir, paths)

      gold = saved.fetch("rows")
    else
      Dir.mkdir(dir)
      paths = install(dir, sources, rails)
      gold = PluginCorpus.scan(dir, [*commands.first, "."], paths)
      File.write(cache, JSON.generate(paths: paths, rails: rails, options: options, digest: fingerprint(dir, paths), rows: gold))
    end
    failures = []
    actual = PluginCorpus.scan(dir, [*commands.last, "."], paths, failures: failures)
    report = PluginCorpus.compare(gold, actual, samples)
    unless failures.empty?
      report[:equal] = false
      report[:failures] = failures
    end
    [paths, report]
  end

  def run(root, sweep, rails, samples, reuse, flag = nil, results = nil, options: [])
    dir = File.join(root, "project")
    sources = GEMS.to_h { |name| [name, PluginCorpus.pinned(name)] }
    PluginCorpus.pinned("rubocop-rails") if rails
    rubocop = File.join(PluginCorpus.pinned("rubocop"), "exe/rubocop")
    common = %w[--format json --cache false] + options
    commands = [[RbConfig.ruby, "-rbundler/setup", rubocop, "--no-server", "--no-parallel", *common],
                [sweep, "rubocop", *common]]
    if flag
      paths = install(dir, sources, rails)
      report = PluginCorpus.autocorrect(dir, paths, commands, flag, samples, results)
    else
      cache = File.join(root, "reference.json")
      paths, report = scan_report(dir, cache, sources, rails, samples, reuse, commands, options: options)
    end
    names = ["rubocop", *GEMS]
    names << "rubocop-rails" if rails
    versions = names.to_h { |name| [name, Gem.loaded_specs.fetch(name).version.to_s] }
    report[:preview] = true if options.include?("--preview")
    report[:enable_pending_cops] = true if options.include?("--enable-pending-cops")
    puts JSON.pretty_generate(report.merge(files: paths.size, ruby_target: "3.4", corpus: "dependencies",
                                           rails: rails, versions: versions))
    return 2 if report[:failures]&.any?

    report[:equal] ? 0 : 1
  end

  def check_destination(path)
    raise "Destination already exists" if File.exist?(path) || File.symlink?(path)

    parent = File.realpath(File.dirname(path))
    vendor = File.realpath(PluginCorpus::Paths::VENDOR_DIR)
    raise "Refusing vendored destination" if parent == vendor || parent.start_with?("#{vendor}/")

    loop do
      raise "Refusing destination inside saved project" if File.file?(File.join(parent, "reference.json")) &&
        File.directory?(File.join(parent, "project"))
      break if File.dirname(parent) == parent

      parent = File.dirname(parent)
    end
  end

  def main(argv)
    sweep = ENV.fetch("SWEEP_BIN", File.join(PluginCorpus::Paths::REPO_ROOT, "sweep"))
    save = reuse = results = nil
    flags = []
    options = []
    rails = false
    samples = 2000
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: dependencies [--save DIR | --reuse DIR] [options]"
      opts.on("--save DIR", "Create a new project and reference cache") { |v| save = v }
      opts.on("--reuse DIR", "Reuse a saved project and reference") { |v| reuse = v }
      opts.on("--autocorrect", "Compare safe corrections and recheck both trees") { flags << "--autocorrect" }
      opts.on("--autocorrect-all", "Include unsafe corrections") { flags << "--autocorrect-all" }
      opts.on("--save-results DIR", "Copy corrected trees to a new directory") { |v| results = v }
      opts.on("--rails") { rails = true }
      opts.on("--preview", "Enable the preview rules in both tools") { options << "--preview" }
      opts.on("--enable-pending-cops", "Enable pending cops in both tools") { options << "--enable-pending-cops" }
      opts.on("--samples N", Integer) { |v| samples = v }
      opts.on("--sweep-bin PATH") { |v| sweep = v }
    end
    parser.parse!(argv)
    options = options.uniq.sort
    raise parser.to_s unless argv.empty? && !(save && reuse) && samples >= 0

    raise parser.to_s if flags.size > 1 || (results && flags.empty?) || (flags.any? && (save || reuse))
    check_destination(save || results) if save || results

    require "bundler/setup"
    sweep = File.realpath(sweep)
    Dir.mkdir(save, 0o700) if save
    return run(File.realpath(save || reuse), sweep, rails, samples, !!reuse, options: options) if save || reuse

    Dir.mktmpdir("sweep-dependencies-") do |tmp|
      run(File.realpath(tmp), sweep, rails, samples, false, flags.first, results, options: options)
    end
  rescue StandardError, LoadError => e
    puts JSON.pretty_generate(equal: false, error: e.message)
    2
  end
end

exit DependencyCorpus.main(ARGV) if $PROGRAM_NAME == __FILE__
