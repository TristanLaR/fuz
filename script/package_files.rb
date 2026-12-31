# frozen_string_literal: true

# Package identity and contents, shared by the packager and release bundle.
require "open3"
require "rubygems/package"

ROOT = File.expand_path("..", __dir__)
GEM_ONLY = %w[exe/fuz lib/rubygems_plugin.rb].freeze

def capture(*cmd)
  output, status = Open3.capture2(*cmd)
  abort "#{cmd.first} failed" unless status.success?
  output.strip
end

def platform_for(binary)
  case capture("file", "-b", binary)
  # Linux and macOS versions of file order these words differently.
  when /\AMach-O 64-bit (?:executable arm64|arm64 executable)/ then "arm64-darwin"
  when /\AELF 64-bit .* x86-64,.*interpreter \S*\/ld-linux-x86-64\.so\.2/ then "x86_64-linux-gnu"
  when /\AELF 64-bit .* ARM aarch64,.*interpreter \S*\/ld-linux-aarch64\.so\.1/ then "aarch64-linux-gnu"
  else abort "Unrecognized or unsupported Fuz executable platform"
  end
end

def release_spec
  spec = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")) or abort "Invalid Fuz gemspec"
  # Alpha is the development stage. A numeric version makes plain gem install
  # eligible to resolve this release without an explicit prerelease opt-in.
  abort "Expected an MIT-licensed Fuz release for RubyGems.org" unless spec.name == "fuz" &&
    !spec.version.prerelease? && spec.licenses == ["MIT"] &&
    spec.metadata["allowed_push_host"] == "https://rubygems.org"
  manifest = File.read(File.join(ROOT, "package.blood"))
  abort "Blood and gem versions differ" unless manifest[/^\s*version:\s*"([^"]+)"/, 1] == spec.version.to_s
  spec
end

def package_files(spec, binary)
  spec.files.to_h do |path|
    [path, File.binread(path == "libexec/fuz" ? binary : File.join(ROOT, path))]
  end
end

def standalone_files(files)
  standalone = files.reject { |path, _| GEM_ONLY.include?(path) }
  standalone["fuz"] = standalone.delete("libexec/fuz")
  standalone
end

def verify_files(dir, expected)
  paths = Dir.chdir(dir) { Dir.glob("**/*", File::FNM_DOTMATCH).reject { |name| File.directory?(name) } }
  abort "Package contents changed" unless paths.sort == expected.keys.sort
  expected.each do |name, data|
    path = File.join(dir, name)
    abort "Package changed #{name}" if File.symlink?(path) || File.binread(path) != data
  end
end

# Extract both packages into dir, compare every byte and return the executable.
def verify_packages(dir, spec, files, archive, gem_path)
  system("tar", "-xzf", archive, "-C", dir, exception: true)
  extracted = File.join(dir, spec.full_name)
  verify_files(extracted, standalone_files(files))
  exe = File.join(extracted, "fuz")
  abort "Archive lost the executable bit" unless File.executable?(exe)

  gem = Gem::Package.new(gem_path)
  gem.verify
  abort "Incorrect gem identity" unless gem.spec.full_name == spec.full_name &&
    gem.spec.licenses == spec.licenses && gem.spec.metadata == spec.metadata
  unpacked = File.join(dir, "unpacked")
  gem.extract_files(unpacked)
  verify_files(unpacked, files)
  %w[libexec/fuz exe/fuz].each do |command|
    abort "Gem lost the executable bit for #{command}" unless File.executable?(File.join(unpacked, command))
  end
  exe
end
