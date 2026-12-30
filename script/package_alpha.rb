# frozen_string_literal: true

# Maintainer tool. Only the executable, tester guide and notices ship.
ENV["SOURCE_DATE_EPOCH"] = "0"
require "digest"
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"
require "zlib"

def capture(*cmd)
  output, status = Open3.capture2(*cmd)
  abort "#{cmd.first} failed" unless status.success?
  output.strip
end

root = File.expand_path("..", __dir__)
binary = File.realpath(ENV.fetch("SWEEP_BIN", File.join(root, "sweep")))
abort "Usage: ruby script/package_alpha.rb [OUTPUT_DIR]" if ARGV.size > 1
out = File.expand_path(ARGV.first || File.join(root, "dist"))

# Label the executable itself. A build host can run a different architecture
# under emulation. Smoke test the bytes extracted from the finished archive.
platform = case capture("file", "-b", binary)
           when /\AMach-O 64-bit executable arm64/ then "macos-arm64"
           when /\AELF 64-bit .* x86-64,/ then "linux-x86_64"
           when /\AELF 64-bit .* ARM aarch64,/ then "linux-arm64"
           else abort "Unrecognized executable platform"
           end
version = capture(binary, "--version")[/\Asweep (\d+\.\d+\.\d+)\z/, 1] or abort "Unexpected Sweep version"
files = { "sweep" => File.binread(binary) }
%w[ALPHA.md RUBOCOP-LICENSE.txt RUBOCOP-PLUGIN-LICENSES.txt].each do |name|
  files[name] = File.binread(File.join(root, name))
end
build = Digest::SHA256.hexdigest(files.values.map { |data| Digest::SHA256.digest(data) }.join)[0, 12]
name = "sweep-#{version}-alpha-#{platform}-#{build}"
archive = "#{name}.tar.gz"

Dir.mktmpdir("sweep-package-") do |dir|
  path = File.join(dir, archive)
  Zlib::GzipWriter.open(path) do |gzip|
    gzip.mtime = 0
    Gem::Package::TarWriter.new(gzip) do |tar|
      tar.mkdir(name, 0o755)
      files.each do |base, data|
        mode = base == "sweep" ? 0o755 : 0o644
        tar.add_file_simple("#{name}/#{base}", mode, data.bytesize) { |io| io.write(data) }
      end
    end
  end

  system("tar", "-xzf", path, "-C", dir, exception: true)
  extracted = File.join(dir, name)
  abort "Archive contents changed" unless Dir.children(extracted).sort == files.keys.sort
  files.each do |base, data|
    abort "Archive changed #{base}" unless File.binread(File.join(extracted, base)) == data
  end
  exe = File.join(extracted, "sweep")
  system("codesign", "--verify", "--strict", exe, exception: true) if platform == "macos-arm64"
  system({ "SWEEP_BIN" => exe }, RbConfig.ruby, File.join(root, "tests/standalone.rb"), exception: true)

  checksum = "#{Digest::SHA256.file(path).hexdigest}  #{archive}\n"
  File.write("#{path}.sha256", checksum)
  FileUtils.mkdir_p(out)
  [path, "#{path}.sha256"].each do |source|
    target = File.join(out, File.basename(source))
    if File.exist?(target) || File.symlink?(target)
      abort "Refusing to replace #{target}" unless File.file?(target) && FileUtils.compare_file(source, target)
    else
      FileUtils.cp(source, target)
    end
    puts target
  end
end
