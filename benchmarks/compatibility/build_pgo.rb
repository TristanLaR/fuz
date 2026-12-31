# frozen_string_literal: true

# Development-only PGO experiment. Compare the instrumented build with the
# release on training data, then compare the optimized build with the
# release on a separate project. Both comparisons require identical JSON.
require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "full_diagnostics"

module FuzPGO
  module_function

  def profile_tool
    return ENV.fetch("LLVM_PROFDATA") if ENV.key?("LLVM_PROFDATA")
    return "llvm-profdata" unless RUBY_PLATFORM.include?("darwin")

    path, err, status = Open3.capture3("xcrun", "--find", "llvm-profdata")
    raise "Cannot locate llvm-profdata: #{err}" unless status.success? && !path.strip.empty?

    path.strip
  end

  # Train without using any files from the project being measured. Keep
  # relative paths so the profile exercises file discovery and configuration.
  def with_stdlib_training(root = RbConfig::CONFIG.fetch("rubylibdir"))
    Dir.mktmpdir("fuz-training-") do |dir|
      %w[net uri json].each do |library|
        paths = Dir.glob("#{library}/**/*.rb", base: root)
        raise "Missing #{library} Ruby sources in #{root}" if paths.empty?

        paths.each do |path|
          target = File.join(dir, path)
          FileUtils.mkdir_p(File.dirname(target))
          FileUtils.cp(File.join(root, path), target)
        end
      end
      File.write(File.join(dir, ".rubocop.yml"), <<~YAML)
        AllCops:
          TargetRubyVersion: 3.4
          NewCops: disable
          SuggestExtensions: false
          UseProjectIndex: false
      YAML
      yield dir
    end
  end

  def inspect_project(binary, project, env = {})
    args = [binary, "rubocop", "--cache", "false", "--format", "json", "."]
    out, err, status = Open3.capture3(env, *args, chdir: project)
    raise "Inspection failed (#{status}): #{err}" unless [0, 1].include?(status.exitstatus) && err.empty?

    paths = JSON.parse(out).fetch("files").map { |f| FullDiagnostics.path(f.fetch("path")) }
    raise "Empty or duplicate file list" if paths.empty? || paths.uniq.size != paths.size

    rows = FullDiagnostics.validate(:fuz, out, status.exitstatus, paths.sort)
    raise "Syntax error in project" if rows.any? { |row| row.first == "Lint/Syntax" }

    { stdout_sha256: Digest::SHA256.hexdigest(out), files: paths.size, offenses: rows.size,
      inputs: paths.map { |path| Digest::SHA256.file(File.join(project, path)).hexdigest } }
  end

  def build(path, *options)
    system("blood", "build", "--release", "--opt", "3", "--lto", "thin", *options, "-o", path,
           out: $stderr, exception: true)
  end

  def run(train, held_out, output)
    raise "Run from the Fuz package root" unless File.file?("package.blood") && File.file?("src/engine/engine.blood")
    raise "Use distinct training and evaluation directories" if File.identical?(train, held_out)
    raise "Output already exists" if File.exist?(output) || File.symlink?(output)

    tool = profile_tool
    system(tool, "--version", out: $stderr, exception: true)
    # Build inside a new output directory. A failed experiment never
    # replaces a release executable or reuses an unrelated training profile.
    Dir.mkdir(output)
    release = File.join(output, "release")
    pgo = File.join(output, "pgo")
    build(release)
    reference = inspect_project(release, held_out)
    training = inspect_project(release, train)
    raise "Training overlaps evaluation files" unless (training[:inputs] & reference[:inputs]).empty?

    Dir.mktmpdir("fuz-pgo-") do |tmp|
      gen = File.join(tmp, "instrumented")
      raw = File.join(tmp, "train.profraw")
      data = File.join(tmp, "train.profdata")
      build(gen, "--pgo", "generate")
      actual = inspect_project(gen, train, "LLVM_PROFILE_FILE" => raw)
      raise "Instrumented run changed the training report" unless actual == training

      system(tool, "merge", raw, "-o", data, out: $stderr, exception: true)
      build(pgo, "--pgo", "use=#{data}")
    end
    raise "PGO changed the evaluation report" unless inspect_project(pgo, held_out) == reference

    [release, pgo].each do |binary|
      system({ "FUZ_BIN" => binary }, RbConfig.ruby, "tests/standalone.rb", out: $stderr, exception: true)
    end
    puts JSON.pretty_generate(training: training.except(:inputs), evaluation: reference.except(:inputs),
                              release_sha256: Digest::SHA256.file(release).hexdigest,
                              pgo_sha256: Digest::SHA256.file(pgo).hexdigest)
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby #{$PROGRAM_NAME} TRAIN_DIR|--stdlib HELD_OUT_DIR NEW_OUTPUT_DIR" unless ARGV.size == 3
  held_out = File.realpath(ARGV[1])
  output = File.expand_path(ARGV[2])
  if ARGV[0] == "--stdlib"
    FuzPGO.with_stdlib_training { |dir| FuzPGO.run(dir, held_out, output) }
  else
    FuzPGO.run(File.realpath(ARGV[0]), held_out, output)
  end
end
