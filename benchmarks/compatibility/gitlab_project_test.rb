# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "gitlab_project"

class GitLabProjectTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir("gitlab-project-test-")
    @app = File.join(@root, "input")
    @dir = File.join(@root, "output")
    FileUtils.mkdir_p(File.join(@app, "models"))
    @user = File.join(@app, "models/user.rb")
    @original = "# frozen_string_literal: true\n\nclass User\nend\n"
    File.binwrite(@user, @original)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_copies_only_regular_ruby_sources_and_pins_their_names_and_bytes
    File.write(File.join(@app, ".rubocop.yml"), "plugins: example")
    File.symlink(@user, File.join(@app, "alias.rb"))
    File.symlink(File.dirname(@user), File.join(@app, "other"))
    File.write(File.join(@app, "models.rb"), "x")
    count, digest = GitLabProject.copy_sources(@dir, @app)
    assert_equal 2, count
    assert_equal %w[app/models.rb app/models/user.rb],
                 Dir.glob("**/*", File::FNM_DOTMATCH, base: @dir).select { |f| File.file?(File.join(@dir, f)) }.sort
    expected = "src/app/models/user.rb\0" + Digest::SHA256.digest(@original) +
               "src/app/models.rb\0" + Digest::SHA256.digest("x")
    assert_equal Digest::SHA256.hexdigest(expected), digest
  end

  def test_cannot_benchmark_a_different_tree
    error = assert_raises(RuntimeError) { GitLabProject.install(@dir, app: @app) }
    assert_includes error.message, GitLabProject::COMMIT
  end

  def test_each_edit_reads_the_original_and_leaves_the_checkout_untouched
    GitLabProject.copy_sources(@dir, @app)
    project = GitLabProject.new(@dir)
    copy = File.join(@dir, GitLabProject::EDIT_PATH)
    [1, 3, 2, 0].each do |revision|
      project.edit(revision)
      assert_equal @original.sub("\n", " " * revision + "\n"), File.binread(copy)
      assert_equal @original, File.binread(@user)
    end
  end
end
