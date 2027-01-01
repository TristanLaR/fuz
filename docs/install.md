# Install Fuz 0.6.0 (alpha)

Choose **one** package for your machine. The gem installs the `fuz`
command and works with Bundler. The standalone archive needs no Ruby
installation. Both contain the same native executable for your platform.
Run `fuz --version` to confirm you have `fuz 0.6.0`.

Fuz is [MIT licensed](../LICENSE). See the [release notes](../RELEASE_NOTES.md)
for known differences and the [third-party notices](../licenses/README.md)
for bundled materials. Keep RuboCop as the required CI check while you
compare results.

## RubyGems

Once this version is published on RubyGems.org, install it with Ruby 2.6
or later on a supported platform. Until then, use one of the local
packages below.

```sh
gem install fuz
fuz check .
```

## Choose your platform

For a local install, put the package and its matching `.sha256` file
in a fresh directory. In that directory, set `pkg` for your machine and
keep that shell open for the next step.

**Apple Silicon, macOS 15 or later**

```sh
pkg=fuz-0.6.0-arm64-darwin
```

The executable has an ad hoc signature and has not been notarized by
Apple. [Gatekeeper](https://support.apple.com/en-us/102445) may block a
downloaded copy. If that happens, keep system protections enabled and
build from a trusted checkout or wait for a notarized release.

**Linux x86-64, glibc 2.36 or later**

```sh
pkg=fuz-0.6.0-x86_64-linux-gnu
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

Use a writable Ruby 2.6 or later installation. The `--local` flag keeps
RubyGems offline. Stop if the checksum fails.

```sh
shasum -a 256 -c "$pkg.gem.sha256" &&
  gem install --local --no-document "./$pkg.gem" &&
  fuz --version
```

If an older RubyGems reports `Unable to find spec`, run the install from
your project directory with the full path to the downloaded gem.

### How the command starts

A fresh install with RubyGems [3.5.19](https://blog.rubygems.org/2024/09/18/3.5.19-released.html)
(September 2024) or later can link `fuz` directly to the native executable.
Earlier versions use the standard Ruby launcher. A custom `--bindir` also
uses the launcher so upgrades can find the selected version. Bundler,
disabled plugins, multiple installed versions or a filesystem without
symlinks can use this path too. Ruby starts once per command and hands
control to the same executable. Either way, the checks are identical.

If your shell says `command not found`, check `gem environment` for the
executable directory. The installer doesn't change your shell profile.
If `$HOME/.local/bin` is already on your PATH and has no command named
`fuz`, you can add `--bindir "$HOME/.local/bin"` to the install command.
You can also run this version directly without changing your PATH.

```sh
fuz_dir="$(gem contents fuz --version 0.6.0 --show-install-dir)" &&
  fuz="$fuz_dir/libexec/fuz" &&
  "$fuz" --version
```

## Bundler and CI

To pin this alpha, add this line to your project's Gemfile.

```ruby
gem "fuz", "0.6.0", require: false
```

For an offline install, put the verified `.gem` for the runner's platform
in `vendor/cache/` alongside the project's other cached dependencies.
From the project root, run the following commands. Once the gem is on
RubyGems.org, you can use `bundle install` without the local cache.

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
classes require RuboCop. Keep automatic correction off for this trial. When you try fixes, start
with a clean working tree. A power loss or forced kill can interrupt
rollback. Check your changes and any hidden files containing `.blood-tmp-`
beside the affected sources before deleting recovery copies.
To measure a normal cached run, repeat `fuz check .` in the same
directory without `--no-cache`.

For a discrepancy, record the package name, OS, command, exit status,
RuboCop version and smallest example that reproduces it. Remove secrets,
private paths and unrelated source before sharing anything.

## Upgrade or remove

When upgrading from an earlier build, point editor and CI
commands at the new executable. Use `source.fixAll.fuz` for the editor
fix-all action. The previous cache stays untouched. Fuz can regenerate
an unmodified alpha TODO with its original checksum and refuses to replace
a hand-edited file. Earlier archives keep their original names and guides.

To remove Fuz, undo the optional CI, Gemfile and lockfile changes and
delete any downloaded packages and extracted directories.
For a gem installed with `gem install`, run
`gem uninstall fuz --version 0.6.0 --executables` in that same
Ruby environment. If you supplied `--bindir` when installing, supply that
directory again when uninstalling. No service needs to be stopped.
