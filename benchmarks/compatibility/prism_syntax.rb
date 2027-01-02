# frozen_string_literal: true

# FUZ_BIN=... ruby benchmarks/compatibility/prism_syntax.rb /path/to/prism-1.2.0
# Use the ruby/prism v1.2.0 source archive. No gems or network access needed.
require "digest"
require "json"
require "open3"
require "tmpdir"

abort "Use Ruby 3.4.3" unless RUBY_VERSION == "3.4.3"
binary = File.realpath(ENV.fetch("FUZ_BIN", "./fuz"))
root = File.realpath(File.join(ARGV.fetch(0), "test/prism"))
paths = Dir["{fixtures,errors}/**/*.txt", base: root].sort
baseline = File.join(__dir__, "prism_1_2_0.txt")
observed = []
Dir.mktmpdir("fuz-prism-") do |dir|
  files = {}
  paths.each_with_index do |name, i|
    source = File.binread(File.join(root, name))
    # Prism's ErrorsTest strips annotated diagnostics and trailing newlines.
    source = source.lines.grep_v(/^\s*\^/).join.sub(/\n+\z/, "") if name.start_with?("errors/")
    files["case#{i}.rb"] = [name, source]
  end
  digest = Digest::SHA256.hexdigest(files.values.map { |name, src| name + "\0" + Digest::SHA256.hexdigest(src) }.join)
  abort "Expected Prism v1.2.0 fixtures (got #{digest})" unless digest == "5f855cc355c50fba6ab7f2ef4211434266487a17e19acb79c8bc116f286cf842"
  files.each { |path, (_, src)| File.binwrite(File.join(dir, path), src) }
  out, err, status = Open3.capture3(binary, "rubocop", "--isolated", "--target-ruby-version", "3.4",
    "--only", "Lint/Syntax", "--cache", "false", "--no-parallel", "-f", "json", *files.keys, chdir: dir)
  abort "#{status} #{err}" unless [0, 1, 2].include?(status.exitstatus)
  results = JSON.parse(out).fetch("files")
  failures = results.flat_map { |f| f.fetch("offenses") }.map { |o| o.fetch("cop_name") }.uniq
  abort "Unexpected inspection failure: #{failures}" unless (failures - %w[Lint/Syntax UnsupportedSyntax]).empty?
  abort err if status.exitstatus == 2 && !failures.include?("UnsupportedSyntax")
  abort "Incomplete Fuz report" unless results.map { |f| f.fetch("path") }.sort == files.keys.sort
  results.each do |result|
    path = result.fetch("path")
    name, = files.fetch(path)
    _, _, rc = Open3.capture3({"RUBYOPT" => nil}, RbConfig.ruby, "--disable=gems", "-c", path, chdir: dir)
    abort "Ruby failed on #{name}" unless [0, 1].include?(rc.exitstatus)
    next if result.fetch("offenses").empty? == rc.success?
    observed << "#{rc.success? ? 'rejected' : 'accepted'} #{name}"
  end
end
puts "#{paths.size} files, #{observed.size} differences"
expected = File.readlines(baseline, chomp: true)
(observed - expected).sort.each { |line| puts "+ #{line}" }
(expected - observed).each { |line| puts "- #{line}" }
exit 1 unless observed.sort == expected
