# Fuz 0.1.0.alpha.2

December 30, 2026 · Private evaluation release by Tristan La Rusic

Try Fuz alongside RuboCop on one project. The [alpha guide](ALPHA.md)
explains how to verify the download, run a read-only comparison and report
a difference. Please keep the packages within your invited evaluation team.

## What to try

- Check a file or a project with `fuz check`. Use `--only` to isolate a
  rule and `--format json` for machine-readable diagnostics.
- Run `fuz rubocop --format json .` to compare with RuboCop 1.93.0.
  The registry covers 613 core rules and 424 rules from nine extensions.
- Repeat a project scan to exercise the cache. Try `fuz check --changed`
  for tracked changes and new files in a local Git checkout.
- Preview corrections with `fuz check --diff` in a clean working tree.
  Keep automatic writes out of the initial CI trial.

## Distribution

This update changes installation only. The standalone archive and local
gem contain the same native executable as alpha.1 on each platform.
`fuz --version` prints `fuz 0.1.0`.

The gem now installs a `fuz` command and supports `bundle exec fuz`.
On a fresh, supported RubyGems install the command links directly to the
binary. Older installers, disabled plugins and multiple versions can use
the standard Ruby launcher. It hands control to the same binary. The
standalone archive remains Ruby-free.

The Mac package targets Apple Silicon on macOS 15 or later. It has an ad
hoc signature and has not been notarized. The Linux package targets x86-64
with glibc 2.36 or later. Neither package is available from a public registry.

## Known differences

Fuz cannot run custom Ruby cops, executable configuration or Ruby
formatter classes. Keep RuboCop as the required check. Treat exit 2 as a
failed or incomplete inspection, even if a report contains no offenses.

Some fixes have stricter safety checks. For example, Fuz can flag a
redundant `self.` but withhold the fix when a pattern match might make
Ruby read a local variable instead of calling a method. Check the diff
and run your own tests before accepting changes.
