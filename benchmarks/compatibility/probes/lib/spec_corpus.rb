# frozen_string_literal: true

# Development only. Read the upstream Ruby specs as syntax, never require
# them, run RSpec hooks, evaluate examples or execute project code. The
# pinned RuboCop gem computes the expected answers from the recovered inputs.
require "prism"
require "rubygems/package"
require "zlib"
require_relative "corpus"
require_relative "spec_expansion"

module Probes
  module SpecExamples
    DYNAMIC = SpecExpansion::DYNAMIC

    private

    def read_spec_archive(path, checksum, prefix, suffix = "_spec.rb")
      unless path && File.file?(path) && Digest::SHA256.file(path).hexdigest == checksum
        raise CorpusError, "Expected the pinned source archive #{path} (sha256 #{checksum})"
      end

      files = {}
      Zlib::GzipReader.open(path) do |gzip|
        Gem::Package::TarReader.new(gzip) do |tar|
          tar.each do |entry|
            name = entry.full_name
            next unless entry.file? && name.start_with?(prefix) && name.end_with?(suffix)

            files[name.delete_prefix(prefix)] = entry.read.force_encoding("UTF-8")
          end
        end
      end
      files
    end

    def parse_spec_source(cop, path, suffix: nil)
      code = @files[path]
      return unless code

      parsed = Prism.parse(code)
      raise CorpusError, "Cannot parse #{path}: #{parsed.errors.first.message}" if parsed.failure?

      @seen = {} unless suffix
      @spec_suffix = suffix
      @call_ordinals = Hash.new(0)
      # Reserve historical ids and duplicate representatives before expansion.
      [false, true].each do |extended|
        SpecExpansion::Walker.new do |call, scope|
          collect(call, cop, scope)
        end.walk(parsed.value, extended: extended)
      end
    end

    def collect(call, cop, scope)
      arguments = call.arguments&.arguments
      return unless arguments && !arguments.empty?

      kwargs_node = arguments.last.is_a?(Prism::KeywordHashNode) ? arguments.last : nil
      positional = kwargs_node ? arguments[0...-1] : arguments
      return unless (1..2).cover?(positional.length)

      bad = %i[expect_offense assert_offense].include?(call.name)
      # RuboCop's expect_no_offenses signature accepts no keyword arguments.
      return if kwargs_node && !bad

      replacements = {}
      chomp = false
      if kwargs_node
        parsed_kwargs = expectation_kwargs(kwargs_node, scope)
        return unless parsed_kwargs

        replacements = parsed_kwargs[:replacements]
        chomp = parsed_kwargs[:chomp]
      end

      raw = SpecExpansion.resolve(positional.first, scope)
      return unless valid_source?(raw)
      return if raw.include?("\0")

      unless replacements.empty?
        raw = SpecExpansion.apply_replacements(raw, replacements)
        return unless valid_source?(raw)
        return if raw.include?("\0")
      end
      return if (positional.length > 1 || kwargs_node) && raw.match?(/%\{[a-zA-Z_]\w*\}/)

      filename = filename_for(cop)
      if positional.length == 2
        name = SpecExpansion.resolve(positional.last, scope)
        return unless name.is_a?(String) && name.match?(/\A[\w.]+(?:\/[\w.]+)*\z/)
        return if name.split("/").any? { |part| part == "." || part == ".." }

        filename = name
      end

      source = bad ? raw.lines.reject { |line| line.match?(/\A\s*\^/) }.join : raw
      source = source.chomp if chomp
      source = source.dup.force_encoding(Encoding::UTF_8)
      return unless source.valid_encoding?
      return if source.include?("\0")

      config = @spec_suffix ? conditional_settings(scope) : resolved_config(scope)
      return unless config
      settings = config.slice(*cop.config.keys).except("Enabled", "Include", "Exclude", "Severity")
      # The CLI uses strings for enumerated styles. Keep method names
      # inside mapping options as symbols, just as in RuboCop's YAML.
      settings.transform_values! { |v| v.is_a?(Symbol) ? v.to_s : v }
      legacy = kwargs_node.nil? && legacy_string?(positional.first) &&
               (positional.length == 1 || legacy_string?(positional.last))
      key = [cop.name, source, filename, settings]
      if (existing = @seen[key])
        # A newly expanded literal binding can produce the same input as an
        # older non-parameterized example. Keep the legacy static fixture (and
        # its fixture id) as the representative for that duplicate input.
        return unless !scope.extended && legacy && !existing[:legacy]

        @fixtures.delete_if { |fixture| fixture.equal?(existing[:fixture]) }
        @example_blocks -= 1
      end

      @cops_with_examples.add(cop.name)
      @example_blocks += 1
      line = call.location.start_line
      column = call.location.start_column
      base_id = "#{cop_slug(cop.name)}#{@spec_suffix}__spec_#{line}_#{column}"
      ordinal = @call_ordinals[[cop.name, line, column]]
      @call_ordinals[[cop.name, line, column]] = ordinal + 1
      id = ordinal.zero? ? base_id : "#{base_id}__v#{ordinal + 1}"
      add_fixture(id: id, cop: cop, kind: bad ? "bad" : "good", origin: "spec", group: "L#{line}",
                  source: source, config: settings, all_cops: {}, header: nil, filename: filename)
      @seen[key] = { fixture: @fixtures.last, legacy: legacy }
    end

    def legacy_string?(node)
      node.is_a?(Prism::StringNode) ||
        (node.is_a?(Prism::InterpolatedStringNode) && node.parts.all?(Prism::StringNode))
    end

    def valid_source?(value)
      value.is_a?(String) && value.valid_encoding? && value.encoding == Encoding::UTF_8
    end

    def expectation_kwargs(node, scope)
      replacements = {}
      chomp = false
      node.elements.each do |element|
        return nil unless element.is_a?(Prism::AssocNode)

        key_node = element.key
        return nil unless key_node.is_a?(Prism::SymbolNode)

        key = key_node.unescaped
        return nil unless key.match?(/\A[a-zA-Z_]\w*\z/)

        value = SpecExpansion.resolve(element.value, scope)
        return nil if value.equal?(DYNAMIC)

        case key
        when "chomp"
          return nil unless value == true || value == false

          chomp = value
        when "severity"
          return nil if SpecExpansion.scalar_to_s(value).equal?(DYNAMIC)
        else
          text = SpecExpansion.scalar_to_s(value)
          return nil if text.equal?(DYNAMIC)

          replacements[key] = text
        end
      end
      { replacements: replacements, chomp: chomp }
    end

    def resolved_config(scope)
      let_def = scope.lookup_let(:cop_config)
      return {} unless let_def

      value = SpecExpansion.resolve_let(let_def, scope)
      value.is_a?(Hash) ? value : {}
    end
  end

  class SpecCorpus < Corpus
    ARCHIVE_SHA256 = "5dd0af9f9540e536dc4c35a87481b573d414b8c9b3491aec1c30f22c3c3f00cd"
    PREFIX = "rubocop-#{Paths::RUBOCOP_VERSION}/spec/rubocop/cop/"
    include SpecExamples

    def initialize(archive: Paths::SPEC_ARCHIVE)
      super(include_hand_written: false)
      @files = read_spec_archive(archive, ARCHIVE_SHA256, PREFIX)
    end

    private

    def extract_examples(cop)
      path = "#{cop.department.downcase}/#{File.basename(cop.file, '.rb')}_spec.rb"
      return parse_spec_source(cop, path) unless cop.name == "Style/ConditionalAssignment"

      @seen = {}
      %w[assign_in_condition assign_to_condition].each do |variant|
        parse_spec_source(cop, "style/conditional_assignment_#{variant}_spec.rb", suffix: "__#{variant}")
      end
    end

    # Read only the cop's own hash. Sibling Layout settings can contain
    # dynamic references and are outside the isolated single-cop oracle.
    def conditional_settings(scope)
      definition = scope.lookup_let(:config)
      body = definition&.body&.body
      return unless body&.one?

      call = body.first
      return unless call.is_a?(Prism::CallNode) && call.name == :new &&
                    call.receiver&.slice == "RuboCop::Config" && !call.block

      args = call.arguments&.arguments
      return unless args&.one? && (args.first.is_a?(Prism::KeywordHashNode) || args.first.is_a?(Prism::HashNode))

      entries = args.first.elements
      return unless entries.all? { |entry| entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::StringNode) }

      matches = entries.select { |entry| entry.key.unescaped == "Style/ConditionalAssignment" }
      return unless matches.one?

      settings = SpecExpansion.resolve(matches.first.value, definition.scope, lets_scope: scope)
      settings if settings.is_a?(Hash)
    end
  end
end
