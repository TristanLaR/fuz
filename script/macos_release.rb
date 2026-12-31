# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"

def notarized_copy(binary, dir, identity, profile)
  abort "Local maintainers only" if ENV["CI"] || ENV["GITHUB_ACTIONS"]
  abort "Expected Developer ID Application identity" unless identity.start_with?("Developer ID Application: ")
  exe = File.join(dir, "fuz")
  FileUtils.cp(binary, exe)
  system("codesign", "--force", "--options", "runtime", "--timestamp", "--sign", identity, exe, exception: true)
  system("codesign", "--verify", "--strict", exe, exception: true)
  zip = File.join(dir, "submission.zip")
  system("ditto", "-c", "-k", "--keepParent", exe, zip, exception: true)
  output, status = Open3.capture2("xcrun", "notarytool", "submit", zip,
                                  "--keychain-profile", profile, "--wait", "--output-format", "json")
  puts output
  abort "Notarization failed" unless status.success? && JSON.parse(output)["status"] == "Accepted"
  exe
end
