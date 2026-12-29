# frozen_string_literal: true

# Export SWEEP_BIN and source benchmarks/duplicate_hash_key/_env.sh with HERE
# set to its directory. Run bundle exec ruby benchmarks/compatibility/syntax_matrix.rb > report.json
require_relative "parser_harness"
ParserHarness.run(%w[syntax], individual: true)
