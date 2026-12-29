# frozen_string_literal: true

# From benchmarks/ with the pinned bundle installed and Sweep built:
# bundle exec ruby compatibility/stdlib_bench_test.rb
ENV["SWEEP_BIN"] ||= File.expand_path("../../sweep", __dir__)
require_relative "full_bench"

Dir.mktmpdir do |tmp|
  library = File.join(tmp, "library")
  FileUtils.mkdir_p(library)
  # Include CRLF, an unterminated last line and a valid non-ASCII character.
  source = "# café\r\nx = { key: 1, key: 2 }"
  File.write(File.join(library, "tiny.rb"), source)
  File.write(File.join(library, "notes.txt"), "not a Ruby file")
  File.symlink("tiny.rb", File.join(library, "alias.rb"))
  original = RbConfig::CONFIG.fetch("rubylibdir")
  begin
    RbConfig::CONFIG["rubylibdir"] = library
    Bundler.with_unbundled_env do
      root = File.join(File.realpath(tmp), "run")
      Dir.mkdir(root)
      report = FullBench.new(root, "stdlib").run(true)
      scope = report.fetch(:scope)
      raise "Unexpected verification report" unless report.values_at(:runs, :mode) == [0, "stdlib"] && scope[:match]
      raise "Missing output hash" unless report.fetch(:sweep_outputs).fetch(0).fetch(:sha256).size == 64
      raise "Manifest differs" unless scope.fetch(:files) == 2
      probe = File.binread(File.join(root, "project", "probe.rb"))
      raise "Incorrect byte or line count" unless scope.values_at(:bytes, :lines) ==
                                                 [source.bytesize + probe.bytesize, 2 + probe.lines.size]
      contents = [["lib/tiny.rb", Digest::SHA256.hexdigest(source)], ["probe.rb", Digest::SHA256.hexdigest(probe)]]
      raise "Incorrect source digest" unless scope.fetch(:source_sha256) == Digest::SHA256.hexdigest(JSON.generate(contents))
      raise "Changed Ruby installation" unless File.read(File.join(library, "tiny.rb")) == source
    end
  ensure
    RbConfig::CONFIG["rubylibdir"] = original
  end
end
puts "Standard library preflight matched."
