# Fuz 0.5.0 (alpha)

Fuz is an MIT-licensed Ruby linter and formatter by Tristan La Rusic.
It reads your Ruby files and RuboCop configuration in one native process.
This alpha is intended for trying Fuz alongside RuboCop. The command
line, editor integrations and machine-readable reports all use version
`0.5.0`.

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
  The registry covers 613 core rules and 424 rules from nine extensions.
- Repeat a project scan to exercise the cache. Try `fuz check --changed`
  for tracked changes and new files in a local Git checkout.
- Preview corrections with `fuz check --diff` in a clean working tree.
  Keep automatic writes out of the initial CI trial.

## Known differences

Fuz cannot run custom Ruby cops, executable configuration or Ruby
formatter classes. Keep RuboCop as the required check. Treat exit 2 as a
failed or incomplete inspection, even if a report contains no offenses.

Some fixes have stricter safety checks. For example, Fuz can flag a
redundant `self.` but withhold the fix when a pattern match might make
Ruby read a local variable instead of calling a method. Check the diff
and run your own tests before accepting changes.

If you find a difference, please include your platform, package version,
commands, exit codes and the smallest Ruby example that reproduces it.
Remove secrets and private code before sharing.
