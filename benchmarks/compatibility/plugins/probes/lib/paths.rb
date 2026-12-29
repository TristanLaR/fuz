# frozen_string_literal: true

require_relative "../../../probes/lib/corpus"

module PluginProbes
  # Paths for the development-only plugin differential probes. Keep generated
  # fixtures and oracles in this directory's own ignored .generated/ tree so
  # the shared core probes are never touched.
  module Paths
    LIB_DIR = __dir__
    PROBES_DIR = File.expand_path("..", LIB_DIR)
    PLUGIN_DIR = File.expand_path("..", PROBES_DIR)
    COMPAT_DIR = File.expand_path("..", PLUGIN_DIR)
    BENCH_DIR = File.expand_path("../..", PLUGIN_DIR)
    REPO_ROOT = File.expand_path("..", BENCH_DIR)
    VENDOR_DIR = File.join(BENCH_DIR, "vendor")
    CORE_GEMS_ROOT = File.join(VENDOR_DIR, "gems")
    PLUGIN_GEMS_ROOT = File.join(VENDOR_DIR, "plugins")
    CORE_GEM_PATH = File.join(CORE_GEMS_ROOT, "gems", "rubocop-1.93.0")
    CORE_DEFAULT_CONFIG = File.join(CORE_GEM_PATH, "config", "default.yml")
    LOCKFILE = File.join(PLUGIN_DIR, "Gemfile.lock")
    SPEC_ARCHIVES = ENV["SWEEP_PLUGIN_SPEC_ARCHIVES"]
    GENERATED_DIR = File.join(PROBES_DIR, SPEC_ARCHIVES ? ".generated/specs" : ".generated")
    FIXTURES_DIR = File.join(GENERATED_DIR, "fixtures")
    ORACLE_PATH = File.join(GENERATED_DIR, "oracle.json")
    CONFIG_PATH = File.join(FIXTURES_DIR, ".rubocop.yml")
    RUBOCOP_VERSION = "1.93.0"
    TARGET_RUBY = "3.4"

    module_function

    # A unique bootstrap config for one plugin. Its basename starts with
    # ".rubocop" so RuboCop resolves path parameters relative to the same
    # fixtures directory as per-fixture oracle configs.
    def bootstrap_config_path(department)
      File.join(FIXTURES_DIR, ".rubocop.plugin-#{department.downcase}.yml")
    end

    def relative_to_repo(path)
      base = "#{REPO_ROOT}/"
      path.start_with?(base) ? path.delete_prefix(base) : path
    end
  end
end
