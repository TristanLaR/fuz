# frozen_string_literal: true

require "json"

# Fuz withholds some corrections that RuboCop applies. Keep those reviewed
# cases in a short list so that every other difference fails. Matches are
# only counted, which also catches a corpus that silently shrinks.
module KnownDifferences
  FIELDS = %w[run kind cop fixture bucket actual_sha256].freeze
  module_function

  # RuboCop's own failures can vary by platform and say nothing about Fuz.
  def rows(result)
    result.fetch("runs").flat_map do |name, run|
      run.fetch("exceptions").reject { |row| row.fetch("bucket") == "invalid_reference" }
         .map { |row| row.merge("run" => name).slice(*FIELDS).compact }
    end.sort_by { |row| row.fetch_values("run", "kind", "cop", "fixture") }
  end

  def cases(result)
    result.fetch("runs").transform_values { |run| run.fetch("cases").size }
  end

  # One case per line keeps review diffs small.
  def dump(result)
    lines = rows(result).map { |row| "    #{JSON.generate(row)}" }
    "{\n  \"cases\": #{JSON.generate(cases(result))},\n  \"differences\": [\n#{lines.join(",\n")}\n  ]\n}\n"
  end

  # A listed difference that disappeared also fails. Leaving it in the list
  # would hide the same regression later.
  def compare(known, result)
    before = known.fetch("differences")
    after = rows(result)
    counts = [known.fetch("cases"), cases(result)]
    added = after - before
    missing = before - after
    { "passed" => added.empty? && missing.empty? && counts.uniq.one?,
      "added" => added, "missing" => missing, "cases" => counts }
  end

  def report(outcome)
    before, after = outcome.fetch("cases")
    warn "Case counts changed from #{before} to #{after}" unless before == after
    %w[added missing].each do |label|
      outcome.fetch(label).first(40).each { |row| warn "#{label}: #{row.fetch_values('kind', 'cop', 'fixture', 'bucket').join(' ')}" }
    end
    warn "#{outcome.fetch('added').size} new and #{outcome.fetch('missing').size} missing differences"
  end
end
