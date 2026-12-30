# frozen_string_literal: true

# Maintainer tool. Build both offline packages from one native executable.
require "digest"
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"
require "zlib"

ROOT = File.expand_path("..", __dir__)

def capture(*cmd)
  output, status = Open3.capture2(*cmd)
  abort "#{cmd.first} failed" unless status.success?
  output.strip
end

def platform_for(binary)
  case capture("file", "-b", binary)
  when /\AMach-O 64-bit executable arm64/ then "arm64-darwin"
  when /\AELF 64-bit .* x86-64,.*interpreter \S*\/ld-linux-x86-64\.so\.2/ then "x86_64-linux-gnu"
  when /\AELF 64-bit .* ARM aarch64,.*interpreter \S*\/ld-linux-aarch64\.so\.1/ then "aarch64-linux-gnu"
  else abort "Unrecognized or unsupported Fuz executable platform"
  end
end

def write_archive(path, name, files)
  Zlib::GzipWriter.open(path) do |gzip|
    gzip.mtime = 0
    Gem::Package::TarWriter.new(gzip) do |tar|
      tar.mkdir(name, 0o755)
      files.keys.map { |base| File.dirname(base) }.uniq.sort.each do |dir|
        tar.mkdir("#{name}/#{dir}", 0o755) unless dir == "."
      end
      files.each do |base, data|
        mode = base == "fuz" ? 0o755 : 0o644
        tar.add_file_simple("#{name}/#{base}", mode, data.bytesize) { |io| io.write(data) }
      end
    end
  end
end

def build_gem(dir, spec, files)
  stage = File.join(dir, "stage")
  Dir.mkdir(stage)
  Dir.chdir(stage) do
    files.each do |base, data|
      dest = base == "fuz" ? "libexec/fuz" : base
      FileUtils.mkdir_p(File.dirname(dest))
      File.binwrite(dest, data)
      File.chmod(base == "fuz" ? 0o755 : 0o644, dest)
    end
    Gem::Package.build(spec, false, true, File.join(dir, spec.file_name))
  end
end

def verify_files(dir, expected)
  paths = Dir.chdir(dir) { Dir.glob("**/*", File::FNM_DOTMATCH).reject { |name| File.directory?(name) } }
  abort "Package contents changed" unless paths.sort == expected.keys.sort
  expected.each do |name, data|
    path = File.join(dir, name)
    abort "Package changed #{name}" if File.symlink?(path) || File.binread(path) != data
  end
end

def verify_packages(dir, spec, files, archive)
  system("tar", "-xzf", archive, "-C", dir, exception: true)
  extracted = File.join(dir, spec.full_name)
  verify_files(extracted, files)
  exe = File.join(extracted, "fuz")
  abort "Archive lost the executable bit" unless File.executable?(exe)
  system("codesign", "--verify", "--strict", exe, exception: true) if spec.platform.os == "darwin"

  gem = Gem::Package.new(File.join(dir, spec.file_name))
  gem.verify
  abort "Incorrect gem identity" unless gem.spec.full_name == spec.full_name
  unpacked = File.join(dir, "unpacked")
  gem.extract_files(unpacked)
  verify_files(unpacked, files.transform_keys { |name| name == "fuz" ? "libexec/fuz" : name })
  abort "Gem lost the executable bit" unless File.executable?(File.join(unpacked, "libexec/fuz"))

  # Both artifacts carry identical bytes. Run the native smoke test once.
  system({ "FUZ_BIN" => exe }, RbConfig.ruby, File.join(ROOT, "tests/standalone.rb"), exception: true)
end

def save_packages(out, artifacts)
  paths = artifacts.flat_map do |path|
    checksum = "#{path}.sha256"
    File.write(checksum, "#{Digest::SHA256.file(path).hexdigest}  #{File.basename(path)}\n")
    [path, checksum]
  end
  # Detect collisions across the entire set before putting anything in place.
  pending = {}
  paths.each do |path|
    target = File.join(out, File.basename(path))
    if File.symlink?(target) || File.exist?(target)
      abort "Refusing to replace #{target}" if File.symlink?(target) ||
        !File.file?(target) || !FileUtils.compare_file(path, target)
    else
      pending[target] = path
    end
  end
  pending.each { |target, path| File.link(path, target) }
  paths.each { |path| puts File.join(out, File.basename(path)) }
end

abort "Usage: ruby script/package_alpha.rb [OUTPUT_DIR]" if ARGV.size > 1
binary = File.realpath(ENV.fetch("FUZ_BIN", File.join(ROOT, "fuz")))
out = File.expand_path(ARGV.first || File.join(ROOT, "dist"))
spec = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")) or abort "Invalid Fuz gemspec"
spec.platform = platform_for(binary)
abort "Expected a private prerelease" unless spec.version.prerelease? &&
  spec.metadata["allowed_push_host"] == "https://private.invalid"
unless capture(binary, "--version") == "fuz #{spec.version.release}"
  abort "Fuz executable does not match the gem release"
end

ENV["SOURCE_DATE_EPOCH"] = spec.date.to_i.to_s
files = spec.files.to_h do |path|
  if path == "libexec/fuz"
    ["fuz", File.binread(binary)]
  else
    [path, File.binread(File.join(ROOT, path))]
  end
end
FileUtils.mkdir_p(out)
Dir.mktmpdir(".fuz-package-", out) do |dir|
  archive = File.join(dir, "#{spec.full_name}.tar.gz")
  write_archive(archive, spec.full_name, files)
  build_gem(dir, spec, files)
  verify_packages(dir, spec, files, archive)
  save_packages(out, [archive, File.join(dir, spec.file_name)])
end
