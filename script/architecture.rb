# frozen_string_literal: true

require "strscan"

# Manual source audit. Keep exceptions specific to one call in one function.
module Architecture
  CALLS = {
    # Standalone contexts may lack embedded syntax.
    "lint/strings/lintstrings_interpolation" => %w[check_lintstrings_literal_in_interpolation fragments(ctx.source,ctx.syntax)],
    "lint/strings/lintstrings_regexp_arrays" => %w[lintstrings_array_values_from_expr parse_ruby(text)],
    # Missing fragment or proposed percent-array correction.
    "lint/strings/lintstrings_lex" => %w[lintstrings_lex_scan parse_ruby(source)],
    # Reassembled heredoc and expanded literal streams.
    "layout/spacing/spacing_line_length" => %w[spacing_nested_allowed_lines parse_ruby(input)],
    "lint/variables/lintvars_inline" => %w[check_lintvars_inlined parse_literal_view(view.source,ctx.syntax.version,view.literals)],
    # Proposed edits, including a synthetic method for begin removal.
    "style/collections/stylecollections_picks" => %w[sc_push_merge parse_versioned(merged,ctx.syntax.version)],
    "style/literals/literals_interpolation" => %w[literals_redundant_interpolation parse_ruby(fix)],
    "style/redundant/styleredundant_grouping" => %w[check_styleredundant_line_continuation parse_ruby(corrected)],
    "style/redundant/styleredundant_begin" => %w[sr_reparse_statement parse_versioned(source,ctx.syntax.version)]
  }.freeze

  # Mask comments and literal data, retaining line numbers for diagnostics.
  def self.code_only(source)
    scanner = StringScanner.new(source)
    code = +""
    stack = []
    until scanner.eos?
      if stack.last == :string
        if scanner.scan(/\$\{/)
          stack << :expression
        elsif scanner.scan(/"/)
          stack.pop
        else
          scanner.scan(/\\.|[^"\\$]+|\$/m) || scanner.getch
        end
      elsif scanner.scan(%r{//[^\n]*|r(\#*)".*?"\1|'(?:\\.|[^'\\])*'}m)
        # Raw strings and character literals never interpolate.
      elsif scanner.scan(/"/)
        stack << :string
      elsif !stack.empty? && scanner.scan(/[{}]/)
        scanner.matched == "{" ? stack.push(:expression) : stack.pop
      else
        code << (scanner.scan(/[a-zA-Z_]\w*|[^a-zA-Z_{}"'\/]+/) || scanner.getch)
        next
      end
      code << " " << "\n" * scanner.matched.count("\n")
    end
    code
  end

  def self.missing_exceptions(paths)
    (CALLS.keys.map { |key| "src/rules/#{key}.blood" } - paths).map do |path|
      "#{path}: remove stale parser exception for missing file"
    end
  end

  PARSER = /\b(?:parse_ruby|parse_versioned|parse_literal_view|parse_source|lex_ruby|bound_fragments|fragments)\s*\(/
  HOST = /\bstd\s*\.\s*(?:sys|os|fs|process)\b/
  POLICY = /\bfuz\s*\.|\b(?:RuleContext|Diagnostic|Registry|Edit)\b/

  def self.errors(path, source)
    return [] if path.end_with?("_tests.blood")

    rules = path.start_with?("src/rules/")
    allowed = CALLS[path.delete_prefix("src/rules/").delete_suffix(".blood")]
    code = code_only(source)
    errors = []
    namespace = rules ? "fuz" : "fuz.mainspring"
    unless code.lines.grep(/^\s*namespace\b/).map(&:strip) == ["namespace #{namespace}"]
      errors << "#{path}:1: expected namespace #{namespace}"
    end
    code.each_line.with_index(1) do |line, number|
      location = "#{path}:#{number}"
      errors << "#{location}: keep host I/O outside syntax and rules" if line.match?(HOST)
      if rules
        if line.match?(/\b(?:analyze|analyze_with_schema|inspect_source|rewrite_pass|store_source|commit_sources|source_syntax)\s*\(/)
          errors << "#{location}: keep engine, correction and writer calls outside rules"
        end
        if line.match?(/\bfuz\s*\.(?!\s*mainspring\b)/)
          errors << "#{location}: rules may only depend on the Mainspring subnamespace"
        end
      else
        next if line.strip == "namespace fuz.mainspring"
        errors << "#{location}: keep rule and application dependencies out of Mainspring" if line.match?(POLICY)
      end
    end
    if rules
      code.scan(PARSER) do
        hit = Regexp.last_match
        before = hit.pre_match
        function = before.scan(/^\s*(?:pub|priv) fn (\w+)/).last&.first
        if allowed && function == allowed.first &&
           (hit[0] + hit.post_match).gsub(/\s/, "").start_with?(allowed.last)
          allowed = nil
          next
        end
        errors << "#{path}:#{before.count("\n") + 1}: reuse document syntax or document a new input for #{hit[0].strip}"
      end
    end
    errors << "#{path}: remove stale parser exception for #{allowed.first}" if allowed
    errors
  end
end

if $PROGRAM_NAME == __FILE__
  Dir.chdir(File.expand_path("..", __dir__))
  paths = Dir["src/{rules,mainspring}/**/*.blood"]
  errors = Architecture.missing_exceptions(paths)
  paths.each { |path| errors.concat(Architecture.errors(path, File.read(path, encoding: "UTF-8"))) }
  abort errors.join("\n") unless errors.empty?
  exec RbConfig.ruby, "-EUTF-8", "benchmarks/compatibility/register.rb", "--check"
end
