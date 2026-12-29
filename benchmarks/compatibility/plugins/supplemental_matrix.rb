# frozen_string_literal: true

# SWEEP_BIN=/absolute/path/to/sweep ruby supplemental_matrix.rb
# Pass fixtures to the linters as files. Never load them.
require "fileutils"
require "json"
require "open3"
require "tmpdir"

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
  gem "rubocop-rails", "= 2.38.0"
  gem "rubocop-factory_bot", "= 2.28.0"
  gem "rubocop-minitest", "= 0.42.0"
  require "rubocop"
  exit RuboCop::CLI.new.run(ARGV)
CLI

CASES = []
def pair(cop, path, bad, good, options = {}, good_path = path)
  CASES << [cop, path, bad, options, true] << [cop, good_path, good, options, false]
end

group = "RSpec.describe User do\nend\n"
pair "RSpec/SpecFilePathSuffix", "spec/user.rb", group, group,
     { "Include" => ["spec/**/*.rb"] }, "spec/user_spec.rb"
pair "Rails/ActionFilter", "app/controllers/users_controller.rb",
     "before_filter :login\n", "before_action :login\n", "EnforcedStyle" => "action"
pair "Rails/DeprecatedActiveModelErrorsMethods", "app/models/user.rb",
     "user.errors.keys\n", "user.errors.attribute_names\n"
pair "FactoryBot/SyntaxMethods", "spec/user_spec.rb",
     "RSpec.describe User do\n  FactoryBot.create(:user)\nend\n", "FactoryBot.create(:user)\n"
pair "Minitest/GlobalExpectations", "test/user_test.rb",
     "user.must_equal other\n", "_(user).must_equal other\n", "EnforcedStyle" => "any"
test_class = "class UserTest < Minitest::Test\n  def %s\n    return unless ready?\n  end\nend\n"
pair "Minitest/ReturnInTestMethod", "test/user_test.rb",
     test_class % "test_user", test_class % "helper"

def run(command, cop, path, source, fix)
  File.binwrite(path, source)
  args = %w[--format json --cache false --no-parallel --config .rubocop.yml --only] + [cop]
  args << "-A" if fix
  out, err, status = Open3.capture3(*command, *args, path)
  raise "#{status}: #{err} #{out}" unless [0, 1].include?(status.exitstatus)
  raise "#{command.first} #{err}" if out.empty?
  files = JSON.parse(out).fetch("files")
  raise "Unexpected files: #{files.inspect} #{err}" unless files.map { |f| f.fetch("path") } == [path]
  offenses = files.first.fetch("offenses").map do |item|
    %w[cop_name severity message location correctable corrected].map { |key| item.fetch(key) }
  end
  [status.exitstatus, offenses, File.binread(path)]
end

failures = 0
checks = 0
CASES.each do |cop, path, source, options, positive|
  Dir.mktmpdir("sweep-supplemental-") do |dir|
    Dir.chdir(File.realpath(dir)) do
      %w[HOME XDG_CONFIG_HOME XDG_CACHE_HOME].each { |key| ENV[key] = Dir.pwd }
      FileUtils.mkdir_p(File.dirname(path))
      plugin = cop.split("/").first.downcase.sub("factorybot", "factory_bot")
      File.write(".rubocop.yml", <<~YAML)
        plugins:
          - rubocop-#{plugin}
        AllCops:
          TargetRubyVersion: 3.4
          TargetRailsVersion: 7.0
          NewCops: enable
        #{cop}:
          Enabled: true
          #{options.map { |key, value| "#{key}: #{value.to_json}" }.join("\n  ")}
      YAML
      [false, true].each do |fix|
        checks += 1
        label = "#{cop} #{path} #{positive ? 'positive' : 'negative'} #{fix ? 'fix' : 'lint'}"
        begin
          expected = run(REFERENCE, cop, path, source, fix)
          raise "Invalid reference #{expected.inspect}" unless expected[1].length == (positive ? 1 : 0)
          actual = run(SWEEP, cop, path, source, fix)
          next if actual == expected

          raise "reference #{expected.inspect}\n  sweep #{actual.inspect}"
        rescue StandardError => e
          failures += 1
          warn "#{label}: #{e.message}"
        end
      end
    end
  end
end
puts "#{checks} checks, #{failures} failures"
exit 1 unless failures.zero?
