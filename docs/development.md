# Developing Fuz

Start with the [architecture](architecture.md) and [rule walkthrough](first-rule.md)
for an overview of parsing, rule registration and regression tests.

## Build from source

The [package manifest](../package.blood) pins the Blood compiler for local builds and CI.
If you already use Blood, run `blood --version` here to select the pinned
version. Blood can install it alongside your other versions.

On macOS with the standalone Command Line Tools wrapper, set the compiler
before building.

```sh
export BLOOD_CC="${BLOOD_CC:-$HOME/.blood/local/clang}"
```

From the repository root, build the native executable and run it directly.

```sh
blood build --release -o fuz
./fuz --help
```

### Updating Blood

Compare `blood --version` in the checkout with the
[latest release](https://github.com/anomalyco/blood/releases/latest).
`blood update --check` can report the machine default even when this
project uses a newer compiler. To try a release, run
`blood toolchain install X.Y.Z` followed by `blood toolchain use X.Y.Z`
here. Keep the existing packages for comparison.

Refresh both archive checksums in [CI](../.github/workflows/ci.yml) from the
verified release and compare the bundled [notices](../licenses/blood/) with
the new toolchain. Run the tests on the new build and [replay the project
checks](../benchmarks/README.md#repository-benchmarks) before comparing
timings. Keep compiler upgrades separate from rule changes so differences
are easy to trace.

## Run the tests

Use Ruby 3.4 and the pinned Blood compiler. Run `script/check` locally before
opening a pull request. It runs Blood type checks, lint (including dead
definitions), the rule registration check and Blood tests. On Apple Silicon
it selects LLVM for tests.

For CLI, packaging or native changes, run `script/check --full`. It includes
the default checks, rebuilds `./fuz` and runs the Ruby integration suites.
Neither command needs the reference gems.

To rerun individual suites against a current release build, use these commands.
The standalone test runs a copy of the executable with an empty `PATH`.

```sh
ruby tests/cli.rb
ruby tests/standalone.rb
ruby tests/mcp_changed.rb
ruby tests/multibyte.rb
ruby tests/cache.rb
ruby tests/safe_fixes.rb
ruby tests/literal_preservation.rb
ruby tests/parser_stress.rb
ruby tests/file_writes.rb
ruby tests/concurrent_save.rb
ruby tests/release_bundle.rb
ruby benchmarks/compatibility/full_bench_test.rb
ruby benchmarks/compatibility/full_report_test.rb
ruby benchmarks/compatibility/resource_report_test.rb
ruby benchmarks/compatibility/repository_sources_test.rb
ruby benchmarks/compatibility/repository_report_test.rb
ruby benchmarks/compatibility/cache_population_test.rb
ruby benchmarks/compatibility/instruction_scaling_test.rb
ruby benchmarks/compatibility/mixed_project_test.rb
ruby benchmarks/compatibility/verify_examples_test.rb
ruby benchmarks/compatibility/encoding_matrix_test.rb
```

### Local syntax and scaling checks

With Ruby 3.4.3 and the unpacked [Prism v1.2.0 source](https://github.com/ruby/prism/releases/tag/v1.2.0),
compare each fixture and annotated error file with `ruby -c`. The script
checks the fixture digest and fails if the [named differences](../benchmarks/compatibility/prism_1_2_0.txt)
change in either direction. It checks whole files without executing them.

```sh
ruby benchmarks/compatibility/prism_syntax.rb /path/to/prism-1.2.0
ruby benchmarks/compatibility/array_scaling.rb
```

Both commands use `./fuz` unless you set `FUZ_BIN`. Use a release build
for timing. The scaling check measures the median of three runs at each
size for both checking and formatting a generated one-line hash.

### Reproducing a behavior change

Add a small, deterministic Ruby program to `tests/safe_fixes.rb`. Use
`assert_correction` with the rule, original source, expected source and
`output:` trace. Print calls in order, exercise both sides of a guard and
rescue expected exceptions by class so the trace includes the failure and
any cleanup. The helper checks the rewrite before running it and repeats
the fix to catch unstable edits. Use `assert_unsafe_only` when the finding
should remain but safe correction must leave the program alone.

Run `ruby tests/safe_fixes.rb -n /test_name/` against a fresh build. For
case matching, also run the [pinned comparison](compatibility.md) with
`FUZ_BIN="$PWD/fuz" BUNDLE_GEMFILE="$PWD/benchmarks/Gemfile" bundle exec ruby benchmarks/compatibility/match_safety.rb`.
Keep programs and allowed rewrites in the test source. Never execute
project inputs, downloaded examples or arbitrary comparison output.

### Release checks

Pull requests and pushes do not start GitHub Actions. For a release, run
[Release checks](releasing.md#build-the-release-bundle) on the exact commit
you plan to ship. Linux and macOS run `ruby tests/architecture.rb` and
`ruby script/architecture.rb` before installing Blood. Both platforms then run
`script/check --full`, package the executable and test offline installation.
Linux also checks glibc
compatibility, runs the benchmark tool tests and compares Fuz with RuboCop.
The workflow keeps reports and packages for seven days and does not publish.

These tests run before packaging.

| Test | What it protects |
| --- | --- |
| [safe_fixes.rb](../tests/safe_fixes.rb) | Ruby output is the same before and after safe corrections |
| [literal_preservation.rb](../tests/literal_preservation.rb) | Formatting and safe fixes keep the values of Ruby literals |
| [file_writes.rb](../tests/file_writes.rb) | Failed or interrupted batches, including file size limits, restore the originals |
| [concurrent_save.rb](../tests/concurrent_save.rb) | Rollback keeps an editor's newer version and a copy of the original |

To check the rule dispatcher separately, run
`ruby benchmarks/compatibility/register.rb --check`.
With the [reference bundle](../benchmarks/README.md) active, run
`bundle exec ruby benchmarks/compatibility/catalog.rb --check` for the
core catalog and defaults. Neither command writes files. To regenerate
stale tables, omit `--check` and review the diff.

## Source layout

A check starts at [the CLI entry point](../src/main.blood). The
[engine](../src/engine/engine.blood) passes parsed Ruby and the effective
configuration to the enabled rules. To follow a small rule end to end,
start with [duplicate hash keys](../src/rules/lint/duplicate_hash_key.blood)
and its [tests](../src/rules/lint/duplicate_hash_key_tests.blood).

| Path | Purpose |
| --- | --- |
| [src/mainspring](../src/mainspring/) | Reusable Ruby lexer, parser, source positions and encodings |
| [src/cli](../src/cli/) and [src/output](../src/output/) | Arguments, file I/O, diagnostics and report formats |
| [src/discovery](../src/discovery/), [src/config](../src/config/) and [src/project](../src/project/) | File selection, RuboCop settings and project checks |
| [src/engine](../src/engine/), [src/syntax](../src/syntax/) and [src/directives](../src/directives/) | Analysis, syntax diagnostics and inline directives |
| [src/rules](../src/rules/) | Registry, core rule groups and [bundled extensions](../src/rules/extensions/) |
| [src/corrections](../src/corrections/) | Edit ordering, safety checks and rewriting |
| [src/cache](../src/cache/) and [src/vcs](../src/vcs/) | Stored results and Git change detection |
| [src/server](../src/server/) | Editor and coding agent protocols |
| [tests](../tests/) | Black-box CLI, editor and packaging tests |
| [benchmarks](../benchmarks/) | Pinned reference tools, compatibility fixtures and timings |
| [exe](../exe/) and [lib](../lib/) | RubyGems launcher and optional install hook |
| [script](../script/) | Local release packaging |

For larger groups, start at the dispatcher and follow the check for the
rule you want to change. For example, [the literal rules](../src/rules/style/literals/literals.blood)
share [a syntax scan](../src/rules/style/literals/literals_syntax.blood).
[Numeric literals](../src/rules/style/literals/literals_numbers.blood) and
[string quoting](../src/rules/style/literals/literals_strings.blood) each
have their own checks. Keep syntax shared across rule groups in Mainspring.

The [Minitest dispatcher](../src/rules/extensions/minitest/minitest.blood)
groups checks by subject, including [test methods](../src/rules/extensions/minitest/minitest_test_methods.blood),
[assertion counts](../src/rules/extensions/minitest/minitest_assertion_counts.blood)
and [skips](../src/rules/extensions/minitest/minitest_skip.blood).
[Concatenation checks](../src/rules/style/literals/literals_concat.blood)
share [operand analysis](../src/rules/style/literals/literals_concat_operands.blood)
and [correction helpers](../src/rules/style/literals/literals_concat_corrections.blood).
The [class rules](../src/rules/style/classes/) and [I/O rules](../src/rules/style/io/)
keep checks such as [aliases](../src/rules/style/classes/styleclasses_alias.blood)
and [environment reads](../src/rules/style/io/styleio_fetch_env_var.blood) with their helpers.

The [Ruby statement parser](../src/mainspring/grammar.blood) delegates
[definitions](../src/mainspring/grammar_definitions.blood),
[parameters](../src/mainspring/grammar_parameters.blood) and
[control flow](../src/mainspring/grammar_control.blood) to sibling files.
For configuration issues, start with [the YAML parser](../src/config/yaml.blood)
and [the configuration loader](../src/config/loader.blood).

Each loaded Rails project owns one read-only index of its `db/schema.rb`.
Schema lookup starts in the working directory or at a nested, automatically
discovered configuration. Apps that share a single configuration also share
one schema per invocation. Run Fuz from each app directory separately when
those apps have different schemas.

Blood tests live next to the code they exercise in files ending in
`_tests.blood`. Run a focused test from the repository root.

```sh
blood test src/rules/lint/duplicate_hash_key_tests.blood
```

For rule examples, use the [shared fixture helpers](../src/rules/fixture_tests.blood).
Build a context with `rule_test_context`, set any rule options, then run the
rule group. Check the number of findings before indexing them.
`assert_finding` checks the rule name, byte range and message.
`assert_edit_safety` also checks that an edit exists.

`apply_fixture_edits` previews one pass of proposed edits, including unsafe
ones. To test which edits Fuz accepts or how several passes interact, use
the [correction tests](../src/corrections/) or the
[CLI tests](../tests/cli.rb).

Run `blood lint --dead` to find unused definitions. It lists helpers used
only by tests separately.

When adding, removing or renaming a rule group, regenerate
[the dispatcher](../src/rules/groups.blood) with
`ruby benchmarks/compatibility/register.rb` before rebuilding.

## Runtime

Fuz implements Ruby parsing, configuration, rules, fixes, formatting and
diagnostics in Blood. The standalone executable uses the Blood runtime
and platform system libraries. It runs as one process without a VM,
subprocess, daemon, foreign parser or launcher.

The gem carries the same executable at `libexec/fuz`. An [installation
hook](../lib/rubygems_plugin.rb) can link the `fuz` command directly to it.
When RubyGems or Bundler needs to select a version, the [gem launcher](../exe/fuz)
uses `exec` to replace its Ruby process with the selected native binary.

[Mainspring](../src/mainspring/parser.blood) is the reusable Ruby syntax layer.
`fuz.mainspring.parse_ruby(source)` returns
[tokens and syntax](../src/mainspring/syntax.blood) with zero-based, end-exclusive
byte ranges in the UTF-8 text passed to the parser. The token stream
preserves whitespace, comments and unparsed input. Fuz owns file
discovery, rule policy, suppressions and rendering.

[Mainspring's source decoder](../src/mainspring/encoding.blood) reads an encoding
comment on the first line, or the second after a shebang. An initial UTF-8
BOM takes precedence. The CLI accepts UTF-8, US-ASCII, ASCII-8BIT and
[53 single-byte code pages](../src/mainspring/encoding_tables.blood), plus
[20 multibyte encodings](../benchmarks/compatibility/multibyte_tables.rb).
These include Shift_JIS, Windows-31J, EUC-JP, GBK, GB18030, Big5 and EUC-KR.
The native decoder accepts only mappings that round-trip without losing
bytes. It validates the entire file, including the `__END__` data section.
Corrections preserve the declared encoding and the original data section.
The [encoding matrix](compatibility.md#encoding-differences) checks the
written bytes independently where RuboCop changes them.
Unsupported encodings, lossy mappings and unrepresentable edits produce an
incomplete result. Open editor documents and inline MCP requests already
supply Unicode text.

Treat source and configuration as data. Never execute project code or
fall back to a Ruby parser or RuboCop at runtime. Unknown extensions,
unsupported syntax and dynamic configuration that Fuz cannot resolve must
produce explicit errors. The development-only comparison tools live under
[benchmarks](../benchmarks/).

## Recovering interrupted writes

The [file writer](../src/cli/source_writes.blood) stages a private copy of
each original beside the file, locks and rechecks it before writing, and
restores earlier files if a subsequent write fails. New configs and TODOs
use exclusive creation. If another process saves a different version,
Fuz reports the conflict and leaves any needed recovery copy in place.

Before starting workers, Fuz calls the platform's `sigignore` for
`SIGXFSZ` so a process file-size limit returns an I/O error to the writer.
That lets the same recovery code handle partial writes and restore earlier
files. Both supported targets use signal number 25. Check the target ABI
before adding a new platform.

SIGINT, SIGTERM, SIGHUP and SIGQUIT request rollback during writes.
A power loss or forced kill can bypass rollback. See the
[recovery instructions](../README.md#recovering-interrupted-writes). Check your working tree
and look for hidden sibling files containing `.blood-tmp-` in their names.
Compare those with the working copies and your VCS before restoring
anything. Avoid running another formatter on the same files concurrently.

## Benchmarks

Use Ruby 3.4 or later and Bundler for the reference commands. The launchers
keep locked dependencies under `benchmarks/vendor/`. Compare positions,
messages and exit behavior before comparing speed. See the
[benchmark charts](../README.md#benchmarks) for median times and peak memory.

```sh
./benchmarks/duplicate_hash_key/parity --fuz-bin "$PWD/fuz"
RUNS=30 ./benchmarks/duplicate_hash_key/bench --fuz-bin "$PWD/fuz" --output /tmp/fuz-single.json
./benchmarks/compatibility/corpus --eight --fuz-bin "$PWD/fuz"
FUZ_BIN="$PWD/fuz" RUNS=20 ./benchmarks/bench > /tmp/fuz-eight.json
```

The [full benchmarks](../benchmarks/README.md#full-rule-benchmarks) compare
Fuz and RuboCop under the default policy, all 613 core rules, and
all 1,047 rules with eleven extensions. The
[single-rule workload](../benchmarks/README.md#single-rule-benchmark) measures
startup through JSON output and exit. Save new results separately from
[the original eight-rule baseline](../benchmarks/baseline.json).

## Packaging

Follow the [release checklist](releasing.md) to stage the standalone
archives, platform gems and checksums locally.
