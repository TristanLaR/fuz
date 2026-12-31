# frozen_string_literal: true

require "tmpdir"
require "json"
require "open3"

gem "rubocop", "= 1.93.0"
gem "rubocop-md", "= 2.0.4"
oracle = [RbConfig.ruby, Gem.bin_path("rubocop", "rubocop", "1.93.0")]
fuz = ENV["FUZ_BIN"] && [File.expand_path(ENV.fetch("FUZ_BIN")), "rubocop"]

# Rails guides/source/getting_started.md at 3f290b759c8e2ffe7c257951b1255740751355e4,
# lines 381–385 and 619–624. Exercise both the original and a spacing mutation.
rails = <<~MD
  ```ruby
  # app/models/product.rb
  class Product < ApplicationRecord
  end
  ```

  ```ruby
  # app/models/product.rb
  class Product < ApplicationRecord
    validates :name, presence: true
  end
  ```
MD
mixed = "Café ☕  \n```js\nx=0\n```\n  ```ruby\n  x=1\n  ```\n```rb\ny=2\n```\nFin  \n"
# The pinned runner still corrects x beneath this HTML directive. The
# unmatched four-backtick opener must not swallow the later Ruby fence.
recovery = <<~MD
  <span style="display:none;"># rubocop:disable all</span>
  ```ruby
  x=1
  ```
  <span style="display:none;"># rubocop:enable all</span>
  ````ruby
  x=1

  ```ruby
  y=2
  ```
MD
cases = {
  recovery: [recovery, true, true, recovery.sub("x=1", "x = 1").sub("y=2", "y = 2")],
  mixed: [mixed, true, true, mixed.sub("x=1", "x = 1").sub("y=2", "y = 2")],
  rails: [rails, false, true, rails],
  rails_spacing: [rails.sub("presence: true", "presence:true"), false, true, rails],
  auto: ["```\nx=1\n```\n", true, true, "```\nx = 1\n```\n"],
  disabled: ["```\nx=1\n```\n", false, true, "```\nx=1\n```\n"],
  invalid: ["```ruby\nx = )\n```\n", false, true, "```ruby\nx = )\n```\n"],
  quiet: ["```ruby\nx = )\n```\n", false, false, "```ruby\nx = )\n```\n"]
}

def check(command, source, expected, invalid)
  File.binwrite("sample.md", source)
  passes = [[], ["-a"], ["-a"]].map do |flags|
    out, err, status = Open3.capture3(*command, "--cache", "false", "--format", "json",
      "--only", "Layout/SpaceAroundOperators,Layout/SpaceAfterColon,Lint/Syntax", *flags, "sample.md")
    raise err unless [0, 1].include?(status.exitstatus)
    rows = JSON.parse(out).fetch("files").fetch(0).fetch("offenses")
    rows.map { |r| [r.fetch("cop_name"), *r.fetch("location").values_at("start_line", "start_column"), r.fetch("corrected")] }
  end
  raise passes.inspect unless File.binread("sample.md") == expected.b
  raise passes.inspect unless invalid ? passes.first.any? { |r| r.first == "Lint/Syntax" } : passes.last.empty?
  passes
end

Dir.mktmpdir("fuz-md") do |dir|
  Dir.chdir(dir) do
    cases.each do |name, (source, auto, warn, expected)|
      File.write(".rubocop.yml", "plugins: [rubocop-md]\nAllCops:\n  NewCops: enable\nMarkdown:\n  Autodetect: #{auto}\n  WarnInvalid: #{warn}\n")
      rows = check(oracle, source, expected, name == :invalid)
      puts "#{name} #{rows.inspect}"
      next unless fuz
      actual = check(fuz, source, expected, name == :invalid)
      raise "#{name}: #{actual.inspect}" unless actual == rows
    end
  end
end
