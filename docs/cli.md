# Using Fuz

Run commands from the root of your Ruby project. See the [installation
guide](install.md) for standalone and Bundler instructions.

- [Check a file](#check-a-file)
- [Inspect a project](#inspect-a-project)
- [Preview or apply changes](#preview-or-apply-changes)
- [Editors, JSON and exit codes](#editors-and-coding-agents)

## Check a file

Use `--only` to check a single rule and `--format json` for a tool or editor.

```sh
fuz check settings.rb
fuz check --only Lint/DuplicateHashKey settings.rb
fuz check --only Lint/DuplicateHashKey --format json settings.rb
```

For `{ timeout: 5, timeout: 30 }` the second command reports the second key.

```text
settings.rb:1:15: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  { timeout: 5, timeout: 30 }
                ^^^^^^^
```

`timeout:` and `:timeout =>` name the same symbol. `"timeout" =>` is a
string key. Each nested hash has its own keys. The label separator falls
outside the diagnostic range.

## Inspect a project

```sh
fuz check .
fuz check --changed --format json-lines
fuz check --show-settings lib/user.rb --format json
fuz check --list-target-files lib
fuz rule Lint/DuplicateHashKey
fuz rubocop --only Lint,Layout --format json lib
```

`check` uses concise human output by default. Passing `rubocop` or omitting
the subcommand selects RuboCop-style options and reports. A project scan
discovers configuration for each path, applies file filters, and can check
files concurrently. Use `--no-parallel` to run serially.

Fuz caches completed checks by file contents, path, effective settings,
executable identity and relevant permissions. It reads the source on every
check, so an edit with the same size and modification time still invalidates
the result. A normal project shares up to 64 cache files. An unchanged scan
rewrites none, and an edit updates only the affected cache file. Small
`MaxFilesInCache` limits below 256 use individual slots.

Use `--debug` to see hits and misses, `--no-cache` for a one-off check, or
`fuz clean --dry-run` to count the results that `fuz clean` would remove.
Stdin, corrections and project-index checks bypass this cache. See the
[release measurements](../README.md#benchmarks).

`--changed` reads the local Git repository and includes untracked source
files. `--changed=REVISION` changes the base.

Use the project's `.rubocop.yml` to set the target Ruby version, enable
bundled extensions, exclude files, or override individual cops.

```yaml
plugins:
  - rubocop-rails

AllCops:
  TargetRubyVersion: 3.4
  NewCops: disable

Layout/LineLength:
  Max: 100

Lint/DuplicateHashKey:
  Enabled: true
```

Use `--config PATH` to select a configuration or `--isolated` to ignore
the project's settings. `--only` and `--except` accept comma-separated
names or departments. `--explain NAME` shows rule examples and settings.

A trailing `# rubocop:disable Lint/DuplicateHashKey` suppresses a finding
on that line. A standalone directive covers subsequent lines until the
matching `# rubocop:enable Lint/DuplicateHashKey`. Fuz also recognizes
`todo`, next-statement directives, and `push`/`pop`. Use
`--display-suppressed` to inspect suppressed findings.

## Preview or apply changes

```sh
fuz check --diff lib
fuz check --fix lib
fuz rubocop -A lib
fuz fmt --check lib
fuz format --diff lib
fuz format lib
```

`fmt` is short for `format`. `--diff` and `format --check` leave files
untouched. `--fix` or `-a` applies corrections classified as safe.
Review the diff and run your tests before
committing changes. **`-A` includes unsafe corrections** that can change
behavior. `format` without a preview flag applies layout corrections.
Some findings have no automatic fix. Source writes always require a complete scan,
so `--fail-fast` only stops read-only inspections early.

Native `check --diff` and `format --diff` write Git patches in each file's
source encoding. Redirect output directly to a file to preserve its bytes.
Apply it from the Git working tree root with `git apply fix.patch`. Outside
a Git working tree, paths are relative to the invocation directory.
RuboCop compatibility reports show text corrections only. MCP previews
provide decoded text for display in JSON.

Fuz treats removing `self.` as unsafe when the bare name could read
a local variable instead of calling the method. In Ruby 3.4 it also
preserves `self.it` when removing the receiver would make a block with
explicit parameters invalid.

`format` and `--fix` preserve significant whitespace in multiline strings,
percent literals, regexps and heredocs. They can remove indentation that
Ruby strips from a `<<~` heredoc or preserve trailing spaces with an
interpolation such as `#{'  '}` where the heredoc allows it. Fuz reports
remaining findings. Aggressive correction (`-A`) can change literal values.
In safe mode, the RuboCop language server also withholds unsafe quick fixes
and avoids inserting disable comments into these literal blanks.

Fuz reparses after each batch of edits. An incomplete scan, invalid
rewritten source, or a correction cycle prevents a successful write.

Corrections and reports are separate transactions. Fuz commits all source
corrections as one batch, restoring earlier files if a later one fails, and
only then publishes reports. If a report cannot be written, Fuz exits 2,
keeps the corrections and lists the corrected files on standard error.
Each report file is replaced atomically and independently. A failed report
keeps its previous contents, while other reports from the same run may
already be updated. Review the listed files before running the command again.

Fuz refuses read-only report files and preserves the existing Unix permission
bits on replacement. The new file can have a different owner, group or ACL.
Use a private output directory for reports containing sensitive information.

For a gradual rollout, `--auto-gen-config` and `--regenerate-todo` manage
RuboCop TODO exclusions. These commands write project configuration.

## Editors and coding agents

Read an unsaved buffer under its intended project path with `--stdin`.

```sh
printf '%s\n' '{ timeout: 5, timeout: 30 }' |
  fuz check --stdin settings.rb --only Lint/DuplicateHashKey --format json
```

The native single-document response uses one-based lines and Unicode
character columns. The end position is exclusive.

```json
{
  "file": "settings.rb",
  "complete": true,
  "diagnostics": [
    {
      "code": "Lint/DuplicateHashKey",
      "severity": "warning",
      "message": "Duplicated key in hash literal.",
      "start": { "line": 1, "column": 15 },
      "end": { "line": 1, "column": 22 }
    }
  ]
}
```

Use `--format json-lines` for one document per line in a project.
`fuz rubocop --format json` emits `metadata`, `files` and `summary`
with RuboCop's inclusive `last_column`. The metadata reports `ruby_engine`
as `fuz` and includes `fuz_version`.
Check the process status as well as the report. A partial result can
contain useful findings.

| Exit | Meaning |
| --- | --- |
| 0 | The check completed and no remaining finding reached the failure threshold. |
| 1 | Findings reached the threshold, a format check found changes, or no files matched with `--fail-on-empty`. |
| 2 | An error or unsupported input prevented a complete check. |
| 101 | A Blood runtime trap stopped the process. Discard any partial report. |

A runtime trap in one worker stops all workers. Blood 0.0.28 cannot
[isolate a failed task](https://github.com/anomalyco/blood/issues/9085).
Fuz defers source and report writes until inspection finishes, so a trap
during inspection leaves those files untouched.

The CLI uses Blood’s process-wide exit cleanup slot to print context on
stderr when available. Serial inspection names the current input. Parallel
inspection lists candidates for runs of up to eight files. To identify the
input, repeat the command with `--no-parallel --no-cache` on a disposable
copy if using `--fix`. A parallel-only failure may not reproduce.
[Report the crash](https://github.com/TristanLaR/fuz/issues) with the Fuz
version, command and a reduced example. To skip the input, add its path to
`AllCops.Exclude` and use `--force-exclusion` for explicitly named files.
If a write was in progress, [inspect recovery copies](../README.md#recovering-interrupted-writes)
before retrying.

If the editor connection stops, restart the language server from your
editor or reconnect your MCP client. The client must launch a fresh
`fuz server` or `fuz --mcp` process and resend open documents as needed.

When no files match, `fuz check` and `fuz fmt --check` warn on stderr and
exit 0 by default. Add `--fail-on-empty` to exit 1 instead. If stderr
carries a structured report, Fuz omits the warning to keep it parseable.
Incomplete runs mark SARIF execution as unsuccessful. JUnit reports a
failure for an unreadable file instead of listing checks as passed.

A native document is clean when `complete` is true and `diagnostics` is
empty. With `--only Lint/Syntax`, a recognized syntax error is itself a
finding. An ordinary lint run on malformed code reports an incomplete check.

Editors can start `fuz server` to use the Language Server Protocol (LSP).
Use `source.fixAll.fuz` for the fix-all action. `fuz --lsp` selects
RuboCop-compatible behavior.

An AI coding tool that supports the Model Context Protocol (MCP) can start
`fuz --mcp` to inspect files, explain rules and preview corrections.
A correction writes to disk only when the tool sends `apply: true`. Both
protocols use standard input and output. Ordinary checks need no server
or background process.

MCP accepts literal relative `inherit_from` paths within the working
directory. It rejects links, glob imports, remote sources and `inherit_gem`.
With `AllCops/UseProjectIndex` enabled, each inspection or correction builds
a fresh index for the selected `Lint/ArgumentMismatch`, `Lint/SuperArgumentMismatch`,
`Lint/DeprecatedReference` and `Lint/NameTypo` checks. An unsaved buffer
replaces its disk copy. An unreadable or invalid Ruby dependency stops
the request before corrections are written. Indexing also rejects any
non-excluded symbolic link because it could point to a source directory.
Ruby version discovery stops at the workspace root.
