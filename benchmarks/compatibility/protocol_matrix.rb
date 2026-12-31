# frozen_string_literal: true

# From repo root with FUZ_BIN exported and benchmark gems installed:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/protocol_matrix.rb)
# Exit 0 for parity, 1 for differences, 2 for a broken session.
require "json"
require "open3"
require "tmpdir"
require "timeout"
require "rubocop"
require_relative "lsp_command"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
COMMANDS = {
  reference: [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"],
  fuz: [File.realpath(ENV.fetch("FUZ_BIN"))]
}.freeze
ROOT = File.realpath(Dir.mktmpdir("fuz-protocol-"))
puts "Evidence in #{ROOT}"

class Session
  include LspCommand

  def initialize(side, protocol)
    @protocol = protocol
    @base = "#{ROOT}/#{protocol}-#{side}"
    @dir = "#{@base}-project"
    Dir.mkdir(@dir)
    File.write("#{@dir}/.rubocop.yml", <<~YAML)
      AllCops:
        DisabledByDefault: true
      Layout/TrailingWhitespace:
        Enabled: true
      Lint/DuplicateHashKey:
        Enabled: true
    YAML
    @command = COMMANDS.fetch(side)
    @steps = {}
    @id = 0
  end

  def run
    env = { "HOME" => @dir, "XDG_CONFIG_HOME" => @dir, "XDG_CACHE_HOME" => @dir,
            "RUBOCOP_OPTS" => nil, "RUBOCOP_CONFIG" => nil }
    @input, @output, wait = Open3.popen2(env, *@command, "--#{@protocol}", chdir: @dir,
                                        err: "#{@base}.stderr", pgroup: true)
    @input.binmode
    @output.binmode
    Timeout.timeout(30) do
      send(@protocol)
      @input.close
      @steps["exit"] = [@output.read, wait.value.exitstatus]
    end
    @steps
  rescue EOFError, Errno::EPIPE
    if @protocol == :mcp && wait.join(3) && File.read("#{@base}.stderr").include?("Unable to load `mcp` gem")
      return nil
    end
    raise
  ensure
    @input&.close
    @output&.close
    if wait&.alive?
      begin
        Process.kill("TERM", -wait.pid)
        Process.kill("KILL", -wait.pid) unless wait.join(1)
      rescue Errno::ESRCH
        # Exited during cleanup.
      end
      wait.join
    end
    File.write("#{@base}.json", JSON.pretty_generate(@steps))
  end

  def exchange(label, method, params = {}, notify: false)
    id = (@id += 1) unless notify
    body = JSON.generate({ jsonrpc: "2.0", method:, params:, id: }.compact)
    @input.write(@protocol == :lsp ? "Content-Length: #{body.bytesize}\r\n\r\n#{body}" : "#{body}\n")
    @input.flush
    return unless label

    if method == "workspace/executeCommand"
      edits = command_edits(id, reference: @command == COMMANDS[:reference])
      return @steps[label] = JSON.parse(JSON.generate(edits).gsub(@dir, "<project>"))
    end

    frames = @steps[label] = []
    loop do
      if @protocol == :lsp
        message = read_lsp_frame
      else
        message = JSON.parse(@output.readline)
      end
      frames << JSON.parse(JSON.generate(message).gsub(@dir, "<project>"))
      return message if notify || message["id"] == id
    end
  end

  def span(first, last)
    { start: { line: 0, character: first }, end: { line: 0, character: last } }
  end

  def lsp
    doc = { uri: "file://#{@dir}/sample.rb" }
    format = { textDocument: doc, options: { tabSize: 2, insertSpaces: true } }
    exchange("initialize", "initialize", { capabilities: {}, rootUri: "file://#{@dir}" })
    exchange(nil, "initialized", notify: true)
    exchange("before open", "textDocument/formatting", format)
    source = "puts 1  \n"
    opened = exchange("open", "textDocument/didOpen",
                      { textDocument: doc.merge(languageId: "ruby", version: 1, text: source) }, notify: true)
    diagnostics = opened.dig("params", "diagnostics") || []
    [nil, ["quickfix"], ["refactor"]].each do |only|
      exchange("actions #{only || 'all'}", "textDocument/codeAction",
               { textDocument: doc, range: span(6, 8), context: { diagnostics:, only: }.compact })
    end
    exchange("format", "textDocument/formatting", format)
    %w[rubocop.formatAutocorrects rubocop.formatAutocorrectsAll].each do |command|
      exchange(command, "workspace/executeCommand", { command:, arguments: [doc] })
    end
    prefix = "{ note: '🎉', key: 1, "
    offset = prefix.encode("UTF-16LE").bytesize / 2
    changes = {
      "unicode" => { text: "#{prefix}key: 2 }  \n" },
      "utf16 edit" => { range: span(offset, offset + 3), text: "other" },
      "syntax" => { text: "items = [\n" },
      "clean" => { text: "puts 1\n" }
    }
    changes.each_with_index do |(name, change), index|
      exchange(name, "textDocument/didChange",
               { textDocument: doc.merge(version: index + 2), contentChanges: [change] }, notify: true)
      exchange("format #{name}", "textDocument/formatting", format)
    end
    @steps["unicode ranges"] = @steps.fetch("unicode").first.dig("params", "diagnostics")&.map do |diagnostic|
      diagnostic.slice("code", "range")
    end
    @steps["utf16 formatted text"] = @steps.fetch("format utf16 edit").last.dig("result", 0, "newText")
    exchange(nil, "textDocument/didClose", { textDocument: doc }, notify: true)
    exchange("close and format", "textDocument/formatting", format)
    exchange("shutdown", "shutdown")
    exchange(nil, "exit", notify: true)
  rescue Errno::EPIPE
    raise unless @steps["shutdown"]&.last&.key?("result")
  end

  def mcp
    exchange("initialize", "initialize", { protocolVersion: "2025-06-18", capabilities: {},
                                          clientInfo: { name: "matrix", version: "1" } })
    exchange(nil, "notifications/initialized", notify: true)
    exchange("list", "tools/list")
    %w[inspection autocorrection].each do |tool|
      exchange(tool, "tools/call", { name: "rubocop_#{tool}", arguments: { source_code: "puts 1  \n" } })
    end
  end
end

def difference(a, b, path = "$")
  if a.is_a?(Hash) && b.is_a?(Hash)
    key = (a.keys | b.keys).find { |k| a.key?(k) != b.key?(k) || a[k] != b[k] }
    return difference(a.fetch(key, :absent), b.fetch(key, :absent), "#{path}.#{key}")
  elsif a.is_a?(Array) && b.is_a?(Array)
    i = (0...[a.size, b.size].max).find { |n| a.fetch(n, :absent) != b.fetch(n, :absent) }
    return difference(a.fetch(i, :absent), b.fetch(i, :absent), "#{path}[#{i}]")
  end
  "#{path} reference=#{a.inspect[0, 100]} fuz=#{b.inspect[0, 100]}"
end

status = 0
%i[lsp mcp].each do |protocol|
  expected = Session.new(:reference, protocol).run
  unless expected
    puts "SKIP MCP (pinned bundle lacks optional mcp gem)"
    next
  end
  actual = Session.new(:fuz, protocol).run
  failures = expected.keys.select { |key| expected[key] != actual.fetch(key) }
  puts "#{protocol}: #{failures.size}/#{expected.size} checks differ"
  puts "  matched #{(expected.keys - failures).join(', ')}"
  failures.each { |key| puts "  #{key} #{difference(expected[key], actual[key])}" }
  status = 1 if failures.any? && status.zero?
rescue StandardError => e
  warn "#{protocol}: #{e.full_message}"
  status = 2
end
exit status
