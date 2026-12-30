# frozen_string_literal: true

# Exercise RubyGems with tiny, visibly different versions instead of rebuilding
# Fuz. No registry, global installation, compiler or prebuilt package needed.
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)

def fixture(version, native: true)
  spec = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")).dup
  spec.version = version
  spec.platform = Gem::Platform::CURRENT
  spec.metadata = spec.metadata.reject { |key, _| key == "fuz_native" } unless native
  spec.files = %w[exe/fuz lib/rubygems_plugin.rb libexec/fuz]
  File.write("libexec/fuz", <<~SHELL)
    #!/bin/sh
    printf '%s\\n' '#{version}' "$@"
  SHELL
  File.chmod(0o755, "libexec/fuz")
  Gem::Package.build(spec, false, true)
end

# Another project that happens to ship a command with the same name.
def other_fixture
  FileUtils.mkdir_p("other/exe")
  Dir.chdir("other") do
    File.write("exe/fuz", "#!/usr/bin/env ruby\nputs 'other gem'\n")
    File.chmod(0o755, "exe/fuz")
    spec = Gem::Specification.new do |s|
      s.name = "other-fuz"
      s.version = "1"
      s.summary = s.description = "Launcher conflict fixture"
      s.authors = ["Fuz"]
      s.bindir = "exe"
      s.executables = ["fuz"]
      s.files = ["exe/fuz"]
    end
    File.expand_path(Gem::Package.build(spec, true))
  end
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

def reject_install(env, package, *flags)
  run(env, RbConfig.ruby, "-e", GEM_RUN, "--", "install", "--norc",
      "--local", "--no-document", *flags, package, status: 1)
end

def remove(env, version, *flags)
  gem_cli(env, "uninstall", "--executables", "--ignore-dependencies", "--version", version, *flags, "fuz")
end

def expect_version(env, command, version)
  args = ["file with spaces", "x;echo oops", "*.rb", "", "café.rb"]
  # Pipes inherit the locale, which may be US-ASCII in a minimal image.
  # The command must forward the original bytes in either locale.
  abort "Wrong executable or arguments for #{command.inspect}" unless
    run(env, *command, *args).b == ([version, *args].join("\n") + "\n").b
end

