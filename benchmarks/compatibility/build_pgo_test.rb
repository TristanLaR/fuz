# frozen_string_literal: true

require "minitest/autorun"
require_relative "build_pgo"

class BuildPGOTest < Minitest::Test
  def test_isolated_stdlib_training_preserves_paths_and_cleans_up
    Dir.mktmpdir do |root|
      paths = %w[net/http.rb uri/common.rb json/ext/parser.rb]
      (paths + %w[other.rb json/README]).each do |path|
        file = File.join(root, path)
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, "# #{path}\n")
      end

      training = FuzPGO.with_stdlib_training(root) do |dir|
        assert_equal paths.sort, Dir.glob("**/*", base: dir).reject { |p| File.directory?(File.join(dir, p)) }
        paths.each { |path| assert_equal File.read(File.join(root, path)), File.read(File.join(dir, path)) }
        assert_includes File.read(File.join(dir, ".rubocop.yml")), "NewCops: disable"
        dir
      end
      refute File.exist?(training)
      assert File.exist?(File.join(root, paths.first))
    end
  end

  def test_incomplete_standard_library_never_starts_training
    Dir.mktmpdir do |root|
      error = assert_raises(RuntimeError) { FuzPGO.with_stdlib_training(root) { flunk } }
      assert_match(/Missing net Ruby sources/, error.message)
    end
  end
end
