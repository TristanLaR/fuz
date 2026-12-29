# frozen_string_literal: true

# Run once, outside the measurements, in the reference bundle selected for
# this benchmark. Eligibility depends on both the file type and target Ruby.
require "rubocop"
require "json"

config = RuboCop::ConfigStore.new.for_file("probe.rb")
registry = RuboCop::Cop::Registry.global
enabled = registry.enabled(config).map(&:cop_name).sort
team = RuboCop::Cop::Team.mobilize(registry, config, {})
eligible = {}
raise "Missing benchmark manifest" if ARGV.empty?
ARGV.each do |path|
  source = RuboCop::ProcessedSource.new("", 3.4, File.expand_path(path))
  team.send(:roundup_relevant_cops, source).each { |cop| eligible[cop.cop_name] = true }
end
puts JSON.generate(enabled: enabled, eligible: eligible.keys.sort)
