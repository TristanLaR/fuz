# frozen_string_literal: true

# The pinned native NitroCop JSON format only carries the start position.
# Compare its entire shared diagnostic against RuboCop. Sweep can additionally
# be held to the exact end position, length, severity, and correctability.
module FullDiagnostics
  module_function

  def path(name)
    name.delete_prefix("./")
  end

  def validate(tool, raw, status, expected)
    doc = JSON.parse(raw)
    raise "#{tool} incomplete" if doc["complete"] == false
    raise "#{tool} skipped rules" if doc.dig("skipped", "total").to_i.positive?

    if tool == :nitrocop
      raise "Missing NitroCop skip count" unless doc.fetch("skipped").fetch("total").zero?
      summary = doc.fetch("metadata")
      count = summary.fetch("files_inspected")
      rows = doc.fetch("offenses").map do |o|
        raise "Unexpected correction" if o.fetch("corrected")
        [o.fetch("cop_name"), path(o.fetch("path")), o.fetch("line"),
         o.fetch("column") + 1, o.fetch("severity"), o.fetch("message")]
      end
      raise "Unknown file in NitroCop report" unless (rows.map { |r| r[1] } - expected).empty?
    else
      files = doc.fetch("files")
      raise "#{tool} file list differs" unless files.map { |f| path(f.fetch("path")) }.sort == expected
      summary = doc.fetch("summary")
      count = summary.fetch("inspected_file_count")
      rows = files.flat_map do |f|
        f.fetch("offenses").map do |o|
          raise "Unexpected correction" if o.fetch("corrected")
          loc = o.fetch("location")
          cop = o.fetch("cop_name")
          [cop, path(f.fetch("path")), loc.fetch("start_line"), loc.fetch("start_column"),
           o.fetch("severity")[0].upcase, o.fetch("message").delete_prefix("#{cop}: "),
           loc.fetch("last_line"), loc.fetch("last_column"), loc.fetch("length"),
           o.fetch("severity"), o.fetch("correctable")]
        end
      end
    end
    raise "#{tool} inspected #{count} of #{expected.size}" unless count == expected.size
    raise "#{tool} inconsistent count" unless rows.size == summary.fetch("offense_count")
    raise "#{tool} inconsistent exit: #{status}" unless status == (rows.empty? ? 0 : 1)
    rows
  end

  def project(tool, rows)
    tool == :nitrocop ? rows.map { |row| row.take(6) } : rows
  end

  # Retain repeated offenses at the same location. Only return positive counts.
  def difference(left, right)
    counts = Hash.new(0)
    samples = []
    left.each do |row, multiplicity|
      n = multiplicity - right.fetch(row, 0)
      next unless n.positive?

      counts[row.first] += n
      samples << [*row.take(5), row[5][0, 180], *row.drop(6), n] if samples.size < 4
    end
    { count: counts.values.sum, by_rule: counts.sort.to_h, samples: samples }
  end

  def compare(gold, actual, tool)
    reference = project(tool, gold).tally
    observations = actual.tally
    { missing: difference(reference, observations), extra: difference(observations, reference),
      match: reference == observations }
  end
end
