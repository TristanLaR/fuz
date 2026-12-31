# frozen_string_literal: true

# Exercise a finished local gem, without network access or a global install.
require "digest"
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)

def run(env, *command, expected: 0)
  stdout, stderr, result = Open3.capture3(env, *command)
  unless result.exitstatus == expected
    abort "#{command.join(' ')} expected exit #{expected}, got #{result.inspect}\n#{stdout}#{stderr}"
  end
  stdout
end

def check_install(dir, root, original)
  path = File.realpath(File.join(dir, "libexec", "fuz"))
  abort "Installed outside the sandbox" unless path.start_with?(File.realpath(root) + "/")
  abort "Installed executable changed" unless File.executable?(path) && FileUtils.compare_file(path, original)
  %w[LICENSE RUBOCOP-LICENSE.txt RUBOCOP-PLUGIN-LICENSES.txt licenses/README.md].each do |file|
    abort "Missing or different #{file}" unless FileUtils.compare_file(File.join(dir, file), File.join(ROOT, file))
  end
  path
end

abort "Usage: ruby tests/alpha_install.rb FILE.gem [PREVIOUS.gem]" unless (1..2).cover?(ARGV.size)
puts "Ruby #{RUBY_VERSION}, RubyGems #{Gem::VERSION}"
package = File.realpath(ARGV.first)
original = File.realpath(ENV.fetch("FUZ_BIN", File.join(ROOT, "fuz")))
expected = "#{Digest::SHA256.file(package).hexdigest}  #{File.basename(package)}\n"
abort "Incorrect checksum" unless File.binread("#{package}.sha256") == expected
spec = Gem::Package.new(package).spec
platform_matches = if Gem::Platform.respond_to?(:match_spec?)
  Gem::Platform.match_spec?(spec)
else
  Gem::Platform.match(spec.platform)
end
# Validate the published filename before RubyGems normalizes the platform.
abort "Unexpected gem" unless spec.name == "fuz" && "#{spec.original_name}.gem" == File.basename(package) &&
  !spec.version.prerelease? && platform_matches
abort "Unexpected release metadata" unless spec.licenses == ["MIT"] &&
  spec.metadata["allowed_push_host"] == "https://rubygems.org" &&
  spec.metadata["fuz_native"] == "libexec/fuz" && spec.metadata["source_code_uri"] == spec.homepage
abort "Unexpected runtime code" unless spec.runtime_dependencies.empty? &&
  spec.bindir == "exe" && spec.executables == ["fuz"] && spec.extensions.empty? &&
  (%w[exe/fuz libexec/fuz] - spec.files).empty? && spec.files.grep(/\.rb$/) == ["lib/rubygems_plugin.rb"]

if ARGV[1]
  previous = File.realpath(ARGV[1])
  checksum = "#{Digest::SHA256.file(previous).hexdigest}  #{File.basename(previous)}\n"
  abort "Incorrect previous checksum" unless File.binread("#{previous}.sha256") == checksum
  old = Gem::Package.new(previous).spec
  abort "Expected older Fuz for this platform" unless old.name == "fuz" &&
    old.version < spec.version && old.platform == spec.platform
end

