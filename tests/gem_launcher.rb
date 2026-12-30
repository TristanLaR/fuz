# frozen_string_literal: true

# Exercise RubyGems with tiny, visibly different versions instead of rebuilding
# Fuz. No registry, global installation, compiler or prebuilt package needed.
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)

def fixture(version)
  spec = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")).dup
  spec.version = version
  spec.files = %w[exe/fuz lib/rubygems_plugin.rb libexec/fuz]
  # RubyGems 3.0 predates support for LicenseRef identifiers in its builder.
  spec.license = "Nonstandard" if Gem::Version.new(Gem::VERSION) < Gem::Version.new("3.1")
  File.write("libexec/fuz", <<~SHELL)
    #!/bin/sh
    printf '%s\\n' '#{version}' "$@"
  SHELL
  File.chmod(0o755, "libexec/fuz")
  Gem::Package.build(spec, false, true)
end

def run(env, *command, status: 0)
  out, err, result = Open3.capture3(env, *command)
  abort "#{command.inspect} failed: #{result.inspect}\n#{out}#{err}" unless result.exitstatus == status
  abort err if err.include?("Error loading RubyGems plugin")
  out
end

# Simulate the conflict checks used in a system Ruby's default bin directory,
# but never give RubyGems a destination outside this test's temporary home.
GEM_RUN = <<~'GEM'
  require "rubygems/gem_runner"
  def Gem.default_bindir
    File.join(ENV.fetch("GEM_HOME"), "bin")
  end
  if ENV["FUZ_TEST_NO_LINKS"]
    def File.symlink(*)
      raise Errno::EPERM
    end
  end
  Gem::GemRunner.new.run(ARGV)
GEM

def gem_cli(env, *args)
  run(env, RbConfig.ruby, "-e", GEM_RUN, "--", *args, "--norc")
end

def install(env, package, *flags)
  gem_cli(env, "install", "--local", "--no-document", *flags, package)
end

def remove(env, version, *flags)
  gem_cli(env, "uninstall", "--executables", "--ignore-dependencies", "--version", version, *flags, "fuz")
end

def expect_version(env, command, version)
  args = ["file with spaces", "x;echo oops", "*.rb", "", "café.rb"]
  abort "Wrong executable or arguments for #{command.inspect}" unless
    run(env, *command, *args) == [version, *args].join("\n") + "\n"
end

Dir.mktmpdir("fuz-launchers-") do |tmp|
  Dir.chdir(tmp) do
    %w[libexec lib exe].each { |dir| Dir.mkdir(dir) }
    %w[exe/fuz lib/rubygems_plugin.rb].each { |file| FileUtils.cp(File.join(ROOT, file), file) }
    old = "0.1.0.alpha.2"
    new_version = "0.1.0.alpha.3"
    first = fixture(old)
    home = File.join(File.realpath(tmp), "private gems")
    bin = File.join(home, "bin")
    cmd = File.join(bin, "fuz")
    env = ENV.keys.grep(/\ABUNDLE_/).to_h { |key| [key, nil] }.merge(
      "HOME" => tmp, "GEM_HOME" => home, "GEM_PATH" => home, "GEMRC" => File::NULL,
      "PATH" => [bin, ENV.fetch("PATH")].join(File::PATH_SEPARATOR),
      "BUNDLE_IGNORE_CONFIG" => "1", "BUNDLE_DISABLE_VERSION_CHECK" => "true", "RUBYOPT" => nil
    )

    install(env, first)
    expect_version(env, [cmd], old)
    unless Gem.respond_to?(:open_file_with_lock)
      abort "Expected the RubyGems wrapper" if File.symlink?(cmd)
      remove(env, old)
      puts "RubyGems #{Gem::VERSION} legacy launcher passed"
      next
    end
    abort "Expected a native link" unless File.symlink?(cmd) && File.readlink(cmd).end_with?("/libexec/fuz")

    install(env, fixture(new_version))
    abort "Bundler requires version selection" if File.symlink?(cmd)
    expect_version(env, [cmd], new_version)
    expect_version(env, [cmd, "_#{old}_"], old)

    File.write("Gemfile", %(source "https://private.invalid"\ngem "fuz", "#{old}", require: false\n))
    bundle = [RbConfig.ruby, "-rbundler", "-rbundler/cli", "-e", "Bundler::CLI.start(ARGV)", "--"]
    bundle_env = env.merge("BUNDLE_PATH__SYSTEM" => "true")
    run(bundle_env, *bundle, "install", "--local")
    expect_version(bundle_env, [*bundle, "exec", "fuz"], old)

    remove(env, new_version)
    expect_version(env, [cmd], old)
    abort "Native link missing after rollback" unless File.symlink?(cmd)
    remove(env, old)
    abort "Command left after uninstall" if File.exist?(cmd) || File.symlink?(cmd)

    custom = File.join(tmp, "custom bin")
    custom_command = File.join(custom, "fuz")
    install(env, first, "--bindir", custom)
    abort "Missing custom link" unless File.symlink?(custom_command)
    expect_version(env, [custom_command], old)
    remove(env, old, "--bindir", custom)
    abort "Custom command left after uninstall" if File.exist?(custom_command) || File.symlink?(custom_command)

    install(env.merge("FUZ_TEST_NO_LINKS" => "1"), first)
    abort "Expected the wrapper after symlink failure" if File.symlink?(cmd)
    expect_version(env, [cmd], old)
    remove(env, old)

    # A different tool already on the default path is a RubyGems conflict.
    # Neither the fresh install nor our hooks should replace it silently.
    File.write(cmd, "another tool")
    run(env, RbConfig.ruby, "-e", GEM_RUN, "--", "install", "--norc",
        "--local", "--no-document", first, status: 1)
    abort "Replaced another command" unless File.read(cmd) == "another tool"
    File.unlink(cmd)

    if Gem::Version.new(Gem::VERSION) >= Gem::Version.new("4.1.0")
      install(env, first, "--no-install-plugin")
      abort "Disabled plugin replaced the wrapper" if File.symlink?(cmd)
      expect_version(env, [cmd], old)
      remove(env, old)
    end
    puts "RubyGems #{Gem::VERSION} launcher lifecycle passed"
  end
end
