# frozen_string_literal: true

require "fileutils"
require "yaml"
require_relative "manifest"

module PluginProbes
  class RuntimeError < StandardError; end

  # Load and validate the pinned RuboCop release plus exactly one plugin gem.
  # Every oracle worker starts from a fresh Ruby process, so plugin defaults,
  # registered cops, and AllCops settings from other plugins cannot leak in.
  module Runtime
    # RSpecRails depends on rubocop-rspec's base class and helper library.
    # The gem's entrypoint does not load all helpers from that dependency and
    # RSpec::Base expects config['RSpec']['Language']; load only the support
    # library and language setting without registering or enabling RSpec cops.
    DEPENDENCY_SUPPORT = {
      "RSpecRails" => {
        "gem" => "rubocop-rspec",
        "requires" => %w[
          rubocop/rspec
          rubocop/rspec/language
          rubocop/rspec/node
          rubocop/rspec/plugin
          rubocop/rspec/version
          rubocop/rspec/wording
          rubocop/cop/rspec/mixin
          rubocop/cop/rspec/base
          rubocop/rspec/align_let_brace
          rubocop/rspec/concept
          rubocop/rspec/corrector/move_node
          rubocop/rspec/example
          rubocop/rspec/example_group
          rubocop/rspec/hook
        ],
        "config_department" => "RSpec",
        "config_keys" => %w[Language]
      }
    }.freeze

    module_function

    def activate!(department)
      gem_name = Manifest.gem_for(department)
      rubocop_version = Manifest.rubocop_version
      unless rubocop_version == Paths::RUBOCOP_VERSION
        raise RuntimeError, "lockfile pins RuboCop #{rubocop_version}, expected #{Paths::RUBOCOP_VERSION}"
      end

      # RuboCop loads URI before the plugin that depends on it. Ruby's
      # default gem can be newer than the copy installed from our lockfile.
      gem "uri", Manifest.locked_version("uri")
      gem "rubocop", rubocop_version
      require "rubocop"
      verify_spec!("rubocop", rubocop_version, Paths::CORE_GEMS_ROOT)
      unless File.realpath(Gem.loaded_specs.fetch("rubocop").full_gem_path) == File.realpath(Paths::CORE_GEM_PATH)
        raise RuntimeError, "RuboCop loaded from #{Gem.loaded_specs.fetch('rubocop').full_gem_path}, expected #{Paths::CORE_GEM_PATH}"
      end

      before = RuboCop::Cop::Registry.global.names.dup
      load_dependency_support!(department)

      gem gem_name, Manifest.locked_version(gem_name)
      RuboCop::ConfigLoader.clear_options
      bootstrap = write_bootstrap!(department, gem_name)
      RuboCop::ConfigLoader.load_file(bootstrap, check: false)
      inject_dependency_config!(department)

      verify_spec!(gem_name, Manifest.locked_version(gem_name), Paths::PLUGIN_GEMS_ROOT)
      verify_loaded_versions!
      new_names = (RuboCop::Cop::Registry.global.names - before).sort.uniq
      {
        "department" => department,
        "gem" => gem_name,
        "version" => Manifest.locked_version(gem_name),
        "bootstrap_config" => bootstrap,
        "registered_cops" => new_names
      }
    rescue LoadError => e
      raise RuntimeError, "cannot load pinned plugin runtime: #{e.message}"
    end

    def load_dependency_support!(department)
      support = DEPENDENCY_SUPPORT[department]
      return unless support

      gem_name = support.fetch("gem")
      version = Manifest.locked_version(gem_name)
      gem gem_name, version
      support.fetch("requires").each { |feature| require feature }
      if defined?(RuboCop::RSpec::Node) && defined?(RuboCop::AST::Node)
        RuboCop::AST::Node.include(RuboCop::RSpec::Node) unless RuboCop::AST::Node < RuboCop::RSpec::Node
      end
      verify_spec!(gem_name, version, Paths::PLUGIN_GEMS_ROOT)
    end

    def inject_dependency_config!(department)
      support = DEPENDENCY_SUPPORT[department]
      return unless support

      gem_name = support.fetch("gem")
      config = Manifest.load_config(Manifest.plugin_config_path(gem_name))
      department_key = support.fetch("config_department")
      source = config[department_key]
      return unless source.is_a?(Hash)

      entry = support.fetch("config_keys").each_with_object({}) do |key, result|
        result[key] = source[key] if source.key?(key)
      end
      return if entry.empty?

      default = RuboCop::ConfigLoader.default_configuration
      default[department_key] = entry if default[department_key].nil?
    end

    def write_bootstrap!(department, gem_name)
      path = Paths.bootstrap_config_path(department)
      document = {
        "plugins" => [gem_name],
        "AllCops" => {
          "NewCops" => "disable",
          "TargetRubyVersion" => 3.4
        }
      }
      bytes = YAML.dump(document).b
      unless File.file?(path) && File.binread(path).b == bytes
        FileUtils.mkdir_p(File.dirname(path))
        tmp = "#{path}.tmp.#{Process.pid}.#{rand(1_000_000)}"
        begin
          File.binwrite(tmp, bytes)
          File.rename(tmp, path)
        rescue StandardError
          File.delete(tmp) if tmp && File.exist?(tmp)
          raise
        end
      end
      path
    end

    def verify_spec!(name, version, root)
      spec = Gem.loaded_specs[name]
      raise RuntimeError, "gem #{name} is not loaded from the locked bundle" unless spec

      actual_version = spec.version.to_s
      unless actual_version == version
        raise RuntimeError, "#{name} loaded version #{actual_version}, lockfile pins #{version}"
      end

      root_gems = File.realpath(File.join(root, "gems"))
      actual = File.realpath(spec.full_gem_path)
      unless actual.start_with?("#{root_gems}/")
        raise RuntimeError, "#{name} loaded from #{actual}, expected under #{root_gems}"
      end
      spec
    rescue Errno::ENOENT => e
      raise RuntimeError, "cannot resolve #{name} gem path: #{e.message}"
    end

    def verify_loaded_versions!
      locked = Manifest.locked_versions
      Gem.loaded_specs.each do |name, spec|
        next if spec.name.to_s.empty?
        next unless locked.key?(name)

        actual = spec.version.to_s
        expected = locked.fetch(name)
        unless actual == expected
          raise RuntimeError, "loaded #{name} #{actual}, lockfile pins #{expected}"
        end

        # If a locked gem is installed in either vendor tree, it must have been
        # loaded from there (never from an unrelated system copy). Match
        # platform-qualified directories such as prism-2.3.0-arm64-darwin too.
        actual_path = begin
          File.realpath(spec.full_gem_path)
        rescue Errno::ENOENT
          nil
        end
        next unless actual_path

        [Paths::CORE_GEMS_ROOT, Paths::PLUGIN_GEMS_ROOT].each do |root|
          gem_dir = File.join(root, "gems")
          next unless File.directory?(gem_dir)

          installed = Dir.glob(File.join(gem_dir, "#{name}-#{expected}*")).select do |path|
            next false unless File.directory?(path)

            base = File.basename(path)
            base == "#{name}-#{expected}" || base.start_with?("#{name}-#{expected}-")
          end
          next if installed.empty?
          next if installed.any? { |path| actual_path == File.realpath(path) }

          raise RuntimeError,
                "loaded #{name} from #{actual_path}, expected one of #{installed.map { |p| File.realpath(p) }.join(', ')}"
        end
      end
      true
    end
  end
end
