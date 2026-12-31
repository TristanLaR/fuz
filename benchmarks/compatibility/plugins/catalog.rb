# frozen_string_literal: true

# In the locked development bundle, ask RuboCop to load the explicitly
# pinned plugins. Neither the gems nor this script ship inside Fuz.
require_relative "../catalog"
require "tmpdir"
require "yaml"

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

root = File.expand_path("../../..", __dir__)
registry = RuboCop::Cop::Registry.global
base = registry.names.dup
config = Dir.mktmpdir do |dir|
  file = File.join(dir, ".rubocop.yml")
  File.write(file, { "plugins" => PLUGINS.values,
                     "AllCops" => { "NewCops" => "disable", "TargetRubyVersion" => 3.4 } }.to_yaml)
  RuboCop::ConfigLoader.configuration_from_file(file)
end
names = (registry.names - base).sort.uniq
abort "Plugin inventory changed: #{names.length}" unless names.length == 434
abort "Missing plugin" unless names.map { |n| n.split("/").first }.uniq.sort == PLUGINS.keys.sort
rows = catalog_rows(names, config, registry)
write_defaults(names, config, plugin: true)
manifest = PLUGINS.map do |dept, gem|
  entry = config[dept] || {}
  globs = %w[Include Exclude].map do |key|
    Array(entry[key]).map { |pattern| pattern.delete_prefix(Dir.pwd + "/") }.join(",")
  end
  [dept, gem, Gem.loaded_specs.fetch(gem).version, *globs].join("\t")
end

# Loading an extension can also change core cops. Keep these settings apart
# from core defaults, so a project only sees the effects of its own plugins.
settings = []
# Inverse method maps are keyed by Ruby symbols, not strings. Keep the YAML
# spelling so plugin defaults and explicit .rubocop.yml entries can merge.
setting_value = ->(v) { v.is_a?(Symbol) ? ":#{v}" : v.to_s.delete_prefix(Dir.pwd + "/") }
emit = lambda do |dept, section, key, value, merge = false|
  type = value.is_a?(Hash) ? "map" : value.is_a?(Array) ? "list" : "scalar"
  items = value.is_a?(Hash) ? value.keys : Array(value)
  fields = items.map(&setting_value)
  abort "Invalid plugin setting #{key}" if fields.any? { |v| v.match?(/[\n\t]/) }
  settings << [dept, section, key, type, merge, *fields].join("\t")
  if value.is_a?(Hash)
    value.each { |k, v| emit.call(dept, section, "#{key}.#{setting_value.call(k)}", v) }
  end
end
PLUGINS.each do |dept, gem|
  defaults = File.join(Gem.loaded_specs.fetch(gem).full_gem_path, "config/default.yml")
  yaml = YAML.safe_load_file(defaults, permitted_classes: [Symbol], aliases: true)
  yaml.each do |section, spec|
    next unless base.include?(section) || section == "AllCops"
    spec.each_key do |key|
      next if key == "inherit_mode" || config[section][key].nil?

      value = config[section].fetch(key)
      merge = value.is_a?(Hash) || Array(spec.dig("inherit_mode", "merge")).include?(key)
      emit.call(dept, section, key, value, merge)
    end
  end
  %w[StyleGuideBaseURL DocumentationBaseURL DocumentationExtension].each do |key|
    value = config.dig(dept, key)
    emit.call(dept, dept, key, value) if value
  end
end
language = lambda do |section, prefix|
  section.each do |key, value|
    next if key == "inherit_mode"
    if value.is_a?(Hash)
      language.call(value, "#{prefix}.#{key}")
    else
      merge = Array(section.dig("inherit_mode", "merge")).include?(key)
      emit.call("RSpec", "RSpec", "#{prefix}.#{key}", value, merge)
    end
  end
end
language.call(config.fetch("RSpec").fetch("Language"), "Language")
out = <<~BLOOD
  namespace fuz

  // Generated from the development-only bundle by benchmarks/compatibility/plugins/catalog.rb.
  // See RUBOCOP-PLUGIN-LICENSES.txt for upstream notices.
  priv const PLUGIN_MANIFEST: str = r###"#{manifest.join("\n")}"###
  priv const PLUGIN_SETTINGS: str = r###"#{settings.join("\n")}"###
  priv const PLUGIN_CATALOG: str = r###"#{rows.join("\n")}"###
BLOOD
abort "Absolute path left in generated catalog" if out.include?(Dir.pwd) || out.include?(Dir.tmpdir)
File.write(File.join(root, "src/rules/plugin_catalog.blood"), out)
notices = PLUGINS.values.sort.map do |gem|
  spec = Gem.loaded_specs.fetch(gem)
  license = Dir[File.join(spec.full_gem_path, "*LICENSE*")].first or abort "Missing notice for #{gem}"
  "#{spec.full_name}\n#{spec.homepage}\n\n#{File.read(license).strip}\n"
end
File.write(File.join(root, "RUBOCOP-PLUGIN-LICENSES.txt"), notices.join("\n" + "-" * 72 + "\n\n"))
