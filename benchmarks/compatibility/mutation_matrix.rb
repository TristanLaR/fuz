# frozen_string_literal: true

# Development only. Run with the benchmark bundle and SWEEP_BIN set.
require_relative "parser_harness"
require "ripper"

SEEDS = {
  keywords: 'client.post(path, body: payload, **headers, &callback)',
  command: 'logger.info "received", user.id, request: request.id',
  chain: 'account&.profile&.fetch(:name, "unknown") || fallback',
  index: 'records[key, limit] = buffer.take(limit)',
  method: 'def build(id, label = nil, active: true, **opts, &block)
  yield id, opts if block
end',
  forwarding: 'def self.dispatch(event, ...)
  router.public_send(event, ...)
end',
  endless: 'def total(items) = items.sum { |item| item.price * item.count }',
  setter: 'def title=(value)
  @title = value.to_s.strip
end',
  nested: 'module Billing
  class Invoice < Base
    attr_reader :amount
  end
end',
  singleton: 'class << self
  def current
    @current ||= new
  end
end',
  map: 'rows.filter_map do |row|
  next unless row.valid?
  row.fetch(:id)
end',
  reduce: 'pairs.each_with_object({}) do |(key, value), result|
  result[key] = value
end',
  block_local: 'tasks.each do |task; result|
  result = task.call
  log(result)
end',
  numbered: 'points.map { [_1.x, _1.y] }.sort_by(&:last)',
  lambda: 'normalize = ->(name, prefix: "") { prefix + name.strip.downcase }',
  destructure: 'first, (key, value), *rest = entries.shift(3)',
  swap: 'array[left], array[right] = array[right], array[left]',
  accumulate: 'counts[entry.kind] += entry.weight || 1',
  memoize: '@cache[key] ||= store.fetch(key) { build(key) }',
  conditional_write: 'session.user &&= users.find_by(id: token.id)',
  arithmetic: 'price = (subtotal - discount) * (1 + tax_rate) / 100.0',
  predicate: 'return false unless enabled? && (admin? || owner?(user))',
  ternary: 'color = active? ? theme.fetch(:active) : theme.default',
  branches: 'if user.admin?
  grant(user)
elsif user.pending?
  queue(user)
else
  deny(user)
end',
  cases: 'case status
when 200..299 then parse(body)
when 404 then nil
else raise Error, status.to_s
end',
  pattern: 'case payload
in { user: { id: }, tags: [first, *] }
  save(id, first)
else
  skip
end',
  match: 'response => { status: Integer => code, body: }',
  loop: 'while (line = input.gets)
  break if line.empty?
  output << line
end',
  iteration: 'for key, value in settings
  config[key.to_sym] = value
end',
  rescue_body: 'begin
  store.write(key, value)
rescue IOError, Timeout::Error => error
  warn error.message
ensure
  store.close
end',
  rescue_method: 'def lookup(key)
  cache.fetch(key)
rescue KeyError => e
  raise Missing, e.message
end',
  rescue_modifier: 'port = Integer(env.fetch("PORT")) rescue 3000',
  interpolation: 'message = "Hello, #{user.name.upcase} (#{user.id})"',
  quoted: 'label = %Q{#{name}: #{items.join(", ")}}',
  words: 'allowed = %i[read write delete] & user.permissions',
  regexp: 'match = /\A#{prefix}-(?<id>\d+)\z/i.match(input)',
  heredoc: 'query = <<~SQL
  SELECT * FROM orders
  WHERE account_id = #{account.id}
SQL
db.execute(query)',
  literal_doc: "text = <<\x27NOTE\x27\nKeep this text.\nNOTE\nputs text",
  hash: 'options = { **defaults, timeout: 5, "X-Id" => request.id }',
  array: 'args = [command, *flags, "--output", paths[1..]]',
  range: 'window = values[(offset + 1)...limit].compact',
  exception: 'raise ArgumentError, "bad id: #{id.inspect}" unless id.positive?',
  super_call: 'def initialize(name, **options)
  super(**options)
  @name = name
end',
  multiline: 'result = records
  .select { |r| r.active? }
  .map(&:id)
  .uniq',
  aliasing: 'class Entry
  alias_method :original_save, :save
  private :original_save
end'
}.freeze

