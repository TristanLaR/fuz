# frozen_string_literal: true

require "fileutils"
require "digest"
require "json"
require "rubygems/package"
require "zlib"
require_relative "gitlab_project"

module RepositorySources
  PINS = JSON.parse(File.read(File.join(__dir__, "repository_sources.json"))).freeze
  LARGE = {
    "mastodon" => PINS.fetch("mastodon"),
    "gitlab" => {
      "repository" => "gitlabhq/gitlabhq", "commit" => GitLabProject::COMMIT,
      "directory" => "app", "files" => GitLabProject::FILES,
      "source_sha256" => "dfaab1baa05f2c53c0fb76944d5e4853143bfc0125ab33f943b41c1bea3f581e"
    }.freeze
  }.freeze
  SAMPLE_SIZE = 1_000
  SAMPLE_SHA256 = "82f867b942b08b68e176c04224b028d21afc8136a0be728b19501817161129de"
  module_function

  # Sample by path alone, independent of source length, diagnostics or timing.
  # The edit probe in the cache benchmark is intentionally absent here.
  def sample_libraries(sources, dir, size: SAMPLE_SIZE)
    raise "Expected an empty destination" unless Dir.empty?(dir)

    files = sources.flat_map do |name, root|
      Dir.glob("lib/**/*.rb", base: root).map { |path| ["#{name}/#{path}", File.join(root, path)] }
    end
    raise "Not enough Ruby files for the sample" if files.length < size

    files.sort_by { |path, _| Digest::SHA256.hexdigest(path) }.first(size).map do |path, source|
      dest = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(dest))
      FileUtils.cp(source, dest)
      path
    end.sort
  end

  def validate(path)
    parts = path.split("/", -1)
    if path.empty? || !path.valid_encoding? || path.match?(/[\\:\x00-\x1f\x7f]/) ||
       parts.any? { |part| part.empty? || part == "." || part == ".." }
      raise "Unsafe repository path #{path.inspect}"
    end
  end

  # Git uses a per-entry PAX path when a name exceeds the tar header limits.
  def pax_path(data)
    path = nil
    until data.empty?
      length = Integer(data.partition(" ").first, 10)
      raise "Invalid PAX record" unless length.between?(3, data.bytesize) && data.getbyte(length - 1) == 10

      record = data.slice!(0, length).partition(" ").last.chomp("\n")
      path = record.delete_prefix("path=").force_encoding("UTF-8") if record.start_with?("path=")
    end
    path
  end

  def extract(archive, dir, prefix:)
    validate(prefix)
    raise "Expected an empty destination" unless Dir.empty?(dir)

    paths = []
    root = extended = nil
    Zlib::GzipReader.open(archive) do |gzip|
      Gem::Package::TarReader.new(gzip).each do |entry|
        if entry.header.typeflag == "x"
          extended = pax_path(entry.read)
          next
        end
        name = extended || entry.full_name
        extended = nil
        next unless entry.file?

        validate(name)
        top, path = name.split("/", 2)
        root ||= top
        raise "Expected one archive root" unless top == root && path
        next unless path.start_with?("#{prefix}/") && path.end_with?(".rb")

        target = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(target))
        # ScriptPermission inspects the executable bit. Discard all other
        # archive permissions and never execute the extracted files.
        mode = (entry.header.mode & 0o111).zero? ? 0o600 : 0o700
        File.open(target, "wbx", mode) { |file| IO.copy_stream(entry, file) }
        paths << path
      rescue Errno::EEXIST
        raise "Duplicate repository path #{path.inspect}"
      end
    end
    raise "No Ruby sources under #{prefix}" if paths.empty?

    paths.sort
  end

  def source_digest(dir, paths)
    entries = paths.map do |path|
      file = File.join(dir, path)
      [path, Digest::SHA256.file(file).hexdigest, (File.stat(file).mode & 0o111).positive?]
    end
    Digest::SHA256.hexdigest(JSON.generate(entries))
  end

  def install(archives, name, dir, pins: PINS)
    pin = pins.fetch(name)
    paths = extract(File.join(archives, "#{name}.tar.gz"), dir, prefix: pin.fetch("directory"))
    unless paths.length == pin.fetch("files") && source_digest(dir, paths) == pin.fetch("source_sha256")
      raise "Unexpected sources for #{name} at #{pin.fetch('commit')}"
    end
    paths
  end
end

if $PROGRAM_NAME == __FILE__
  pins = ARGV.delete("--large") ? RepositorySources::LARGE : RepositorySources::PINS
  abort "Usage: ruby repository_sources.rb [--large] ARCHIVE_DIR" unless ARGV.size == 1

  dir = ARGV.first
  FileUtils.mkdir_p(dir)
  pins.each do |name, pin|
    path = File.join(dir, "#{name}.tar.gz")
    next if File.file?(path)

    url = "https://codeload.github.com/#{pin.fetch('repository')}/tar.gz/#{pin.fetch('commit')}"
    warn "Fetching #{url}"
    File.open(path, "wbx") do |file|
      system("curl", "-fsS", "--retry", "2", url, out: file, exception: true)
    rescue StandardError
      File.delete(path)
      raise
    end
  end
end
