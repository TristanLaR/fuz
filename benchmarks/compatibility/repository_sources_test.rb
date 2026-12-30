# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "repository_sources"

class RepositorySourcesTest < Minitest::Test
  def test_library_sample_is_determined_by_paths_alone
    Dir.mktmpdir do |dir|
      sources = %w[a b].to_h do |name|
        root = File.join(dir, name)
        FileUtils.mkdir_p(File.join(root, "lib"))
        %w[x.rb y.rb readme.txt].each { |file| File.write(File.join(root, "lib", file), name) }
        [name, root]
      end
      expected = %w[a/lib/x.rb a/lib/y.rb b/lib/x.rb b/lib/y.rb].sort_by { |p| Digest::SHA256.hexdigest(p) }.first(3).sort
      [sources, sources.to_a.reverse.to_h].each_with_index do |input, index|
        target = File.join(dir, index.to_s)
        Dir.mkdir(target)
        assert_raises(RuntimeError) { RepositorySources.sample_libraries(input, target, size: 5) }
        assert_equal expected, RepositorySources.sample_libraries(input, target, size: 3)
        assert_equal expected, Dir.glob("**/*", base: target).select { |p| File.file?(File.join(target, p)) }
        File.write(File.join(sources.fetch("a"), "lib/x.rb"), "different content")
      end
    end
  end

  def fixture(*names, prefix: "app", pax: nil, mode: 0o644, configs: {})
    Dir.mktmpdir do |tmp|
      archive = File.join(tmp, "repo.tar.gz")
      dir = File.join(tmp, "out")
      Dir.mkdir(dir)
      Zlib::GzipWriter.open(archive) do |gzip|
        Gem::Package::TarWriter.new(gzip) do |tar|
          tar.mkdir("repo/", 0o755)
          tar.add_symlink("repo/app/link.rb", "../../outside", 0o777)
          if pax
            record = " path=#{pax}\n"
            data = "#{record.bytesize + 3}#{record}"
            gzip.write(Gem::Package::TarHeader.new(name: "pax", prefix: "", mode: 0o644,
                                                   typeflag: "x", size: data.bytesize).to_s)
            gzip.write(data.ljust(512, "\0"))
          end
          names.each do |name|
            tar.add_file_simple(name, mode, 3) { |file| file.write("a\xFF\n".b) }
          end
        end
      end
      paths = RepositorySources.extract(archive, dir, prefix:, configs:)
      yield paths, dir if block_given?
      paths
    end
  end

  def test_only_pinned_configurations_are_materialized_separately_from_the_sources
    configs = { ".rubocop.yml" => Digest::SHA256.hexdigest("a\xFF\n".b) }
    names = %w[repo/app/source.rb repo/.rubocop.yml repo/app/.rubocop.yml]
    fixture(*names, configs:) do |paths, dir|
      assert_equal ["app/source.rb"], paths
      assert_equal "a\xFF\n".b, File.binread(File.join(dir, ".rubocop.yml"))
      refute File.exist?(File.join(dir, "app/.rubocop.yml"))
    end
    assert_raises(RuntimeError) { fixture(names.first, configs:) }
    assert_raises(RuntimeError) { fixture(*names, names[1], configs:) }
    assert_raises(RuntimeError) { fixture(*names, configs: { ".rubocop.yml" => "0" * 64 }) }
  end

  def test_keeps_executable_bit_without_importing_arbitrary_permissions
    fixture("repo/app/command.rb", mode: 0o4777) do |paths, dir|
      file = File.join(dir, paths.first)
      assert_equal 0o700, File.stat(file).mode & 0o7777
      digest = RepositorySources.source_digest(dir, paths)
      File.chmod(0o600, file)
      refute_equal digest, RepositorySources.source_digest(dir, paths)
    end
  end

  def test_only_regular_sources_below_exact_directory
    fixture("repo/app/z.rb", "repo/app/models/a.rb", "repo/application/b.rb",
            "repo/app/.rubocop.yml", "repo/app/a.erb", "repo/config/init.rb") do |paths, dir|
      assert_equal %w[app/models/a.rb app/z.rb], paths
      assert_equal %w[app app/models app/models/a.rb app/z.rb], Dir.glob("**/*", File::FNM_DOTMATCH, base: dir) - ["."]
      paths.each { |path| assert_equal "a\xFF\n".b, File.binread(File.join(dir, path)) }
    end
  end

  def test_nested_prefix
    assert_equal ["activesupport/lib/a.rb"], fixture("repo/activesupport/lib/a.rb", "repo/lib/b.rb",
                                                    prefix: "activesupport/lib")
  end

  def test_extended_path
    path = "app/#{"a" * 120}.rb"
    assert_equal [path], fixture("repo/placeholder", pax: "repo/#{path}")
    assert_raises(RuntimeError) { fixture("repo/app/a.rb", pax: "repo/app/../#{path}") }
  end

  def test_invalid_archives
    assert_raises(RuntimeError) { fixture }
    assert_raises(RuntimeError) { fixture("repo/app/a.rb", "repo/app/a.rb") }
    assert_raises(RuntimeError) { fixture("repo/app/a.rb", "other/app/b.rb") }
    assert_raises(RuntimeError) { fixture("repo/app/a.rb", prefix: "../app") }
    %w[/repo/app/b.rb ../app/b.rb repo/app/../b.rb repo/app/./b.rb repo/app//b.rb repo/app/..\\b.rb].each do |name|
      assert_raises(RuntimeError, name) { fixture("repo/app/a.rb", name) }
    end
  end
end