Dir.mktmpdir("fuz-install-") do |tmp|
  Dir.chdir(tmp) do
    gems = File.join(tmp, "private gems")
    env = ENV.keys.grep(/\ABUNDLE_/).to_h { |k| [k, nil] }.merge(
      "HOME" => tmp, "GEM_HOME" => gems, "GEM_PATH" => gems, "GEMRC" => File::NULL,
      "RUBYOPT" => nil, "BUNDLE_IGNORE_CONFIG" => "1", "BUNDLE_DISABLE_VERSION_CHECK" => "true"
    )
    gem = [RbConfig.ruby, "-S", "gem"]
    run(env, *gem, "install", "--local", "--no-document", "--norc", package)
    installed = run(env, *gem, "contents", "fuz", "--version", spec.version.to_s, "--show-install-dir").strip
    native = check_install(installed, gems, original)
    link = File.join(gems, "bin", "fuz")
    check_launcher = lambda do
      if Gem::Version.new(Gem::VERSION) >= Gem::Version.new("3.5.19")
        abort "Expected a symlink" unless File.symlink?(link)
        target = File.expand_path(File.readlink(link), File.dirname(link))
        abort "Expected a direct native symlink" unless !File.symlink?(target) && File.realpath(target) == native
        run(env.merge("PATH" => File.dirname(link)), "fuz", "--version")
      else
        abort "Expected the RubyGems launcher" if File.symlink?(link)
        run(env, link, "--version")
      end
    end
    version = check_launcher.call
    abort "Unexpected native version" unless version.strip == "fuz #{spec.version}"
    abort "Launcher version mismatch" unless run(env, RbConfig.ruby, File.join(installed, "exe", "fuz"), "--version") == version
    direct_env = env
    if previous
      remove = lambda do |v|
        run(direct_env, *gem, "uninstall", "fuz", "--executables", "--ignore-dependencies", "--version", v.to_s, "--norc")
      end
      remove.call(spec.version)
      abort "Launcher survived uninstall" if File.exist?(link) || File.symlink?(link)
      run(env, *gem, "install", "--local", "--no-document", "--norc", previous)
      abort "Wrong previous version" unless run(env, link, "--version").strip == "fuz #{old.version}"
      run(env, *gem, "install", "--local", "--no-document", "--norc", package)
      abort "Expected a wrapper with both versions installed" if File.symlink?(link)
      abort "Upgrade failed" unless run(env, link, "--version") == version
      remove.call(old.version)
      abort "Removing previous version broke launcher" unless check_launcher.call == version
    end
    puts "Local RubyGems installation passed (#{spec.full_name})"

    # A separate install from vendor/cache proves Bundler can resolve the
    # pinned version even if Fuz is absent from the user's installed gems.
    FileUtils.mkdir_p("vendor/cache")
    # Bundler looks up the filename computed by this RubyGems version.
    FileUtils.cp(package, File.join("vendor/cache", spec.file_name))
    File.write("Gemfile", <<~GEMFILE)
      source "https://offline.invalid"
      gem "fuz", "#{spec.version}", require: false
    GEMFILE
    bundle_dir = File.join(tmp, "bundle")
    env = env.merge("GEM_HOME" => File.join(tmp, "empty"), "GEM_PATH" => Gem.path.join(File::PATH_SEPARATOR),
                    "BUNDLE_PATH" => bundle_dir, "BUNDLE_DISABLE_SHARED_GEMS" => "true")
    bundle = [RbConfig.ruby, "-S", "bundle"]
    run(env, *bundle, "install", "--local")
    installed = run(env, *bundle, "info", "fuz", "--path").strip
    native = check_install(installed, bundle_dir, original)
    bundled = [*bundle, "exec", "fuz"]
    abort "Bundler version mismatch" unless run(env, *bundled, "--version") == version
    file = "app settings.rb"
    args = ["check", "--no-cache", "--only", "Lint/DuplicateHashKey", "--format", "json", file]
    ["{ timeout: 5 }\n", "{ timeout: 5, timeout: 30 }\n", "{ timeout: 5, timeout:\n"].each_with_index do |source, status|
      File.write(file, source)
      direct = run(env, native, *args, expected: status)
      abort "Launcher output mismatch" unless run(direct_env, link, *args, expected: status) == direct
      abort "Bundler output mismatch for #{source.inspect}" unless run(env, *bundled, *args, expected: status) == direct
    end
    if previous
      remove.call(spec.version)
      abort "Incomplete uninstall" if File.exist?(link) || File.symlink?(link) || File.exist?(File.join(gems, "gems", spec.full_name))
    end
    puts "Offline Bundler installation passed (#{spec.full_name})"
  end
end
