# frozen_string_literal: true

# Check actual repository policies separately from the common-policy timings.
# --fetch only downloads archives. The comparison itself works offline.
require "open3"
require "tmpdir"
require_relative "full_diagnostics"
require_relative "repository_sources"

module ProjectConfigs
  MANIFEST = JSON.load_file(File.join(__dir__, "project_configs.json")).freeze
  CONFIGS = MANIFEST.fetch("configs")
  PINS = RepositorySources::PINS.merge(MANIFEST.fetch("additional_projects")).slice(*CONFIGS.keys)
  UNSUPPORTED = MANIFEST.fetch("unsupported")
  OMAKASE = "rubocop-rails-omakase-1.1.0"
  VENDOR = File.expand_path("../vendor", __dir__)
  # A clean repository alone cannot tell us whether any cops ran.
  PROBE = <<~'RUBY'
    def findUser(userID, unused)
      values = { :key => 'value', :key => "again" }
      return [values,userID]
    end


    puts  "ready"
  RUBY

  module_function

  def fetch(archives)
    RepositorySources.download(archives, PINS)
    RepositorySources.fetch(File.join(archives, "#{OMAKASE}.gem"), "https://rubygems.org/gems/#{OMAKASE}.gem")
  end

  # Fizzy inherits YAML from a gem. Verify it against the pinned lockfile and
  # extract just that data. No install hooks or project Gemfile are executed.
  def install_policy(archives, dir)
    path = File.join(archives, "#{OMAKASE}.gem")
    lock = File.read(File.join(dir, "Gemfile.lock"))
    digest = lock[/^  rubocop-rails-omakase \(1\.1\.0\) sha256=([a-f0-9]{64})$/, 1]
    raise "Unexpected Omakase package" unless Digest::SHA256.file(path).hexdigest == digest

    package = Gem::Package.new(path)
    package.verify
    spec = package.spec
    raise "Expected a data-only configuration" unless spec.full_name == OMAKASE && spec.files == ["rubocop.yml"]

    package.extract_files(File.join(dir, "vendor/gems", OMAKASE), "rubocop.yml")
    specs = File.join(dir, "vendor/specifications")
    FileUtils.mkdir_p(specs)
    File.write(File.join(specs, "#{OMAKASE}.gemspec"), spec.to_ruby_for_cache)
  end

  def invoke(tool, binary, dir, path)
    env = { "HOME" => File.dirname(dir), "PATH" => "", "LC_ALL" => "C.UTF-8" }
    if tool == :rubocop
      gems = File.join(VENDOR, "gems")
      env["GEM_HOME"] = gems
      system_gems = File.join(RbConfig::CONFIG["libdir"], "ruby/gems", RbConfig::CONFIG["ruby_version"])
      env["GEM_PATH"] = [File.join(dir, "vendor"), File.join(VENDOR, "plugins"), gems, system_gems].join(File::PATH_SEPARATOR)
      cmd = [RbConfig.ruby, File.join(gems, "bin/rubocop"), "--no-server"]
    else
      cmd = [binary, "rubocop"]
    end
    raw, err, status = Open3.capture3(env, *cmd, "--no-parallel", "--cache", "false", "-f", "json", path,
                                      chdir: dir, unsetenv_others: true)
    raise "#{tool} failed: #{status} #{err[0, 500]}" unless status.exited? && !raw.empty?
    [raw, err, status.exitstatus]
  end

  def compare(binary, dir, path, paths)
    results = %i[rubocop fuz].map do |tool|
      raw, err, code = invoke(tool, binary, dir, path)
      raise "Expected RuboCop 1.93.0" unless JSON.parse(raw).dig("metadata", "rubocop_version") == "1.93.0"
      [FullDiagnostics.validate(tool, raw, code, paths), err]
    end
    (gold, expected_err), (rows, err) = results
    raise "Different warnings for #{dir}: #{err[0, 250]} vs #{expected_err[0, 250]}" unless expected_err == err
    diff = FullDiagnostics.compare(gold, rows, :fuz)
    raise "#{dir}: #{JSON.generate(diff)}" unless diff.fetch(:match)

    { files: paths.size, findings: gold.size,
      diagnostic_sha256: Digest::SHA256.hexdigest(JSON.generate(gold.sort_by { |r| JSON.generate(r) })) }
  end

  def check(name, dir, archives, binary)
    pin = PINS.fetch(name)
    paths = RepositorySources.install(archives, name, dir, pins: PINS, configs: CONFIGS.fetch(name))
    directory = pin.fetch("directory")
    if (reason = UNSUPPORTED[name])
      # Never execute a project's custom Ruby, even with the reference tool.
      raw, _, code = invoke(:fuz, binary, dir, directory)
      doc = JSON.parse(raw)
      errors = doc.fetch("files").flat_map { |file| file.fetch("offenses") }
      unless code == 2 && doc["complete"] == false &&
             errors.any? { |o| o["cop_name"] == "ConfigurationError" && o.fetch("message").include?(reason) }
        raise "#{name} should explicitly reject #{reason}"
      end
      return { unsupported: reason, exit: code }
    end

    install_policy(archives, dir) if name == "fizzy"
    original = compare(binary, dir, directory, paths)
    probe = "#{directory}/fuz_probe.rb"
    File.open(File.join(dir, probe), "wx") { |file| file.write(PROBE) }
    injected = compare(binary, dir, probe, [probe])
    raise "#{name}: probe did not exercise any rule" if injected.fetch(:findings).zero?
    { original:, probe: injected }
  end

  def run(archives, binary)
    sha = Digest::SHA256.file(binary).hexdigest
    version, status = Open3.capture2(binary, "--version")
    raise "Fuz version unavailable" unless status.success? && version.start_with?("fuz ")
    projects = CONFIGS.keys.to_h do |name|
      warn "Checking #{name}"
      result = Dir.mktmpdir("fuz-configs-") do |root|
        dir = File.join(File.realpath(root), name)
        Dir.mkdir(dir)
        check(name, dir, archives, binary)
      end
      [name, result]
    end
    raise "Fuz changed while running" unless Digest::SHA256.file(binary).hexdigest == sha
    { rubocop: "1.93.0", ruby: RUBY_DESCRIPTION, fuz: version.strip, fuz_sha256: sha,
      manifest_sha256: Digest::SHA256.hexdigest(JSON.generate([MANIFEST, PINS, PROBE])), projects: }
  end
end

if $PROGRAM_NAME == __FILE__
  fetch = ARGV.delete("--fetch")
  abort "Usage: ruby project_configs.rb [--fetch] ARCHIVE_DIR" unless ARGV.size == 1
  if fetch
    ProjectConfigs.fetch(ARGV.first)
  else
    binary = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../../fuz", __dir__)))
    puts JSON.pretty_generate(ProjectConfigs.run(File.realpath(ARGV.first), binary))
  end
end