def documents
  unique = {}
  SEEDS.each do |name, body|
    source = body + "\n"
    unique[source] = { name: name.to_s, seed: name, source: }
    offsets = [0]
    source.each_line { |line| offsets << offsets.last + line.bytesize }
    Ripper.lex(source).each_with_index do |((line, column), event, token, _), index|
      next if token.strip.empty?

      start = offsets.fetch(line - 1) + column
      raise "Bad offset in #{name}" unless source.byteslice(start, token.bytesize) == token

      edited = source.byteslice(0, start) + source.byteslice(start + token.bytesize..)
      unique[edited] ||= { name: "#{name}_#{index}", seed: name, source: edited,
                           deleted: { event:, token:, line:, column: column + 1 } }
    end
  end
  unique.values.to_h { |row| ["#{row[:name]}.rb", row] }
end

def collect(paths, mode, batches)
  code, complete, files, offenses = ParserHarness.invoke(paths, mode)
  cops = files.values.flatten.map { |o| o.fetch("cop_name") }.uniq
  unsupported = mode == :syntax && cops.include?("UnsupportedSyntax")
  expected = unsupported ? 2 : (offenses ? 1 : 0)
  failures = []
  failures << "exit" unless code == expected
  failures << "complete" unless complete == !unsupported
  failures << "unexpected_cop" unless (cops - ["Lint/Syntax", ("UnsupportedSyntax" if unsupported)]).empty?
  batches << { mode:, paths:, code:, expected:, complete:, failures: }
  files
rescue RuntimeError, JSON::ParserError, KeyError, TypeError => error
  batches << { mode:, paths:, error: error.message, failures: ["run_error"] }
  return { paths.first => nil } if paths.one?

  paths.each_slice((paths.size + 1) / 2).flat_map { |part| collect(part, mode, batches).to_a }.to_h
end

def classify(reference, sweep)
  return "run_error" unless reference && sweep
  return "unsupported" if sweep.any? { |o| o["cop_name"] == "UnsupportedSyntax" }
  return "false_clean" if reference.any? && sweep.empty?
  return "false_rejection" if reference.empty? && sweep.any?

  reference == sweep ? "exact" : "diagnostic_difference"
end

rows = documents
batches = []
Dir.mktmpdir("sweep-mutations") do |dir|
  Dir.chdir(dir) do
    File.write(".rubocop.yml", "AllCops:\n  TargetRubyVersion: 3.4\n  NewCops: disable\n")
    rows.each { |path, row| File.binwrite(path, row.fetch(:source)) }
    rows.keys.each_slice(128) do |paths|
      expected = collect(paths, :reference, batches)
      actual = collect(paths, :syntax, batches)
      paths.each do |path|
        reference = expected.fetch(path)
        sweep = actual.fetch(path)
        # Preserve every offense in report order, primary first.
        rows.fetch(path).merge!(reference:, sweep:, result: classify(reference, sweep),
                                differences: reference ? ParserHarness.compare(reference, sweep, :syntax) : ["run_error"])
      end
    end
  end
end

rows = rows.values
summary = {
  target: "3.4", rubocop: RuboCop::Version::STRING, ruby: RUBY_VERSION,
  seeds: SEEDS.size, documents: rows.size,
  invalid_seeds: rows.filter_map { |r| r[:name] unless r[:deleted] || r[:reference] == [] },
  rejected: rows.count { |r| r[:reference]&.any? },
  results: rows.map { |r| r[:result] }.tally,
  missed_by_token: rows.filter_map { |r| r.dig(:deleted, :event) if r[:result] == "false_clean" }.tally,
  failed_batches: batches.count { |b| b[:failures].any? }
}
warn summary.to_json
puts JSON.pretty_generate(summary:, batches:, rows:)
exit 1 unless summary[:results]["exact"] == rows.size && summary[:failed_batches].zero? && summary[:invalid_seeds].empty?
