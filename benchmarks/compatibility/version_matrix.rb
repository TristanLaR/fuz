# frozen_string_literal: true

# Export FUZ_BIN and source benchmarks/duplicate_hash_key/_env.sh with HERE
# set to its directory. Run bundle exec ruby benchmarks/compatibility/version_matrix.rb > report.json
# --guard exits 0 when every remaining mismatch is listed in KNOWN. The report still includes them.
require "json"

module VersionMatrix
  VERSIONS = %w[2.7 3.0 3.1 3.2 3.3 3.4 4.0].freeze
  # RuboCop's parser for these targets accepts the invalid sources below. Prism rejects them.
  KNOWN_VERSIONS = %w[2.7 3.0 3.1 3.2].freeze
  # Source => [message, line, first column, last column] for each diagnostic from Fuz.
  KNOWN = {
    "retry\n" => [["Invalid retry without rescue", 1, 1, 5]],
    "defined?(x) || retry\n" => [["Invalid retry without rescue", 1, 16, 20]],
    "begin; x; rescue; items.each { retry }; end\n" => [["Invalid retry without rescue", 1, 32, 36]],
    "begin; x; rescue; -> { retry }; end\n" => [["Invalid retry without rescue", 1, 24, 28]],
    "begin; x; rescue; def f; retry; end; end\n" => [["Invalid retry without rescue", 1, 26, 30]],
    "begin; run; ensure; retry; end\n" => [["Invalid retry after ensure", 1, 21, 25]],
    "begin; run; rescue; retry; else; retry; ensure; retry; end\n" =>
      [["Invalid retry after else", 1, 34, 38], ["Invalid retry after ensure", 1, 49, 53]],
    "defined?(f(return 1))\n" => [["unexpected void value expression", 1, 12, 19]],
    "case x\nin a | b then true\nend\n" =>
      [["variable capture in alternative pattern", 2, 4, 4], ["variable capture in alternative pattern", 2, 8, 8]]
  }.freeze
  # The report stores these two modes under different names.
  ROW_KEYS = { syntax: :fuz, lint: :lint_syntax }.freeze

  module_function

  def offenses(source, version, mode)
    suffix = "\n(Using Ruby #{version} parser; configure using `TargetRubyVersion` parameter, under `AllCops`)"
    KNOWN.fetch(source).map do |message, line, first, last|
      { "cop_name" => "Lint/Syntax", "message" => mode == :check ? message : message + suffix, "severity" => "fatal",
        "location" => { "start_line" => line, "start_column" => first, "last_line" => line, "last_column" => last,
                        "length" => last - first + 1, "line" => line, "column" => first } }
    end
  end

  def known?(row)
    source, version = row.values_at(:source, :version)
    return false unless KNOWN.key?(source) && KNOWN_VERSIONS.include?(version)
    return false unless row.fetch(:reference).empty? && row.fetch(:failures).empty?

    row.fetch(:differences).all? do |mode, reasons|
      reasons == ["false_rejection"] && row.fetch(ROW_KEYS.fetch(mode, mode)) == offenses(source, version, mode)
    end
  end

  def guard(failed)
    known, unexpected = failed.partition { |row| known?(row) }
    warn JSON.generate(guard: { known: known.size, unexpected: unexpected.map { |row| row.values_at(:version, :name).join("/") } })
    unexpected.empty?
  end
end

if $PROGRAM_NAME == __FILE__
  extended = ARGV.delete("--extended")
  guard = ARGV.delete("--guard")
  abort "Usage: version_matrix.rb [--extended] [--guard]" unless ARGV.empty?

  require_relative "parser_harness"
  ParserHarness.run(extended ? %w[syntax edit version] : %w[version], versions: VersionMatrix::VERSIONS,
                    guard: guard ? VersionMatrix.method(:guard) : nil)
end
