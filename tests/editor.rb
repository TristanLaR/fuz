# frozen_string_literal: true

require "timeout"

class FuzCliTest
  VERSIONED_CLIENT = {
    workspace: { workspaceEdit: { documentChanges: true } },
    textDocument: { publishDiagnostics: { versionSupport: true } }
  }.freeze

  def test_rubocop_mode_does_not_report_chmod_as_a_source_edit
    project_config("Lint/ScriptPermission:\n  Enabled: true\n")
    source = "#!/usr/bin/env ruby\nputs 1\n"
    write("script.rb", source)
    path = File.join(@dir, "script.rb")
    File.chmod(0o644, path)
    args = %w[--only Lint/ScriptPermission --format json]
    %w[--display-only-correctable --display-only-safe-correctable].each do |flag|
      result = JSON.parse(invoke(0, *args, flag, "script.rb").first)
      assert_equal 0, result.fetch("summary").fetch("offense_count")
    end
    [[], ["-a"]].each do |flags|
      assert_equal 0o644, File.stat(path).mode & 0o777
      result = JSON.parse(invoke(1, *args, *flags, "script.rb").first)
      rows = result.fetch("files").first.fetch("offenses")
      assert_equal 1, rows.size
      assert_equal "Lint/ScriptPermission", rows.first.fetch("cop_name")
      assert_equal false, rows.first.fetch("correctable")
      assert_equal false, rows.first.fetch("corrected")
    end
    assert_equal 0o755, File.stat(path).mode & 0o777
    assert_equal source, File.binread(path)
  end

  def test_script_permission_is_a_projected_correction
    write("script.rb", "#!/usr/bin/env ruby\nputs 1\n")
    path = File.join(@dir, "script.rb")
    File.chmod(0o644, path)
    mode = -> { File.stat(path).mode & 0o777 }
    original = File.binread(path)
    args = %w[check --only Lint/ScriptPermission]
    assert_includes invoke(1, *args, "script.rb").first, "doesn't have execute permission"
    assert_includes invoke(1, *args, "--diff", "script.rb").first, "old mode 100644\nnew mode 100755"
    assert_equal 0o644, mode.call
    write("partial.rb", "items = [")
    invoke(2, *args, "-a", "script.rb", "partial.rb")
    assert_equal 0o755, mode.call
    File.chmod(0o644, path)
    invoke(0, *args, "--stdin", "script.rb", input: original)
    invoke(0, *args, "-a", "script.rb")
    assert_equal 0o755, mode.call
    assert_equal original, File.binread(path)
    invoke(0, *args, "script.rb")
    File.chmod(0o644, path)
    project_config("Lint/ScriptPermission:\n  Enabled: true\n  AutoCorrect: disabled\n")
    invoke(1, *args, "-a", "script.rb")
    assert_equal 0o644, mode.call
  end

  def with_language_server(command = "server", rules: "#{COP},Layout/TrailingWhitespace", isolated: true)
    env = { "PATH" => "" }
    args = [command, ("--isolated" if isolated), "--only", rules].compact
    Open3.popen3(env, @exe, *args, chdir: @dir, unsetenv_others: true) do |stdin, stdout, stderr, wait|
      send_frame = lambda do |fields|
        body = JSON.generate({ jsonrpc: "2.0" }.merge(fields))
        stdin.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
        stdin.flush
      end
      send_message = lambda do |method, params, id = nil|
        send_frame.call({ method:, params:, id: }.compact)
      end
      read_message = lambda do
        Timeout.timeout(15) do
          line = stdout.gets
          assert_match(/\AContent-Length: [0-9]+\r\n\z/, line)
          length = Integer(line.split.last, 10)
          assert_equal "\r\n", stdout.gets
          JSON.parse(stdout.read(length))
        end
      end
      begin
        yield send_message, read_message, send_frame
        send_message.call("shutdown", nil, 99)
        assert_equal({ "jsonrpc" => "2.0", "id" => 99, "result" => nil }, read_message.call)
        send_message.call("exit", nil)
        stdin.close
        assert_equal 0, Timeout.timeout(15) { wait.value.exitstatus }
        assert_empty stderr.read
      ensure
        stdin.close unless stdin.closed?
        Process.kill("TERM", wait.pid) if wait.alive?
      end
    end
  end

  def test_language_server_buffers_utf16_edits_and_formatting
    path = File.join(@dir, "edit.rb")
    uri = "file://#{path}"
    buffer = "{ note: '🎉', key: 1, key: 2 }  \n"
    start = buffer[0...buffer.rindex("key")].encode("UTF-16LE").bytesize / 2
    doc = { uri: }
    with_language_server do |send_message, receive|
      send_message.call("initialize", { capabilities: {} }, 1)
      assert_equal "utf-16", receive.call.dig("result", "capabilities", "positionEncoding")
      send_message.call("initialized", {})
      send_message.call("textDocument/didOpen", { textDocument: doc.merge(version: 1, languageId: "ruby", text: buffer) })
      published = receive.call
      assert_equal "textDocument/publishDiagnostics", published["method"]
      findings = published.dig("params", "diagnostics")
      assert_equal [COP, "Layout/TrailingWhitespace"], findings.map { |row| row.fetch("code") }
      duplicate = findings.first
      assert_equal start, duplicate.dig("range", "start", "character")
      assert_equal start + 3, duplicate.dig("range", "end", "character")
      send_message.call("textDocument/formatting", { textDocument: doc, options: { tabSize: 2, insertSpaces: true } }, 2)
      assert_equal buffer.rstrip + "\n", receive.call.dig("result", 0, "newText")
      send_message.call("textDocument/codeAction", { textDocument: doc, range: findings.last["range"],
        context: { only: %w[refactor quickfix], diagnostics: [findings.last] } }, 3)
      assert_equal "", receive.call.dig("result", 0, "edit", "changes", uri, 0, "newText")
      change = { textDocument: doc.merge(version: 2), contentChanges: [{ range: duplicate["range"], text: "other" }] }
      send_message.call("textDocument/didChange", change)
      assert_equal ["Layout/TrailingWhitespace"], receive.call.dig("params", "diagnostics").map { |row| row["code"] }
      send_message.call("textDocument/didChange", { textDocument: doc.merge(version: 3), contentChanges: [{ text: "partial = {\n" }] })
      assert_equal "SyntaxError", receive.call.dig("params", "diagnostics", 0, "code")
      send_message.call("textDocument/didClose", { textDocument: doc })
      assert_equal [], receive.call.dig("params", "diagnostics")
    end
    assert_equal SAMPLE, File.read(path)
  end

  def test_language_server_versions_code_actions_for_capable_clients
    uri = "file://#{File.join(@dir, "edit.rb")}"
    doc = { uri: }
    with_language_server do |send_message, receive|
      send_message.call("initialize", { capabilities: VERSIONED_CLIENT }, 1)
      receive.call
      send_message.call("textDocument/didOpen", { textDocument: doc.merge(version: 4, text: "puts 1  \n") })
      finding = receive.call.dig("params", "diagnostics", 0)
      send_message.call("textDocument/codeAction", { textDocument: doc, range: finding["range"], context: { diagnostics: [] } }, 2)
      edits = receive.call.fetch("result").map { |action| action.fetch("edit") }
      assert_equal 2, edits.size
      edits.each do |edit|
        refute edit.key?("changes")
        assert_equal({ "uri" => uri, "version" => 4 }, edit.dig("documentChanges", 0, "textDocument"))
      end
    end
  end

  def test_disable_actions_respect_literal_boundaries
    project_config("Layout/LineLength:\n  Enabled: true\n  Max: 20\n  AllowHeredoc: false\n")
    body = "abcdefghijklmnopqrstuvwxyz"
    sources = ["text = \"first\n#{body}\nlast\"\n", "text = <<TEXT\n#{body}\nTEXT\n",
               "text = %Q(first\n#{body}\nlast)\n", "text = \"🎉#{body}\"\r\n"]
    with_language_server("--lsp", rules: "Layout/LineLength", isolated: false) do |send_message, receive|
      send_message.call("initialize", { capabilities: VERSIONED_CLIENT }, 1)
      receive.call
      sources.each_with_index do |source, i|
        doc = { uri: "file://#{@dir}/literal#{i}.rb" }
        send_message.call("textDocument/didOpen", { textDocument: doc.merge(version: 5, text: source) })
        params = receive.call.fetch("params")
        assert_equal 5, params.fetch("version")
        finding = params.fetch("diagnostics").find { |d| d["code"] == "Layout/LineLength" }
        actions = finding.fetch("data").fetch("code_actions")
        query = { textDocument: doc, range: finding["range"], context: { diagnostics: [finding] } }
        send_message.call("textDocument/codeAction", query, i + 2)
        assert_equal actions, receive.call.fetch("result")
        disable = actions.find { |a| a["title"].start_with?("Disable ") }
        if i < 3
          assert_nil disable
          next
        end

        change = disable.dig("edit", "documentChanges", 0)
        assert_equal 5, change.dig("textDocument", "version")
        edit = change.fetch("edits").first
        point = { "line" => 0, "character" => source.chomp.encode("UTF-16LE").bytesize / 2 }
        assert_equal({ "start" => point, "end" => point }, edit.fetch("range"))
        updated = source.chomp + edit.fetch("newText") + "\r\n"
        assert_equal source.chomp + " # rubocop:disable Layout/LineLength\r\n", updated
        send_message.call("textDocument/didChange", { textDocument: doc.merge(version: 6), contentChanges: [{ text: updated }] })
        refute receive.call.dig("params", "diagnostics").any? { |d| d["code"] == "Layout/LineLength" }
      end
    end
  end

  def test_rubocop_lsp_returns_only_buffer_edits
    path = File.join(@dir, "edit.rb")
    uri = "file://#{path}"
    doc = { uri: }
    format = { textDocument: doc, options: {} }
    with_language_server("--lsp") do |send_message, receive, send_frame|
      send_message.call("initialize", { capabilities: {} }, 1)
      capabilities = receive.call.dig("result", "capabilities")
      assert_equal 2, capabilities.dig("textDocumentSync", "change")
      commands = %w[rubocop.formatAutocorrects rubocop.formatAutocorrectsAll]
      assert_equal commands, capabilities.dig("executeCommandProvider", "commands")
      send_message.call("textDocument/formatting", format, 2)
      assert_equal [], receive.call.fetch("result")
      send_message.call("textDocument/didOpen", { textDocument: doc.merge(version: 5, text: "puts '🎉'  \n") })
      params = receive.call.fetch("params")
      refute params.key?("version")
      finding = params.fetch("diagnostics").first
      assert_equal "RuboCop", finding.fetch("source")
      assert_equal 9, finding.dig("range", "start", "character")
      actions = finding.dig("data", "code_actions")
      assert_equal 2, actions.size
      assert_nil actions.first.dig("edit", "documentChanges", 0, "textDocument", "version")
      query = { textDocument: doc, range: finding["range"], context: { diagnostics: [finding] } }
      send_message.call("textDocument/codeAction", query, 3)
      assert_equal actions, receive.call.fetch("result")
      query[:context][:only] = %w[refactor source.organizeImports]
      send_message.call("textDocument/codeAction", query, 31)
      assert_equal [], receive.call.fetch("result")
      query[:context][:only] = %w[refactor quickfix]
      finding["data"]["code_actions"] = [{ "kind" => "quickfix", "command" => "untrusted" }]
      send_message.call("textDocument/codeAction", query, 30)
      assert_equal actions, receive.call.fetch("result")
      ids = commands.zip([4, "all"]).map do |command, command_id|
        send_message.call("workspace/executeCommand", { command:, arguments: [doc] }, command_id)
        reply = receive.call
        assert_equal "workspace/applyEdit", reply.fetch("method")
        edit = reply.dig("params", "edit", "changes", uri, 0)
        assert_equal "puts '🎉'\n", edit.fetch("newText")
        assert_equal 2, edit.dig("range", "end", "line")
        refute_equal command_id, reply.fetch("id")
        reply.fetch("id")
      end
      refute_equal ids.first, ids.last
      send_frame.call(id: ids.last, error: { code: -32603, message: "Edit failed" })
      assert_equal({ "jsonrpc" => "2.0", "id" => "all",
                     "error" => { "code" => -32803, "message" => "Edit failed" } }, receive.call)
      # Neither a duplicate nor an unrelated response may complete the other command.
      send_frame.call(id: ids.last, result: { applied: true })
      send_frame.call(id: 4, result: { applied: false })
      send_frame.call(id: ids.first, result: { applied: true })
      assert_equal({ "jsonrpc" => "2.0", "id" => 4, "result" => nil }, receive.call)
      send_message.call("workspace/executeCommand", { command: "unknown" }, 6)
      assert_equal(-32601, receive.call.dig("error", "code"))
      send_message.call("workspace/executeCommand", { command: commands.first }, 7)
      assert_equal(-32602, receive.call.dig("error", "code"))
      send_message.call("textDocument/didChange", { textDocument: doc, contentChanges: [{ text: "puts 1\n" }] })
      assert_equal [], receive.call.dig("params", "diagnostics")
      send_message.call("workspace/executeCommand", { command: commands.first, arguments: [doc] }, 9)
      assert_equal({ "jsonrpc" => "2.0", "id" => 9, "result" => nil }, receive.call)
      send_message.call("textDocument/didClose", { textDocument: doc })
      assert_equal({ "uri" => uri, "diagnostics" => [] }, receive.call.fetch("params"))
      send_message.call("textDocument/formatting", format, 8)
      assert_equal [], receive.call.fetch("result")
    end
    assert_equal SAMPLE, File.read(path)
  end

  def test_rubocop_lsp_reserves_unsafe_edits_for_autocorrect_all
    path = File.join(@dir, "edit.rb")
    uri = "file://#{path}"
    # Renaming x to _x would shadow the method call. Use Ruby 2.7 syntax
    # because the isolated server defaults to that parser.
    text = "def _x\n  2\nend\ndef sample(x)\n  _x\nend\np sample(1)\n"
    with_language_server("--lsp", rules: "Lint/UnusedMethodArgument") do |send_message, receive, send_frame|
      send_message.call("initialize", { capabilities: {} }, 1)
      receive.call
      send_message.call("textDocument/didOpen", { textDocument: { uri:, text:, version: 1 } })
      assert_equal ["Lint/UnusedMethodArgument"], receive.call.dig("params", "diagnostics").map { |d| d.fetch("code") }
      params = { command: "rubocop.formatAutocorrects", arguments: [{ uri: }] }
      send_message.call("workspace/executeCommand", params, 2)
      assert_equal({ "jsonrpc" => "2.0", "id" => 2, "result" => nil }, receive.call)
      send_message.call("workspace/executeCommand", params.merge(command: "rubocop.formatAutocorrectsAll"), 3)
      request = receive.call
      assert_equal "workspace/applyEdit", request.fetch("method")
      assert_equal text.sub("sample(x)", "sample(_x)"), request.dig("params", "edit", "changes", uri, 0, "newText")
      send_frame.call(id: request.fetch("id"), result: { applied: true })
      assert_equal({ "jsonrpc" => "2.0", "id" => 3, "result" => nil }, receive.call)
    end
    assert_equal SAMPLE, File.read(path)
  end

  def test_rubocop_lsp_rejects_stale_versions_and_resets_on_reopen
    path = File.join(@dir, "edit.rb")
    uri = "file://#{path}"
    doc = { uri: }
    format = { textDocument: doc, options: {} }
    command = "rubocop.formatAutocorrects"
    with_language_server("--lsp") do |send_message, receive, send_frame|
      sync = lambda do |version, *changes|
        send_message.call("textDocument/didChange", { textDocument: doc.merge(version:), contentChanges: changes })
      end
      # A dropped change publishes nothing, so the next message is this reply.
      formatted = lambda do |id|
        send_message.call("textDocument/formatting", format, id)
        reply = receive.call
        assert_equal id, reply["id"]
        reply.dig("result", 0, "newText")
      end
      send_message.call("initialize", { capabilities: VERSIONED_CLIENT }, 1)
      receive.call
      send_message.call("textDocument/didOpen", { textDocument: doc.merge(version: 1, text: "puts 'one'  \n") })
      assert_equal 1, receive.call.dig("params", "version")
      sync.call(3, { text: "puts '🎉 three'  \n" })
      params = receive.call.fetch("params")
      assert_equal 3, params.fetch("version")
      action = params.dig("diagnostics", 0, "data", "code_actions", 0)
      assert_equal({ "uri" => uri, "version" => 3 }, action.dig("edit", "documentChanges", 0, "textDocument"))
      sync.call(2, { text: "puts 'two'  \n" })
      assert_equal "puts '🎉 three'\n", formatted.call(2)

      # The emoji is two UTF-16 units, so "three" spans characters 9 to 14.
      range = { start: { line: 0, character: 9 }, end: { line: 0, character: 14 } }
      sync.call(4, { range:, text: "four" })
      assert_equal 4, receive.call.dig("params", "version")
      assert_equal "puts '🎉 four'\n", formatted.call(3)
      send_message.call("workspace/executeCommand", { command:, arguments: [doc.merge(version: 4)] }, 4)
      request = receive.call
      assert_equal "workspace/applyEdit", request.fetch("method")
      edit = request.dig("params", "edit", "documentChanges", 0)
      assert_equal({ "uri" => uri, "version" => 4 }, edit.fetch("textDocument"))
      assert_equal "puts '🎉 four'\n", edit.dig("edits", 0, "newText")
      send_message.call("workspace/executeCommand", { command:, arguments: [doc.merge(version: 5)] }, 5)
      assert_equal(-32801, receive.call.dig("error", "code"))
      send_frame.call(id: request.fetch("id"), result: { applied: false, failureReason: "Buffer changed" })
      assert_equal({ "jsonrpc" => "2.0", "id" => 4,
                     "error" => { "code" => -32803, "message" => "Buffer changed" } }, receive.call)

      send_message.call("textDocument/didClose", { textDocument: doc })
      assert_equal({ "uri" => uri, "diagnostics" => [] }, receive.call.fetch("params"))
      sync.call(5, { text: "puts 'late'  \n" })
      assert_nil formatted.call(6)
      send_message.call("textDocument/didOpen", { textDocument: doc.merge(version: 1, text: "puts 'again'  \n") })
      assert_equal 1, receive.call.dig("params", "version")
      sync.call(2, { text: "puts 'newest'  \n" })
      assert_equal 2, receive.call.dig("params", "version")
      assert_equal "puts 'newest'\n", formatted.call(7)
    end
    assert_equal SAMPLE, File.read(path)
  end
end
