# frozen_string_literal: true

# Parens in an enclosing call can set the indentation of an array or hash
# several interpolation levels down. Keep source columns explicit here.
def interpolated_collections(kind)
  open, close, key, pair = case kind
                           when "Array" then ["[", "]", "", "1, 2"]
                           when "Hash" then ["{", "}", "k: ", "a: 1, b: 2"]
                           else raise ArgumentError, kind
                           end
  list = "#{open}\n  #{key}1,\n#{close}"
  item = "#{open}\n  #{key}item,\n#{close}"
  cases = {
    outer: %Q(f("b \#{#{list}}")\n),
    extra: %Q(  puts f("é \#{#{list}}")\n),
    send: %Q(foo.bar("b \#{#{item}}")\n),
    caller: %Q(foo&.bar("b \#{#{item}}")\n),
    indexed: %Q(foo["b \#{#{open}\n  #{key}x,\n#{close}}"]\n),
    arg_op: %Q(f("b \#{a + #{list}}")\n),
    inner_method: %Q(f("b \#{g(#{item})}")\n),
    inner_csend: %Q(f("b \#{g&.h(#{item})}")\n),
    outer_line: %Q(f(\n   "\#{#{list}}"\n)\n),
    outer_regexp: %Q(f(/a \#{#{list}}/)\n),
    parent: %Q(f("pre \#{g("b \#{#{list}}")}")\n),
    no_parent: %Q(puts "pre \#{g "hello \#{#{open}\n   #{key}1,\n#{close}}"}"\n),
    compact: %Q(foo("\#{#{open}\n  #{key}1\n#{close}}")\n),
    group: %Q(( "a\#{#{open}\n    #{key}1\n #{close}}" )\n),
    lambda: %Q(f(-> { "a \#{#{open}\n  #{key}1\n#{close}}" })\n),
    atomic_call: %Q(puts "z\#{obj.f("a \#{#{open}\n   #{key}bar\n #{close}}")}"\n),
    simple: %Q(  puts "\#{#{open}\n  #{pair}\n #{close}}"\n),
    assigned: %Q(  puts "\#{items = #{open}\n   #{pair}\n#{close}}"\n),
    method: %Q(  puts "α 😃 \#{render(#{open}\n    #{pair}\n  #{close})}"\n),
    heredoc: %Q(puts <<~EOS\n  HELLO \#{#{open}\n    #{key}123,\n #{close}}\nEOS\n),
    regexp: %Q(regex = /\#{render(#{open}\n   #{key}word,\n    #{close})}/\n),
    symbol: %Q(puts :"\#{#{open}\n   #{key}elem,\n #{close}}"\n),
    param: %Q(puts "\#{render(\n  #{open}\n   #{pair}\n  #{close})}"\n),
    clean: %Q(  puts "\#{#{open}\n    #{pair}\n  #{close}}"\n),
    percent_own: %Q(puts %Q(a \#{#{open}\n  #{kind == "Hash" ? "k: 5, b: 6" : "5, 6"}\n #{close}})\n),
    inner: %Q(puts "a \#{f("b \#{#{open}\n     #{key}1,\n    #{close}}")}"\n),
    command: %Q(puts `echo \#{#{open}\n   #{key}name,\n #{close}}`\n)
  }
  if kind == "Array"
    cases.merge!(
      operator: %Q(f("b \#{#{list} + list}")\n),
      arg_method: %Q(f("b \#{h [\n  elem,\n]}")\n),
      inner_call: %Q(f("b \#{#{list}.size}")\n),
      arg_percent: %Q(foo("hi \#{%w(\n  a\n )}")\n),
      second: %Q(puts "ab\#{f(:x, [\n   element.call(2),\n  ])}"\n),
      pct: %Q(  puts "\#{%w(\n  things\n )}"\n),
      pct_s: %Q(  puts "\#{%I(\n  things\n )}"\n),
      inline: %Q(puts "\#{render([1, 2,\n  3, 4])}"\n),
      call: %Q(  puts "\#{a[\n   0,\n  1\n ]}"\n),
      nested: %Q(  puts "\#{[\n   [\n  1, 2\n  ],\n]}"\n),
      key: %Q(puts "\#{render(opt: [\n  a,\n ])}"\n),
      strings: %Q(puts "\#{[\n    'str', a\n ]}"\n),
      hash: %Q(puts "\#{{ opt: [\n  1, 2,\n    ] }}"\n),
      unary: %Q(puts "p\#{[\n     -1,\n  ]}"\n)
    )
  end
  cases.transform_keys { |name| "#{name}.rb" }
end

# The pattern that writes a value observed by a later arm is a deliberate
# safety difference. tests/safe_fixes.rb executes it before and after -a.
LITERAL_WRITES = {
  "alias_name" => %q{alias :"æ#{γ = value}" :déjà},
  "alias_target" => %q{alias current :"#{v = a}"},
  "alias_order" => %q{alias :"#{v = a}" :"#{v}"},
  "alias_keyword" => %q{alias end :"#{q = 1}"},
  "alias_operator" => %q{alias :"#{v = a}" []=},
  "alias_compound" => %q{v = 3; alias :"#{v += 1}" original},
  "alias_nested" => %q{alias :"nested#{"hello#{v = a}"}" old},
  "alias_block" => %q{v = 1; alias :"#{items.map { |v| v = 3 }}" old; p v},
  "alias_guard" => %q{v = 1; alias :"#{v = a}" old if ok; p v},
  "alias_read" => %q{v = 1; alias :"#{v = a}" old; p v},
  "alias_unrelated" => %q{alias :"#{name}" old; p "#{v = a}"},
  "alias_pattern" => %q{alias :"#{case x; in "#{v = 1}"; 1; end}" old},
  "undef_names" => %q{undef :"#{v = a}", :"#{z = b}"},
  "undef_read" => %q{undef :"#{v = a}", :"#{v}"},
  "undef_mixed" => %q{class Foo; undef a=, :"#{q = 1}", []=; end},
  "match_guard" => %q{case obj; in "#{v = a}" if v; true; end},
  "match_siblings" => %q{case obj; in ["#{v = a}", "#{v}"]; true; end},
  "match_capture" => %q{case x; in /#{v = 1}/ => full; p full; end},
  "match_pin" => %q{case a; in ^("#{x = get}"); true; end},
  "match_range" => %q{case a; in "#{tmp = value}"..
  true
end},
  "match_after" => %q{data in "#{v = a}"; p v},
  "right_hash" => %q{data => {a: "#{v = a}"}},
  "right_symbol" => %q{data => :"#{v = a}"},
  "right_alt" => %q{data => "#{v = a}" | "x"},
  "range_from" => %q{data => "#{v = a}".."z"},
  "range_to" => %q{data => "a".."#{v = a}"},
  "beginless" => %q{data in .."#{v = a}"}
}.to_h { |name, source| ["#{name}.rb", "#{source}\n"] }.freeze

# Use the same expression in both lexical scopes. An embedded write
# can shadow a parameter before a later expression or statement reads it.
ARGUMENT_WRITES = begin
  bodies = {
    "dead" => %q{"#{arg = get}"},
    "read-after" => %q{"#{arg = get}"} + "\narg",
    "read-before" => "p arg\n\"\#{arg = get}\"\narg",
    "earlier-interpolation" => %q{"#{arg}#{arg = get}"} + "\narg",
    "separate" => %q{"#{arg = get}"} + "\n" + %q{"#{arg}"},
    "later-interpolation" => %q{"#{arg = get}#{arg}"},
    "rebind" => %q{"#{arg = a}#{arg = b}"} + "\narg",
    "alias" => %q{alias :"#{arg = get}" original} + "\narg",
    "alias-read" => %q{alias :"#{arg = get}" :"#{arg}"},
    "undef" => %q{undef :"#{arg = get}"} + "\narg",
    "multibyte" => %q{"é✨#{arg = get}"} + "\nputs arg",
    "multiline" => "\"é\#{\n  arg = get(1,\n     2)\n  arg\n}\"",
    "bare" => "arg = get\narg",
    "read-direct" => %q{arg = get} + "\n" + %q{"#{arg}"},
    "read-second" => "\"\#{arg}\"\narg = get\narg",
    "uses" => %q{"#{arg = run(arg)}"} + "\narg",
    "conditional" => %q{"#{arg = run if cond}"} + "\narg",
    "compound" => %q{"#{arg ||= run}"} + "\narg",
    "shadow_inner" => %q{"#{items.map { |arg| arg = get; arg }}"} + "\narg",
    "assign_inner" => %q{"#{items.map { arg = get }}"} + "\narg",
    "shadow_both" => "\"\#{items.map { |arg| arg = get; arg }}\"\narg = 1\narg",
    "after_default" => %q{"#{arg = 1}"} + "\nputs arg if ok",
    "inner_literal" => %q{"#{arg = "a#{key}"}"} + "\narg",
    "adjacent" => %q{"#{arg = get}" "v#{arg}"},
    "indirect" => %q{"#{arg = get}"} + "\np(**{arg:})",
    "label" => %q{p("#{arg = get}": some)} + "\narg",
    "nested" => %q{"a#{"b#{arg = 1}"}"} + "\narg",
    "nested-read" => %q{"a#{"b#{arg = 1}#{arg}"}"},
    "opassign" => %q{"#{arg += 1}"} + "\narg",
    "regex" => %q{/#{arg = get}/} + "\narg",
    "regexp-after" => %q{/#{arg = get}#{arg}/},
    "symbol" => %q{:"#{arg = get}"} + "\narg",
    "words" => %q{%W[#{arg = get} item]} + "\narg",
    "backticks" => %q{`echo #{arg = get}`} + "\narg",
    "branch" => "if ok\n  \"\#{arg = get}\"\nend\narg",
    "implicit" => %q{"#{arg = get}"} + "\nbinding",
    "super" => %q{"#{arg = get}"} + "\nsuper",
    "pattern" => %q{data => "#{arg = get}"} + "\narg",
    "in_guard" => "case data\nin \"\#{arg = get}\" if arg\n  true\nend",
    "assignment_value" => %q{out = "#{arg = get}"} + "\nputs out, arg",
    "masgn" => %q{"#{arg, b = call}"} + "\nputs arg,b",
    "embeddedmasgn" => %q{"#{arg = 1, 2}"} + "\np arg",
    "hash" => %q{"#{arg = { a: b }}"} + "\narg",
    "rescue" => %q{"#{begin; run; rescue => arg; p arg; end}"},
    "write-conditional" => "\"\#{arg = get if ok}\"\narg = 1\narg",
    "shorthand" => %q{"#{arg = get}"} + "\np({arg:})",
    "heredoc" => "p <<~TEXT\n  hello \#{arg = get}\nTEXT\narg",
    "heredoc-args" => "p(<<~TEXT, arg)\n  hello \#{arg = get}\nTEXT",
    "shadow_across" => "\"\#{items.map { |x| x = get; x }}\"\n\"\#{arg = get}\"\narg",
    "outerread" => "\"\#{get(arg)}\"\narg = get\narg"
  }
  sources = {
    "params-one" => %q{def f(arg: 1); "#{arg = 1}"; p arg;end},
    "default" => %q{def f(arg = 1); "#{arg = 1}"; p arg;end},
    "default-other" => %q{def f(arg, y = "#{arg = get}"); p arg;end},
    "destructure" => %q{def f((arg, b)); "#{arg = 1}"; p arg;end},
    "param-destruct_block" => %q{rows.each { |(arg, b)| "#{arg = get}"; p arg }},
    "nested-block" => %q{items.each { |arg| "#{arg = get}#{arg}" }},
    "multi-def" => %q{def f(arg, b); "#{arg = 1} #{b = 2}"; p arg, b; end},
    "method_in_literal" => %q{"#{def f(arg); arg = get; arg; end}"}
  }
  { "def" => "def f(arg)", "block" => "items.each do |arg|" }.each do |scope, header|
    bodies.each { |key, body| sources["#{scope}-#{key}"] = "#{header}\n#{body}\nend" }
  end
  sources.to_h { |key, source| ["#{key}.rb", "#{source}\n"] }.freeze
end
