# Fuz

Fuz is a fast Ruby linter and formatter by [Tristan La Rusic](https://github.com/TristanLaR).
It reads Ruby source and RuboCop settings directly. The single native
executable is written in Blood and runs without a Ruby installation.

[How RuboCop and Fuz find the same bug](HOW_IT_WORKS.md) follows one
line of Ruby through both linters and explains where Fuz saves time.

**Fuz 0.1.0.alpha.3** is available as a local gem or standalone archive
for Apple Silicon Macs on macOS 15+ and x86-64 Linux with glibc 2.36+.
See the [installation guide](ALPHA.md) and [release notes](RELEASE_NOTES.md).
Keep RuboCop as the required CI check while comparing reports.

Fuz targets **RuboCop 1.93.0**. The native registry covers 613 core cops
and 424 cops from nine bundled extensions. Matching a rule name is only the
first check. See [compatibility and verification](COMPATIBILITY.md) for
the comparisons, known differences, and runtime limits. The
[engineering review](REVIEW.md) covers the safety issues found in earlier
builds, their regression tests and remaining design work.

## Install

For a local package, [choose your platform and verify the download](ALPHA.md#choose-your-platform).
Once this prerelease is on RubyGems.org, you can install it with Ruby 2.6+
and run a read-only check from your project directory.

```sh
gem install fuz --version 0.1.0.alpha.3
fuz check .
```

Use `bundle exec fuz` for a [Gemfile install](ALPHA.md#bundler-and-ci)
or `./fuz` from the extracted directory or a [source build](#develop).
The package version includes the alpha suffix. `fuz --version` reports
the engine version, `fuz 0.1.0`.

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
`fuz clean` to remove recognized cache entries. Stdin, corrections and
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
Some findings have no automatic fix.

Fuz treats removing `self.` as unsafe when the bare name could read
a local variable instead of calling the method. In Ruby 3.4 it also
preserves `self.it` when removing the receiver would make a block with
explicit parameters invalid.

Fuz reparses after each batch of edits. An incomplete scan, invalid
rewritten source, or a correction cycle prevents a successful write.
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
| 1 | Findings reached the threshold, or a format check found changes. |
| 2 | An error or unsupported input prevented a complete check. |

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

## Runtime

Fuz implements Ruby parsing, configuration, rules, fixes, formatting and
diagnostics in Blood. The standalone executable uses the Blood runtime
and platform system libraries. It runs as one process without a VM,
subprocess, daemon, foreign parser or launcher.

The gem carries the same executable at `libexec/fuz`. An [installation
hook](lib/rubygems_plugin.rb) can link the `fuz` command directly to it.
When RubyGems or Bundler needs to select a version, the [gem launcher](exe/fuz)
uses `exec` to replace its Ruby process with the selected native binary.

[Mainspring](mainspring/parser.blood) is the reusable Ruby syntax layer.
`fuz.mainspring.parse_ruby(source)` returns
[tokens and syntax](mainspring/syntax.blood) with zero-based, end-exclusive
byte ranges in the UTF-8 text passed to the parser. The token stream
preserves whitespace, comments and unparsed input. Fuz owns file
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
unsupported syntax and dynamic configuration that Fuz cannot resolve must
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
blood build --release -o fuz
./fuz --help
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
ruby benchmarks/compatibility/instruction_scaling_test.rb
ruby benchmarks/compatibility/mixed_project_test.rb
```

When adding or renaming a rule group, regenerate
[the dispatcher](rules/groups.blood) with
`ruby benchmarks/compatibility/register.rb` before rebuilding.

## Package an alpha

Run the packager once on each target with the tested release binary.
It reads `./fuz` or `FUZ_BIN` and stages the exact files listed in
[fuz.gemspec](fuz.gemspec). Use the packaging script so the binary is
placed at `libexec/fuz` and the gem platform comes from the executable.
Ruby is needed for packaging and the installation tests. The standalone
executable runs without it.

```sh
release=fuz-0.1.0.alpha.3
out="dist/$release"
ruby script/package_alpha.rb "$out"
case "$(uname -sm)" in
  "Darwin arm64") ruby tests/alpha_install.rb "$out/$release-arm64-darwin.gem" ;;
  "Linux x86_64") ruby tests/alpha_install.rb "$out/$release-x86_64-linux-gnu.gem" ;;
esac
```

The script writes a `.tar.gz`, a `.gem` and a SHA-256 sidecar for each.
It compares the extracted files with the inputs and runs the standalone
smoke test once on the shared executable. It refuses to overwrite a
different build with the same name. The installation test uses temporary
RubyGems and Bundler directories and runs entirely offline.

For a packaging-only revision, reuse a trusted, previously tested binary
with `ruby script/package_alpha.rb --from-gem PREVIOUS.gem "$out"`.
Keep the matching checksum beside the source gem. The script verifies the
package, platform and engine release, then checks the bytes in both new
packages without rerunning the engine. Run `ruby tests/gem_launcher.rb`
to exercise upgrades and version selection with tiny offline fixtures.

The [release checklist](RELEASING.md) covers staging the two platforms
and their checksums together. Packaging runs locally and never uploads,
signs or notarizes a release.

## Benchmarks

On the 1,010-file benchmark with 613 core rules enabled, a warm check took
94 ms and an edit took 95 ms on an Apple M2. These are medians from 24 runs,
including process startup and JSON output. See [release performance](PERFORMANCE.md)
for p95s, the single-file check and the comparison with RuboCop.

Use Ruby 3.4 or later and Bundler for the reference commands. The launchers
keep locked dependencies under `benchmarks/vendor/`. Compare positions,
messages and exit behavior before comparing speed.

```sh
./benchmarks/duplicate_hash_key/parity --fuz-bin "$PWD/fuz"
RUNS=30 ./benchmarks/duplicate_hash_key/bench --fuz-bin "$PWD/fuz" --output /tmp/fuz-single.json
./benchmarks/compatibility/corpus --eight --fuz-bin "$PWD/fuz"
FUZ_BIN="$PWD/fuz" RUNS=20 ./benchmarks/bench > /tmp/fuz-eight.json
```

The [full benchmarks](benchmarks/README.md#full-rule-benchmarks) compare
Fuz and RuboCop under the default policy, all 613 core rules, and
all 1,037 rules with nine extensions. The
[single-rule workload](benchmarks/duplicate_hash_key/README.md) measures
startup through JSON output and exit. Save new results separately from
[the original eight-rule baseline](benchmarks/baseline.json).

## License

Copyright © 2026 Tristan La Rusic. Fuz is released under the
[MIT License](LICENSE). See the [third-party notices](licenses/README.md)
for RuboCop, its extensions, Blood and Ruby data.
