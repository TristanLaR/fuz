# frozen_string_literal: true

# Exercise a finished local gem, without network access or a global install.
require "digest"
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"

def run(env, *command)
  stdout, stderr, result = Open3.capture3(env, *command)
  abort "#{command.join(' ')} failed\n#{stdout}#{stderr}" unless result.success?
  stdout.strip
end

def check_install(dir, root, spec, original)
  path = File.realpath(File.join(dir, "libexec", "fuz"))
  abort "Installed outside the sandbox" unless path.start_with?(File.realpath(root) + "/")
  abort "Installed executable changed" unless File.executable?(path) && FileUtils.compare_file(path, original)
  abort "Missing evaluation terms" unless File.file?(File.join(dir, "LICENSE"))
  # Exercise the documented PATH without access to a Ruby executable.
  version = run({ "PATH" => File.dirname(path) }, "fuz", "--version")
  abort "Unexpected native version" unless version == "fuz #{spec.version.release}"
end

abort "Usage: ruby tests/alpha_install.rb FILE.gem" unless ARGV.size == 1
package = File.realpath(ARGV.first)
original = File.realpath(ENV.fetch("FUZ_BIN", File.expand_path("../fuz", __dir__)))
expected = "#{Digest::SHA256.file(package).hexdigest}  #{File.basename(package)}\n"
abort "Incorrect checksum" unless File.binread("#{package}.sha256") == expected
spec = Gem::Package.new(package).spec
abort "Unexpected gem" unless spec.name == "fuz" && spec.file_name == File.basename(package) &&
  spec.version.prerelease? && Gem::Platform.match_spec?(spec)
abort "Missing private release safeguards" unless spec.license == "LicenseRef-LICENSE" &&
  spec.metadata["allowed_push_host"] == "https://private.invalid"
abort "Unexpected runtime code" unless spec.runtime_dependencies.empty? &&
  spec.executables.empty? && spec.extensions.empty? && spec.files.grep(/\.rb$/).empty?

Dir.mktmpdir("fuz-install-") do |tmp|
  Dir.chdir(tmp) do
    gems = File.join(tmp, "private gems")
    env = ENV.keys.grep(/\ABUNDLE_/).to_h { |k| [k, nil] }.merge(
      "HOME" => tmp, "GEM_HOME" => gems, "GEM_PATH" => gems, "GEMRC" => File::NULL,
      "RUBYOPT" => nil, "BUNDLE_IGNORE_CONFIG" => "1", "BUNDLE_DISABLE_VERSION_CHECK" => "true"
    )
    gem = [RbConfig.ruby, "-S", "gem"]
    run(env, *gem, "install", "--local", "--no-document", "--norc", package)
    installed = run(env, *gem, "contents", "fuz", "--version", spec.version.to_s, "--show-install-dir")
    check_install(installed, gems, spec, original)
    abort "Unexpected wrapper" if File.exist?(File.join(gems, "bin", "fuz"))
    puts "Local RubyGems installation passed (#{spec.full_name})"

    # A separate install from vendor/cache proves Bundler can resolve the
    # prerelease even if Fuz is absent from the user's installed gems.
    FileUtils.mkdir_p("vendor/cache")
    FileUtils.cp(package, "vendor/cache")
    File.write("Gemfile", <<~GEMFILE)
      source "https://private.invalid"
      gem "fuz", "#{spec.version}", require: false
    GEMFILE
    bundle_dir = File.join(tmp, "bundle")
    env = env.merge("GEM_HOME" => File.join(tmp, "empty"), "GEM_PATH" => Gem.path.join(File::PATH_SEPARATOR),
                    "BUNDLE_PATH" => bundle_dir, "BUNDLE_DISABLE_SHARED_GEMS" => "true")
    bundle = [RbConfig.ruby, "-S", "bundle"]
    run(env, *bundle, "install", "--local")
    installed = run(env, *bundle, "info", "fuz", "--path")
    check_install(installed, bundle_dir, spec, original)
    puts "Offline Bundler installation passed (#{spec.full_name})"
  end
end
