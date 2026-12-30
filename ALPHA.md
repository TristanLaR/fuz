# Fuz private alpha

Choose **one** package for your machine. The local gem installs the
`fuz` command and works with Bundler. The archive needs no Ruby
installation. Both contain the same executable. No registry account is needed.

This build is for [private evaluation](LICENSE). See the
[release notes](RELEASE_NOTES.md) for features and known differences.
Keep RuboCop as the required check while you compare results.

## Choose your platform

Run the command for your machine in the directory containing the package
and its matching `.sha256` file. Keep that shell open for the next step.

**Apple Silicon, macOS 15 or later**

```sh
pkg=fuz-0.1.0.alpha.2-arm64-darwin
```

The executable has an ad hoc signature and has not been notarized. If
macOS blocks a download, ask the maintainer for a signed build or use
a trusted local checkout. Keep system protections enabled.

**Linux x86-64, glibc 2.36 or later**

```sh
pkg=fuz-0.1.0.alpha.2-x86_64-linux-gnu
```

The Linux build uses packed relative relocations, which require
[glibc 2.36](https://github.com/bminor/glibc/blob/glibc-2.36/NEWS).
It was tested on Debian 13 with glibc 2.41. It does not run on Alpine's
default musl environment. On Linux use `sha256sum -c` if `shasum` is absent.

## Option 1. Standalone archive

Use a fresh directory. Stop if the checksum fails. This verifies the
download against the checksum supplied by the maintainer.

```sh
shasum -a 256 -c "$pkg.tar.gz.sha256" &&
  tar -xzf "$pkg.tar.gz" &&
  fuz="$PWD/$pkg/fuz" &&
  "$fuz" --version
```

You can move the extracted directory anywhere. To use `fuz` as a command
for the current session, run `export PATH="$(dirname "$fuz"):$PATH"`.
Check `command -v fuz` to see which copy your shell will use.

## Option 2. Install the local gem

Use RubyGems from a writable Ruby installation. Keep the `--local` flag
and give it the exact file you received. The private alpha is unavailable
on RubyGems.org.

```sh
shasum -a 256 -c "$pkg.gem.sha256" &&
  gem install --local --no-document "./$pkg.gem" &&
  fuz --version
```

Run `fuz check .` like any other gem command. Version output is
`fuz 0.1.0`, the native engine version.

A fresh install on supported RubyGems links the command directly to the
native executable. If the plugin doesn't run, or several versions supply
the command, RubyGems can use its normal launcher. Ruby starts once per
command and hands control to Fuz. Either way, the checks are identical.

If your shell says `command not found`, check `gem environment` for the
executable directory. The installer doesn't change your shell profile.
If `$HOME/.local/bin` is already on your PATH and has no command named
`fuz`, you can add `--bindir "$HOME/.local/bin"` to the install command.
You can also run this version directly without changing your PATH.

```sh
fuz_dir="$(gem contents fuz --version 0.1.0.alpha.2 --show-install-dir)" &&
  fuz="$fuz_dir/libexec/fuz" &&
  "$fuz" --version
```

### Bundler and CI

To pin the gem, keep the verified package in a private cache on the
runner. Put the matching `.gem` file in `vendor/cache/` and add this
line to the evaluation project's Gemfile.

```ruby
gem "fuz", "0.1.0.alpha.2", require: false
```

With the project's other dependencies already cached, run these commands
from the project root. Keep the private package out of public repositories,
caches and logs. Use the archive instead if you want to avoid Gemfile edits.

```sh
bundle install --local && bundle exec fuz --version
bundle exec fuz check .
```

For repeated checks, you can resolve the pinned executable once and skip
Bundler startup on each run.

```sh
fuz_dir="$(bundle info fuz --path)" &&
  fuz="$fuz_dir/libexec/fuz" &&
  "$fuz" --version
```

## Check your project

Use `bundle exec fuz` in place of `fuz` for Bundler, or `"$fuz"` if you
saved the full path to the executable above.

```sh
cd /path/to/ruby-project
fuz check --no-cache --only Lint/DuplicateHashKey lib
fuz check --no-cache .
```

Exit 0 means the check completed with no findings at the failure threshold.
Exit 1 means findings reached that threshold. **Exit 2 means incomplete or
failed.** Check stderr and the report before trusting the result. Neither
of these commands rewrites source files.

## Compare with RuboCop

Fuz targets RuboCop 1.93.0. Use the same checkout, working directory,
configuration and paths for both tools. If the project already uses
Bundler and RuboCop, these commands keep the reports outside the repository.

```sh
reports=$(mktemp -d)
fuz_exit=0
rubocop_exit=0
fuz rubocop --cache false --format json . > "$reports/fuz.json" || fuz_exit=$?
bundle exec rubocop --cache false --format json . > "$reports/rubocop.json" || rubocop_exit=$?
printf 'Fuz exit %s, RuboCop exit %s, reports in %s\n' "$fuz_exit" "$rubocop_exit" "$reports"
```

Each command can exit 1 when it reports findings. In CI, collect each
exit code independently. Compare the inspected paths first, then the rule,
message, severity and location of each offense. The reports identify the
tools differently, and some fixes are marked unsafe in Fuz.

Custom Ruby cops, dynamically executed configuration and Ruby formatter
classes require RuboCop. Keep automatic correction off for this trial.
To measure a normal cached run, repeat `fuz check .` in the same
directory without `--no-cache`.

For a discrepancy, record the archive name, OS, command, exit status,
RuboCop version and smallest example that reproduces it. Remove secrets,
private paths and unrelated source before sharing anything.

## Upgrade or remove

When upgrading from an earlier private build, point editor and CI
commands at the new executable. Use `source.fixAll.fuz` for the editor
fix-all action. The previous cache stays untouched. Fuz can regenerate
an unmodified alpha TODO with its original checksum and refuses to replace
a hand-edited file. Earlier archives keep their original names and guides.

To end the trial, remove the optional CI step, any trial Gemfile and
lockfile changes, the private package files and the extracted directory.
For a gem installed with `gem install`, run
`gem uninstall fuz --version 0.1.0.alpha.2 --executables` in that same
Ruby environment. If you supplied `--bindir` when installing, supply that
directory again when uninstalling. No service needs to be stopped.
