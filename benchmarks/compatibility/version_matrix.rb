# frozen_string_literal: true

require_relative "parser_harness"

extended = ARGV.delete("--extended")
abort "Usage: version_matrix.rb [--extended]" unless ARGV.empty?

ParserHarness.run(extended ? %w[syntax edit version] : %w[version], versions: %w[2.7 3.0 3.1 3.2 3.3 3.4 4.0])
