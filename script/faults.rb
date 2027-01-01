# frozen_string_literal: true

# Plant known bugs one at a time and require a test to notice each of them.
# Run locally before a minor release with ruby script/faults.rb [NAME...].
# It works on a temporary copy of HEAD and needs the pinned Blood compiler.
#
# When a real bug escapes, add a similar fault here with the test that now
# catches it. A fault whose source text has changed fails, so update it.
require "open3"
require "rbconfig"
require "tmpdir"

module Faults
  ROOT = File.expand_path("..", __dir__)
  RULES = "src/rules"
  # Name, suite that must fail, file, original source, broken source.
  LIST = [
    ["rule-never-reports", :blood, "#{RULES}/extensions/rspec/specmocks.blood",
     'if n is "any_instance" | "allow_any_instance_of" | "expect_any_instance_of" {', 'if n is "never" {'],
    ["wrong-suggestion", :blood, "#{RULES}/extensions/rails/railsquery.blood",
     '"find($value)"))', '"find_by($value)"))'],
    ["catalog-safety-ignored", :blood, "src/engine/engine.blood", "            copy.safe = false\n", ""],
    ["dropped-parentheses", :blood, "#{RULES}/extensions/capybara/capybara_css.blood",
     '{ "$good($body)" } else', '{ "$good $body" } else'],
    ["wrong-inverse", :blood, "#{RULES}/style/conditional/styleconditional_basic.blood",
     '"<" => ">=",', '"<" => ">",'],
    ["nan-comparison", :safe_fixes, "#{RULES}/style/conditional/styleconditional_basic.blood",
     "if sic_relational_operator(opposite) { withhold_safe_edit(mut finding) }", ""],
    ["captured-parameter", :safe_fixes, "#{RULES}/metrics_and_naming/measures_naming_parameters.blood",
     "if captures { withhold_safe_edit(mut finding) }", ""],
    ["shadowed-call", :blood, "#{RULES}/style/methods/stylemethods_call_parentheses.blood",
     "ctx.syntax.shadowed_calls.contains(call.selector.start)", "false"],
    ["bare-forwarding", :safe_fixes, "#{RULES}/style/methods/stylemethods_forwarding.blood",
     "if prev.span.end >= first_arg ||", "if true ||"],
    ["unrenamed-interpolation", :safe_fixes, "#{RULES}/metrics_and_naming/measures_naming_forwarding.blood",
     "for part in ctx.fragments { measures_collect", "for part in ctx.fragments[..0] { measures_collect"],
    ["overwrite-in-sibling-branch", :safe_fixes, "#{RULES}/lint/variables/lintvars_unused.blood",
     "                    && scan.blocks[next_path.block].open < path.split && ", "                    && "],
    ["guard-opens-a-block", :safe_fixes, "#{RULES}/style/conditional/styleconditional_blocks.blood",
     " && !guards.contains(i)", ""],
    ["branch-swap-merged", :safe_fixes, "src/corrections/correction_policy.blood",
     'if names[0] == "Style/IfInsideElse"', "if false"],
    ["lost-hash-key", :safe_fixes, "#{RULES}/api.blood",
     "read.end < source.len() && source.byte(read.end) == ':' &&", "false &&"],
    ["split-group", :safe_fixes, "#{RULES}/style/redundant/styleredundant_paren_index.blood",
     "if site.statements.len() > 1 { index.multiple", "if false { index.multiple"],
    ["bad-rule-kept", :blood, "src/corrections/corrections.blood",
     "let _ = rejected.insert(codes[from].clone())", ""],
    ["safe-mode-applies-unsafe", :blood, "src/corrections/corrections.blood",
     "if !edit.safe && !(mode is .Unsafe) { continue }", ""],
    ["invalid-ruby-accepted", :blood, "src/corrections/corrections.blood",
     'if is_error_diagnostic(findings[i]) || findings[i].code == "Lint/Syntax" { return .Some(i) }', ""],
    ["data-changed", :blood, "src/corrections/corrections.blood",
     "source[document_data_start(source, policy)..] != current[document_data_start(current, policy)..]", "false"],
    ["touching-edits-conflict", :blood, "src/corrections/corrections.blood",
     "    a.start < b.end && b.start < a.end\n", "    a.start <= b.end && b.start <= a.end\n"],
    ["operator-precedence", :blood, "src/mainspring/expressions.blood",
     "\"||\" => 1,\n        \"&&\" => 2,", "\"||\" => 2,\n        \"&&\" => 1,"],
    ["regexp-as-division", :blood, "src/mainspring/lexer.blood",
     "if !(state is .Arg) || !had_space { return false }\n    if start + 1", "if true { return false }\n    if start + 1"],
    ["cache-ignores-mode", :cache, "src/cache/results.blood",
     "$engine:${slot.route}:$mode:", "$engine:${slot.route}::", 2],
    ["cache-ignores-directives", :mcp_changed, "src/cache/results.blood", '"${opts.ignore_directives}", ', ""],
    ["cache-accepts-corruption", :blood, "src/cache/pack.blood",
     "if cache_item_sum(address.route, address.key, rows[i]) != address.checksum {", "if false {"],
    ["overwrites-editor-save", :concurrent_save, "src/cli/source_writes.blood",
     "if !verify_source(fd, path, entry.before, original)? {", "if false {"],
    ["partial-rollback", :blood, "src/cli/source_writes.blood", "for j in 0..count {", "for j in 1..count {"],
    ["ignores-file-lock", :file_writes, "src/cli/source_writes.blood",
     "if stat.mode != 0 { std.sys.Fs.lock(fd, .ExclusiveNonBlocking)? }", ""],
    ["utf16-columns", :blood, "src/server/lsp_protocol.blood", "units += lsp_utf16_units(decoded.c)", "units += 1"]
  ].freeze
  module_function

  def run(env, *command, dir:)
    out, status = Open3.capture2e(env, *command, chdir: dir)
    [status.success?, out]
  end

  # Only an assertion counts. A compiler or linker error proves nothing.
  def caught?(suite, env, dir)
    if suite == :blood
      passed, out = run(env, "blood", "test", dir: dir)
      failures = out[/\bfailed=(\d+)/, 1].to_i
      raise "Blood tests did not run:\n#{out[-2000..] || out}" if !passed && failures.zero?

      return !passed
    end
    passed, out = run({}, "blood", "build", "-o", "fuz", dir: dir)
    raise "Build failed:\n#{out[-2000..] || out}" unless passed

    passed, out = run({ "FUZ_BIN" => File.join(dir, "fuz") }, RbConfig.ruby, "tests/#{suite}.rb", dir: dir)
    raise "#{suite} did not run:\n#{out[-2000..] || out}" unless out.match?(/\d+ runs, \d+ assertions/)

    !passed
  end

  def main(names)
    unknown = names - LIST.map(&:first)
    abort "Unknown faults: #{unknown.join(', ')}" if unknown.any?
    selected = names.empty? ? LIST : LIST.select { |fault| names.include?(fault.first) }
    env = RUBY_PLATFORM.match?(/arm64-darwin/) ? { "BLOOD_DEV_BACKEND" => "llvm", "BLOOD_TEST_CC" => "clang" } : {}
    missed = Dir.mktmpdir("fuz-faults-") do |dir|
      archive, status = Open3.capture2("git", "archive", "HEAD", chdir: ROOT, binmode: true)
      abort "git archive failed" unless status.success?
      _, status = Open3.capture2("tar", "-x", "-C", dir, stdin_data: archive, binmode: true)
      abort "tar failed" unless status.success?
      abort "Tests must pass before planting faults" if caught?(:blood, env, dir)

      selected.reject do |name, suite, file, before, after, count = 1|
        path = File.join(dir, file)
        source = File.read(path)
        abort "#{name}: expected #{count} matches in #{file}" unless source.scan(before).size == count
        begin
          File.write(path, source.gsub(before) { after })
          found = caught?(suite, env, dir)
        ensure
          File.write(path, source)
        end
        puts "#{found ? 'caught' : 'MISSED'} #{name} (#{suite})"
        $stdout.flush
        found
      end
    end
    abort "#{missed.size} of #{selected.size} faults were missed" if missed.any?
    puts "All #{selected.size} faults were caught"
  end
end

Faults.main(ARGV) if $PROGRAM_NAME == __FILE__
