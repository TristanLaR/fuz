# Fuz private alpha

Start with a read-only check of a project you know. Keep your existing
RuboCop job required in CI. Use Fuz's results to find disagreements in
file selection, findings and timing.

## Run the binary

For archives made before the rename, follow the guide inside the archive.
Its executable and checksum keep their original names.

When switching to Fuz, point your editor and CI commands at the new
executable. If you configured a fix-all action, use `source.fixAll.fuz`.
Fuz starts with a fresh cache and leaves the previous cache alone.
You can regenerate an existing `.rubocop_todo.yml` from the private alpha
if its contents and checksum are intact. Fuz refuses to overwrite hand edits.

The Mac build needs Apple Silicon and macOS 15 or later. It has an ad hoc
signature and has not been notarized. If macOS blocks the download, use
a local build from a trusted checkout or ask the maintainer for a signed
build. Do not disable system protections.

The Linux build targets x86-64 with glibc. We tested it on Debian 13
with glibc 2.41. Its newest required symbol version is GLIBC_2.34.
Alpine's default musl environment needs a different build.

Keep the archive and its matching `.sha256` file together. From their
directory, substitute your archive name in the first command. On Linux,
you can use `sha256sum -c` in place of `shasum -a 256 -c`. Stop if the
checksum fails.

```sh
archive='fuz-<version>-alpha-<platform>-<build>.tar.gz'
shasum -a 256 -c "$archive.sha256" &&
  tar -xzf "$archive" &&
  cd "${archive%.tar.gz}" &&
  ./fuz --version
```

Only the `fuz` executable is needed to check a project. It runs without
Ruby, Bundler, a server, or network access. From the extracted directory,
store its absolute path before changing directories.

```sh
fuz="$PWD/fuz"
cd /path/to/ruby-project
"$fuz" check --no-cache --only Lint/DuplicateHashKey lib
"$fuz" check --no-cache .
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
"$fuz" rubocop --cache false --format json . > "$reports/fuz.json" || fuz_exit=$?
bundle exec rubocop --cache false --format json . > "$reports/rubocop.json" || rubocop_exit=$?
printf 'Fuz exit %s, RuboCop exit %s, reports in %s\n' "$fuz_exit" "$rubocop_exit" "$reports"
```

Each command can exit 1 when it reports findings. In CI, collect each
exit code independently. Compare the inspected paths first, then the rule,
message, severity and location of each offense. The reports identify the
tools differently, and some fixes are marked unsafe in Fuz.

Custom Ruby cops, dynamically executed configuration and Ruby formatter
classes require RuboCop. Keep automatic correction off for this trial.
To measure a normal cached run, repeat `"$fuz" check .` in the same
directory without `--no-cache`.

For a discrepancy, record the archive name, OS, command, exit status,
RuboCop version and smallest example that reproduces it. Remove secrets,
private paths and unrelated source before sharing anything. To stop the
trial, remove the optional CI step and the extracted directory. No service
needs to be stopped.
