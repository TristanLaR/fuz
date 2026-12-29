# frozen_string_literal: true

require "digest"

# Collect host load outside the timer. Do not discard observations based on
# machine load. A reproducible report includes every sample, even outliers.
module Measurement
  module_function

  def load_averages
    values = if File.file?("/proc/loadavg")
               File.read("/proc/loadavg")
             elsif RUBY_PLATFORM.include?("darwin")
               IO.popen(%w[/usr/sbin/sysctl -n vm.loadavg], &:read)
             end
    values&.scan(/\d+(?:\.\d+)?/)&.first(3)&.map(&:to_f)
  rescue SystemCallError
    nil
  end

  # Rotate the warm-up independently of the timed order. Six timed rounds
  # put each of three tools first, middle and last twice.
  def order(names, round)
    return names if round.zero?

    orders = names.permutation.to_a
    orders.fetch((round - 1) % orders.length)
  end

  # The RuboCop comparison omits Sweep-specific edit payloads. Match the
  # entire output too, across both releases and all cache states for each
  # source revision. Hashing runs after the timer stops.
  def check_output!(outputs, revision, raw)
    stamp = { bytes: raw.bytesize, sha256: Digest::SHA256.hexdigest(raw) }
    outputs[revision] ||= stamp
    raise "Sweep JSON changed at revision #{revision}" unless outputs.fetch(revision) == stamp
  end

  def fingerprints(paths)
    paths.to_h do |path|
      st = File.lstat(path)
      raise "Expected a regular cache file" unless st.file?

      [path, [st.dev, st.ino, st.mtime.to_r, st.size]]
    end
  end

  def replacements(before, after)
    raise "The warm result cache lost entries" unless (before.keys - after.keys).empty?

    after.count { |name, stat| before[name] != stat }
  end
end
