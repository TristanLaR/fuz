# Fuz 0.6.2 (alpha)

Fuz is a native Ruby linter and formatter. It reads your existing
`.rubocop.yml` and runs without a Ruby runtime or a background service.
This MIT-licensed alpha is ready to try alongside your current CI check.

Fuz 0.6.0 ran **more than 20× faster than RuboCop** on all five benchmark projects. [See benchmarks](https://github.com/TristanLaR/fuz#benchmarks)

## Changes in 0.6.2

- Keep blocks attached to the intended Ruby call and protect rescue
  variables from named regexp captures during safe correction.
- Withhold overlapping fixes and preserve comments and evaluation order
  in Rails, RSpec and Performance corrections.
- Report unreadable files and warn when no files match.
- Restore interrupted writes on SIGQUIT.
- Prevent crashes on multibyte Ruby text and long decimal numbers.
- Preserve splatted returns, literal regexp text, RSpec matcher calls and
  setup order during safe correction.
- Use `--ignore-unrecognized-cops` to skip unsupported plugins and custom
  cops. Fuz reports what it skipped on stderr and in JSON.
- Warn about obsolete settings accepted by RuboCop in `fuz rubocop`.
- Keep assignments that a later branch, loop pass or error handler still
  reads. Safe fixes could delete them in 0.6.0.
- Stop several safe fixes from moving code to the wrong branch, including
  around pattern guards such as `in x if y`.
- Keep renamed arguments from changing hash keys or capturing other variables.
- Skip only the file whose correction fails instead of stopping the run.
- Match RuboCop's findings more closely on 19 public Ruby projects.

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
