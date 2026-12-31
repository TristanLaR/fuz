# frozen_string_literal: true

# Exercise release assembly in a temporary checkout. The executables are only
# headers, so both platforms can be packaged on either host without a build.
require "digest"
require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "rubygems/package"
require "tmpdir"

class ReleaseBundleTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  VERSION = Gem::Specification.load(File.join(ROOT, "fuz.gemspec")).version.to_s
  MAC = "arm64-darwin"
  LINUX = "x86_64-linux-gnu"
  PLATFORMS = [MAC, LINUX].freeze

  # Packaging is the slow part, so build one good set and copy it for each test.
  def self.template
    @template ||= Dir.mktmpdir("fuz-release-").tap do |dir|
      Minitest.after_run { FileUtils.remove_entry(dir) }
      yield File.realpath(dir)
    end
  end

  def setup
    template = self.class.template { |dir| build_template(dir) }
    @tmp = File.realpath(Dir.mktmpdir("fuz-release-"))
    FileUtils.cp_r("#{template}/.", @tmp)
    @repo = File.join(@tmp, "repo")
    @out = File.join(@tmp, "out/bundle")
    @dirs = PLATFORMS.to_h { |platform| [platform, File.join(@tmp, platform)] }
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def test_bundle_is_complete_and_independent_of_job_order
    assert_bundle
    packages = PLATFORMS.flat_map { |platform| names(platform) }
    assert_equal (packages + packages.map { |name| "#{name}.sha256" } + ["SHA256SUMS"]).sort, Dir.children(@out).sort
    sums = File.binread(File.join(@out, "SHA256SUMS"))
    assert_equal packages.sort.map { |name| "#{sha(File.join(@out, name))}  #{name}\n" }.join, sums

    @out = File.join(@tmp, "reversed")
    assert_bundle(@dirs.values.reverse)
    assert_equal sums, File.binread(File.join(@out, "SHA256SUMS"))
  end

  def test_existing_output_is_kept
    FileUtils.mkdir_p(@out)
    refute_bundle "Refusing to replace"
  end

  def test_every_file_is_required
    files = @dirs.flat_map { |_, dir| Dir.children(dir).map { |name| File.join(dir, name) } }
    assert_equal 10, files.size
    files.each do |path|
      File.rename(path, "#{@tmp}/held")
      refute_bundle(path.end_with?(".build.json") ? "Expected one build record" : "Missing from")
      File.rename("#{@tmp}/held", path)
    end
    assert_bundle
  end

  def test_duplicated_platform
    copy = File.join(@tmp, "copy")
    FileUtils.cp_r(@dirs[MAC], copy)
    refute_bundle "Expected one build each", [@dirs[MAC], copy]
  end

  def test_extra_package
    FileUtils.cp(File.join(@dirs[MAC], names(MAC).first), File.join(@dirs[LINUX], "copy.gem"))
    refute_bundle "Unexpected in"
  end

  def test_linked_package
    path = File.join(@dirs[LINUX], names(LINUX).first)
    File.rename(path, "#{@tmp}/held")
    File.symlink("#{@tmp}/held", path)
    refute_bundle "Not a regular file"
  end

  def test_build_from_an_earlier_commit
    File.write(File.join(@repo, "later.txt"), "later\n")
    commit("Later")
    @dirs[MAC] = package(MAC)
    refute_bundle "has source_sha"
  end

  def test_build_from_another_run
    @dirs[LINUX] = package(LINUX, run: "2")
    refute_bundle "has workflow_run"
  end

  def test_build_of_another_version
    edit_record(LINUX) { |record| record["version"] = "0.0.1" }
    refute_bundle "has version"
  end

  def test_unsupported_platform
    edit_record(LINUX) { |record| record["platform"] = "aarch64-linux-gnu" }
    refute_bundle "Unexpected platform"
  end

  def test_invalid_record
    File.write(Dir.glob("#{@dirs[MAC]}/*.build.json").first, "{")
    refute_bundle "Invalid build record"
  end

  def test_corrupt_package
    File.open(File.join(@dirs[MAC], names(MAC).last), "ab") { |file| file.write("x") }
    refute_bundle "Incorrect checksum"
  end

  def test_corrupt_sidecar
    File.write(File.join(@dirs[MAC], "#{names(MAC).first}.sha256"), "#{'0' * 64}  #{names(MAC).first}\n")
    refute_bundle "Incorrect checksum"
  end

  # A valid sidecar is not enough if the package was replaced after recording.
  def test_replaced_package
    other = package(LINUX, note: "different build")
    names(LINUX).flat_map { |name| [name, "#{name}.sha256"] }.each do |name|
      FileUtils.cp(File.join(other, name), @dirs[LINUX])
    end
    refute_bundle "Packages differ from"
  end

  # Records can be wrong too. The gem and archive must hold the same executable.
  def test_gem_and_archive_from_different_builds
    other = package(LINUX, note: "different build")
    archive = names(LINUX).last
    [archive, "#{archive}.sha256"].each { |name| FileUtils.cp(File.join(other, name), @dirs[LINUX]) }
    edit_record(LINUX) { |record| record["packages"][archive] = sha(File.join(other, archive)) }
    refute_bundle "Package changed fuz"
  end

  def test_packaged_text_must_match_the_commit
    File.write(File.join(@repo, "LICENSE"), "changed\n")
    commit("Change a packaged file")
    PLATFORMS.each { |platform| edit_record(platform) { |record| record["source_sha"] = head } }
    refute_bundle "Package changed LICENSE"
  end

  def test_modified_checkout_cannot_be_recorded_or_bundled
    File.write(File.join(@repo, "untracked.txt"), "local\n")
    refute_bundle "Source differs from the commit"
    FileUtils.rm(Dir.glob("#{@dirs[MAC]}/*.build.json"))
    output, status = release("record", @dirs[MAC])
    refute status.success?
    assert_includes output, "Source differs from the commit"
  end

  def test_workflow_run_is_required
    output, status = release("bundle", @out, *@dirs.values, run: nil)
    refute status.success?
    assert_includes output, "Set GITHUB_RUN_ID"
  end

  private

  def build_template(dir)
    @tmp = dir
    @repo = File.join(dir, "repo")
    spec = Gem::Specification.load(File.join(ROOT, "fuz.gemspec"))
    paths = spec.files - ["libexec/fuz"] + Dir.chdir(ROOT) { Dir.glob("script/*") } + %w[fuz.gemspec package.blood]
    paths.each do |path|
      FileUtils.mkdir_p(File.dirname(File.join(@repo, path)))
      FileUtils.cp(File.join(ROOT, path), File.join(@repo, path))
    end
    git("init", "--quiet")
    commit("Release")
    PLATFORMS.each { |platform| File.rename(package(platform), File.join(dir, platform)) }
  end

  def names(platform)
    %w[gem tar.gz].map { |type| "fuz-#{VERSION}-#{platform}.#{type}" }
  end

  def sha(path)
    Digest::SHA256.file(path).hexdigest
  end

  def execute(*command, env: {})
    output, status = Open3.capture2e(env, *command, chdir: @repo)
    assert status.success?, output
    output
  end

  def git(*args)
    execute("git", "-c", "user.name=Fuz", "-c", "user.email=fuz@example.invalid",
            "-c", "commit.gpgsign=false", "-c", "core.autocrlf=false", *args)
  end

  def commit(message)
    git("add", "--all", "--force")
    git("commit", "--quiet", "--no-verify", "-m", message)
  end

  def head
    git("rev-parse", "HEAD").strip
  end

  def release(*args, run: "1")
    Open3.capture2e({ "GITHUB_RUN_ID" => run }, RbConfig.ruby, "script/release_bundle.rb", *args, chdir: @repo)
  end

  def assert_bundle(dirs = @dirs.values)
    output, status = release("bundle", @out, *dirs)
    assert status.success?, output
    assert_includes output, head
  end

  def refute_bundle(message, dirs = @dirs.values)
    before = File.directory?(@out)
    output, status = release("bundle", @out, *dirs)
    refute status.success?, "Accepted an invalid bundle"
    assert_includes output, message
    assert_equal before, File.exist?(@out)
  end

  def edit_record(platform)
    path = Dir.glob("#{@dirs[platform]}/*.build.json").first
    record = JSON.parse(File.read(path))
    yield record
    File.write(path, JSON.generate(record))
  end

  # The packager accepts an earlier alpha gem without running its executable.
  def package(platform, run: "1", note: "")
    dir = Dir.mktmpdir("packages-", @tmp)
    source = Dir.mktmpdir("source-", @tmp)
    Dir.chdir(source) do
      FileUtils.mkdir_p("libexec")
      File.binwrite("libexec/fuz", executable(platform) + note)
      File.chmod(0o755, "libexec/fuz")
      spec = Gem::Specification.new do |s|
        s.name = "fuz"
        s.version = "#{VERSION}.alpha.1"
        s.platform = platform
        s.summary = s.description = "Release bundle fixture"
        s.authors = ["Fuz"]
        s.files = ["libexec/fuz"]
      end
      capture_io { Gem::Package.build(spec, true) }
      File.write("#{spec.file_name}.sha256", "#{sha(spec.file_name)}  #{spec.file_name}\n")
      execute(RbConfig.ruby, "script/package_alpha.rb", "--from-gem", File.join(source, spec.file_name), dir,
              env: { "FUZ_BIN" => nil })
    end
    output, status = release("record", dir, run: run)
    assert status.success?, output
    dir
  end

  def executable(platform)
    if platform == MAC
      # 64-bit Mach-O, arm64, executable, no load commands.
      return [0xfeedfacf, 0x0100000c, 0, 2, 0, 0, 0, 0].pack("L<8")
    end

    interpreter = "/lib64/ld-linux-x86-64.so.2\0"
    offset = 64 + 56
    header = ["\x7FELF".b, 2, 1, 1, 0].pack("a4C4x8") +
             [2, 62, 1, 0, 64, 0, 0, 64, 56, 1, 0, 0, 0].pack("S<2L<Q<3L<S<6")
    segment = [3, 4, offset, 0, 0, interpreter.bytesize, interpreter.bytesize, 1].pack("L<2Q<6")
    header + segment + interpreter
  end
end
