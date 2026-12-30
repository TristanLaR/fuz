# frozen_string_literal: true

require "digest"
require "fileutils"

# Measure the unmodified Ruby application tree. Only regular Ruby files go
# into the temporary project. Never load the application's own configuration.
class GitLabProject
  COMMIT = "d7b9a6176ab4e279465ba3ee09922cde2b74de47"
  FILES = 6_882
  MANIFEST = "7eefb2ae25e96d7ca595676d3660365051e0928936c71525417457122a3a1b19"
  EDIT_PATH = "app/models/user.rb"

  def self.install(dir, app: ENV.fetch("GITLAB_APP"))
    count, digest = copy_sources(dir, app)
    unless count == FILES && digest == MANIFEST
      raise "Wrong GitLab app/ tree (#{count} files, #{digest}). Use gitlabhq/gitlabhq at #{COMMIT}."
    end

    new(dir)
  end

  def self.copy_sources(dir, app)
    app = File.realpath(app)
    entries = Dir.glob("**/*.rb", File::FNM_DOTMATCH, base: app).select do |path|
      File.lstat(File.join(app, path)).file?
    end
    digest = Digest::SHA256.new
    # Match the external corpus manifest's component order and path prefix.
    entries.sort_by { |path| path.split("/") }.each do |path|
      raw = File.binread(File.join(app, path))
      digest << "src/app/#{path}\0" << Digest::SHA256.digest(raw)
      target = File.join(dir, "app", path)
      FileUtils.mkdir_p(File.dirname(target))
      File.open(target, "wbx") { |io| io.write(raw) }
    end
    [entries.length, digest.hexdigest]
  end

  def initialize(dir)
    @file = File.join(dir, EDIT_PATH)
    @original = File.binread(@file)
    raise "Expected a header line" unless @original.include?("\n")
  end

  def edit(revision)
    # Change one location on a real file. Its trailing whitespace diagnostic
    # has a distinct length on each revision, including after the warm-up.
    source = @original.sub("\n") { " " * revision + "\n" }
    File.binwrite(@file, source)
  end

  def metadata
    { repository: "gitlabhq/gitlabhq", commit: COMMIT, manifest_sha256: MANIFEST,
      edit_path: EDIT_PATH, edit: "trailing spaces on the first line", new_cops: "enable" }
  end
end
