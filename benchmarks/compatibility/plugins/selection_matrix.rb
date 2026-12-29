# frozen_string_literal: true

# SWEEP_BIN=/absolute/path/to/sweep ruby selection_matrix.rb
# Pass fixtures to the linters as files. Never load them.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
ruby = RUBY_VERSION.to_f >= 3.4 ? RbConfig.ruby : "/opt/homebrew/opt/ruby/bin/ruby"
ENV.delete_if { |key, _| key.start_with?("BUNDLE_", "RUBOCOP") || key == "RUBYOPT" }
vendor = File.expand_path("../../vendor", __dir__)
ENV["GEM_HOME"] = File.join(vendor, "plugins")
system_gems, status = Open3.capture2(ruby, "-e", <<~'PATHS')
  print File.join(RbConfig::CONFIG["libdir"], "ruby", "gems", RbConfig::CONFIG["ruby_version"])
PATHS
abort "Cannot locate system gems" unless status.success?
ENV["GEM_PATH"] = [ENV["GEM_HOME"], File.join(vendor, "gems"), system_gems].join(File::PATH_SEPARATOR)
REFERENCE = [ruby, "-e", <<~'CLI', "--"].freeze
  abort "Use Ruby 3.4+" if RUBY_VERSION.to_f < 3.4
  gem "rubocop", "= 1.93.0"
  gem "rubocop-rspec", "= 3.11.0"
  gem "rubocop-rspec_rails", "= 2.34.0"
  gem "rubocop-performance", "= 1.27.0"
  gem "rubocop-rails", "= 2.38.0"
  gem "rubocop-factory_bot", "= 2.28.0"
  gem "rubocop-minitest", "= 0.42.0"
  require "rubocop"
  exit RuboCop::CLI.new.run(ARGV)
CLI

FOCUS = "RSpec/Focus"
ONLY = ["--only", FOCUS].freeze
SOURCE = "RSpec.describe User do\n  fit('works') { expect(true).to be(true) }\nend\n"
SPEC = "spec/user_spec.rb"
BASE = { "plugins" => ["rubocop-rspec"],
         "AllCops" => { "NewCops" => "disable", "TargetRubyVersion" => 3.4 } }.freeze
CASES = []

def check(label, config = BASE, files: { SPEC => SOURCE }, args: ONLY, target: ".", extra: {}, hidden: false)
  CASES << [label, files.merge(extra.merge(".rubocop.yml" => config).transform_values(&:to_yaml)),
            [*args, target], hidden]
end

paths = [SPEC, "spec/unit/user_spec.rb", "lib/user.rb"].to_h { |path| [path, SOURCE] }
inc = { "Include" => ["spec/unit/**/*.rb", "lib/**/*.rb"] }
exc = { "Exclude" => ["spec/unit/**/*.rb"] }
check "default department", files: paths
check "department include", BASE.merge("RSpec" => inc), files: paths
check "cop include", BASE.merge(FOCUS => inc), files: paths
check "department exclude", BASE.merge("RSpec" => exc), files: paths
check "cop exclude", BASE.merge(FOCUS => exc), files: paths
check "department include cop exclude", BASE.merge("RSpec" => inc, FOCUS => exc), files: paths
check "cop include department exclude", BASE.merge(FOCUS => inc, "RSpec" => exc), files: paths

parent = { "base.yml" => BASE.merge(FOCUS => exc) }
child = { "inherit_from" => "base.yml", FOCUS => { "Exclude" => [SPEC] } }
check "inherited replace", child, files: paths, extra: parent
check "inherited merge", child.merge("inherit_mode" => { "merge" => ["Exclude"] }), files: paths, extra: parent
check "inherited department", { "inherit_from" => "base.yml", FOCUS => exc },
      files: paths, extra: { "base.yml" => BASE.merge("RSpec" => inc) }

excluded = BASE.merge("AllCops" => BASE["AllCops"].merge("Exclude" => [SPEC]))
check "excluded directory", excluded, target: "spec"
check "excluded explicit", excluded, target: SPEC
check "excluded forced", excluded, target: SPEC, args: ONLY + ["--force-exclusion"]
check "explicit cop exclusion", BASE.merge(FOCUS => { "Exclude" => [SPEC] }), target: SPEC
check "hidden ancestor", hidden: true
check "hidden component", files: { "spec/.private/user_spec.rb" => SOURCE, SPEC => SOURCE }
check "hidden explicit", files: { "spec/.private/user_spec.rb" => SOURCE }, target: "spec/.private/user_spec.rb"

