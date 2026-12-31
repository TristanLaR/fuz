# frozen_string_literal: true

require "yaml"
require_relative "paths"

module PluginProbes
  class ManifestError < StandardError; end

  # Plugin inventory, lockfile pins, and cop source lookup. This stays
  # dependency-free so corpus extraction never loads RubyGems or RuboCop.
  module Manifest
    PLUGINS = {
      "Rails" => "rubocop-rails",
      "RSpec" => "rubocop-rspec",
      "RSpecRails" => "rubocop-rspec_rails",
      "Performance" => "rubocop-performance",
      "Minitest" => "rubocop-minitest",
      "Capybara" => "rubocop-capybara",
      "FactoryBot" => "rubocop-factory_bot",
      "ThreadSafety" => "rubocop-thread_safety",
      "Rake" => "rubocop-rake",
      "Packaging" => "rubocop-packaging",
      "I18n" => "rubocop-i18n"
    }.freeze

    EXPECTED_COP_COUNTS = {
      "Rails" => 138,
      "RSpec" => 116,
      "RSpecRails" => 11,
      "Performance" => 52,
      "Minitest" => 56,
      "Capybara" => 25,
      "FactoryBot" => 11,
      "ThreadSafety" => 10,
      "Rake" => 5,
      "Packaging" => 4,
      "I18n" => 6
    }.freeze

    # Directories inside each gem's lib/rubocop/cop tree. Top-level department
    # directories are not all plain downcase (RSpec -> rspec, etc.); nested
    # segments use the core snake_case convention (Capybara/RSpec -> r_spec).
    SOURCE_DIRS = {
      "Rails" => "rails",
      "RSpec" => "rspec",
      "RSpecRails" => "rspec_rails",
      "Performance" => "performance",
      "Minitest" => "minitest",
      "Capybara" => "capybara",
      "FactoryBot" => "factory_bot",
      "ThreadSafety" => "thread_safety",
      "Rake" => "rake",
      "Packaging" => "packaging",
      "I18n" => "i18n"
    }.freeze

    # Department Include patterns need a matching fixture basename/path:
    # RSpec/RSpecRails/Capybara expect spec files, Minitest test files,
    # FactoryBot factory files, and Rake rakefiles.
    FILENAMES = {
      "Rails" => "sample.rb",
      "RSpec" => "spec/sample_spec.rb",
      "RSpecRails" => "spec/sample_spec.rb",
      "Performance" => "sample.rb",
      "Minitest" => "test/sample_test.rb",
      "Capybara" => "spec/sample_spec.rb",
      "FactoryBot" => "spec/factories/sample.rb",
      "ThreadSafety" => "sample.rb",
      "Rake" => "sample.rake",
      "Packaging" => "test/sample.rb",
      "I18n" => "sample.rb"
    }.freeze

    module_function

    def snake_case(word)
      word.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
          .gsub(/([a-z\d])([A-Z])/, '\1_\2')
          .tr("-", "_")
          .downcase
    end

    # Parse the locked GEM specs section. Platform-qualified duplicate entries
    # (for example prism 2.3.0-aarch64-linux-gnu) normalize to the base version.
    def lockfile_specs(path = Paths::LOCKFILE)
      unless File.file?(path)
        raise ManifestError, "plugin lockfile not found: #{path}"
      end

      specs = {}
      in_gem = false
      in_specs = false
      File.readlines(path).each do |line|
        if line == "GEM\n"
          in_gem = true
          in_specs = false
          next
        end
        if in_gem && line.start_with?("  specs:\n")
          in_specs = true
          next
        end
        if in_specs
          if (match = /\A    ([A-Za-z0-9_.-]+) \(([^)]+)\)\n?\z/.match(line))
            name = match[1]
            version = normalize_version(match[2])
            specs[name] = version if specs[name].nil? || specs[name] == version
          elsif !line.start_with?("      ")
            in_specs = false
            in_gem = false
          end
        elsif in_gem && !line.start_with?(" ")
          in_gem = false
        end
      end
      raise ManifestError, "no specs parsed from #{path}" if specs.empty?

      specs
    end

    def normalize_version(raw)
      raw.split("-").first
    end

    def locked_versions
      @locked_versions ||= lockfile_specs
    end

    def locked_version(name)
      locked_versions.fetch(name) do
        raise ManifestError, "#{name} is not pinned in #{Paths::LOCKFILE}"
      end
    end

    def rubocop_version
      locked_version("rubocop")
    end

    def gem_for(department)
      PLUGINS.fetch(department) do
        raise ManifestError, "unknown plugin department #{department.inspect}"
      end
    end

    def department_for_gem(gem_name)
      PLUGINS.key(gem_name) || raise(ManifestError, "unknown plugin gem #{gem_name.inspect}")
    end

    def plugin_gem_root(gem_name)
      version = locked_version(gem_name)
      path = File.join(Paths::PLUGIN_GEMS_ROOT, "gems", "#{gem_name}-#{version}")
      raise ManifestError, "pinned plugin gem missing: #{path}" unless File.directory?(path)

      path
    end

    def plugin_config_path(gem_name)
      File.join(plugin_gem_root(gem_name), "config", "default.yml")
    end

    def load_config(path)
      config = YAML.safe_load(File.read(path), permitted_classes: [Regexp, Symbol], aliases: true)
      raise ManifestError, "invalid YAML config: #{path}" unless config.is_a?(Hash)

      config
    rescue Psych::Exception => e
      raise ManifestError, "cannot parse #{path}: #{e.message}"
    end

    def plugin_config(department)
      gem_name = gem_for(department)
      load_config(plugin_config_path(gem_name))
    end

    def core_default_config
      load_config(Paths::CORE_DEFAULT_CONFIG)
    end

    # Cop entries in a plugin's default.yml that belong to that plugin. The
    # Description key distinguishes cops from department/namespace entries
    # (for example Capybara/RSpec).
    def cop_names_for(department, config = plugin_config(department))
      prefix = "#{department}/"
      config.select do |key, value|
        key.start_with?(prefix) && value.is_a?(Hash) && (value.key?("Description") || (department == "I18n" && key.count("/") == 2))
      end.keys.sort
    end

    def cop_source_path(cop_name, gem_name)
      parts = cop_name.split("/")
      department = parts.first
      rest = parts.drop(1)
      raise ManifestError, "cop name lacks cop part: #{cop_name}" if rest.empty?

      dir = File.join(plugin_gem_root(gem_name), "lib", "rubocop", "cop",
                      SOURCE_DIRS.fetch(department), *rest[0...-1].map { |part| part == "RailsI18n" ? "rails_i18n" : part.downcase })
      File.join(dir, "#{snake_case(rest.last)}.rb")
    end

    def filename_for(department)
      FILENAMES.fetch(department) do
        raise ManifestError, "no fixture filename for plugin department #{department.inspect}"
      end
    end

    # Rows used in oracle metadata and overview output. Include/Exclude are the
    # department-level path filters from the plugin config.
    def plugin_metadata(department)
      gem_name = gem_for(department)
      config = plugin_config(department)
      entry = config[department] || {}
      {
        "department" => department,
        "gem" => gem_name,
        "version" => locked_version(gem_name),
        "include" => Array(entry["Include"]).map(&:to_s),
        "exclude" => Array(entry["Exclude"]).map(&:to_s)
      }
    end

    def manifest_by_department
      PLUGINS.keys.sort.to_h { |department| [department, plugin_metadata(department)] }
    end
  end
end
