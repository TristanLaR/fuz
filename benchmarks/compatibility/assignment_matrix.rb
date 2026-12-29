# frozen_string_literal: true

# Compare evaluation, target lists and partial edits in both parser families.
require_relative "parser_harness"

ParserHarness.run(%w[assignment], versions: %w[2.7 3.0 3.1 3.2 3.3 3.4 4.0])
