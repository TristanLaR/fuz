# frozen_string_literal: true

# Maintainer tool. Build both offline packages from one native executable.
require "digest"
require "fileutils"
require "rubygems/package"
require "tmpdir"
require "zlib"
require_relative "package_files"
require_relative "macos_release"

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

def smoke_test(exe, spec)
  system("codesign", "--verify", "--strict", exe, exception: true) if spec.platform.os == "darwin"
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

usage = "Usage: ruby script/package_alpha.rb [--from-gem PREVIOUS.gem | --notarize IDENTITY PROFILE] [OUTPUT_DIR]"
if ARGV.first == "--notarize"
  ARGV.shift
  identity, profile = ARGV.shift(2)
  abort usage if identity.to_s.empty? || profile.to_s.empty?
elsif ARGV.first == "--from-gem"
  ARGV.shift
  source = ARGV.shift
  abort usage unless source&.end_with?(".gem")
end
abort usage if ARGV.size > 1 || ARGV.first&.start_with?("-")
abort "Choose --from-gem or FUZ_BIN" if source && ENV.key?("FUZ_BIN")
out = File.expand_path(ARGV.first || File.join(ROOT, "dist"))
spec = release_spec

%w[docs/install.md RELEASE_NOTES.md].each do |name|
  title = File.open(File.join(ROOT, name), &:gets)
  prefix = name == "docs/install.md" ? "Install Fuz" : "Fuz"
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
  if identity
    abort "Expected macOS arm64" unless platform == "arm64-darwin" && RUBY_PLATFORM.include?("darwin")
    binary = notarized_copy(binary, dir, identity, profile)
  end
  files = package_files(spec, binary)
  archive = File.join(dir, "#{spec.full_name}.tar.gz")
  write_archive(archive, spec.full_name, standalone_files(files))
  build_gem(dir, spec, files)
  exe = verify_packages(dir, spec, files, archive, File.join(dir, spec.file_name))
  # The byte-for-byte comparison covers previously tested binaries.
  smoke_test(exe, spec) unless source
  save_packages(out, [archive, File.join(dir, spec.file_name)])
end
