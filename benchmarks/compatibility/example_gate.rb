# frozen_string_literal: true

module ExampleGate
  PINS = %w[rubocop_version target_ruby config_mode].freeze
  DIGESTS = %w[corpus_sha256 fixture_set_sha256].freeze
  ID = %w[kind cop fixture].freeze
  module_function

  def outcome(kind, row, bucket)
    result = row.slice("cop", "fixture", "fix_flag", "expected_sha256", "actual_sha256",
                       "source_preserved", "unsafe_recheck", "status", "complete")
    unless bucket == "match"
      result.merge!(row.slice("reason", "missing", "extra", "diagnostics"))
    end
    result.merge("kind" => kind, "bucket" => bucket)
  end

  def digest(value)
    raise "Invalid SHA-256 in comparison" unless /\A[0-9a-f]{64}\z/.match?(value)
    value
  end

  def run_pins(name)
    keys = DIGESTS + ["reference_ruby"]
    keys << "plugin_manifest" if name.start_with?("plugin_")
    keys
  end

  def index(report)
    PINS.each { |key| raise "Missing #{key}" if report.fetch(key).to_s.empty? }
    digest(report.fetch("fuz_sha256"))
    runs = report.fetch("runs")
    VerifyExamples.aggregate(runs)
    runs.to_h do |name, run|
      DIGESTS.each { |key| digest(run.fetch(key)) }
      run_pins(name).each { |key| raise "Missing #{key}" if run.fetch(key).to_s.empty? }
      cases = {}
      run.fetch("cases").each do |row|
        key = row.fetch_values(*ID)
        raise "Invalid fixture identity" unless key.all? { |v| v.is_a?(String) && !v.empty? }
        raise "Duplicate fixture in #{name}: #{key}" if cases.key?(key)
        raise "Unknown outcome" unless VerifyExamples::TOTALS.include?(row.fetch("bucket"))
        if row["kind"] == "corrections"
          raise "Invalid correction flag" unless %w[--fix -A].include?(row.fetch("fix_flag"))
          digest(row.fetch("expected_sha256")) if %w[match mismatch].include?(row["bucket"])
          actual = row.fetch("actual_sha256")
          digest(actual) if actual || row["bucket"] == "match"
        elsif row["kind"] == "diagnostics"
          digest(row.fetch("expected_sha256"))
        else
          raise "Unknown comparison kind"
        end
        cases[key] = row
      end
      %w[diagnostics corrections].each do |kind|
        counts = cases.values.select { |row| row["kind"] == kind }.map { |row| row["bucket"] }.tally
        raise "Invalid #{name} inventory" if counts.empty? || counts != run.fetch(kind).reject { |_, n| n.zero? }
      end
      [name, cases]
    end
  end

  def compare(previous, current)
    before = index(previous)
    after = index(current)
    changes = []
    resolved = []
    pins = PINS.to_h { |key| [key, [previous.fetch(key), current.fetch(key)]] }
    before.each do |name, old|
      fresh = after.fetch(name)
      run_pins(name).each do |key|
        pins["#{name}.#{key}"] = [previous, current].map { |doc| doc.fetch("runs").fetch(name).fetch(key) }
      end
      (old.keys | fresh.keys).each do |id|
        a = old[id]
        b = fresh[id]
        next if a == b

        detail = { "run" => name, "before" => a, "after" => b }
        if a && !%w[match rejected invalid_reference].include?(a["bucket"]) && b && b["bucket"] == "match" &&
           a.slice("fix_flag", "expected_sha256") == b.slice("fix_flag", "expected_sha256")
          resolved << detail
        else
          changes << detail
        end
      end
    end
    drift = pins.reject { |_, (a, b)| a == b }
    { "passed" => changes.empty? && drift.empty?, "input_changes" => drift,
      "changes" => changes, "resolved" => resolved }
  end
end
