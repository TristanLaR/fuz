# frozen_string_literal: true

require "minitest/autorun"
require_relative "config_parity"

class ConfigParityTest < Minitest::Test
  # Exercise the native side independently of the slower pinned reference run.
  def observe(name)
    ConfigParity.observe([File.realpath(ENV.fetch("FUZ_BIN")), "rubocop"], *ConfigParity.fixtures.fetch(name))
  end

  def test_inherited_exclusion_and_cop_override
    merged = observe("merge")
    assert_equal ["lib/main.rb"], merged[:paths]
    assert_equal %w[lib/main.rb lib/skip1.rb], observe("override")[:paths]
    assert_equal true, merged[:settings].fetch("Enabled")
    assert_equal "warning", merged[:settings].fetch("Severity")
    assert_equal "warning", merged.dig(:lint, :files, 0, "offenses", 0, "severity")
    assert_equal "puts 1\n", merged[:bytes]["lib/main.rb"]
    assert_equal "puts 2  \n", merged[:bytes]["lib/skip1.rb"]
  end

  def test_heredoc_setting_changes_writes
    refute_equal observe("heredoc-true")[:bytes], observe("heredoc-false")[:bytes]
  end

  def test_target_version_changes_shorthand
    refute_equal observe("ruby-3.0")[:bytes], observe("ruby-3.1")[:bytes]
  end

  def test_plugin_runs
    row = observe("plugin")
    assert_equal "RSpec/Focus", row.dig(:lint, :files, 0, "offenses", 0, "cop_name")
    refute_includes row[:bytes]["spec/user_spec.rb"], "fit("
  end
end
