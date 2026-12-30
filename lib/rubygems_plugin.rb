# frozen_string_literal: true

# RubyGems loads plugins for unrelated gem commands too. Register once and
# only manage the entry point for a Fuz gem that opts into this layout.
return if defined?(FuzGemPlugin) || !Gem.respond_to?(:open_file_with_lock) || Gem.win_platform?

module FuzGemPlugin
  module_function

  def managed?(spec)
    spec.name == "fuz" && spec.metadata["fuz_native"] == "libexec/fuz" &&
      spec.bindir == "exe" && spec.executables == ["fuz"]
  end

  def installed
    Gem::Specification.find_all_by_name("fuz", ">= 0.a").select do |spec|
      spec.executables.include?("fuz") && spec.loaded_from && File.file?(spec.loaded_from)
    end
  end

  def native(spec)
    File.join(spec.full_gem_path, "libexec", "fuz")
  end

  # Keep the previous command in place until its replacement is ready.
  # Use RubyGems' own lock and rename within the destination filesystem.
  def replace(path)
    require "tmpdir"
    Gem.open_file_with_lock(path) do
      Dir.mktmpdir(".fuz-", File.dirname(path)) { |dir| yield File.join(dir, "fuz") }
    end
  rescue SystemCallError, NotImplementedError, ArgumentError => error
    warn "fuz: could not switch the RubyGems launcher (#{error.message})"
  end

  # In the default bin directory RubyGems treats a native binary as a
  # conflicting command. Restore its wrapper before the upgrade check.
  def restore(path, home)
    return unless File.symlink?(path)
    replace(path) do |tmp|
      next unless File.symlink?(path)
      target = File.readlink(path)
      previous = installed.find do |spec|
        managed?(spec) && File.identical?(spec.base_dir, home) && native(spec) == target
      end
      next unless previous

      wrapper = Gem::Installer.for_spec(previous, install_dir: home).app_script_text("fuz")
      File.open(tmp, "wb", 0o755) { |io| io.write(wrapper) }
      File.rename(tmp, path) if File.symlink?(path) && File.readlink(path) == target
    end
  end

  def optimize(path, home, installer = nil)
    return if File.symlink?(path) || !File.file?(path)
    # RubyGems doesn't record a custom --bindir or a formatted executable
    # name. A later install in the normal directory could leave a link to
    # an old or removed version. These entry points need version selection.
    return unless File.basename(path) == "fuz" && File.identical?(File.dirname(path), Gem.bindir(home))

    replace(path) do |tmp|
      # Multiple versions need the normal RubyGems wrapper so Bundler can
      # activate the one in the project's lockfile.
      specs = installed
      next unless specs.size == 1 && managed?(specs.first)
      spec = specs.first
      next unless File.identical?(spec.base_dir, home)
      next if installer && installer.spec.full_name != spec.full_name
      target = native(spec)
      next unless File.file?(target) && File.executable?(target) && !File.symlink?(target)

      # Compare the entire generated script before replacing it. Anything
      # customized, including explicit --no-wrappers links, stays untouched.
      installer ||= Gem::Installer.for_spec(spec, install_dir: home)
      expected = installer.app_script_text("fuz")
      File.symlink(target, tmp)
      if File.lstat(path).file? && File.binread(path, expected.bytesize + 1) == expected
        File.rename(tmp, path)
      end
    end
  end

  # A native link always runs one version. Before another version becomes
  # available, restore wrappers in every gem home RubyGems searches.
  def restore_all(installer)
    home = installer.gem_home
    current = command(installer, home)
    restore(current, home)
    return unless installer.spec.name == "fuz"

    return unless Gem.path.any? { |path| File.identical?(path, home) }
    Gem.path.each do |other|
      path = File.join(Gem.bindir(other), "fuz")
      restore(path, other) unless path == current
    end
  end

  def ruby_gems_install?(installer)
    # Bundler has its own Installer subclass and owns its project's binstubs.
    installer.instance_of?(Gem::Installer) &&
      !installer.build_root && !installer.options[:install_as_default] &&
      installer.respond_to?(:app_script_text) && installer.respond_to?(:formatted_program_filename)
  end

  def command(operation, home)
    File.join(operation.bin_dir || Gem.bindir(home), operation.formatted_program_filename("fuz"))
  end
end

Gem.pre_install do |installer|
  # Other gems can ship a fuz command too. RubyGems needs to see our wrapper
  # to report that conflict instead of overwriting an unknown file.
  if installer.spec.executables.include?("fuz") && FuzGemPlugin.ruby_gems_install?(installer)
    FuzGemPlugin.restore_all(installer)
  end
  true
end

Gem.post_install do |installer|
  next unless FuzGemPlugin.managed?(installer.spec) && FuzGemPlugin.ruby_gems_install?(installer)
  next if installer.options[:install_plugin] == false || installer.options[:prog_mode]
  FuzGemPlugin.optimize(FuzGemPlugin.command(installer, installer.gem_home), installer.gem_home, installer)
end

Gem.post_uninstall do |uninstaller|
  next unless FuzGemPlugin.managed?(uninstaller.spec) && uninstaller.respond_to?(:formatted_program_filename)
  require "rubygems/installer"
  home = uninstaller.spec.base_dir
  FuzGemPlugin.optimize(FuzGemPlugin.command(uninstaller, home), home)
end
