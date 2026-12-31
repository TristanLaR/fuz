# frozen_string_literal: true

require "json"
require "yaml"
require "open3"
require "tmpdir"
require "fileutils"
require "digest"

module ConfigParity
  SPACE = "Layout/TrailingWhitespace"
  BASE = { "AllCops" => { "DisabledByDefault" => true, "NewCops" => "disable",
                          "SuggestExtensions" => false, "UseCache" => false } }.freeze
  REFERENCE = [RbConfig.ruby, "-e", <<~'CLI', "--"].freeze
    gem "rubocop", "= 1.93.0"
    gem "rubocop-rspec", "= 3.11.0"
    require "rubocop"
    exit RuboCop::CLI.new.run(ARGV)
  CLI
  module_function

  def fixtures
    cases = {}
    %w[merge override].each do |mode|
      parent = { "AllCops" => { "Exclude" => ["lib/skip*.rb"] },
                 "Layout" => { "Enabled" => false }, SPACE => { "Severity" => "error" } }
      config = BASE.merge("inherit_from" => "base.yml", "inherit_mode" => { mode => ["Exclude"] },
                          "AllCops" => BASE["AllCops"].merge("Exclude" => ["spec/**/*.rb"]),
                          SPACE => { "Enabled" => true, "Severity" => "warning" })
      cases[mode] = [SPACE, %w[Enabled Severity], config,
                     { "base.yml" => parent.to_yaml, "lib/main.rb" => "puts 1  \n",
                       "lib/skip1.rb" => "puts 2  \n", "spec/demo.rb" => "puts 3  \n" }]
    end
    [false, true].each do |allow|
      config = BASE.merge(SPACE => { "Enabled" => true, "AllowInHeredoc" => allow })
      cases["heredoc-#{allow}"] = [SPACE, %w[Enabled AllowInHeredoc], config,
                                  { "main.rb" => "text = <<~TEXT\n  hello  \nTEXT\n" }]
    end
    [3.0, 3.1].each do |version|
      cop = "Style/HashSyntax"
      config = BASE.merge("AllCops" => BASE["AllCops"].merge("TargetRubyVersion" => version),
                          cop => { "Enabled" => true, "EnforcedShorthandSyntax" => "always" })
      cases["ruby-#{version}"] = [cop, %w[Enabled EnforcedShorthandSyntax], config,
                                  { "main.rb" => "def f(x)\n  { x: x }\nend\n" }]
    end
    cop = "RSpec/Focus"
    config = BASE.merge("plugins" => ["rubocop-rspec"], cop => { "Enabled" => true })
    cases["plugin"] = [cop, %w[Enabled], config,
                       { "spec/user_spec.rb" => "RSpec.describe User do\n  fit('works') { expect(true).to be(true) }\nend\n" }]
    cases
  end

  def invoke(command, dir, *args)
    env = { "HOME" => dir, "XDG_CONFIG_HOME" => dir, "XDG_CACHE_HOME" => dir }
    out, err, status = Open3.capture3(env, *command, *args, chdir: dir)
    raise "#{args.inspect}: #{status} #{err}" unless status.success? || (args.include?("json") && status.exitstatus == 1)
    [out, status.exitstatus, err.gsub(dir, "<project>")]
  end

  def observe(command, cop, keys, config, files)
    Dir.mktmpdir("fuz-parity-") do |tmp|
      dir = File.realpath(tmp)
      files.merge(".rubocop.yml" => config.to_yaml).each do |path, bytes|
        file = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(file))
        File.binwrite(file, bytes)
      end
      paths, _, list_err = invoke(command, dir, "--list-target-files")
      settings, _, show_err = invoke(command, dir, "--show-cops", cop)
      result = { paths: paths.lines(chomp: true).sort, settings: YAML.safe_load(settings).fetch(cop).slice(*keys),
                 warnings: [list_err, show_err] }
      { lint: [], correct: ["-A"] }.each do |phase, flags|
        raw, code, err = invoke(command, dir, *flags, "--format", "json")
        reports = JSON.parse(raw).fetch("files").sort_by { |file| file.fetch("path") }
        result[phase] = { exit: code, files: reports, stderr: err }
      end
      result[:bytes] = files.keys.grep(/\.rb\z/).to_h { |path| [path, File.binread(File.join(dir, path))] }
      result
    end
  end

  def compare(binary)
    fixtures.map do |name, fixture|
      expected = observe(REFERENCE, *fixture)
      actual = observe([binary, "rubocop"], *fixture)
      diff = expected.keys.select { |key| expected[key] != actual[key] }
      { name: name, diff: diff, reference: expected, fuz: actual }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  ENV.delete_if { |key, _| key.start_with?("RUBOCOP") }
  begin
    binary = File.realpath(ENV.fetch("FUZ_BIN"))
    rows = ConfigParity.compare(binary)
  rescue StandardError => e
    warn "config_parity: #{e.message}"
    exit 2
  end
  puts JSON.pretty_generate(fuz_sha256: Digest::SHA256.file(binary).hexdigest, cases: rows)
  exit 1 if rows.any? { |row| row[:diff].any? }
end
