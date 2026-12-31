# frozen_string_literal: true

# Maintainer tool. Build both offline packages from one native executable.
require "digest"
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"
require "zlib"

ROOT = File.expand_path("..", __dir__)
GEM_ONLY = %w[exe/fuz lib/rubygems_plugin.rb].freeze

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

# A packaging-only revision can reuse a trusted, previously tested gem
# across hosts. Only the engine carries over. All notices, installer files
# and metadata come from the current checkout.
def reuse_binary(package, spec, dir)
  path = File.realpath(package)
  digest = Digest::SHA256.file(path).hexdigest
  abort "Incorrect source gem checksum" unless File.binread("#{path}.sha256") == "#{digest}  #{File.basename(path)}\n"
  gem = Gem::Package.new(path)
  gem.verify
  source = gem.spec
  abort "Expected an earlier Fuz alpha of the same engine" unless source.name == spec.name &&
    source.file_name == File.basename(path) && source.version < spec.version &&
    source.version.to_s.start_with?("#{spec.version}.alpha.") && source.files.include?("libexec/fuz")

  gem.extract_files(dir, "libexec/fuz")
  binary = File.join(dir, "libexec/fuz")
  abort "Invalid source binary" unless File.file?(binary) && !File.symlink?(binary) &&
    File.executable?(binary) && platform_for(binary) == source.platform.to_s
  binary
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
    files.each do |dest, data|
      FileUtils.mkdir_p(File.dirname(dest))
      File.binwrite(dest, data)
      File.chmod(%w[libexec/fuz exe/fuz].include?(dest) ? 0o755 : 0o644, dest)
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

def verify_packages(dir, spec, files, archive, standalone, reuse:)
  system("tar", "-xzf", archive, "-C", dir, exception: true)
  extracted = File.join(dir, spec.full_name)
  verify_files(extracted, standalone)
  exe = File.join(extracted, "fuz")
  abort "Archive lost the executable bit" unless File.executable?(exe)
  system("codesign", "--verify", "--strict", exe, exception: true) if spec.platform.os == "darwin" && !reuse

  gem = Gem::Package.new(File.join(dir, spec.file_name))
  gem.verify
  abort "Incorrect gem identity" unless gem.spec.full_name == spec.full_name &&
    gem.spec.licenses == spec.licenses && gem.spec.metadata == spec.metadata
  unpacked = File.join(dir, "unpacked")
  gem.extract_files(unpacked)
  verify_files(unpacked, files)
  %w[libexec/fuz exe/fuz].each do |command|
    abort "Gem lost the executable bit for #{command}" unless File.executable?(File.join(unpacked, command))
  end

  # The byte-for-byte comparison above covers previously tested binaries.
  return if reuse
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

usage = "Usage: ruby script/package_alpha.rb [--from-gem PREVIOUS.gem] [OUTPUT_DIR]"
if ARGV.first == "--from-gem"
  ARGV.shift
  source = ARGV.shift
  abort usage unless source&.end_with?(".gem")
end
abort usage if ARGV.size > 1 || ARGV.first&.start_with?("-")
abort "Choose --from-gem or FUZ_BIN" if source && ENV.key?("FUZ_BIN")
out = File.expand_path(ARGV.first || File.join(ROOT, "dist"))
spec = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")) or abort "Invalid Fuz gemspec"
# Alpha is the development stage. A numeric version makes plain gem install
# eligible to resolve this release without an explicit prerelease opt-in.
abort "Expected an MIT-licensed Fuz release for RubyGems.org" unless spec.name == "fuz" &&
  !spec.version.prerelease? && spec.licenses == ["MIT"] &&
  spec.metadata["allowed_push_host"] == "https://rubygems.org"
manifest = File.read(File.join(ROOT, "package.blood"))
abort "Blood and gem versions differ" unless manifest[/^\s*version:\s*"([^"]+)"/, 1] == spec.version.to_s

%w[ALPHA.md RELEASE_NOTES.md].each do |name|
  title = File.open(File.join(ROOT, name), &:gets)
  prefix = name == "ALPHA.md" ? "Install Fuz" : "Fuz"
  abort "Update the version in #{name} for #{spec.version}" unless title&.strip == "# #{prefix} #{spec.version} (alpha)"
end

ENV["SOURCE_DATE_EPOCH"] = spec.date.to_i.to_s
FileUtils.mkdir_p(out)
Dir.mktmpdir(".fuz-package-", out) do |dir|
  if source
    binary = reuse_binary(source, spec, File.join(dir, "source"))
  else
    binary = File.realpath(ENV.fetch("FUZ_BIN", File.join(ROOT, "fuz")))
    abort "Fuz executable does not match the gem release" unless capture(binary, "--version") == "fuz #{spec.version}"
  end
  platform = platform_for(binary)
  spec.platform = platform
  abort "Update RubyGems to package #{platform} without changing its name" unless spec.platform.to_s == platform
  files = spec.files.to_h do |path|
    [path, File.binread(path == "libexec/fuz" ? binary : File.join(ROOT, path))]
  end
  standalone = files.reject { |path, _| GEM_ONLY.include?(path) }
  standalone["fuz"] = standalone.delete("libexec/fuz")
  archive = File.join(dir, "#{spec.full_name}.tar.gz")
  write_archive(archive, spec.full_name, standalone)
  build_gem(dir, spec, files)
  verify_packages(dir, spec, files, archive, standalone, reuse: !source.nil?)
  save_packages(out, [archive, File.join(dir, spec.file_name)])
end
