# frozen_string_literal: true

# Export SWEEP_BIN and source benchmarks/duplicate_hash_key/_env.sh with HERE
# set to its directory. Run bundle exec ruby benchmarks/compatibility/version_matrix.rb > report.json
require_relative "parser_harness"

extended = ARGV.delete("--extended")
abort "Usage: version_matrix.rb [--extended]" unless ARGV.empty?

ParserHarness.run(extended ? %w[syntax edit version] : %w[version],
                  versions: %w[2.7 3.0 3.1 3.2 3.3 3.4 4.0])
