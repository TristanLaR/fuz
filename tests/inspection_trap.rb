# frozen_string_literal: true

# Local fault injection. Compile a disposable copy so no production input or
# option can trigger the test fault. Run with ruby tests/inspection_trap.rb.
require "fileutils"
require "open3"
require "tmpdir"

root = File.expand_path("..", __dir__)
Dir.mktmpdir("fuz-inspection-") do |dir|
  FileUtils.cp_r(%w[package.blood src].map { |name| File.join(root, name) }, dir)
  cli = File.join(dir, "src/cli/cli.blood")
  source = File.read(cli)
  marker = "    let directive = fuz.mainspring.encoding_directive(raw)"
  abort "inspection site changed" unless source.scan(marker).size == 1
  File.write(cli, source.sub(marker, <<~BLOOD + marker))
    if target.file.ends_with("b.rb") && raw[raw.len()] == 0 {
        return failed_file(target.file, "InternalError", "unreachable")
    }
  BLOOD
  binary = File.join(dir, "fuz")
  system("blood", "build", "-o", binary, chdir: dir, exception: true)
  Dir.chdir(dir) do
    File.write("a.rb", "x = 1  \n")
    File.write("b.rb", "x = 2  \n")
    File.write("report.json", "previous report")
    args = %w[check --fix --no-cache --only Layout/TrailingWhitespace --format json --out report.json]
    before = Dir["*.rb", "report.json"].to_h { |file| [file, File.binread(file)] }
    %w[--no-parallel --parallel].each do |mode|
      out, err, status = Open3.capture3(binary, *args, mode, "a.rb", "b.rb")
      abort "#{mode}: #{out} #{err}" unless status.exitstatus == 101 && err.include?("bounds_check")
      context = mode == "--parallel" ? "--no-parallel" : "while checking"
      [context, "b.rb", "AllCops.Exclude", "github.com/TristanLaR/fuz/issues"].each do |text|
        abort "missing #{text}: #{err}" unless err.include?(text)
      end
      before.each { |file, bytes| abort "#{mode} changed #{file}" unless File.binread(file) == bytes }
    end
    # Positive control for the earlier input and normal disarming.
    _, err, status = Open3.capture3(binary, *args, "a.rb")
    abort err unless status.success? && File.read("a.rb") == "x = 1\n" && !err.include?("inspection interrupted")
  end
end
puts "Inspection trap checks passed"
