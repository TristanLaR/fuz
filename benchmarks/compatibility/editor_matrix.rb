# frozen_string_literal: true

# With the benchmark bundle and FUZ_BIN set, run bundle exec ruby benchmarks/compatibility/editor_matrix.rb
# stdout is JSON. Exit 0 for parity, 1 for differences, 2 for session failures.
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
DISK = "puts :saved\n"
CONFIG = <<~YAML
  AllCops:
    DisabledByDefault: true
  Layout/TrailingWhitespace:
    Enabled: true
  Style/StringLiterals:
    Enabled: true
    EnforcedStyle: double_quotes
  Lint/DuplicateHashKey:
    Enabled: true
YAML
BUFFERS = {
  "open" => DISK,
  "mixed" => "puts '🧭'  \nputs({ a: 1, a: 2 })\n",
  "replace" => "puts :new\nputs '🚲🚲'   ",
  "broken" => "puts '🧭'  \nputs(]  \n",
  "recovered" => "puts 'back'  \n",
  "disabled" => "puts 'skip' # rubocop:disable Style/StringLiterals, Layout/TrailingWhitespace  \n"
}.freeze

class Editor
  include LspCommand

  attr_reader :steps

  def initialize(dir)
    @dir = dir
    @doc = { uri: "file://#{dir}/editor.rb" }
    @steps = {}
    @id = 0
  end

  def run(command, options)
    @reference = command == COMMANDS[:reference]
    env = { "HOME" => @dir, "XDG_CONFIG_HOME" => @dir, "XDG_CACHE_HOME" => @dir,
            "RUBOCOP_OPTS" => nil, "RUBOCOP_CONFIG" => nil }
    @input, @output, wait = Open3.popen2(env, *command, "--lsp", chdir: @dir,
                                        err: "#{@dir}/stderr", pgroup: true)
    @input.binmode
    @output.binmode
    Timeout.timeout(30) do
      request("initialize", "initialize", capabilities: {}, rootUri: "file://#{@dir}",
              initializationOptions: options)
      notify("initialized", {})
      BUFFERS.each_with_index { |(label, text), i| snapshot(label, text, i + 1) }
      notify("textDocument/didClose", textDocument: @doc)
      request("shutdown", "shutdown", {})
      @input.close
      @steps["exit"] = [@output.read, wait.value.exitstatus]
      @steps["disk"] = File.read("#{@dir}/editor.rb")
    end
  ensure
    @input&.close
    @output&.close
    if wait&.alive?
      begin
        Process.kill("TERM", -wait.pid)
        Process.kill("KILL", -wait.pid) unless wait.join(1)
      rescue Errno::ESRCH
        # Already exited.
      end
      wait.join
    end
  end

  private

  def notify(method, params, id = nil)
    body = JSON.generate({ jsonrpc: "2.0", method:, params:, id: }.compact)
    @input.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
    @input.flush
  end

  def request(label, method, params)
    notify(method, params, @id += 1)
    if method == "workspace/executeCommand"
      return @steps[label] = command_edits(@id, reference: @reference)
    end

    frames = @steps[label] = []
    loop do
      frame = read_lsp_frame
      frames << frame
      return frames if frame["id"] == @id
    end
  end

  def snapshot(label, text, version)
    doc = @doc.merge(version:)
    if version == 1
      notify("textDocument/didOpen", textDocument: doc.merge(languageId: "ruby", text:))
    else
      notify("textDocument/didChange", textDocument: doc, contentChanges: [{ text: }])
    end
    # Formatting serves as a barrier even if diagnostics are missing.
    frames = request("#{label}/format", "textDocument/formatting",
                     textDocument: @doc, options: { tabSize: 2, insertSpaces: true })
    publications = @steps["#{label}/publish"] = frames.shift(frames.size - 1)
    diagnostics = publications.last&.dig("params", "diagnostics") || []
    return if version == 1

    range = { start: { line: 0, character: 0 },
              end: { line: text.count("\n"), character: text.split("\n", -1).last.encode("UTF-16LE").bytesize / 2 } }
    request("#{label}/actions", "textDocument/codeAction", textDocument: @doc, range:,
            context: { diagnostics:, only: ["quickfix"] })
    %w[formatAutocorrects formatAutocorrectsAll].each do |name|
      request("#{label}/#{name}", "workspace/executeCommand", command: "rubocop.#{name}", arguments: [@doc])
    end
  end
end

status = 0
report = {}
{ default: {}, lint: { lintMode: true }, layout: { layoutMode: true },
  contextual: {}, suppressed: {}, whitespace: {}, modern: {}, combined: { lintMode: true, layoutMode: true } }.each do |mode, options|
  config = CONFIG.dup
  config.sub!("  DisabledByDefault:", "  TargetRubyVersion: 3.4\n  DisabledByDefault:") if mode == :modern
  if %i[contextual suppressed].include?(mode)
    config.sub!("  EnforcedStyle:", "  AutoCorrect: #{mode == :contextual ? 'contextual' : 'disabled'}\n  EnforcedStyle:")
  end
  if mode == :whitespace
    config.sub!("Layout/TrailingWhitespace:", "Layout/TrailingWhitespace:\n  AutoCorrect: disabled")
  end
  row = report[mode] = { config:, options:, buffers: BUFFERS }
  COMMANDS.each do |side, command|
    Dir.mktmpdir("editor-") do |tmp|
      dir = File.realpath(tmp)
      File.write("#{dir}/.rubocop.yml", config)
      File.write("#{dir}/editor.rb", DISK)
      editor = Editor.new(dir)
      begin
        editor.run(command, options)
      rescue StandardError => e
        (row[:error] ||= {})[side] = [e.message, File.read("#{dir}/stderr").slice(0, 2000)]
        status = 2
      ensure
        row[side] = JSON.parse(JSON.generate(editor.steps).gsub(dir, "<project>"))
      end
    end
  end
  row[:differences] = (row[:reference].keys | row[:fuz].keys).reject { |key| row[:reference][key] == row[:fuz][key] }
  status = 1 if status.zero? && row[:differences].any?
end
puts JSON.pretty_generate(report)
exit status
