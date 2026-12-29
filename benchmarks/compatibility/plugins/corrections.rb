# frozen_string_literal: true

module PluginCorpus
  def source(dir, path)
    file = File.join(dir, path)
    [File.binread(file), File.stat(file).mode & 0o7777]
  end

  def difference(path, left, right)
    example = { path: path, modes: [left.last, right.last].map { |mode| "%04o" % mode } }
    return example if left.first == right.first

    lines = [left, right].map { |bytes, _| bytes.lines }
    index = 0
    index += 1 while lines.first[index] == lines.last[index]
    start = [index - 2, 0].max
    context = lines.map do |side|
      side[start..index + 2].map { |line| line.force_encoding("UTF-8").scrub }
    end
    example.merge(first_line: index + 1, context_start: start + 1, reference: context.first, sweep: context.last)
  end

  def compare_sources(base, reference, native, paths, samples)
    counts = { reference_changed: 0, sweep_changed: 0, different: 0, bytes: 0, modes: 0 }
    examples = []
    paths.each do |path|
      original, left, right = [base, reference, native].map { |dir| source(dir, path) }
      counts[:reference_changed] += 1 unless original == left
      counts[:sweep_changed] += 1 unless original == right
      next if left == right

      counts[:different] += 1
      counts[:bytes] += 1 unless left.first == right.first
      counts[:modes] += 1 unless left.last == right.last
      examples << difference(path, left, right) if examples.size < samples
    end
    counts.merge(equal: counts[:different].zero?, examples: examples)
  end

  # Development-only. Each command edits its own copy, never the installed gems.
  def autocorrect(base, paths, commands, flag, samples, save)
    dirs = %w[reference sweep].map do |name|
      dir = File.join(File.dirname(base), name)
      FileUtils.cp_r(base, dir, preserve: true)
      dir
    end
    failures = []
    pairs = dirs.zip(commands)
    runs = pairs.map { |dir, cmd| scan(dir, [*cmd, flag, "."], paths, correcting: true, failures: failures) }
    sources = compare_sources(base, *dirs, paths, samples)
    rechecks = pairs.map { |dir, cmd| scan(dir, [*cmd, "."], paths, failures: failures) }
    report = compare(*runs, samples)
    report[:mode] = flag
    report[:corrected] = compare(*runs.map { |rows| rows.select(&:last) }, samples)
    report[:sources] = sources
    report[:recheck] = compare(*rechecks, samples)
    report[:failures] = failures
    report[:equal] &&= failures.empty? && sources[:equal] && report[:recheck][:equal]
    if save
      Dir.mkdir(save, 0o700)
      dirs.each { |dir| FileUtils.cp_r(dir, save, preserve: true) }
    end
    report
  end
end
