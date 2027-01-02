# frozen_string_literal: true

# Run with the benchmark bundle and FUZ_BIN pointing at the native executable.
require "rubocop"
require "tmpdir"
require "open3"
require "json"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
binary = File.realpath(ENV.fetch("FUZ_BIN"))
data = YAML.load_file(File.join(Gem.loaded_specs.fetch("rubocop").full_gem_path, "config/obsoletion.yml"))
cases = {}
data.each_value do |entries|
  if entries.is_a?(Hash)
    entries.each_key { |cop| cases[cop] = [cop, "Enabled", false] }
  else
    entries.each do |row|
      Array(row["cops"]).product(Array(row["parameters"])).each do |cop, key|
        value = row["value"] || case key
                               when /^(Ignored|Excluded|DebuggerReceivers|AllowedVars)/ then ["describe"]
                               when /Size$|Threshold$/ then 3
                               else true
                               end
        cases["#{cop}.#{key}"] = [cop, key, value]
      end
    end
  end
end

def run(command)
  stdout, stderr, status = Open3.capture3(*command, "--format", "json", "sample.rb")
  offenses = JSON.parse(stdout).fetch("files").flat_map { |f| f["offenses"].map { |o| o["cop_name"] } } if status.exitstatus < 2
  # A namespace correction can warn before a fatal obsolete parameter error.
  # Compare the obsoletion severity independently of that unrelated warning.
  warning = stderr.match?(/^Warning: (?:obsolete |The `.*` cop has been (?:renamed|removed|moved))/)
  [status.exitstatus, warning, offenses]
end

failed = []
Dir.mktmpdir("fuz-obsoletion") do |dir|
  Dir.chdir(dir) do
    cases.each do |name, (cop, key, value)|
      config = { "AllCops" => { "TargetRubyVersion" => 3.4, "DisabledByDefault" => true,
                                "NewCops" => "disable", "SuggestExtensions" => false, "UseCache" => false },
                 "Layout/TrailingWhitespace" => { "Enabled" => true } }
      (config[cop] ||= {})[key] = value
      source = "puts 1  \n"
      if cop == "Metrics/BlockLength" && %w[IgnoredMethods ExcludedMethods].include?(key)
        config[cop].merge!("Enabled" => true, "Max" => 1)
        source += "describe do\n  one\n  two\nend\n"
      elsif cop == "Layout/LineLength" && key == "IgnoredPatterns"
        config[cop].merge!("Enabled" => true, "Max" => 10)
        source += "describe 'a long line'\n"
      end
      File.write("sample.rb", source)
      File.write(".rubocop.yml", YAML.dump(config))
      reference = run([RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"])
      actual = run([binary, "rubocop"])
      next if reference == actual
      failed << name
      warn "#{name} expected #{reference.inspect}, got #{actual.inspect}"
    end
  end
end
puts "#{cases.size} obsolete configurations, #{failed.size} differences"
exit 1 unless failed.empty?
