# frozen_string_literal: true

# Source benchmarks/duplicate_hash_key/_env.sh, export SWEEP_BIN, then run
# bundle exec ruby benchmarks/compatibility/correction_matrix.rb > report.json
require_relative "corpus"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
abort "Set SWEEP_BIN" unless SWEEP

module CorrectionMatrix
  DEFAULT = {
    clean: "# frozen_string_literal: true\n\nputs 'ok'\n",
    eof: 'puts "end"  ',
    crlf: "def f(x,y)  \r\nreturn [x,y]\r\nend\r\n\r\n",
    unicode: "puts \"café 🦊\",\"東京\"  \n",
    identifiers: "π=3.14; puts π\n",
    tabs: "if ready\n\tputs \"go\"\t\nend\n",
    shebang: "#!/usr/bin/env ruby\n# encoding: utf-8\nputs \"ok\"\n",
    magic: "# frozen_string_literal: false\n\nputs \"ok\"\n",
    inline: "puts \"ok\" # rubocop:disable Style/StringLiterals\n",
    region: "# rubocop:disable Layout/SpaceAfterComma\np [1,2]\n# rubocop:enable Layout/SpaceAfterComma\np [3,4]\n",
    redundant: "# rubocop:disable Style/StringLiterals\np 1\n# rubocop:enable Style/StringLiterals\n",
    todo: "p [1,2] # rubocop:todo Layout/SpaceAfterComma\n",
    heredoc: "x=<<~TEXT\n  hi  \n  there\nTEXT\nputs x\n",
    quoted: "puts <<-'END'\n  raw \#{x}\n END\n",
    interpolation: "puts <<~MSG\n  sum: \#{1+2}\nMSG\n",
    data: "puts DATA.read\n__END__\n   \"raw\"  \n",
    nesting: "def f(x)\nif x\nif x.valid?\nreturn true\nend\nend\nfalse\nend\n",
    guard: "def log(x)\n if !x.nil?\n puts x\n end\nend\n",
    case_when: "case x\n when 1,2 then puts \"yes\"\n else puts \"no\"\nend\n",
    rescue_clause: "def read\n begin\n fetch()\n rescue Exception => e\n raise e\n end\nend\n",
    loop_body: "for i in [1,2]\n next if i==1\n puts i\nend\n",
    ternary: "p(x == nil ? false : true)\n",
    arrow: "fn=->(a,b){a+b}\np fn.call(1,2)\n",
    lambda_block: "p lambda { |x| x.to_s }.call(2)\n",
    multiline_lambda: "f = -> (x) {\nx.map{|n| n*2}\n}\np f\n",
    chain: "p items.select{|x| x.active?}.map{|x| x.name}\n",
    numbered: "p [1,2].collect{_1.to_s}\n",
    hash: "p({:a=>1,:b=>[2,3]})\n",
    aligned_hash: "x={\n:a=>1,\n  :long_key =>2\n}\np x\n",
    nested_hash: "p({a:{b:1,c:2},d:[3,4]})\n",
    duplicate: "p({:a=>1,:a=>2})\n",
    keywords: "def call(a:1,b:2)\nreturn {a:a,b:b}\nend\n",
    blank_lines: "class A\n\n\n def a; 1; end\n def b; 2; end\n\nend\n\n\n",
    module_body: "module M\nclass Foo\nattr_reader(:x)\ndef initialize(x)\n@x=x\nend\nend\nend\n",
    access: "class C\nprivate\ndef f()\nreturn nil\nend\nend\n",
    array: "p [\n  1,\n2,\n  3\n ]\n",
    words: "p [\"red\",\"green\",\"blue\"]\n",
    symbols: "p [:red,:green,:blue]\n",
    numeric: "p 1000000+2000000\n",
    regexp: "p /a/i =~ name\n",
    bool: "if x and !y then puts \"ok\" end\n",
    range: "p (1 .. 4).to_a\n",
    safe_nav: "p user && user.name\n",
    conditional: "x ||= ( foo() )\np x\n",
    assignment: "x = x + 1\nputs x.to_s\n",
    comments: "#hello  \nputs( \"hi\" ) #world\n",
    passes: "def foo( a,b ) ; return [ \"a\",\"b\" ].map { |s| s.upcase } ; end  \n"
  }.freeze

  GROUPS = {
    default: [DEFAULT, [], ""],
    focused: [{
      commas: "p [ 1,2,  3 ]  \n",
      trailing: "p [1,2]  \r\n\r\n",
      disabled: "p [1,2]  # rubocop:disable Layout/SpaceAfterComma\n"
    }, %w[--only Layout/SpaceAfterComma,Layout/TrailingWhitespace,Layout/TrailingEmptyLines], ""],
    configured: [{
      literals: "p ['one','two']\n",
      braces: "p({ a: 'a', b: 'b' })\n",
      block: "items.each { |i| puts 'x',i }\n"
    }, [], <<~YAML]
      Style/StringLiterals:
        EnforcedStyle: double_quotes
      Layout/SpaceInsideHashLiteralBraces:
        EnforcedStyle: no_space
    YAML
  }.freeze

  def self.run(group, flag)
    sources, selection, config = GROUPS.fetch(group)
    Dir.mktmpdir("sweep-correction-") do |root|
      base = File.join(File.realpath(root), "input")
      Dir.mkdir(base)
      File.write(File.join(base, ".rubocop.yml"), RealCorpus::CONFIG + config)
      sources.each do |name, source|
        parsed = RuboCop::ProcessedSource.new(source, 3.4, parser_engine: :parser_prism)
        raise "Invalid fixture #{name}: #{parsed.diagnostics}" unless parsed.valid_syntax?

        File.binwrite(File.join(base, "#{name}.rb"), source)
      end
      paths = Dir.glob("*.rb", base: base).sort
      common = ["--format", "json", "--cache", "false", *selection]
      commands = [%w[bundle exec rubocop --no-server --no-parallel] + common, [SWEEP, "rubocop", *common]]
      # run! verifies exit codes against uncorrected rows. Matching multisets
      # therefore imply matching statuses on both correction and recheck.
      RealCorpus.autocorrect(base, paths, commands, flag, paths.size * 100, nil)
                .merge(group: group, files: paths.size)
    end
  end
end

ENV.delete("RUBOCOP_OPTS")
results = CorrectionMatrix::GROUPS.keys.product(%w[-a -A]).map { |group, flag| CorrectionMatrix.run(group, flag) }
puts JSON.pretty_generate(results)
exit(results.all? { |result| result[:equal] } ? 0 : 1)
