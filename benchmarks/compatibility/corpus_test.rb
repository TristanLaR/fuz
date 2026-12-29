# frozen_string_literal: true

# Run with the development bundle from benchmarks/: bundle exec ruby compatibility/corpus_test.rb
require_relative "corpus"

Dir.mktmpdir do |root|
  library = File.join(root, "library")
  FileUtils.mkdir_p(File.join(library, "nested"))
  file = File.join(library, "nested", "one.rb")
  File.write(file, "puts 1  \n")
  File.chmod(0o751, file)
  File.symlink(file, File.join(library, "link.rb"))
  File.symlink("nested", File.join(library, "alias"))
  File.write(File.join(library, "nested", ".rubocop.yml"), "invalid: [")
  mirror = File.join(root, "mirror")
  RealCorpus.install_stdlib(mirror, library)
  raise unless Dir.children(File.join(mirror, "lib")) == ["nested"]
  raise unless Dir.children(File.join(mirror, "lib", "nested")) == ["one.rb"]
  raise unless RealCorpus.source(mirror, "lib/nested/one.rb") == ["puts 1  \n", 0o751]

  File.chmod(0o451, file)
  copy = File.join(root, "read-only-copy")
  RealCorpus.install_stdlib(copy, library)
  raise unless RealCorpus.prepare_corrections(copy, ["lib/nested/one.rb"]) == 1
  raise unless RealCorpus.prepare_corrections(copy, ["lib/nested/one.rb"]).zero?
  raise unless RealCorpus.source(copy, "lib/nested/one.rb").last == 0o651
  raise unless File.stat(file).mode & 0o7777 == 0o451
  File.chmod(0o751, file)

  # Stand in for Sweep with a second RuboCop invocation on the fixture only.
  driver = File.join(root, "driver")
  File.write(driver, "#!/bin/sh\nshift\necho \"$@\" >> \"$0.log\"\nexec bundle exec rubocop --no-server --no-parallel \"$@\"\n")
  File.chmod(0o700, driver)
  script = 'RbConfig::CONFIG["rubylibdir"] = ARGV.shift; exit RealCorpus.main(ARGV)'
  command = [RbConfig.ruby, "-r", File.expand_path("corpus", __dir__), "-e", script, "--",
             library, "--stdlib", "--sweep-bin", driver]
  _, err, status = Open3.capture3(*command, "--extra")
  raise unless status.exitstatus == 2 && err.include?("Usage:")
  [%w[--eight], %w[--only Layout/TrailingWhitespace --autocorrect-all]].each do |args|
    out, err, status = Open3.capture3(*command, *args)
    raise err unless status.success?
    result = JSON.parse(out)
    raise unless result.values_at("corpus", "files", "equal") == ["stdlib", 1, true]
    raise if result.key?("enable_pending_cops")
    raise unless result.fetch("versions") == { "ruby" => RUBY_VERSION, "rubocop" => Gem.loaded_specs.fetch("rubocop").version.to_s }
    raise unless result.fetch("selection") == (args.include?("--eight") ? RULES : "Layout/TrailingWhitespace")
    raise unless RealCorpus.source(library, "nested/one.rb") == ["puts 1  \n", 0o751]
  end
  pending = "--enable-pending-cops"
  _, err, status = Open3.capture3(*command, "--eight", pending)
  raise unless status.exitstatus == 2 && err.include?("Usage:")
  log = "#{driver}.log"
  raise if File.read(log).include?(pending)
  _, err, status = Open3.capture3(*command, "--eight", "--preview")
  raise unless status.exitstatus == 2 && err.include?("Usage:")
  File.truncate(log, 0)
  out, err, status = Open3.capture3(*command, "--preview", "--autocorrect")
  raise err unless status.success?
  raise unless JSON.parse(out).values_at("preview", "equal") == [true, true]
  calls = File.readlines(log)
  raise unless calls.size == 2 && calls.all? { |line| line.split.count("--preview") == 1 }

  File.write(file, "items = []\nitems [0]\n")
  [[], %w[--autocorrect], %w[--autocorrect-all --only Layout/SpaceBeforeBrackets]].each do |args|
    File.truncate(log, 0)
    out, err, status = Open3.capture3(*command, pending, *args)
    raise err unless status.success?
    result = JSON.parse(out)
    raise unless result.fetch("enable_pending_cops") && result.fetch("equal")
    raise unless result.fetch("by_cop").fetch("Layout/SpaceBeforeBrackets").fetch("matched") == 1
    calls = File.readlines(log)
    raise unless calls.size == (args.empty? ? 1 : 2) && calls.all? { |line| line.split.count(pending) == 1 }
    raise unless result.fetch("selection") == (args.include?("--only") ? args.last : "default")
  end
