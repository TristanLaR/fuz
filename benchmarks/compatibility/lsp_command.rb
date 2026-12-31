# frozen_string_literal: true

# RuboCop 1.93 sends only applyEdit, even for an empty edit. Compare the
# proposed edits, checking Fuz's separate command completion before returning.
module LspCommand
  def read_lsp_frame
    header = @output.readline("\r\n\r\n")
    size = Integer(header[/^Content-Length: *(\d+)/i, 1])
    JSON.parse(@output.read(size) || raise(EOFError))
  end

  def command_edits(id, reference:)
    frame = read_lsp_frame
    completion = { "jsonrpc" => "2.0", "id" => id, "result" => nil }
    return [] if !reference && frame == completion

    raise "Expected applyEdit, got #{frame}" unless frame["method"] == "workspace/applyEdit"

    if reference
      return [] if frame.dig("params", "edit", "changes").values == [[]]
    else
      body = JSON.generate(jsonrpc: "2.0", id: frame.fetch("id"), result: { applied: true })
      @input.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
      @input.flush
      reply = read_lsp_frame
      raise "Unexpected command reply: #{reply}" unless reply == completion
    end
    [frame.except("id")]
  end
end
