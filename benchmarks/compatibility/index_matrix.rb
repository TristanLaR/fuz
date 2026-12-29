# frozen_string_literal: true

# Export SWEEP_BIN and make Rubydex available on RUBYLIB (e.g. an unpacked gem's lib).
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/index_matrix.rb)
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
REFERENCE = [RbConfig.ruby, Gem.bin_path("rubocop", "rubocop")].freeze
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
COPS = %w[Lint/NameTypo Lint/DeprecatedReference Lint/ArgumentMismatch Lint/SuperArgumentMismatch].freeze
CONFIG = <<~YAML + COPS.map { |cop| "#{cop}:\n  Enabled: true\n" }.join
  AllCops:
    DisabledByDefault: true
    UseProjectIndex: true
    UseCache: false
    SuggestExtensions: false
    DisplayCopNames: false
YAML

DEFINITIONS = {
  base: <<~RUBY_SOURCE,
    module Shop
      class Invoice
        # @deprecated Use LIMIT instead.
        OLD_LIMIT = 5
        LIMIT = 10
        # @deprecated
        def self.archive; end
        def self.generate(item, format:); end
        def self.configure(options); end
        def self.lookup(key, fallback = nil); end
        def save(item, force: false); end
        # @deprecated
        def obsolete; end
        # @deprecated
        attr_accessor :legacy
        # @deprecated
        alias old_save save
      end
    end
  RUBY_SOURCE
  reopen: "class Shop::Invoice\n  def self.export(item); end\nend",
  mixins: <<~RUBY_SOURCE,
    module Tracking
      def track(id); end
      # @deprecated
      def trace; end
    end
    module Search
      def search(query); end
    end
  RUBY_SOURCE
  child: <<~RUBY_SOURCE,
    module Shop
      class Receipt < Invoice
        include Tracking
        extend Search
        def self.lookup; end
        def obsolete; end
      end
    end
  RUBY_SOURCE
  shadow: "class Invoice\n  def self.export; end\nend"
}.freeze

PROBES = {
  constant_typo: "Shop::Invioce",
  method_typo: "Shop::Invoice.genrate(1)",
  inherited_typo: "Shop::Receipt.genrate(1)",
  safe_typo: "Shop::Invoice&.genrate(1)",
  old_constant: "Shop::Invoice::OLD_LIMIT",
  old_singleton: "Shop::Receipt.archive",
  safe_old: "Shop::Invoice&.archive",
  old_reader: "class Shop::Receipt\n  def read; legacy; end\nend",
  old_writer: "class Shop::Receipt\n  def write; self.legacy = 1; end\nend",
  old_alias: "class Shop::Receipt\n  def store; old_save(1); end\nend",
  included_old: "class Shop::Receipt\n  def log; trace; end\nend",
  nested: "module Shop\n  module Billing\n    Invoice.export\n  end\nend",
  reopened: "Shop::Invoice.export",
  inherited: "Shop::Receipt.export",
  extended: "Shop::Receipt.search",
  override: "Shop::Receipt.lookup(1)",
  missing_positional: "Shop::Invoice.generate(format: :pdf)",
  extra_positional: "Shop::Invoice.generate(1, 2, format: :pdf)",
  optional_overflow: "Shop::Invoice.lookup(1, 2, 3)",
  safe_arity: "Shop::Invoice&.export",
  super_empty: "class Empty < Shop::Invoice\n  def save; super(); end\nend",
  super_keywords: "class Forced < Shop::Invoice\n  def save; super(force: true); end\nend",
  super_mixin: "class Tracked < Shop::Receipt\n  def track; super(1, 2); end\nend",
  super_nested: "module Shop\n  class Copy < Invoice\n    def save; super(1, 2); end\n  end\nend"
}.freeze

VALID = {
  qualified: "Shop::Invoice::LIMIT",
  absolute: "module Shop\n  ::Invoice.export\nend",
  lexical: "module Shop\n  module Orders\n    Invoice.export(1)\n  end\nend",
  keywords: "Shop::Receipt.generate(1, format: :pdf)",
  hash: "Shop::Invoice.configure(retries: 2, delay: 1)",
  safe: "Shop::Receipt&.export(1)",
  optional: "Shop::Invoice.lookup(1, 2)",
  override_arity: "Shop::Receipt.lookup",
  override_old: "class Shop::Receipt\n  def use; obsolete; end\nend",
  extended_valid: "Shop::Receipt.search('item')",
  forwarded: "class Forward < Shop::Invoice\n  def save(item); super; end\nend",
  explicit: "class Exact < Shop::Invoice\n  def save(item); super(item, force: true); end\nend",
  deprecated_body: "class Shop::Invoice\n  # @deprecated\n  def retired; obsolete; end\nend"
}.freeze

def snapshot
  Dir.glob("**/*", File::FNM_DOTMATCH).select { |path| File.file?(path) }.to_h do |path|
    [path, [File.binread(path), File.mtime(path)]]
  end
end

def run(command, targets)
  before = snapshot
  out, err, status = Open3.capture3({ "RUBOCOP_OPTS" => nil }, *command, "-fj", "--no-parallel",
                                    "--only", COPS.join(","), *targets)
  raise "#{command.first}: #{status} #{err}" unless [0, 1].include?(status.exitstatus)
  raise err if err.match?(/skipped|index build failed|error occurred/i)
  after = snapshot
  changed = (before.keys | after.keys).reject { |path| before[path] == after[path] }
  raise "#{command.first} changed #{changed}" unless changed.empty?
  report = JSON.parse(out)
  files = report.fetch("files").to_h do |file|
    path = File.realpath(file.fetch("path")).delete_prefix("#{Dir.pwd}/")
    [path, file.fetch("offenses")]
  end
  raise "Unexpected targets #{files.keys}" unless files.keys.sort == targets.sort && files.size == report["files"].size

  files.merge(status: status.exitstatus, summary: report.fetch("summary"))
end

failures = 0
{ all: PROBES, selected: PROBES, valid: VALID }.each do |group, cases|
  Dir.mktmpdir("sweep-index") do |dir|
    Dir.chdir(dir) do
      File.write(".rubocop.yml", CONFIG)
      sources = DEFINITIONS.merge(cases)
      sources.each { |name, source| File.write("#{name}.rb", source.chomp + "\n") }
      targets = (group == :selected ? cases : sources).keys.map { |name| "#{name}.rb" }
      expected = run(REFERENCE, targets)
      found = targets.flat_map { |path| expected.fetch(path) }.map { |o| o.fetch("cop_name") }
      abort "Reference index inactive for #{COPS - found}" if group == :all && !(COPS - found).empty?
      abort "Unexpected reference offenses #{expected}" if group == :valid && found.any?
      actual = run(SWEEP, targets)
      expected.each do |key, value|
        next if value == actual.fetch(key)

        failures += 1
        warn "#{group} #{key}\n  RuboCop #{value.inspect}\n  Sweep   #{actual.fetch(key).inspect}"
      end
    end
  end
end
puts "#{PROBES.size * 2 + VALID.size} index cases, #{failures} differences"
exit 1 unless failures.zero?
