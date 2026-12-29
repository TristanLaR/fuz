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