nested = { "spec/unit/.rubocop.yml" => BASE.merge(FOCUS => { "Exclude" => ["user_spec.rb"] }) }
check "nested implicit", files: paths, extra: nested
check "nested explicit root", files: paths, extra: nested, args: ONLY + %w[--config .rubocop.yml]
check "nested explicit child", files: paths, extra: nested, args: ONLY + %w[--config spec/unit/.rubocop.yml]
check "nested inherited", files: paths, extra: {
  "spec/unit/.rubocop.yml" => { "inherit_from" => "../../.rubocop.yml", FOCUS => { "Severity" => "error" } }
}

mixed = BASE.merge("plugins" => %w[rubocop-rspec rubocop-performance],
                   "AllCops" => BASE["AllCops"].merge("DisabledByDefault" => true),
                   FOCUS => { "Enabled" => true }, "Performance/ReverseEach" => { "Enabled" => true })
both = { SPEC => SOURCE + "items.reverse.each { |item| item.save }\n" }
check "two plugins", mixed, files: both, args: []
check "only departments", mixed, files: both, args: %w[--only RSpec,Performance]
check "except department", mixed, files: both, args: %w[--except RSpec]
check "except cop", mixed, files: both, args: %w[--except Performance/ReverseEach]
http = { SPEC => "expect(response).to have_http_status(200)\n" }
check "extension alone", BASE.merge("plugins" => %w[rubocop-rspec_rails]),
      files: http, args: %w[--only RSpecRails/HttpStatus]
check "extension with dependency", BASE.merge("plugins" => %w[rubocop-rspec rubocop-rspec_rails]),
      files: http, args: %w[--only RSpecRails/HttpStatus,RSpec/Focus]

pending = { SPEC => "RSpec.describe User do\n  include_examples 'shared'\nend\n" }
%w[enable disable].each do |policy|
  check "pending #{policy}", BASE.merge("AllCops" => BASE["AllCops"].merge("NewCops" => policy)),
        files: pending, args: %w[--only RSpec]
end
check "pending explicit", files: pending, args: %w[--only RSpec/IncludeExamples]

def scan(command, args)
  out, err, status = Open3.capture3(*command, "--format", "json", "--cache", "false", "--no-parallel", *args)
  raise "#{status}: #{err} #{out}" unless [0, 1].include?(status.exitstatus)
  files = JSON.parse(out).fetch("files").map do |file|
    offenses = file.fetch("offenses").map do |item|
      %w[cop_name severity message location correctable corrected].map { |key| item.fetch(key) }
    end
    [file.fetch("path"), offenses]
  end
  [status.exitstatus, files.sort_by(&:first)]
end

errors = Hash.new(0)
CASES.each do |label, files, args, hidden|
  Dir.mktmpdir("sweep-selection-") do |dir|
    root = File.join(File.realpath(dir), hidden ? ".hidden" : "visible", "project")
    FileUtils.mkdir_p(root)
    Dir.chdir(root) do
      %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = Dir.pwd }
      files.each do |path, data|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, data)
      end
      category = "reference error"
      begin
        expected = scan(REFERENCE, args)
        if label == "two plugins"
          cops = expected.last.flat_map { |_, rows| rows.map(&:first) }
          raise "Expected both plugins, got #{cops.inspect}" unless cops.sort == ["Performance/ReverseEach", FOCUS]
        end
        category = "Sweep error"
        actual = scan(SWEEP, args)
        next if expected == actual

        category = "mismatch"
        raise "reference #{expected.inspect}\n  sweep #{actual.inspect}"
      rescue StandardError => e
        category = "unsupported" if category == "Sweep error" && e.message.match?(/unsupported/i)
        errors[category] += 1
        warn "#{label} (#{args.join(' ')}) #{category}: #{e.message}"
      end
    end
  end
end
puts "#{CASES.size} checks, #{CASES.size - errors.values.sum} passed, #{errors.inspect}"
exit 1 unless errors.empty?
