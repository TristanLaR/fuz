# frozen_string_literal: true

require_relative "../../../probes/lib/spec_corpus"

module PluginProbes
  # The source archives never enter the executable. Read only literal Ruby
  # examples from the test files for the locked plugin versions.
  class PluginSpecCorpus < PluginCorpus
    include Probes::SpecExamples

    def initialize(**options)
      super
      @seen = Set.new
      checksums = File.readlines(File.join(Paths::PROBES_DIR, "archives.sha256"), chomp: true).to_h do |line|
        digest, name = line.split
        [name, digest]
      end
      @files = {}
      plugin_departments.each do |dept|
        gem = Manifest.gem_for(dept)
        name = "#{gem}-#{Manifest.locked_version(gem)}"
        filename = "#{name}.tar.gz"
        test = dept == "Minitest" ? "test" : "spec"
        archive = File.join(Paths::SPEC_ARCHIVES, filename)
        files = read_spec_archive(archive, checksums.fetch(filename), "#{name}/#{test}/rubocop/cop/", "_#{test}.rb")
        @files.merge!(files)
      end
    end

    private

    def extract_examples(cop)
      test = cop.department == "Minitest" ? "test" : "spec"
      path = cop.file.split("/lib/rubocop/cop/").last.delete_suffix(".rb")
      parse_spec_source(cop, "#{path}_#{test}.rb")
    end
  end
end