end

Dir.mktmpdir do |root|
  extra = File.join(root, "extra")
  RealCorpus.install_extra(extra)
  raise unless Dir.children(extra).sort == RealCorpus::EXTRA_GEMS.sort
  raise unless Dir.glob("**/*.rb", base: extra).size == 661
  raise unless Dir.glob("**/*", base: extra).all? do |path|
    File.directory?(File.join(extra, path)) || path.end_with?(".rb")
  end
  base = File.join(root, "baseline")
  Dir.mkdir(base)
  File.write(File.join(base, ".rubocop.yml"), RealCorpus::CONFIG)
  original = "puts 1  \n"
  file = File.join(base, "one.rb")
  File.write(file, original)
  command = %w[bundle exec rubocop --no-server --no-parallel --format json --only Layout/TrailingWhitespace]
  save = File.join(root, "saved trees")
  report = RealCorpus.autocorrect(base, ["one.rb"], [command, command], "--autocorrect", 1, save)
  raise unless report[:equal] && report[:corrected][:matched] == 1 && report[:recheck][:matched].zero?
  raise unless File.read(file) == original

  left, right = %w[reference sweep].map { |name| File.join(save, name) }
  check = ->(limit) { RealCorpus.compare_sources(base, left, right, ["one.rb"], limit) }
  changed = File.join(right, "one.rb")
  File.chmod(0o755, changed)
  modes = check.call(1)
  raise unless modes.values_at(:equal, :modes, :bytes) == [false, 1, 0]
  File.binwrite(changed, "puts 1\n\xFF\n")
  diff = check.call(1)
  raise unless diff.values_at(:different, :bytes) == [1, 1]
  raise unless diff[:examples].first.values_at(:first_line, :reference) == [2, ["puts 1\n"]]
  JSON.generate(diff)
  raise unless check.call(0)[:examples].empty?
  # A failed correction must stay a failure even when both trees are unchanged.
  failed = [RbConfig.ruby, "-rjson", "-e", <<~'SCRIPT', "--"]
    correcting = ARGV.include?("--autocorrect-all")
    puts JSON.generate(complete: !correcting, files: [{ path: "one.rb", offenses: [] }],
                       summary: { inspected_file_count: 1, offense_count: 0 })
    exit(correcting ? 2 : 0)
  SCRIPT
  Dir.mktmpdir do |scratch|
    baseline = File.join(scratch, "baseline")
    FileUtils.cp_r(base, baseline)
    incomplete = RealCorpus.autocorrect(baseline, ["one.rb"], [failed, failed], "--autocorrect-all", 0, nil)
    raise if incomplete[:equal]
    raise unless incomplete[:failures].map { |failure| failure[:status] } == [2, 2]
    raise unless incomplete[:sources][:equal] && incomplete[:recheck][:equal]
  end
  raise unless RealCorpus.main(["--autocorrect", "--save-results", save]) == 2
  raise unless File.binread(changed) == "puts 1\n\xFF\n".b
end
puts "Corpus autocorrect tests passed"
