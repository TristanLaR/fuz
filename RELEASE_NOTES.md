# Fuz 0.6.0 (alpha)

Fuz is a native Ruby linter and formatter. It reads your existing
`.rubocop.yml` and runs without a Ruby runtime or a background service.
This MIT-licensed alpha is ready to try alongside your current CI check.

In the 0.5.0 benchmark on 1,000 Ruby files from RuboCop and Rack, Fuz reported the
same 4,318 findings as RuboCop 1.93.0. Median time from startup through
JSON output was 606 ms versus 12.74 s on an Apple M2 and 398 ms versus
7.42 s on x86-64 Linux. Each comparison used four runs with empty caches
and the same default rules.

## Changes in 0.6.0

- Check Ruby code blocks in Markdown and apply fixes inside the original fences.
- Add native Packaging and I18n checks, bringing the total to 1,047 rules.
- Share Rails schema data across model checks and reuse source positions
  when editors request many diagnostics on one line.
- Handle sparse Git indexes in changed-file scans. Preview cache cleanup
  with `fuz clean --dry-run`.
- Protect report inputs and symlink targets from accidental overwrites.
  Keep reporting offenses when Fuz cannot safely rewrite the expression.

## Changes in 0.5.5

- Restore `Style/SafeNavigation` diagnostics when you exclude
  `Lint/SafeNavigationChain` with `--except`.

## Changes in 0.5.4

- Build with Blood 0.0.28. Parser error handling, editor quick fixes and
  `Rails/WhereExists` were adapted for its ownership checks. This release
  adds no new features.

## Changes in 0.5.3

- Fix `Lint/DuplicateMethods` for dynamically scoped constants and implicit
  block parameters.

## Changes in 0.5.2

- Withhold fixes that can change evaluation order, variable bindings,
  block arguments, or return values. Review opt-in changes with `-A --diff`.
- Recheck files before writing, preserve hard links and permissions, and
  roll back earlier writes if another file fails. Stage generated TODOs
  together with the config that loads them.
- Handle incomplete edits inside interpolations and nested expressions.
  Reject excessive nesting with a diagnostic.
- Match configuration warnings in `fuz rubocop` and keep `fuz check` strict.
  Cache entries follow the running executable, even through a launcher.

## Changes in 0.5.1

- Keep RubyGems version selection working across updates and uninstalls.
- Respect the Ruby target for frozen regular expressions and recognize
  guarded environment variable reads in conditional expressions.

## Get started

Use the standalone archive without Ruby, or install the platform gem
with Ruby 2.6 or later. Both contain the same executable for each platform.
Each package includes `ALPHA.md` with checksum, installation and Bundler
instructions, the MIT license and third-party notices.

- **Apple Silicon, macOS 15+** uses `arm64-darwin`. The executable has an
  ad hoc signature. Apple has not notarized it, so macOS may block it
  on first launch.
- **Linux x86-64, glibc 2.36+** uses `x86_64-linux-gnu`. The Linux build
  requires glibc and does not support Alpine's default musl environment.

Once the gem is on RubyGems.org, use the following commands in a Ruby project.

```sh
gem install fuz
fuz check .
```

## What to try

- Check a file or a project with `fuz check`. Use `--only` to isolate a
  rule and `--format json` for machine-readable diagnostics.
- Run `fuz rubocop --format json .` to compare with RuboCop 1.93.0.
  The registry covers 613 core rules and 434 rules from eleven extensions.
- Repeat a project scan to exercise the cache. Try `fuz check --changed`
  for tracked changes and new files in a local Git checkout.
- Preview corrections with `fuz check --diff` in a clean working tree.
  Keep automatic writes out of the initial CI trial.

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
