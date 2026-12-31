# frozen_string_literal: true

# ruby benchmarks/compatibility/lsp_dense.rb BASELINE CANDIDATE
# Fresh process per sample. Includes startup, lint, serialization, pipe I/O
# and shutdown. This does not isolate position conversion or warm editor latency.
require "json"
require "open3"
require "tmpdir"

def frame(method, params, id = nil)
  body = JSON.generate({ jsonrpc: "2.0", method: method, params: params, id: id }.compact)
  "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
end

def session(dir, source)
  doc = { uri: "file://#{dir}/dense.rb", languageId: "ruby", version: 1, text: source }
  frame("initialize", { capabilities: {}, rootUri: "file://#{dir}" }, 1) +
    frame("initialized", {}) + frame("textDocument/didOpen", { textDocument: doc }) +
    frame("shutdown", nil, 2) + frame("exit", nil)
end

def run(binary, mode, dir, input)
  output, status = Open3.capture2(binary, mode, "--only", "Layout/SpaceAfterComma",
                                 chdir: dir, stdin_data: input, binmode: true)
  raise "#{binary} #{mode} failed: #{status}" unless status.success?
  output
end

def validate(output, count)
  messages = []
  until output.empty?
    header, _, output = output.partition("\r\n\r\n")
    messages << JSON.parse(output.slice!(0, Integer(header[/Content-Length: (\d+)/i, 1])))
  end
  raise "Unexpected LSP session" unless messages.size == 3 && messages.first["id"] == 1 &&
    messages.last["id"] == 2 && messages.none? { |m| m.key?("error") }

  publish = messages[1]
  diagnostics = publish.dig("params", "diagnostics") || []
  raise "Expected #{count} diagnostics, got #{diagnostics.size}" unless
    publish["method"] == "textDocument/publishDiagnostics" && diagnostics.size == count &&
    diagnostics.all? { |d| d["code"] == "Layout/SpaceAfterComma" }
  messages.first
end

abort "Usage: ruby #{$PROGRAM_NAME} BASELINE CANDIDATE" unless ARGV.size == 2
binaries = ARGV.map { |path| File.realpath(path) }
sources = { "short" => "p ['😀',1]\n" * 500 }
[500, 1000, 5000].each { |n| sources[n] = "p ['😀'#{',1' * n}]\n" }
$stdout.sync = true
Dir.mktmpdir("fuz-lsp-dense") do |dir|
  cases = %w[server --lsp].product(sources.keys).map do |mode, label|
    input = session(dir, sources.fetch(label))
    baseline, candidate = binaries.map { |binary| run(binary, mode, dir, input) }
    replies = [baseline, candidate]
    init = replies.map { |reply| validate(reply, label == "short" ? 500 : label) }
    if init.first != init.last && mode == "server"
      flags = init.map { |m| m.dig("result", "capabilities", "diagnosticProvider").delete("interFileDependencies") }
      puts "initialize interFileDependencies: #{flags.inspect}"
    end
    raise "Unexpected initialize difference" unless init.first == init.last
    tails = replies.map do |reply|
      header, _, body = reply.partition("\r\n\r\n")
      body.byteslice(Integer(header[/Content-Length: (\d+)/i, 1])..-1)
    end
    raise "#{mode} #{label}: responses differ" unless tails.first == tails.last
    puts "#{mode} #{label}: identical diagnostics and shutdown (#{tails.first.bytesize} bytes)"
    [mode, label, input, replies]
  end

  puts "Median wall ms over 5 runs (short = 500 one-comma lines)"
  cases.each do |mode, label, input, expected|
    samples = [[], []]
    5.times do |round|
      (round.even? ? [0, 1] : [1, 0]).each do |i|
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        output = run(binaries[i], mode, dir, input)
        samples[i] << 1000 * (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start)
        raise "#{mode} #{label}: response changed" unless output == expected[i]
      end
    end
    before, after = samples.map { |times| times.sort[2] }
    printf "%-6s %5s baseline %.2f candidate %.2f speedup %.2fx\n", mode, label, before, after, before / after
  end
end

# Local verification, 2026-12-31, macOS arm64, Ruby 2.6.10. Both report 0.5.5.
# Original SHA256 4c560ba603d09240d8c1c6b4c60fc9dedbc675b4f4df6237dc0dcd88a24a590b
# a833806 SHA256 fb0a39d7d7950fc81d038277bd72441b6c218c87e26bbb63ac446babd4206394
# Diagnostics and shutdown matched byte for byte in all eight cases. Native
# initialize changed diagnosticProvider.interFileDependencies from false to true.
# Median ms, original -> candidate, in order short / 500 / 1000 / 5000:
# server  68.69 -> 56.56 | 62.21 -> 113.48 | 144.01 -> 57.50 | 2378.38 -> 87.81
# --lsp  115.14 -> 124.07 | 99.26 -> 187.90 | 639.51 -> 227.79 | 4560.26 -> 439.97
# Busy shared host (one-minute load average 99.52 during run). Treat small
# cases as noisy. These binaries include other changes besides issue #88.
