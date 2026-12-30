# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "repository_sources"

class RepositorySourcesTest < Minitest::Test
  def fixture(*names, prefix: "app", pax: nil, mode: 0o644)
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
      paths = RepositorySources.extract(archive, dir, prefix: prefix)
      yield paths, dir if block_given?
      paths
    end
  end

  def test_keeps_executable_bit_without_importing_arbitrary_permissions
    fixture("repo/app/command.rb", mode: 0o4777) do |paths, dir|
      assert_equal 0o700, File.stat(File.join(dir, paths.first)).mode & 0o7777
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
