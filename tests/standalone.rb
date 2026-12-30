# frozen_string_literal: true

# Run with ruby tests/standalone.rb after building the release executable.
require "fileutils"
require "json"
require "open3"
require "tmpdir"

binary = File.realpath(ENV.fetch("SWEEP_BIN", File.expand_path("../sweep", __dir__)))
cop = "Lint/DuplicateHashKey"
sample = "{ timeout: 5, timeout: 30 }\n"
partial = "{ timeout: 5, timeout:\n"

Dir.mktmpdir("sweep-") do |tmp|
  dir = File.join(tmp, "standalone check")
  Dir.mkdir(dir)
  exe = File.join(dir, "sweep")
  FileUtils.cp(binary, exe)
  env = { "PATH" => File.join(tmp, "empty") }
  Dir.mkdir(env.fetch("PATH"))
  run = lambda do |expected, *args|
    out, err, status = Open3.capture3(env, exe, *args, chdir: dir, unsetenv_others: true)
    unless status.exitstatus == expected && err.empty?
      raise "sweep #{args.inspect} expected exit #{expected}, got #{status.inspect}\n#{out}#{err}"
    end
    out
  end

  Dir.chdir(dir) do
    File.binwrite("settings.rb", sample)
    File.binwrite("clean.rb", "{ timeout: 5 }\n")
    File.binwrite("partial.rb", partial)
    check = ["check", "--only", cop]
    human = run.call(1, *check, "settings.rb")
    raise human unless human.include?("settings.rb:1:15: warning: #{cop}: Duplicated key in hash literal.")

    check.push("--format", "json")
    doc = JSON.parse(run.call(1, *check, "settings.rb"))
    findings = doc.fetch("diagnostics")
    raise doc.inspect unless doc.fetch("complete") && findings.size == 1 &&
      findings.first.values_at("code", "start", "end") ==
        [cop, { "line" => 1, "column" => 15 }, { "line" => 1, "column" => 22 }]
    clean = JSON.parse(run.call(0, *check, "clean.rb"))
    raise clean.inspect unless clean.fetch("complete") && clean.fetch("diagnostics").empty?
    incomplete = JSON.parse(run.call(2, *check, "partial.rb"))
    raise incomplete.inspect unless incomplete.fetch("complete") == false && incomplete.fetch("diagnostics").any?

    FileUtils.mkdir_p("lib/nested")
    File.binwrite("lib/nested/settings.rb", sample)
    File.binwrite(".rubocop.yml", "AllCops:\n  DisabledByDefault: true\n#{cop}:\n  Enabled: true\n")
    report = JSON.parse(run.call(1, "rubocop", "--format", "json", "lib"))
    files = report.fetch("files")
    raise report.inspect unless files.size == 1 && files.first.fetch("path") == "lib/nested/settings.rb"
    offenses = files.first.fetch("offenses")
    raise report.inspect unless offenses.size == 1 && offenses.first.fetch("cop_name") == cop &&
      offenses.first.fetch("location").values_at("start_line", "start_column", "last_column") == [1, 15, 21]

    %w[settings.rb lib/nested/settings.rb].each do |path|
      raise "check changed #{path}" unless File.binread(path) == sample
    end
    raise "check changed clean.rb" unless File.binread("clean.rb") == "{ timeout: 5 }\n"
    raise "check changed partial.rb" unless File.binread("partial.rb") == partial
  end
end

puts "Standalone smoke test passed"
