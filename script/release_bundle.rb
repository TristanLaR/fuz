# frozen_string_literal: true

# Maintainer tool. Record what each CI job packaged, then accept the packages
# only as one complete set from a single commit and workflow run.
require "digest"
require "fileutils"
require "json"
require "tmpdir"
require_relative "package_files"

PLATFORMS = %w[arm64-darwin x86_64-linux-gnu].freeze
RECORD_SUFFIX = ".build.json"

def source_sha
  changes = capture("git", "-C", ROOT, "status", "--porcelain")
  abort "Source differs from the commit:\n#{changes}" unless changes.empty?
  capture("git", "-C", ROOT, "rev-parse", "HEAD")
end

def workflow_run
  run = ENV.fetch("GITHUB_RUN_ID", "")
  abort "Set GITHUB_RUN_ID to the workflow run" unless run.match?(/\A[1-9]\d*\z/)
  run
end

def build_identity(spec)
  { "source_sha" => source_sha, "workflow_run" => workflow_run, "version" => spec.version.to_s }
end

def package_names(spec, platform)
  %w[gem tar.gz].map { |type| "#{spec.name}-#{spec.version}-#{platform}.#{type}" }
end

def check_names(dir, expected)
  actual = Dir.children(dir)
  missing = expected - actual
  extra = actual - expected
  abort "Missing from #{dir}: #{missing.sort.join(', ')}" if missing.any?
  abort "Unexpected in #{dir}: #{extra.sort.join(', ')}" if extra.any?
  expected.each do |name|
    path = File.join(dir, name)
    abort "Not a regular file: #{path}" if File.symlink?(path) || !File.file?(path)
  end
end

# Recompute each digest instead of trusting the sidecar.
def package_digests(dir, names)
  names.to_h do |name|
    digest = Digest::SHA256.file(File.join(dir, name)).hexdigest
    abort "Incorrect checksum for #{name}" unless File.binread(File.join(dir, "#{name}.sha256")) == "#{digest}  #{name}\n"
    [name, digest]
  end
end

def record(dir)
  spec = release_spec
  platforms = PLATFORMS.select { |platform| File.exist?(File.join(dir, package_names(spec, platform).first)) }
  abort "Expected one platform's gem in #{dir}" unless platforms.size == 1
  platform = platforms.first
  names = package_names(spec, platform)
  check_names(dir, names.flat_map { |name| [name, "#{name}.sha256"] })
  contents = build_identity(spec).merge("platform" => platform, "packages" => package_digests(dir, names))
  path = File.join(dir, "#{spec.name}-#{spec.version}-#{platform}#{RECORD_SUFFIX}")
  File.write(path, "#{JSON.pretty_generate(contents)}\n")
  puts path
end

def read_record(dir)
  paths = Dir.children(dir).select { |name| name.end_with?(RECORD_SUFFIX) }
  abort "Expected one build record in #{dir}, found #{paths.size}" unless paths.size == 1
  contents = JSON.parse(File.read(File.join(dir, paths.first)))
  abort "Invalid build record #{paths.first}" unless contents.is_a?(Hash)
  [paths.first, contents]
rescue JSON::ParserError
  abort "Invalid build record #{paths.first}"
end

# Text files must match this checkout, and the executable its gem platform.
def check_contents(dir, spec, platform, names)
  spec = spec.dup
  spec.platform = platform
  gem_path, archive = names.map { |name| File.join(dir, name) }
  Dir.mktmpdir("fuz-bundle-") do |tmp|
    source = File.join(tmp, "source")
    Gem::Package.new(gem_path).extract_files(source, "libexec/fuz")
    binary = File.join(source, "libexec/fuz")
    abort "Missing executable in #{names.first}" unless File.file?(binary) && !File.symlink?(binary)
    abort "Wrong executable platform in #{names.first}" unless platform_for(binary) == platform
    verify_packages(tmp, spec, package_files(spec, binary), archive, gem_path)
  end
end

def check_build(dir, spec, identity)
  record_name, contents = read_record(dir)
  identity.each do |key, expected|
    abort "#{record_name} has #{key} #{contents[key].inspect}, expected #{expected.inspect}" unless contents[key] == expected
  end
  platform = contents["platform"]
  abort "Unexpected platform #{platform.inspect} in #{record_name}" unless PLATFORMS.include?(platform)
  names = package_names(spec, platform)
  check_names(dir, names.flat_map { |name| [name, "#{name}.sha256"] } + ["#{spec.name}-#{spec.version}-#{platform}#{RECORD_SUFFIX}"])
  digests = package_digests(dir, names)
  abort "Packages differ from #{record_name}" unless contents["packages"] == digests
  check_contents(dir, spec, platform, names)
  [platform, digests]
end

def bundle(out, dirs)
  abort "Refusing to replace #{out}" if File.symlink?(out) || File.exist?(out)
  spec = release_spec
  identity = build_identity(spec)
  builds = dirs.map { |dir| [dir, *check_build(dir, spec, identity)] }
  platforms = builds.map { |_, platform, _| platform }.sort
  abort "Expected one build each of #{PLATFORMS.join(' and ')}, got #{platforms.join(', ')}" unless platforms == PLATFORMS

  # Nothing appears at the destination until the entire set has passed.
  FileUtils.mkdir_p(File.dirname(out))
  Dir.mktmpdir(".fuz-bundle-", File.dirname(out)) do |tmp|
    stage = File.join(tmp, "bundle")
    Dir.mkdir(stage)
    sums = builds.flat_map do |dir, _, digests|
      digests.map do |name, digest|
        [name, "#{name}.sha256"].each { |file| FileUtils.cp(File.join(dir, file), stage) }
        "#{digest}  #{name}\n"
      end
    end
    # Sort by filename so the order of the jobs does not matter.
    File.write(File.join(stage, "SHA256SUMS"), sums.sort_by { |line| line.split("  ", 2).last }.join)
    File.rename(stage, out)
  end
  puts "Verified fuz #{spec.version} from #{identity['source_sha']} (workflow run #{identity['workflow_run']})"
  puts File.read(File.join(out, "SHA256SUMS"))
end

command, *paths = ARGV
paths.map! { |path| File.expand_path(path) }
if command == "record" && paths.size == 1
  record(paths.first)
elsif command == "bundle" && paths.size == 3
  bundle(paths.first, paths.drop(1))
else
  abort "Usage: ruby script/release_bundle.rb record PACKAGE_DIR\n" \
        "       ruby script/release_bundle.rb bundle OUTPUT_DIR PACKAGE_DIR PACKAGE_DIR"
end
