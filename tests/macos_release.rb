# frozen_string_literal: true

require "tmpdir"
require_relative "../script/macos_release"

# Only fixture commands are reachable, even on a maintainer machine.
Dir.mktmpdir("fuz-notary-") do |dir|
  ENV["PATH"] = dir
  ENV.delete("CI")
  ENV.delete("GITHUB_ACTIONS")
  def fixture(dir, name, body)
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, path)
  end

  fixture(dir, "codesign", 'for file do :; done; if [ "$1" = --force ]; then echo signed >> "$file"; fi')
  fixture(dir, "ditto", 'echo zip > "$5"')
  fixture(dir, "xcrun", %q(echo '{"status":"Accepted"}'))
  source = File.join(dir, "original")
  File.write(source, "input\n")
  args = [source, dir, "Developer ID Application: Fixture", "fixture"]
  copy = notarized_copy(*args)
  raise unless File.read(source) == "input\n" && File.read(copy) == "input\nsigned\n"
  fixture(dir, "xcrun", %q(echo '{"status":"Invalid"}'))
  begin
    notarized_copy(*args)
    raise "Accepted invalid submission"
  rescue SystemExit => error
    raise if error.success?
  end
end