Dir.mktmpdir("fuz-launchers-") do |tmp|
  Dir.chdir(tmp) do
    %w[libexec lib exe].each { |dir| Dir.mkdir(dir) }
    %w[exe/fuz lib/rubygems_plugin.rb].each { |file| FileUtils.cp(File.join(ROOT, file), file) }
    old = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")).version.to_s
    new_version = "#{old}.1"
    first = fixture(old)
    home = File.join(File.realpath(tmp), "private gems")
    bin = File.join(home, "bin")
    cmd = File.join(bin, "fuz")
    env = ENV.keys.grep(/\ABUNDLE_/).to_h { |key| [key, nil] }.merge(
      "HOME" => tmp, "XDG_DATA_HOME" => nil, "GEM_HOME" => home, "GEM_PATH" => home, "GEMRC" => File::NULL,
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

    second = fixture(new_version)
    install(env, "fuz") # An unversioned request must select the newer gem.
    abort "Bundler requires version selection" if File.symlink?(cmd)
    expect_version(env, [cmd], new_version)
    expect_version(env, [cmd, "_#{old}_"], old)

    File.write("Gemfile", %(source "https://offline.invalid"\ngem "fuz", "#{old}", require: false\n))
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
    abort "Expected a selectable custom wrapper" if File.symlink?(custom_command)
    expect_version(env, [custom_command], old)
    install(env, second)
    expect_version(env, [custom_command], new_version)
    expect_version(env, [custom_command, "_#{old}_"], old)
    remove(env, new_version)
    expect_version(env, [custom_command], old)
    remove(env, old, "--bindir", custom)
    abort "Custom command left after uninstall" if File.exist?(custom_command) || File.symlink?(custom_command)
    FileUtils.rm_f(cmd) # RubyGems leaves the other directory's wrapper behind.

    install(env.merge("FUZ_TEST_NO_LINKS" => "1"), first)
    abort "Expected the wrapper after symlink failure" if File.symlink?(cmd)
    expect_version(env, [cmd], old)
    remove(env, old)

    # A different tool already on the default path is a RubyGems conflict.
    # Neither the fresh install nor our hooks should replace it silently.
    File.write(cmd, "another tool")
    reject_install(env, first)
    abort "Replaced another command" unless File.read(cmd) == "another tool"
    File.unlink(cmd)

    other = other_fixture
    install(env, first)
    reject_install(env, other)
    expect_version(env, [cmd], old)
    remove(env, old)

    # The wrapper preserves ownership outside the default directory.
    install(env, first, "--bindir", custom)
    reject_install(env, other, "--bindir", custom)
    expect_version(env, [custom_command], old)
    remove(env, old, "--bindir", custom)

    # A release without native metadata must not mistake our own link for a
    # conflicting command when it is installed beside a newer version.
    install(env, first)
    install(env, fixture("0.0.1", native: false))
    expect_version(env, [cmd], old)
    expect_version(env, [cmd, "_0.0.1_"], "0.0.1")
    remove(env, "0.0.1")
    remove(env, old)

    # An explicit link to the Ruby fallback is the user's choice.
    install(env, first, "--no-wrappers")
    abort "Replaced an explicit link" unless File.readlink(cmd).end_with?("/exe/fuz")
    expect_version(env, [cmd], old)
    remove(env, old)

    # RubyGems searches the user's directory before the system directory. A
    # version added there must also be visible to the existing system command.
    user = run(env, RbConfig.ruby, "-e", "print Gem.user_dir")
    abort "User gems outside the sandbox" unless user.start_with?("#{tmp}/")
    shared = env.merge("GEM_PATH" => [user, home].join(File::PATH_SEPARATOR))
    user_cmd = File.join(user, "bin", "fuz")
    install(shared, first)
    install(shared, second, "--user-install")
    expect_version(shared, [cmd], new_version)
    expect_version(shared, [user_cmd], new_version)
    File.write("Gemfile", %(source "https://offline.invalid"\ngem "fuz", "#{new_version}", require: false\n))
    File.unlink("Gemfile.lock")
    expect_version(shared.merge("BUNDLE_PATH__SYSTEM" => "true"), [*bundle, "exec", "fuz"], new_version)
    remove(shared, old)
    expect_version(shared, [cmd], new_version)
    File.unlink(cmd)
    remove(shared, new_version, "--user-install")
    # RubyGems pointed this home's plugin at the user's copy and leaves it
    # behind. That affects every plugin gem, so just reset the fixture.
    FileUtils.rm_f(File.join(home, "plugins", "fuz_plugin.rb"))

    # Bundler can add a version beside a global native link.
    install(env, first)
    FileUtils.mkdir_p("vendor/cache")
    FileUtils.cp(second, "vendor/cache")
    File.write("Gemfile", %(source "https://offline.invalid"\ngem "fuz", "#{new_version}", require: false\n))
    File.unlink("Gemfile.lock")
    run(bundle_env, *bundle, "install", "--local")
    expect_version(bundle_env, [*bundle, "exec", "fuz"], new_version)
    expect_version(env, [cmd, "_#{old}_"], old)
    remove(env, new_version)
    remove(env, old)

    if Gem::Version.new(Gem::VERSION) >= Gem::Version.new("4.1.0")
      install(env, first, "--no-install-plugin")
      abort "Disabled plugin replaced the wrapper" if File.symlink?(cmd)
      expect_version(env, [cmd], old)
      remove(env, old)
    end
    puts "RubyGems #{Gem::VERSION} launcher lifecycle passed"
  end
end
