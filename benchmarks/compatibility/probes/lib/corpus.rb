# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "set"
require "yaml"
require_relative "hand_written"

module Probes
  module Paths
    LIB_DIR = __dir__
    PROBES_DIR = File.expand_path("..", __dir__)
    BENCH_DIR = File.expand_path("../..", PROBES_DIR)
    REPO_ROOT = File.expand_path("..", BENCH_DIR)
    VENDOR_DIR = File.join(BENCH_DIR, "vendor")
    GEM_ROOT = File.join(VENDOR_DIR, "gems", "gems", "rubocop-1.93.0")
    DEFAULT_CONFIG_PATH = File.join(GEM_ROOT, "config", "default.yml")
    SPEC_ARCHIVE = ENV["SWEEP_PROBE_SPEC_ARCHIVE"]
    GENERATED_DIR = File.join(PROBES_DIR, SPEC_ARCHIVE ? ".generated/specs" : ".generated")
    FIXTURES_DIR = File.join(GENERATED_DIR, "fixtures")
    ORACLE_PATH = File.join(GENERATED_DIR, "oracle.json")
    RUBOCOP_VERSION = "1.93.0"
    TARGET_RUBY = "3.4"
  end

  class SelectionError < StandardError; end
  class CorpusError < StandardError; end

  Cop = Struct.new(:name, :department, :file, :config, :all_cops, keyword_init: true)

  Fixture = Struct.new(
    :id, :cop, :department, :kind, :origin, :group, :source, :config, :all_cops,
    :header, :filename, :path, :source_sha256, keyword_init: true
  ) do
    def abs_path(generated_dir = Paths::GENERATED_DIR)
      File.join(generated_dir, path)
    end

    def metadata
      row = {
        "cop" => cop, "kind" => kind, "origin" => origin, "group" => group,
        "path" => path, "sha256" => source_sha256
      }
      row["config"] = config unless config.nil? || config.empty?
      row["all_cops"] = all_cops unless all_cops.nil? || all_cops.empty?
      row
    end
  end

  # Build the deterministic fixture corpus directly from the installed gem's
  # @example documentation plus hand-written cases. This path does not load
  # RuboCop and never invokes Sweep.
  class Corpus
    MARKER_RE = /\A\s*#\s*(also\s+good|good|okay|ok|accepted|acceptable|correct|bad)\b(.*)\z/i.freeze
    EXAMPLE_RE = /\A\s*#\s*@example\b(.*)\z/.freeze
    PROTECTED_ALL_COPS = %w[
      TargetRubyVersion NewCops DisabledByDefault EnabledByDefault UseCache
      UseProjectIndex ProjectIndexIncludesGems SuggestExtensions
    ].freeze

    attr_reader :cops, :fixtures, :example_blocks, :ignored_headers

    def self.build(**kwargs)
      new(**kwargs).tap(&:build!)
    end

    def initialize(gem_root: Paths::GEM_ROOT, target_ruby: Paths::TARGET_RUBY, include_hand_written: true)
      @gem_root = gem_root
      @target_ruby = target_ruby
      @include_hand_written = include_hand_written
      @cops = []
      @fixtures = []
      @example_blocks = 0
      @ignored_headers = []
      @cops_with_examples = Set.new
    end

    def build!
      @default_config = load_default_config
      @cops = build_cops
      @cop_by_name = @cops.to_h { |cop| [cop.name, cop] }
      @cops.each { |cop| extract_examples(cop) }
      add_hand_written if @include_hand_written
      @fixtures.sort_by!(&:id)
      validate_fixtures!
      self
    end

    def cop_names
      @cops.map(&:name)
    end

    def departments
      @cops.map(&:department).uniq.sort
    end

    def fixture_by_id
      @fixtures_by_id ||= @fixtures.to_h { |fixture| [fixture.id, fixture] }
    end

    def selection(only: [], dept: [])
      provided = Array(only).any? || Array(dept).any?
      only = Array(only).flat_map { |value| value.to_s.split(",") }.map(&:strip).reject(&:empty?)
      dept = Array(dept).flat_map { |value| value.to_s.split(",") }.map(&:strip).reject(&:empty?)
      if provided && only.empty? && dept.empty?
        raise SelectionError, "empty selector; pass a cop or department name"
      end
      return @fixtures.dup if only.empty? && dept.empty?

      selected = Set.new
      unknown = []
      dept_lookup = departments.to_h { |name| [name.downcase, name] }
      cop_lookup = cop_names.to_h { |name| [name.downcase, name] }

      only.each do |token|
        if (cop = cop_lookup[token.downcase])
          selected << cop
        elsif (department = dept_lookup[token.downcase])
          selected.merge(@cops.select { |cop_info| cop_info.department == department }.map(&:name))
        else
          unknown << token
        end
      end

      dept.each do |token|
        if (department = dept_lookup[token.downcase])
          selected.merge(@cops.select { |cop_info| cop_info.department == department }.map(&:name))
        else
          unknown << token
        end
      end

      raise SelectionError, "unknown cop or department: #{unknown.join(', ')}" unless unknown.empty?

      selected_fixtures = @fixtures.select { |fixture| selected.include?(fixture.cop) }
      raise SelectionError, "selection matched no fixtures" if selected_fixtures.empty?

      selected_fixtures
    end

    def digest
      rows = @fixtures.map do |fixture|
        config = canonical(fixture.config)
        # A symbol key and a string key have different RuboCop semantics.
        config = YAML.dump(config) if fixture.origin == "spec" && !config.empty?
        [fixture.id, fixture.cop, fixture.kind, fixture.origin, fixture.group,
         fixture.path, fixture.source_sha256, config, canonical(fixture.all_cops)]
      end
      Digest::SHA256.hexdigest(JSON.generate(rows))
    end

    def overview(fixtures: @fixtures)
      scoped_cops = if fixtures.equal?(@fixtures)
                      @cops
                    else
                      selected = fixtures.map(&:cop).uniq.to_set
                      @cops.select { |cop| selected.include?(cop.name) }
                    end
      scoped_names = scoped_cops.map(&:name).to_set

      departments_by_name = Hash.new do |hash, name|
        hash[name] = {
          "cops" => 0, "cops_with_fixtures" => 0, "fixtures" => 0,
          "match" => 0, "mismatch" => 0, "unsupported" => 0, "invalid" => 0
        }
      end

      scoped_cops.each do |cop|
        row = departments_by_name[cop.department]
        row["cops"] += 1
        row["cops_with_fixtures"] += 1 if fixtures.any? { |f| f.cop == cop.name }
      end

      by_cop = Hash.new do |hash, cop|
        hash[cop] = { "total" => 0, "bad" => 0, "good" => 0, "example" => 0, "hard" => 0, "invalid" => 0, "syntax" => 0 }
      end
      by_origin = Hash.new(0)
      by_kind = Hash.new(0)
      by_group = Hash.new(0)

      fixtures.each do |fixture|
        row = by_cop[fixture.cop]
        row["total"] += 1
        row[fixture.kind] = row.fetch(fixture.kind, 0) + 1
        by_origin[fixture.origin] += 1
        by_kind[fixture.kind] += 1
        by_group[fixture.group] += 1
        departments_by_name[fixture.department]["fixtures"] += 1
      end

      covered = by_cop.keys
      example_cops = (@cops_with_examples & scoped_names).to_a
      scoped_example_blocks = if fixtures.equal?(@fixtures)
                                @example_blocks
                              else
                                scoped_cops.sum do |cop|
                                  File.readlines(cop.file).count { |line| line.delete_suffix("\n").match?(EXAMPLE_RE) }
                                end
                              end

      {
        "rubocop_version" => Paths::RUBOCOP_VERSION,
        "target_ruby" => @target_ruby,
        "gem_root" => relative_to_repo(@gem_root),
        "cops_total" => scoped_cops.size,
        "departments" => departments_by_name.sort.to_h,
        "example_blocks" => scoped_example_blocks,
        "fixtures" => fixtures.size,
        "by_origin" => by_origin.sort.to_h,
        "by_kind" => by_kind.sort.to_h,
        "by_group" => by_group.sort.to_h,
        "cops_covered" => covered.size,
        "uncovered_cops" => (scoped_cops.map(&:name) - covered).sort,
        "cops_with_examples" => example_cops.size,
        "cops_without_examples" => (scoped_cops.map(&:name) - example_cops).sort,
        "by_cop" => by_cop.sort.to_h,
        "ignored_headers" => @ignored_headers.uniq.sort
      }
    end

    def write_fixtures!(fixtures = @fixtures, generated_dir: Paths::GENERATED_DIR, only_missing: false)
      fixtures.each do |fixture|
        path = fixture.abs_path(generated_dir)
        if only_missing
          next if File.file?(path)
        else
          next if File.file?(path) && File.binread(path).b == fixture.source.b
        end

        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, fixture.source)
      end
      fixtures.size
    end

    private

    def relative_to_repo(path)
      base = "#{Paths::REPO_ROOT}/"
      path.start_with?(base) ? path.delete_prefix(base) : path
    end

    def canonical(value)
      case value
      when Hash
        value.sort_by { |key, _| key.to_s }.to_h { |key, item| [key, canonical(item)] }
      when Array
        value.map { |item| canonical(item) }
      when Float
        return value if value.finite?

        value.nan? ? ".nan" : (value.positive? ? ".inf" : "-.inf")
      else
        value
      end
    end

    def load_default_config
      text = File.read(Paths::DEFAULT_CONFIG_PATH)
      config = YAML.safe_load(text, permitted_classes: [Regexp, Symbol], aliases: true)
      raise CorpusError, "invalid RuboCop default config" unless config.is_a?(Hash)

      config
    rescue Psych::Exception => e
      raise CorpusError, "cannot parse #{Paths::DEFAULT_CONFIG_PATH}: #{e.message}"
    end

    def build_cops
      names = @default_config.keys.grep(%r{\A[A-Z][A-Za-z0-9]+/[A-Za-z0-9]+\z}).sort
      raise CorpusError, "expected 613 cops in default config, found #{names.size}" unless names.size == 613

      names.map do |name|
        department, cop_part = name.split("/", 2)
        file = File.join(@gem_root, "lib", "rubocop", "cop", department.downcase,
                         "#{snake_case(cop_part)}.rb")
        raise CorpusError, "missing cop source for #{name}: #{file}" unless File.file?(file)

        Cop.new(
          name: name,
          department: department,
          file: file,
          config: @default_config.fetch(name, {}),
          all_cops: @default_config.fetch("AllCops", {})
        )
      end
    end

    def snake_case(word)
      word.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
          .gsub(/([a-z\d])([A-Z])/, '\1_\2')
          .tr("-", "_")
          .downcase
    end

    def cop_slug(cop_name)
      cop_name.split("/").map { |part| snake_case(part) }.join("__")
    end

    def filename_for(cop)
      case cop.department
      when "Bundler" then "Gemfile"
      when "Gemspec" then "sample.gemspec"
      else "sample.rb"
      end
    end

    def extract_examples(cop)
      lines = File.binread(cop.file).lines.map { |line| line.delete_suffix("\n").delete_suffix("\r") }
      index = 0
      block_number = 0
      while index < lines.size
        line = lines[index]
        match = EXAMPLE_RE.match(line)
        unless match
          index += 1
          next
        end

        header = match[1].strip
        line_number = index + 1
        index += 1
        raw_body = []
        while index < lines.size
          candidate = lines[index]
          rest = candidate[/^\s*#(.*)$/, 1]
          break unless rest
          break if candidate.match?(EXAMPLE_RE)

          raw_body << rest
          index += 1
        end

        block_number += 1
        @example_blocks += 1
        @cops_with_examples << cop.name
        groups = split_example_groups(raw_body)
        next if groups.empty?

        parsed_header = parse_example_header(header, cop)
        groups.each_with_index do |group, group_index|
          next if group[:lines].empty?

          source = "#{group[:lines].join("\n")}\n"
          add_fixture(
            id: "#{cop_slug(cop.name)}--ex-l#{line_number}-g#{group_index}-#{group[:kind]}",
            cop: cop, kind: group[:kind], origin: "example", group: "example",
            source: source, config: parsed_header[:config], all_cops: parsed_header[:all_cops],
            header: header, filename: filename_for(cop)
          )
        end
      end
    end

    def split_example_groups(raw_body)
      # YARD returns from the indented Ruby block to the surrounding prose
      # after a blank comment line. Keep comments and blank lines inside the
      # example, including unindented examples and their empty paragraphs.
      first = raw_body.find { |line| !line.strip.empty? }
      if first && first[/\A */].size > 1
        end_index = raw_body.each_index.find do |i|
          i.positive? && raw_body[i - 1].strip.empty? && raw_body[i].match?(/\A ?\S/)
        end
        raw_body = raw_body.take(end_index) if end_index
      end
      nonblank = raw_body.reject { |line| line.strip.empty? }
      return [] if nonblank.empty?

      marker_line = raw_body.find { |line| line.match?(MARKER_RE) }
      doc_indent = if marker_line
                     marker_line[/\A */].size
                   else
                     nonblank.map { |line| line[/\A */].size }.min
                   end

      content = raw_body.map do |line|
        regex = /\A {0,#{doc_indent}}/
        line.sub(regex, "")
      end

      groups = []
      current = nil
      content.each do |line|
        match = MARKER_RE.match(line)
        if match
          marker = match[1].downcase.gsub(/\s+/, " ")
          kind = marker == "bad" ? "bad" : "good"
          current = { kind: kind, marker: marker, desc: match[2].strip, lines: [] }
          groups << current
        elsif current
          current[:lines] << line
        end
      end

      if groups.empty?
        groups << { kind: "example", marker: "example", desc: "", lines: content.dup }
      end

      groups.each do |group|
        group[:lines].pop while group[:lines].any? && group[:lines].last.strip.empty?
      end
      groups.reject { |group| group[:lines].empty? }
    end

    def add_hand_written
      HandWritten.cases.each do |entry|
        cop = @cop_by_name.fetch(entry.fetch(:cop))
        config = validate_explicit_overrides(cop, entry.fetch(:config, {}), entry[:name])
        all_cops = validate_explicit_all_cops(entry.fetch(:all_cops, {}), entry[:name])
        name = entry.fetch(:name).gsub(/[^A-Za-z0-9_-]+/, "-").downcase
        add_fixture(
          id: "#{cop_slug(cop.name)}--hand-#{name}",
          cop: cop, kind: entry.fetch(:kind), origin: "hand_written",
          group: entry.fetch(:group, "hand_written"), source: entry.fetch(:source),
          config: config, all_cops: all_cops, header: "",
          filename: entry[:filename] || filename_for(cop)
        )
      end
    end

    def validate_explicit_overrides(cop, overrides, name)
      overrides.each_with_object({}) do |(key, value), result|
        unless cop.config.key?(key) && key != "Enabled"
          raise CorpusError, "hand-written #{name}: unknown #{cop.name} parameter #{key.inspect}"
        end
        validate_value!(cop, key, value, "hand-written #{name}")
        result[key] = value
      end
    end

    def validate_explicit_all_cops(overrides, name)
      overrides.each_with_object({}) do |(key, value), result|
        unless @default_config.fetch("AllCops").key?(key)
          raise CorpusError, "hand-written #{name}: unknown AllCops parameter #{key.inspect}"
        end
        result[key] = value
      end
    end

    def validate_value!(cop, key, value, context)
      allowed = cop.config["SupportedStyles"] if key == "EnforcedStyle"
      if allowed.is_a?(Array) && !allowed.include?(value)
        raise CorpusError, "#{context}: #{key}=#{value.inspect} is not one of #{allowed.inspect}"
      end

      default = cop.config[key]
      case default
      when Array
        raise CorpusError, "#{context}: #{key} must be an Array" unless value.is_a?(Array)
      when Hash
        raise CorpusError, "#{context}: #{key} must be a Hash" unless value.is_a?(Hash)
      when true, false
        raise CorpusError, "#{context}: #{key} must be true or false" unless value == true || value == false
      when Integer, Float
        raise CorpusError, "#{context}: #{key} must be numeric" unless value.is_a?(Numeric)
      end
    end

    def parse_example_header(header, cop)
      result = { config: {}, all_cops: {} }
      return result if header.nil? || header.strip.empty?

      original = header.strip
      cleaned = original.gsub(/\s*\(default[^)]*\)/i, "").strip
      return result if cleaned.empty?

      segments = []
      if (match = cleaned.match(/\AAllCops:([A-Za-z0-9_]+):\s*(.+)\z/))
        segments << ["AllCops", match[1], match[2].strip]
      else
        parts = cleaned.split(/,\s+(?=[A-Za-z_][A-Za-z0-9_]*:)|\s+with\s+(?=[A-Za-z_][A-Za-z0-9_]*:)/)
        parts.each do |part|
          match = part.match(/\A([A-Za-z_][A-Za-z0-9_]*):\s*(.+)\z/)
          unless match
            @ignored_headers << original
            return result
          end
          segments << ["Cop", match[1], match[2].strip]
        end
      end

      segments.each do |scope, key, raw_value|
        parsed, value = parse_header_value(raw_value)
        unless parsed
          @ignored_headers << original
          next
        end

        if scope == "AllCops"
          unless cop.all_cops.key?(key) && !PROTECTED_ALL_COPS.include?(key)
            @ignored_headers << original
            next
          end
          result[:all_cops][key] = value
        else
          unless cop.config.key?(key) && key != "Enabled"
            @ignored_headers << original
            next
          end
          # A few @example headers show a scalar where the default value is an
          # array (e.g. `ContextCreatingMethods: concerning`). RuboCop accepts
          # both forms at runtime, so apply the documented intent.
          default = cop.config[key]
          if default.is_a?(Array) && !value.is_a?(Array) && !value.is_a?(Hash) && !value.nil?
            value = [value]
          end
          begin
            validate_header_value!(cop, key, value, original)
          rescue CorpusError
            @ignored_headers << original
            next
          end
          result[:config][key] = value
        end
      end

      result[:config] = canonical(result[:config])
      result[:all_cops] = canonical(result[:all_cops])
      result
    end

    def validate_header_value!(cop, key, value, original)
      allowed = cop.config["SupportedStyles"] if key == "EnforcedStyle"
      if allowed.is_a?(Array) && !allowed.include?(value)
        raise CorpusError, "header #{original.inspect}: unsupported #{key}=#{value.inspect}"
      end

      default = cop.config[key]
      case default
      when Hash
        # Array forms are used by Lint/Debugger's DebuggerMethods /
        # DebuggerRequires examples; the cop accepts either.
        raise CorpusError, "header #{original.inspect}: #{key} must be a Hash or Array" unless value.is_a?(Hash) || value.is_a?(Array)
      when Array
        raise CorpusError, "header #{original.inspect}: #{key} must be an Array" unless value.is_a?(Array)
      when true, false
        raise CorpusError, "header #{original.inspect}: #{key} must be true or false" unless value == true || value == false
      when Integer, Float
        raise CorpusError, "header #{original.inspect}: #{key} must be numeric" unless value.is_a?(Numeric)
      when String
        raise CorpusError, "header #{original.inspect}: #{key} must be a String" unless value.is_a?(String)
      end
    end

    def parse_header_value(raw)
      value = raw.to_s.strip
      return [false, nil] if value.empty?
      return [false, nil] if value.include?("%w") || value.include?("!ruby")

      begin
        parsed = YAML.safe_load(value, aliases: false)
        return [false, nil] if parsed.is_a?(Float) && !parsed.finite?

        return [true, parsed]
      rescue Psych::Exception
        # Fall through to a small literal parser for values Psych cannot read.
      end

      return [true, true] if value == "true"
      return [true, false] if value == "false"
      return [true, value.to_i] if value.match?(/\A-?\d+\z/)
      return [true, value.to_f] if value.match?(/\A-?\d+\.\d+\z/)
      return [true, value] if value.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

      [false, nil]
    end

    def add_fixture(id:, cop:, kind:, origin:, group:, source:, config:, all_cops:, header:, filename:)
      config ||= {}
      all_cops ||= {}
      source = source.to_s.dup.force_encoding(Encoding::UTF_8)
      path = File.join("fixtures", cop_slug(cop.name), id, filename)
      @fixtures << Fixture.new(
        id: id, cop: cop.name, department: cop.department, kind: kind, origin: origin,
        group: group, source: source, config: config, all_cops: all_cops, header: header,
        filename: filename, path: path, source_sha256: Digest::SHA256.hexdigest(source)
      )
    end

    def validate_fixtures!
      duplicates = @fixtures.group_by(&:id).select { |_, rows| rows.size > 1 }.keys
      raise CorpusError, "duplicate fixture ids: #{duplicates.first(5).join(', ')}" unless duplicates.empty?

      unknown = @fixtures.map(&:cop).uniq - cop_names
      raise CorpusError, "fixtures reference unknown cops: #{unknown.join(', ')}" unless unknown.empty?
    end
  end
end
