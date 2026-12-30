# Sweep

Fuz is a Ruby linter and formatter. It runs as one native
Blood executable. It reads Ruby source and RuboCop project settings directly.
No Ruby installation is needed to use the executable.

[How RuboCop and Sweep find the same bug](HOW_IT_WORKS.md) follows one
line of Ruby through both linters and explains where Sweep saves time.

For a private trial, follow the [alpha guide](ALPHA.md). Keep RuboCop as
the required CI check while comparing reports on your own project.

For a terminal or CI job, use the command-line interface (CLI), starting
with `sweep check .`. Editors and AI tools can [use the same executable](#editors-and-coding-agents)
to check unsaved text or request changes.

Sweep targets **RuboCop 1.93.0**. The native registry covers 613 core cops
and 424 cops from nine bundled extensions. Matching a rule name is only the
first check. See [compatibility and verification](COMPATIBILITY.md) for
the comparisons, known differences, and runtime limits. The
[engineering review](REVIEW.md) covers the safety issues found in earlier
builds, their regression tests and remaining design work.

## Check a file

[Build the executable](#develop) and run it from the package root. Use
`--only` when you want to check a single rule.

```sh
./sweep check settings.rb
./sweep check --only Lint/DuplicateHashKey settings.rb
./sweep check --only Lint/DuplicateHashKey --format json settings.rb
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
./sweep check .
./sweep check --changed --format json-lines
./sweep check --show-settings lib/user.rb --format json
./sweep check --list-target-files lib
./sweep rule Lint/DuplicateHashKey
./sweep rubocop --only Lint,Layout --format json lib
```

`check` uses concise human output by default. Passing `rubocop` or omitting
the subcommand selects RuboCop-style options and reports. A project scan
discovers configuration for each path, applies file filters, and can check
files concurrently. Use `--no-parallel` to run serially.

Sweep caches completed checks by file contents, path, effective settings,
executable identity and relevant permissions. It reads the source on every
check, so an edit with the same size and modification time still invalidates
the result. A normal project shares up to 64 cache files. An unchanged scan
rewrites none, and an edit updates only the affected cache file. Small
`MaxFilesInCache` limits below 256 use individual slots.

Use `--debug` to see hits and misses, `--no-cache` for a one-off check, or
`sweep clean` to remove recognized cache entries. Stdin, corrections and
project-index checks bypass this cache. See the
[release measurements](COMPATIBILITY.md#release-timings).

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
matching `# rubocop:enable Lint/DuplicateHashKey`. Sweep also recognizes
`todo`, next-statement directives, and `push`/`pop`. Use
`--display-suppressed` to inspect suppressed findings.

## Preview or apply changes

```sh
./sweep check --diff lib
./sweep check --fix lib
./sweep rubocop -A lib
./sweep format --check lib
./sweep format --diff lib
./sweep format lib
```

`--diff` and `format --check` leave files untouched. `--fix` or `-a` applies
corrections classified as safe. Review the diff and run your tests before
committing changes. **`-A` includes unsafe corrections** that can change
behavior. `format` without a preview flag applies layout corrections.
Some findings have no automatic fix.

Sweep treats removing `self.` as unsafe when the bare name could read
a local variable instead of calling the method. In Ruby 3.4 it also
preserves `self.it` when removing the receiver would make a block with
explicit parameters invalid.

Sweep reparses after each batch of edits. An incomplete scan, invalid
rewritten source, or a correction cycle prevents a successful write.
For a gradual rollout, `--auto-gen-config` and `--regenerate-todo` manage
RuboCop TODO exclusions. These commands write project configuration.

## Editors and coding agents

Read an unsaved buffer under its intended project path with `--stdin`.

```sh
printf '%s\n' '{ timeout: 5, timeout: 30 }' |
  ./sweep check --stdin settings.rb --only Lint/DuplicateHashKey --format json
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
`sweep rubocop --format json` emits `metadata`, `files` and `summary`
with RuboCop's inclusive `last_column`. The metadata identifies Sweep.
Check the process status as well as the report. A partial result can
contain useful findings.

| Exit | Meaning |
| --- | --- |
| 0 | The check completed and no remaining finding reached the failure threshold. |
| 1 | Findings reached the threshold, or a format check found changes. |
| 2 | An error or unsupported input prevented a complete check. |

A native document is clean when `complete` is true and `diagnostics` is
empty. With `--only Lint/Syntax`, a recognized syntax error is itself a
finding. An ordinary lint run on malformed code reports an incomplete check.

Editors can start `sweep server` to use the Language Server Protocol (LSP).
`sweep --lsp` selects RuboCop-compatible behavior.

An AI coding tool that supports the Model Context Protocol (MCP) can start
`sweep --mcp` to inspect files, explain rules and preview corrections.
A correction writes to disk only when the tool sends `apply: true`. Both
protocols use standard input and output. Ordinary checks need no server
or background process.

## Runtime

Keep all production logic in Blood, including Ruby parsing, configuration,
rules, fixes, formatting and diagnostics. Ship a single native process
using the Blood runtime and platform system libraries. It must work without
a VM, subprocess, daemon, foreign parser or Ruby launcher. A future gem
should install the native executable directly.

[Mainspring](mainspring/parser.blood) is the reusable Ruby syntax layer.
`sweep.mainspring.parse_ruby(source)` returns
[tokens and syntax](mainspring/syntax.blood) with zero-based, end-exclusive
byte ranges in the UTF-8 text passed to the parser. The token stream
preserves whitespace, comments and unparsed input. Sweep owns file
discovery, rule policy, suppressions and rendering.

[Mainspring's source decoder](mainspring/encoding.blood) reads an encoding
comment on the first line, or the second after a shebang. An initial UTF-8
BOM takes precedence. The CLI accepts UTF-8, US-ASCII, ASCII-8BIT and
[53 single-byte code pages](mainspring/encoding_tables.blood), plus
[20 multibyte encodings](benchmarks/compatibility/multibyte_tables.rb).
These include Shift_JIS, Windows-31J, EUC-JP, GBK, GB18030, Big5 and EUC-KR.
The native decoder accepts only mappings that round-trip without losing
bytes. It validates the entire file, including the `__END__` data section.
Corrections preserve the declared encoding and the original data section.
Unsupported encodings, lossy mappings and unrepresentable edits produce an
incomplete result. Open editor documents and inline MCP requests already
supply Unicode text.

Treat source and configuration as data. Never execute project code or
fall back to a Ruby parser or RuboCop at runtime. Unknown extensions,
unsupported syntax and dynamic configuration that Sweep cannot resolve must
produce explicit errors. The development-only comparison tools live under
[benchmarks](benchmarks/).

## Develop

Use Blood 0.0.19. On macOS with the standalone Command Line Tools wrapper,
set the compiler before testing or building.

```sh
export BLOOD_CC="${BLOOD_CC:-$HOME/.blood/local/clang}"
blood check
blood test
blood lint
blood build --release -o sweep
./sweep --help
```

The black-box test driver uses Ruby with Minitest. It copies the executable
into a temporary directory and runs it with an empty `PATH`. It does not
need the reference gems.

```sh
ruby tests/cli.rb
ruby tests/standalone.rb
ruby tests/mcp_changed.rb
ruby tests/multibyte.rb
ruby tests/cache.rb
ruby tests/safe_fixes.rb
ruby benchmarks/compatibility/full_bench_test.rb
ruby benchmarks/compatibility/full_report_test.rb
ruby benchmarks/compatibility/cache_population_test.rb
ruby benchmarks/compatibility/mixed_project_test.rb
```

When adding or renaming a rule group, regenerate
[the dispatcher](rules/groups.blood) with
`ruby benchmarks/compatibility/register.rb` before rebuilding.

## Package a private alpha

After testing a release build, run `ruby script/package_alpha.rb` on the
target system. It reads `./sweep` or `SWEEP_BIN`, packages the executable,
the [tester guide](ALPHA.md) and the license notices, and tests a fresh
extraction. The resulting archive and SHA-256 file stay in `dist/` unless
you provide a different output directory. Ruby is only used for packaging
and testing. This command neither publishes the build nor notarizes it.

### Gem distribution plan

**The private alpha uses the archives above.** The proposed gem name is
`fuz`. It hasn't been registered. The existing
[`sweep` gem](https://rubygems.org/gems/sweep) is an unrelated UI testing tool.

For teams that want to pin Sweep in a lockfile, a platform-specific gem can
carry the native executable at `libexec/sweep`. The
[RubyGems executable mechanism](https://guides.rubygems.org/specification-reference/#executables)
expects Ruby scripts, so the gem would leave that list empty. Bundler would
handle installation with `gem "fuz", require: false`. After installation,
CI could resolve the directory once and run the binary directly.

```sh
sweep_dir=$(bundle info fuz --path) || exit 1
"$sweep_dir/libexec/sweep" check .
```

This also selects the pinned binary when another tool named `sweep` is on
`PATH`. A local macOS arm64 packaging experiment preserved both the binary's
bytes and its executable mode. A public gem would still need its own release.

## Benchmarks

On the 1,010-file benchmark with 613 core rules enabled, a warm check took
94 ms and an edit took 95 ms on an Apple M2. These are medians from 24 runs,
including process startup and JSON output. See [release performance](PERFORMANCE.md)
for p95s, the single-file check and the comparison with RuboCop.

Use Ruby 3.4 or later and Bundler for the reference commands. The launchers
keep locked dependencies under `benchmarks/vendor/`. Compare positions,
messages and exit behavior before comparing speed.

```sh
./benchmarks/duplicate_hash_key/parity --sweep-bin "$PWD/sweep"
RUNS=30 ./benchmarks/duplicate_hash_key/bench --sweep-bin "$PWD/sweep" --output /tmp/sweep-single.json
./benchmarks/compatibility/corpus --eight --sweep-bin "$PWD/sweep"
SWEEP_BIN="$PWD/sweep" RUNS=20 ./benchmarks/bench > /tmp/sweep-eight.json
```

The [full benchmarks](benchmarks/README.md#full-rule-benchmarks) compare
Sweep and RuboCop under the default policy, all 613 core rules, and
all 1,037 rules with nine extensions. The
[single-rule workload](benchmarks/duplicate_hash_key/README.md) measures
startup through JSON output and exit. Save new results separately from
[the original eight-rule baseline](benchmarks/baseline.json).
