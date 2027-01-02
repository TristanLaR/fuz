# frozen_string_literal: true

module ExtensionCoverage
  # A skipped correction can look identical to a correct no-op. Check the raw
  # file list for each pass before converting it to a path-keyed hash.
  def self.verify!(paths, files, pass)
    reported = files.map { |file| file.fetch("path") }
    return if reported.sort == paths.sort

    duplicates = reported.tally.select { |_, count| count > 1 }.keys
    abort "#{pass} file selection mismatch: missing #{(paths - reported).first(5)}, " \
          "unexpected #{(reported - paths).first(5)}, duplicates #{duplicates.first(5)}"
  end
end
