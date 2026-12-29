# frozen_string_literal: true

# Run under benchmarks/duplicate_hash_key/_env.sh with the Sweep binary as argv[0].
# SHOW_ONLY=1 skips list reports when testing a partial registry build.
require 'open3'
require 'tmpdir'
require 'yaml'

sweep = File.expand_path(ARGV.fetch(0))
cases = {
  defaults: '',
  selected: '',
  wildcard: '',
  disabled: "AllCops:\n  DisabledByDefault: true\nLayout:\n  Enabled: true\nStyle/StringLiterals:\n  EnforcedStyle: double_quotes\n",
  enabled: "AllCops:\n  EnabledByDefault: true\nLint:\n  Enabled: false\n",
  department: "Style:\n  Enabled: true\nLayout:\n  Enabled: false\nLayout/LineLength:\n  Enabled: true\n",
  pending: "AllCops:\n  NewCops: enable\n",
  overrides: <<~'YAML'
    Layout/LineLength:
      Max: 99 # comment
      Severity: warning
      AllowedPatterns: ['foo # bar', 'a: b', abc, 'a,b', x/y, 'a''b', 'foo#bar']
    Style/InverseMethods:
      InverseMethods:
        :any?: :empty?
        :foo?: :bar?
  YAML
}
errors = 0
reports = 0
Dir.mktmpdir do |dir|
  Dir.chdir(dir) do
    File.write('a.rb', '')
    cases.each do |name, config|
      File.write('.rubocop.yml', config)
      [%w[--show-cops], %w[--list-enabled-cops-for a.rb]].each do |args|
        next if ENV["SHOW_ONLY"] && args.length > 1
        if %i[selected wildcard].include?(name)
          next if args.length > 1
          args << (name == :selected ? 'Style/StringLiterals,Layout/LineLength' : 'Layout/Line*')
        end
        reports += 1
        expected, actual = [['bundle', 'exec', 'rubocop'], [sweep, 'rubocop']].map do |cmd|
          output, err, status = Open3.capture3(*cmd, *args)
          abort err unless status.success?
          output
        end
        next if expected == actual
        errors += 1
        warn "#{name} #{args.first}"
        if args.first == '--show-cops'
          a, b = [expected, actual].map { |s| YAML.safe_load(s, permitted_classes: [Symbol, Regexp]) }
          diff = (a.keys | b.keys).reject { |k| a[k] == b[k] }
          warn "#{diff.size} changed #{diff.take(4)}"
          diff.take(2).each { |k| warn [k, a[k].to_a - b[k].to_a, b[k].to_a - a[k].to_a].inspect }
          warn (expected.lines - actual.lines).take(8).inspect
        else
          warn [(expected.lines - actual.lines).take(5), (actual.lines - expected.lines).take(5)].inspect
        end
      end
    end
  end
end
abort "#{errors} reports differed" unless errors.zero?
puts "All #{reports} reports matched"
