# frozen_string_literal: true

# Run with the development bundle's Ruby: ruby compatibility/mixed_project_test.rb
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "mixed_project"

Dir.mktmpdir do |root|
  first, second = %w[one two].map do |name|
    dir = File.join(root, name)
    paths = MixedProject.install(dir)
    raise "Expected sorted unique paths" unless paths == paths.uniq.sort

    files = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).select { |path| File.file?(File.join(dir, path)) }
    raise "Unexpected files" unless files.sort == (paths + MixedProject::SUPPORTING_FILES.keys).sort
    raise "Reserved file" if files.any? { |path| path == "probe.rb" || File.basename(path).start_with?(".rubocop") }

    paths.each do |path|
      _, err, status = Open3.capture3(RbConfig.ruby, "-c", File.join(dir, path))
      raise "#{path}: #{err}" unless status.success?
    end
    files.sort.to_h { |path| [path, File.binread(File.join(dir, path))] }
  end
  raise "Samples are not deterministic" unless first == second
end
puts "Mixed project samples passed"
