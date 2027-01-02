# frozen_string_literal: true

# Run locally against a release binary, outside timing-sensitive CI.
require "tmpdir"
require "open3"
require "benchmark"

binary = File.realpath(ENV.fetch("FUZ_BIN", "./fuz"))
Dir.mktmpdir("fuz-array-scaling-") do |dir|
  [%w[check], %w[fmt --check]].each do |command|
    times = [15_000, 30_000, 60_000].map do |size|
      path = File.join(dir, "table.rb")
      File.write(path, "x = {" + Array.new(size) { |i| %(a#{i}: [#{i},"v#{i}"]) }.join(",") + "}\n")
      samples = Array.new(3) do
        Benchmark.realtime do
          _, err, status = Open3.capture3(binary, *command, "--isolated", "--cache", "false", "table.rb", chdir: dir)
          abort "#{command} failed: #{status} #{err}" unless status.exitstatus == 1
        end
      end
      median = samples.sort[1]
      puts format("%s %d arrays %.3fs", command.join(" "), size, median)
      median
    end
    abort "Superlinear growth in #{command}" if times.last > 9 * times.first
  end
end
