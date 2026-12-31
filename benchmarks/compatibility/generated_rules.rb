# frozen_string_literal: true

# The catalog and dispatcher generators share a read-only mode for CI.
module GeneratedRules
  def self.check_mode(args)
    return false if args.empty?
    return true if args == ["--check"]

    abort "Usage: ruby #{$PROGRAM_NAME} [--check]"
  end

  def self.emit(name, contents, check:)
    path = File.expand_path("../../src/rules/#{name}.blood", __dir__)
    if check
      abort "Stale #{path}. Run ruby #{$PROGRAM_NAME} to regenerate it." unless File.file?(path) && File.read(path) == contents
    else
      File.write(path, contents)
    end
  end
end
