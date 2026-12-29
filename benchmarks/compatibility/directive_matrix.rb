# frozen_string_literal: true

# From the repository root with SWEEP_BIN exported:
# (HERE=$PWD/benchmarks/duplicate_hash_key; . "$HERE/_env.sh"; bundle exec ruby benchmarks/compatibility/directive_matrix.rb)
require "json"
require "open3"
require "tmpdir"
require "rubocop"

abort "Expected RuboCop 1.93.0" unless RuboCop::Version::STRING == "1.93.0"
REFERENCE = [RbConfig.ruby, "-rrubocop", "-e", "exit RuboCop::CLI.new.run(ARGV)", "--"].freeze
SWEEP = [File.realpath(ENV.fetch("SWEEP_BIN")), "rubocop"].freeze
EVAL = "Security/Eval"
SPACE = "Layout/TrailingWhitespace"
COPS = [EVAL, SPACE, "Lint/CopDirectiveSyntax", "Lint/MissingCopEnableDirective",
        "Lint/RedundantCopDisableDirective", "Lint/RedundantCopEnableDirective"].freeze
CASES = {
  inline: "eval(x) # rubocop:disable #{EVAL} -- trusted\neval(y)\n",
  standalone: "# rubocop:disable #{EVAL}\neval(x)\n# rubocop:enable #{EVAL}\neval(y)\n",
  multiple: "# rubocop:disable #{SPACE}, #{EVAL} -- both\neval(x)  \n# rubocop:enable #{SPACE}, #{EVAL}\n",
  adjacent: "eval(x) # rubocop:disable #{EVAL} # rubocop:disable #{SPACE}\n",
  nested: "# rubocop:push -#{EVAL}\neval(x)\n# rubocop:push +#{EVAL}\neval(y)\n# rubocop:pop\neval(z)\n# rubocop:pop\n",
  repeated: "# rubocop:disable #{EVAL}\n# rubocop:disable #{EVAL}\neval(x)\n# rubocop:enable #{EVAL}\neval(y)\n# rubocop:enable #{EVAL}\n",
  todo: "eval(x) # rubocop:todo #{EVAL}\n",
  next_line: "# rubocop:disable-next #{EVAL}\n# why\neval(x)\neval(y)\n",
  todo_next: "# rubocop:todo-next #{EVAL}\neval(x)\neval(y)\n",
  enable_next: "# rubocop:disable #{EVAL}\n# rubocop:enable-next #{EVAL}\neval(x)\neval(y)\n# rubocop:enable #{EVAL}\n",
  detached: "# rubocop:disable-next #{EVAL}\n\neval(x)\n",
  department: "# rubocop:disable Security\neval(x)\n# rubocop:enable Security\n",
  all: "# rubocop:disable all\neval(x)  \n# rubocop:enable all\n",
  partial: "# rubocop:disable #{SPACE}, #{EVAL} -- trusted\neval(x)\n# rubocop:enable #{SPACE}, #{EVAL}\n",
  unused: "# rubocop:disable #{EVAL} -- old\nputs x\n# rubocop:enable #{EVAL}\n",
  unused_todo: "puts x # rubocop:todo #{EVAL} -- old\n",
  unused_enable: "# rubocop:enable #{EVAL} -- old\nputs x\n",
  missing: "# rubocop:disable #{EVAL}\neval(x)\n"
}.freeze
ANNOTATE = {
  comment: "eval(x); eval(y) # note\n",
  mixed: "eval(x)  \n",
  suppressed: "eval(x) # rubocop:todo #{EVAL}\n",
  long: "eval(#{'x' * 100})\n"
}.freeze

def run(command, flags, cases)
  paths = cases.map do |name, source|
    path = "#{name}.rb"
    File.binwrite(path, source)
    path
  end
  out, err, status = Open3.capture3({ "RUBOCOP_OPTS" => nil }, *command, "-fj", *flags, *paths)
  raise "#{command.first}: #{status} #{err}" unless [0, 1].include?(status.exitstatus)

  report = JSON.parse(out)
  files = report.fetch("files").to_h { |file| [file.fetch("path"), file.fetch("offenses")] }
  raise "Unexpected files: #{files.keys}" unless files.keys.sort == paths.sort

  paths.to_h { |path| [path, [files.fetch(path), File.binread(path)]] }
       .merge("status" => status.exitstatus, "summary" => report.fetch("summary"))
end

failures = 0
Dir.mktmpdir("sweep-directives") do |dir|
  Dir.chdir(dir) do
    config = +"AllCops:\n  DisabledByDefault: true\n  DisplayCopNames: false\n  UseCache: false\n  SuggestExtensions: false\n"
    COPS.each { |cop| config << "#{cop}:\n  Enabled: true\n" }
    File.write(".rubocop.yml", config)
    [[[], CASES], [%w[--display-suppressed], CASES], [%w[-a], CASES],
     [%w[-a --disable-uncorrectable], ANNOTATE]].each do |flags, cases|
      expected = run(REFERENCE, flags, cases)
      actual = run(SWEEP, flags, cases)
      expected.each do |key, value|
        next if value == actual.fetch(key)

        failures += 1
        warn "#{flags.join(' ')} #{key}\n  RuboCop #{value.inspect}\n  Sweep   #{actual.fetch(key).inspect}"
      end
    end
  end
end
puts "#{CASES.size * 3 + ANNOTATE.size} directive cases, #{failures} differences"
exit 1 unless failures.zero?
