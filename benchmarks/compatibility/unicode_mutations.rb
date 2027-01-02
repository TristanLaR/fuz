# frozen_string_literal: true

# Run after script/parity, or pass directories of upstream fixtures explicitly.
# Mutations can be invalid Ruby. Only a crash or signal is a failure.
require "tmpdir"
require "open3"

binary = File.expand_path(ENV.fetch("FUZ_BIN", "../../fuz"), __dir__)
roots = if ARGV.empty?
          Dir.glob(File.join(__dir__, "{,plugins/}probes/.generated/{,specs/}fixtures"))
        else
          ARGV
        end
files = roots.flat_map { |dir| Dir.glob(File.join(dir, "**", "*.rb")) }.uniq.sort
abort "No Ruby examples found. Run script/parity first." if files.empty?

# Confirm the flags work before accepting syntax errors from mutated files.
Dir.mktmpdir("fuz-unicode-smoke-") do |dir|
  File.write(File.join(dir, "sample.rb"), "puts 1\n")
  _, error, status = Open3.capture3(binary, "rubocop", "--enable-all-cops", "--no-cache", "sample.rb", chdir: dir)
  abort "Could not lint a plain Ruby file (#{status}) #{error}" unless [0, 1].include?(status.exitstatus)
end

def inspect_batch(binary, dir, paths, origins)
  [[], ["-A"]].each do |mode|
    _, error, status = Open3.capture3(binary, "rubocop", "--enable-all-cops", "--no-cache", *mode, *paths, chdir: dir)
    next if [0, 1, 2].include?(status.exitstatus)

    if paths.size > 1
      paths.each_slice((paths.size + 1) / 2) { |part| inspect_batch(binary, dir, part, origins) }
    end
    abort "#{status} #{mode.join} in #{paths.map { |path| origins.fetch(path) }.join(', ')}\n#{error}"
  end
end

count = 0
files.each_slice(128) do |batch|
  Dir.mktmpdir("fuz-unicode-") do |dir|
    File.write(File.join(dir, ".rubocop.yml"), "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: enable\n")
    origins = {}
    batch.each do |file|
      source = File.read(file, encoding: "UTF-8")
      next unless source.valid_encoding?

      [0, source.length / 2, source.rstrip.length].uniq.each_with_index do |offset, i|
        path = "sample_#{count}.rb"
        origins[path] = "#{file} at character #{offset}"
        File.write(File.join(dir, path), source.dup.insert(offset, %w[é 設 💎][i]))
        count += 1
      end
    end
    inspect_batch(binary, dir, origins.keys, origins) unless origins.empty?
  end
end
abort "No UTF-8 examples" if count.zero?
puts "Checked #{count} mutations with and without autocorrection."
