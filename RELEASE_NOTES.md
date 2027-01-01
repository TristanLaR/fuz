# Fuz 0.6.0 (alpha)

Fuz is a native Ruby linter and formatter. It reads your existing
`.rubocop.yml` and runs without a Ruby runtime or a background service.
This MIT-licensed alpha is ready to try alongside your current CI check.

Fuz ran **more than 20× faster than RuboCop** on all five benchmark projects. [See benchmarks](https://github.com/TristanLaR/fuz#benchmarks)

## Changes in 0.6.0

- Check Ruby code blocks in Markdown and apply fixes inside the original fences.
- Add native Packaging and I18n checks, bringing the total to 1,047 rules.
- Share Rails schema data across model checks and reuse source positions
  when editors request many diagnostics on one line.
- Handle sparse Git indexes in changed-file scans. Preview cache cleanup
  with `fuz clean --dry-run`.
- Protect report inputs and symlink targets from accidental overwrites.
  Keep reporting offenses when Fuz cannot safely rewrite the expression.

## Installation

Run `gem install fuz` on Apple Silicon (macOS 15+) or x86-64 Linux
(glibc 2.36+), then try `fuz check .`. Use `fuz check --diff` to preview fixes.

See the [installation guide](https://github.com/TristanLaR/fuz/blob/main/docs/install.md) for standalone downloads,
checksums, macOS Gatekeeper and Bundler. See the [changelog](https://github.com/TristanLaR/fuz/blob/main/CHANGELOG.md)
for earlier releases.

## Known differences

Fuz cannot run custom Ruby cops, executable configuration or Ruby
formatter classes. For unknown options on a known cop or an invalid
`Severity`, `fuz rubocop` can warn and continue. The native `fuz check`
command rejects those settings. Treat exit 2 as a failed or incomplete
inspection.

Use `fuz rubocop` to compare exit codes and diagnostics. A syntax error
can produce a `Lint/Syntax` offense with exit 1 in that mode. The native
`fuz check` command uses exit 2 for incomplete input.

Some fixes have stricter safety checks. For example, Fuz can flag a
redundant `self.` but withhold the fix when a pattern match might make
Ruby read a local variable instead of calling a method. Check the diff
and run your own tests before accepting changes.

If you find a difference, please include your platform, package version,
commands, exit codes and the smallest Ruby example that reproduces it.
Remove secrets and private code before sharing.
