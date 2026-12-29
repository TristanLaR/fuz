# frozen_string_literal: true

# Run with SWEEP_BIN and GEM_PATH pointing at an isolated mcp 1.15.0 install
# plus benchmarks/vendor/gems and the Ruby distribution's bundled gems.
require "json"
require "open3"
require "tmpdir"

gem "rubocop", "= 1.93.0"
gem "mcp", "= 1.15.0"
oracle = [RbConfig.ruby, "-e", 'gem "mcp", "= 1.15.0"; gem "rubocop", "= 1.93.0"; require "rubocop"; exit RuboCop::CLI.new.run(ARGV)', "--"]
sweep = [File.realpath(ENV.fetch("SWEEP_BIN"))]
source = "x = {a: 1, a: 2}\ny = {b: 1, b: 2}\n"
cases = {
  missing_tool: [:absent, {}],
  invalid_arguments: [:inspection, []],
  clean: [:inspection, { source_code: "puts 1\n" }],
  capped: [:inspection, { source_code: source, max_offenses_per_cop: 1 }],
  disk: [:inspection, { path: "sample.rb" }],
  inline: [:autocorrection, { source_code: "puts 1  \n", safety: true }],
  preview: [:autocorrection, { path: "sample.rb", safety: true, dry_run: true }],
  missing: [:autocorrection, {}],
  empty: [:explain, { cop_names: [] }],
  unknown: [:inspection, { only: ["BadCop"], source_code: source }],
  changed: [:inspection, { changed: true, source_code: source }],
  invalid: [:inspection, { only: [1] }],
  extra: [:inspection, { apply: true }],
  minimum: [:inspection, { max_offenses_per_cop: 0 }]
}
standard = {
  missing_version: ["initialize", {}],
  missing_capabilities: ["initialize", { protocolVersion: "2025-06-18" }],
  missing_client: ["initialize", { protocolVersion: "2025-06-18", capabilities: {} }],
  ping: ["ping", {}],
  prompts: ["prompts/list", {}],
  resources: ["resources/list", {}],
  templates: ["resources/templates/list", {}],
  logging: ["logging/setLevel", { level: "info" }],
  invalid_level: ["logging/setLevel", { level: "bad" }],
  unknown_method: ["missing", {}]
}
requests = standard.map do |id, (method, params)|
  JSON.generate(jsonrpc: "2.0", id:, method:, params:) + "\n"
end.join
requests << cases.map do |id, (tool, args)|
  JSON.generate(jsonrpc: "2.0", id: id, method: "tools/call",
                params: { name: "rubocop_#{tool}", arguments: args }) + "\n"
end.join

expected, actual = [oracle, sweep].map do |command|
  Dir.mktmpdir("sweep-mcp") do |dir|
    File.write("#{dir}/.rubocop.yml", <<~YAML)
      AllCops:
        DisabledByDefault: true
      Layout/TrailingWhitespace:
        Enabled: true
      Lint/DuplicateHashKey:
        Enabled: true
    YAML
    file = "#{dir}/sample.rb"
    File.write(file, "puts 1  \n")
    env = { "HOME" => dir, "XDG_CONFIG_HOME" => dir, "XDG_CACHE_HOME" => dir,
            "RUBOCOP_OPTS" => nil, "RUBOCOP_CONFIG" => nil }
    out, err, status = Open3.capture3(env, *command, "--mcp", chdir: dir, stdin_data: requests)
    abort err unless status.success?
    abort "Unexpected disk change" unless File.read(file) == "puts 1  \n"
    responses = out.lines.to_h do |line|
      response = JSON.parse(line)
      item = response.dig("result", "content", 0)
      if item && item["text"].start_with?('{"files":')
        item["text"] = JSON.parse(item["text"])
      end
      [response.fetch("id"), response]
    end
    abort "Incomplete MCP session" unless responses.keys.sort == (cases.keys + standard.keys).map(&:to_s).sort
    responses
  end
end
failures = expected.keys.reject { |id| expected[id] == actual[id] }
failures.each { |id| warn "#{id} reference=#{expected[id].inspect} sweep=#{actual[id].inspect}" }
puts "MCP: #{expected.size - failures.size}/#{expected.size} matched"
exit 1 unless failures.empty?
