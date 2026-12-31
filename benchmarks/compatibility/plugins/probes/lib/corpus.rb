# frozen_string_literal: true

require_relative "manifest"

module PluginProbes
  # Plugin Fixture uses the plugin probe generated tree by default, so reused
  # core helpers (Oracle, Compare) resolve fixture paths inside this probe's
  # ignored .generated/ directory rather than the core probe tree.
  class PluginFixture < Probes::Fixture
    def abs_path(generated_dir = PluginProbes::Paths::GENERATED_DIR)
      File.join(generated_dir, path)
    end
  end

  # Extends the core @example documentation corpus extractor to the 434 cops
  # from the eleven locked RuboCop plugins. Documentation blocks, bad/good group
  # splitting, header config parsing, and fixture validation are inherited from
  # the shared core probes.
  class PluginCorpus < Probes::Corpus
    # Plugin docs sometimes place YARD tags after @example code and before the
    # next non-comment line. Those tags are documentation metadata, not Ruby
    # source, so remove them before inheriting the core group splitter.
    YARD_DIRECTIVE_RE = /\A\s*@(?:param|return|yield|!method|!attribute|!scope|see|note|raise|deprecated|since)\b/i.freeze

    attr_reader :plugin_departments

    def initialize(plugins: nil, include_hand_written: false, target_ruby: Paths::TARGET_RUBY)
      @plugin_departments = Array(plugins || Manifest::PLUGINS.keys).map(&:to_s).uniq.sort
      unknown = @plugin_departments - Manifest::PLUGINS.keys
      unless unknown.empty?
        raise Probes::CorpusError, "unknown plugin departments: #{unknown.join(', ')}"
      end
      unless !include_hand_written
        raise Probes::CorpusError, "hand-written cases are not defined for plugin probes"
      end

      super(gem_root: Paths::CORE_GEM_PATH, target_ruby: target_ruby, include_hand_written: false)
    end

    def overview(fixtures: @fixtures)
      result = super
      result["plugin_gems_root"] = Paths.relative_to_repo(Paths::PLUGIN_GEMS_ROOT)
      result["plugin_manifest"] = @plugin_departments.to_h do |department|
        [department, Manifest.plugin_metadata(department)]
      end
      result
    end

    # Always content-check existing fixture files so extraction changes cannot
    # leave stale bytes behind after the core oracle's only_missing: true call.
    def write_fixtures!(fixtures = @fixtures, generated_dir: Paths::GENERATED_DIR, only_missing: false)
      super(fixtures, generated_dir: generated_dir, only_missing: false)
    end

    private

    def build_cops
      core_all_cops = @default_config.fetch("AllCops")
      @plugin_departments.flat_map do |department|
        config = Manifest.plugin_config(department)
        names = Manifest.cop_names_for(department, config)
        expected = Manifest::EXPECTED_COP_COUNTS.fetch(department)
        unless names.size == expected
          raise Probes::CorpusError, "#{department}: expected #{expected} cops, found #{names.size}"
        end

        gem_name = Manifest.gem_for(department)
        all_cops = core_all_cops.merge(config.fetch("AllCops", {}))
        names.map do |name|
          file = Manifest.cop_source_path(name, gem_name)
          unless File.file?(file)
            raise Probes::CorpusError, "missing cop source for #{name}: #{file}"
          end

          Probes::Cop.new(
            name: name,
            department: department,
            file: file,
            config: config.fetch(name, {}),
            all_cops: all_cops
          )
        end
      end.sort_by(&:name)
    end

    def filename_for(cop)
      Manifest.filename_for(cop.department)
    end

    def split_example_groups(raw_body)
      # YARD also allows a caret under a source range, followed immediately
      # by a maintenance note at the enclosing documentation indentation.
      # Keep comments within Ruby snippets, including indented "# TODO:".
      filtered = raw_body.take_while { |line| !line.match?(/\A ?(?:TODO|FIXME):\s/) }
      filtered.reject! { |line| line.match?(YARD_DIRECTIVE_RE) || line.match?(/\A\s*\^{2,}\s*\z/) }
      super(filtered)
    end

    def add_fixture(id:, cop:, kind:, origin:, group:, source:, config:, all_cops:, header:, filename:)
      config ||= {}
      all_cops ||= {}
      source = source.to_s.dup.force_encoding(Encoding::UTF_8)
      path = File.join("fixtures", cop_slug(cop.name), id, filename)
      @fixtures << PluginFixture.new(
        id: id, cop: cop.name, department: cop.department, kind: kind, origin: origin,
        group: group, source: source, config: config, all_cops: all_cops, header: header,
        filename: filename, path: path, source_sha256: Digest::SHA256.hexdigest(source)
      )
    end
  end
end

require_relative "spec_corpus" if PluginProbes::Paths::SPEC_ARCHIVES

module PluginProbes
  def self.build_corpus(**options)
    (Paths::SPEC_ARCHIVES ? PluginSpecCorpus : PluginCorpus).build(**options)
  end
end
