# Reproducing Fuz benchmarks

To check the published numbers, use the offline reader below. To measure
your own machine, [build a release](../docs/development.md#build-from-source)
and use Ruby 3.4 with Bundler. Run commands from the project root unless
noted. The launchers install locked development gems in `benchmarks/vendor/`.
Set `FUZ_BIN` to use a different native executable.

- [Small, medium and large workloads across two releases](workloads.md)
- [Public repositories and the 1,010-file control](#repository-benchmarks)
- [Linting, parsing and memory](#project-timing-and-memory)
- [Core rules, extensions and cache experiments](#full-rule-benchmarks)
- [A single rule](#single-rule-benchmark) and [the original baseline](#running-this-baseline)
- [Comparing fixes](#comparing-edits-on-real-ruby-sources) and [upstream examples](#rule-examples)

## Portable comparison

On macOS or Linux, point `FUZ_BIN` at the native release binary for that
machine. Use the same Fuz and Ruby versions across hosts. The default sample
is 1,000 pinned Ruby files from RuboCop and Rack.

```sh
export FUZ_BIN="$PWD/fuz"
./benchmarks/compatibility/full_bench portable > results.json
```

To include Mastodon and GitLab, download the pinned archives once and reuse them.

```sh
ruby benchmarks/compatibility/repository_sources.rb --large /tmp/fuz-archives
./benchmarks/compatibility/full_bench portable /tmp/fuz-archives > large.json
```

Each tool gets two warm-ups and five timed runs per sample, alternating
which goes first. Set `RUNS=6` for equal turns going first or `RUNS=1` for a
smoke test. Each invocation gets a new empty result cache. This preserves
RuboCop’s default parallelism. Neither command uses a persistent server.
The timer includes startup, inspection, JSON capture and exit.

The runner rejects differences in lint findings and reports differences in
fix availability separately. It prints medians to stderr. JSON includes the
hardware, versions, Fuz digest, run order, wall and child CPU times, and
pre-run load averages when available. Compare median ratios within each
host. This measures fresh CLI checks, not cached edits or server mode.

## Repository benchmarks

[Read the results](../docs/performance.md#direct-cli-comparison) or
recompute the tables from the [recorded samples](results/2026-12-30-repositories.json)
without installing either linter.

```sh
ruby benchmarks/compatibility/repository_report.rb benchmarks/results/2026-12-30-repositories.json
```

To run the comparison, use a quiet machine and a fresh directory.
The [downloader](compatibility/repository_sources.rb) needs `curl`.
It keeps the archives in the directory you specify so you can reuse them.

```sh
work=$(mktemp -d)
ruby benchmarks/compatibility/repository_sources.rb "$work/archives" &&
  RUNS=10 ./benchmarks/compatibility/full_bench repositories "$work/archives" > "$work/results.json" &&
  ruby benchmarks/compatibility/repository_report.rb "$work/results.json"
```

To reproduce the [README benchmarks](../README.md#benchmarks), use the
large suite. It checks the default rules on the `app/` directories of
Mastodon and GitLab and a fixed sample of 1,000 files from RuboCop and Rack.
The sample takes the first 1,000 library paths sorted by the SHA-256 hash
of each gem name and relative path.

```sh
work=$(mktemp -d)
blood build --release -o "$work/fuz" &&
  ruby benchmarks/compatibility/repository_sources.rb --large "$work/archives" &&
  FUZ_BIN="$work/fuz" RUNS=4 ./benchmarks/compatibility/full_bench \
    repositories --large "$work/archives" > "$work/results.json" &&
  ruby benchmarks/compatibility/repository_report.rb "$work/results.json"
```

The [manifest](compatibility/repository_sources.json) pins each Git commit,
directory, file count and a digest of the sorted paths, contents and
executable flags. The driver extracts regular `.rb` files into a temporary
project. It ignores symlinks, configuration and dependencies from the archive.
An unexpected source digest stops the run.

To check a new binary against the recorded RuboCop results without timing
either tool, reuse the downloaded archives.

```sh
FUZ_BIN="$PWD/fuz" FUZ_REPOSITORY_ARCHIVES="$work/archives" \
  ruby benchmarks/compatibility/repository_report_test.rb
```

The [driver](compatibility/repository_bench.rb) launches both commands
directly, without Bundler or a server. It compares the default core rules,
then repeats with `--lint` on both sides. The library control uses defaults
only. All projects use the same Ruby 3.4 settings with pending rules and
project indexing disabled.

Each pair starts with an untimed comparison. If even one finding differs,
the report records missing and extra findings by rule and skips measurement
for that pair. An invalid scan stops the run. The driver rechecks every
measured report, including file paths, duplicate findings and exit status.
Each invocation must populate a new, empty result cache. The filesystem
stays warm. Use an even `RUNS` to balance which tool starts first. Memory
uses four additional runs on macOS with the [sampler below](#project-timing-and-memory).

### Project configurations

To check the repositories' own settings, prepare the [pinned reference
gems](#full-rule-benchmarks) and run this separate, untimed comparison.

```sh
work=$(mktemp -d)
ruby benchmarks/compatibility/project_configs.rb --fetch "$work/archives"
FUZ_BIN="$PWD/fuz" ruby benchmarks/compatibility/project_configs.rb "$work/archives"
```

The [manifest](compatibility/project_configs.json) lists the allowed policy
files and their digests. Each supported project is checked twice, once
with its original files and once with an added file that must trigger a
finding. Unsupported configurations must produce the expected explicit
error. Those cases contribute no matching files or speed claims.

## Project timing and memory

The [resource benchmark](compatibility/resource_bench.rb) runs the same
1,010 Ruby files through two linters, a parser and Ruby's syntax checker.
See the [results](../docs/performance.md#linting-parsing-and-syntax-checks)
for the distinction between these workloads.

Use macOS, Ruby 3.4 with Fiddle, Bundler and a [release build](../docs/development.md#build-from-source).
From the project root, run the following in a terminal with the machine otherwise idle.

```sh
out=$(mktemp -d)
RUNS=24 ./benchmarks/compatibility/full_bench resources > "$out/resources.json" &&
  ruby benchmarks/compatibility/resource_report.rb "$out/resources.json"
```

The [offline reader](compatibility/resource_report.rb) checks the recorded
diagnostic agreement, file counts, order, worker observations and sample
counts. It recomputes the medians and p95s. To check the archived run
without starting any benchmarks, use Ruby alone.

```sh
ruby benchmarks/compatibility/resource_report.rb benchmarks/results/2026-12-30-resources.json
```

- **Linting.** The driver starts with the default project and diagnostic
  checks from [the full benchmark](compatibility/full_bench.rb). Each run
  gets its own empty result cache. Both linters must populate it and
  produce all the expected findings. RuboCop runs via Bundler with its
  default parallelism, Fuz runs directly, and both emit JSON.
- **Parsing.** One Ruby process loads the pinned Prism C extension directly
  with gems disabled. It calls `Prism.parse_file` once per path with the
  Ruby 3.4 grammar, checks for errors, counts warnings and discards each
  syntax tree. It never loads RuboCop.
- **Syntax checks.** The driver feeds the same paths, separated by NULs,
  to `xargs -0 -P <logical CPUs> -n 1 ruby -wc --`. Ruby treats later
  filenames as script arguments, so this starts an interpreter per file.
  Each file must return `Syntax OK`. Warnings are allowed and counted.
  Both syntax baselines get the file list up front.
- **Timing.** One warm-up per tool precedes all 24 permutations of the
  four commands. Use multiples of 24 for a balanced report. The monotonic
  clock covers start through output capture and exit. Validation, project
  preparation and cache cleanup happen outside the timer. Filesystem
  caches stay warm. The p95 uses nearest rank.
- **Memory.** Four separate runs rotate the starting tool. The
  [macOS sampler](compatibility/macos_memory.rb) records the largest
  individual process RSS from `/usr/bin/time -l` and samples an isolated
  process group with a target interval of 5 ms. Each sample sums the current
  `ri_phys_footprint` of live group members, including workers and their
  coordinator. The sampler and `time` are outside that sum. Short spikes
  can be missed and shared memory can affect accounting. The reported
  group peak is an estimate of concurrent usage.

## Full rule benchmarks

[Build the native executable](../docs/development.md#build-from-source) and run these commands from the project root with Ruby 3.4 or later and Bundler. The [launcher](compatibility/full_bench) uses the frozen development bundle. The `plugins` and `mixed` modes also need the [eleven pinned extension gems](#bundled-extensions) in `benchmarks/vendor/plugins`. To prepare that bundle once, run the following in a subshell.

```sh
(
  export HERE="$PWD/benchmarks/compatibility"
  . "$HERE/../duplicate_hash_key/_env.sh"
  export GEM_HOME="$BENCH_DIR/vendor/plugins"
  export GEM_PATH="$GEM_HOME:$GEM_PATH"
  export BUNDLE_GEMFILE="$HERE/plugins/Gemfile" BUNDLE_IGNORE_CONFIG=true
  bundle check || bundle install --prefer-local
)
```

Start with `--verify` for an untimed comparison. The [driver](compatibility/full_bench.rb) prints a JSON report to stdout. It exits with status 1 on a diagnostic mismatch and withholds timings.

```sh
./benchmarks/compatibility/full_bench all --verify

RUNS=20 ./benchmarks/compatibility/full_bench all > /tmp/fuz-all.json
RUNS=20 ./benchmarks/compatibility/full_bench plugins > /tmp/fuz-plugins.json
RUNS=20 ./benchmarks/compatibility/full_bench mixed > /tmp/fuz-mixed.json
RUNS=20 ./benchmarks/compatibility/full_bench default > /tmp/fuz-default.json
RUNS=20 ./benchmarks/compatibility/full_bench stdlib > /tmp/fuz-stdlib.json
RUNS=20 ./benchmarks/compatibility/full_bench all --single > /tmp/fuz-one.json
```

| Mode | Selection and comparison |
| --- | --- |
| `all` | Enable all 613 RuboCop core rules. Compare RuboCop and Fuz. |
| `plugins` | Enable the core and all eleven extensions for 1,047 rules. Compare RuboCop and Fuz. |
| `mixed` | Add a [36-file application](compatibility/mixed_project.rb) with Rails 8, RSpec, Minitest and other extension-specific paths. Check all 1,047 rules with both tools. |
| `default` | Run the core default policy with pending rules disabled. Compare RuboCop and Fuz. |
| `stdlib` | Apply the same default policy to a copy of the installed Ruby standard library and the edit probe. |
| `gitlab` | Check all 6,882 Ruby files from the pinned GitLab application tree with core defaults and pending rules enabled. |
| `cache` | Compare two Fuz releases on the original eight rules. Set `BASE_FUZ_BIN` to the earlier executable. |

The common project contains 1,009 Ruby files from pinned Rack and RuboCop sources and one generated probe. `mixed` expands it to 1,046 paths. `--single` keeps only the probe and cannot be combined with `mixed`, `stdlib` or `gitlab`. The target is Ruby 3.4 with project indexing disabled. Enabled rules, rules eligible for at least one path and Ruby version, and rules with findings are separate counts. The [inventory](compatibility/benchmark_rules.rb) gets eligibility from the pinned RuboCop team. It does not imply a positive test for every rule.

The `stdlib` corpus uses the regular `.rb` files under the development Ruby’s `rubylibdir`. Distributions and patch releases can differ. For comparisons across machines, check the Ruby description, manifest, source and configuration hashes. The source count includes comments, blank lines, the probe and any final line without a newline. Bytes and physical lines are measured before the edit trials.

For `gitlab`, point `GITLAB_APP` at the `app/` directory from [gitlabhq/gitlabhq at d7b9a617](https://github.com/gitlabhq/gitlabhq/tree/d7b9a6176ab4e279465ba3ee09922cde2b74de47/app). The [loader](compatibility/gitlab_project.rb) copies only regular Ruby files to a temporary project and verifies the paths and contents against the pinned SHA-256 manifest. A different revision or a local edit that changes these sources fails the check.

```sh
export GITLAB_APP=/path/to/gitlab/app
./benchmarks/compatibility/full_bench gitlab --verify
RUNS=20 ./benchmarks/compatibility/full_bench gitlab > /tmp/fuz-gitlab.json
```

Both tools use Ruby 3.4 syntax with `NewCops: enable` and project indexing disabled. The run excludes GitLab’s own configuration, custom rules and plugins. The empty-cache and unchanged checks use the original file contents. Each edit adds a different amount of trailing whitespace on the first line of the temporary `app/models/user.rb`. This changes a real diagnostic without introducing a synthetic file. RuboCop checks each revision independently before timing starts.

The [validator](compatibility/full_diagnostics.rb) checks the file list, counts, exit status and diagnostics as multisets, retaining duplicates. For Fuz it compares rule, path, severity, message, first and last line and column, length and correctability.

Each scenario has a conditioning round followed by rotating tool order. The wall clock covers process startup, JSON output capture and process exit. Project setup, result comparison and file edits happen outside the timer. Each empty-cache invocation uses its own disposable directory. Unchanged and one-edit runs start from primed caches. Every edit shifts diagnostics in the probe and is checked against an uncached reference for that revision. The rest of the project must still match the original result. An untimed Fuz debug trace checks cold, warm and one-edit invalidation. The disabled scenario passes `--cache false` to each tool. RuboCop 1.93.0 disables its usual parallel mode with this flag. RuboCop runs via Bundler without its server, and Fuz launches directly.

### Check an archived result

Use the [offline report reader](compatibility/full_report.rb) on an `all`, `plugins`, `mixed`, `stdlib` or `default` run with at least 20 rounds. It works with or without `--compare-fuz`. It needs Ruby and the saved JSON only.

```sh
ruby benchmarks/compatibility/full_report.rb benchmarks/results/2026-12-29-core-single-positions.json
```

It prints the Markdown table with **median / p95 in milliseconds**. It recalculates both statistics from the recorded samples and checks diagnostic comparisons, unique edit results, RuboCop parallelism, cache hits, file counts and writes. This checks the recorded evidence. Repeat the benchmark to verify behavior on another build or machine.

### Measuring a change to reporting

Use `--compare-fuz` with `all`, `plugins`, `mixed`, `stdlib` or `default` to compare two builds against the same RuboCop invocation. The driver gives each build a separate cache and requires identical Fuz JSON at each revision, including proposed fixes, file order and diagnostics. It checks both binaries again when the run finishes. Use this when the older and newer builds should agree exactly and share the same cache layout. Choose a multiple of six rounds so every tool order occurs equally often.

For the release before the position lookup changes, run the following in the repository root.

```sh
positions=$(mktemp -d)
git archive e98ff04 | tar -x -C "$positions"
export BLOOD_CC="${BLOOD_CC:-$HOME/.blood/local/clang}"
(cd "$positions" && blood load . && blood build --release -o fuz)
BASE_FUZ_BIN="$positions/fuz" FUZ_BIN="$PWD/fuz" RUNS=24 \
  ./benchmarks/compatibility/full_bench all --compare-fuz > /tmp/fuz-reporting.json
```

### Comparing cache changes

The [paired cache comparison](compatibility/cache_compare.rb) requires the exact original eight-rule finding digest and compares complete per-file reports between builds. It checks all modes before recording times and includes file counts and bytes for every sample. Use a previous release or rebuild the source from commit `14df3b4`.

```sh
before=$(mktemp -d)
git archive 14df3b4 | tar -x -C "$before"
export BLOOD_CC="${BLOOD_CC:-$HOME/.blood/local/clang}"
(cd "$before" && blood load . && blood build --release -o fuz)
BASE_FUZ_BIN="$before/fuz" FUZ_BIN="$PWD/fuz" RUNS=30 \
  ./benchmarks/compatibility/full_bench cache > /tmp/fuz-cache-paired.json
```

Run the suites sequentially on an idle machine. Use `RUNS=1` only as a smoke test. Reports include all measured samples and a median. At least 20 samples are required for the nearest-rank p95. Empty cache refers to each tool's persisted results. No operating-system page caches are flushed.

### Cache pressure and large classes

Two more benchmarks isolate different costs. Run the commands below after preparing `before` above. The [scaling test](compatibility/scaling.rb) compares RuboCop and the two native builds on one class containing 125, 250 or 500 methods. It measures `Style/DocumentationMethod` with caching disabled, using short and multiline bodies. It checks each run against RuboCop.

The [population test](compatibility/cache_population.rb) compares commit `76bdb65`, which shared cache files across projects, with the current build. It checks one file and a 50-file project before and after four unrelated projects add 10,000 files. Each synthetic file has 42 known findings. The driver checks those findings independently, traces misses and records cache size. Check the reported byte counts to see whether a build retained the intended 120–200 MiB working set.

```sh
BASE_FUZ_BIN="$before/fuz" FUZ_BIN="$PWD/fuz" RUNS=24 \
  ./benchmarks/compatibility/full_bench scaling > /tmp/fuz-scaling.json

shared=$(mktemp -d)
git archive 76bdb65 | tar -x -C "$shared"
(cd "$shared" && blood load . && blood build --release -o fuz)
BASE_FUZ_BIN="$shared/fuz" FUZ_BIN="$PWD/fuz" RUNS=30 \
  ./benchmarks/compatibility/full_bench population > /tmp/fuz-population.json
```

### Where a rule spends CPU time

The [macOS instruction counter](compatibility/instruction_scaling.rb) compares two existing release binaries. It uses `/usr/bin/time -l` to count retired instructions and peak footprint for a fresh process, including JSON output. It runs serially without a result cache. Give it two different paths.

```sh
BASE_FUZ_BIN=/path/to/before FUZ_BIN=/path/to/after \
  SHAPES=branch,service SIZES=400,800 RUNS=2 \
  ./benchmarks/compatibility/full_bench instructions
```

Set `MAX_INSTRUCTION_GROWTH_PCT=5` to fail if the median retired instruction
count increases by more than 5% on any input. Choose the budget before
running the comparison. The driver still writes the full JSON report to
standard output and names failing inputs on standard error. Leave the
variable unset for measurement alone.

For the four-rule experiment, set `ONLY=Lint/NumericOperationWithConstantResult,Style/ZeroLengthPredicate,Lint/SuppressedExceptionInNumberConversion,Style/RedundantParentheses` on that command. Omit `ONLY` for the default policy with pending cops disabled. The shapes `mixed`, `branch` and `service` repeat a method. Each unit of `interpolation` adds two statements containing two interpolations each.

Use `SHAPES=siblings SIZES=2000,6000 ONLY=Metrics/BlockNesting` to check how nesting scales. Each file has the chosen number of independent conditionals and one deeply nested conditional that triggers a single finding.

Use `SHAPES=constants SIZES=1000,4000 ONLY=Style/MutableConstant` to check directive lookups. Each file starts with a sharing directive that covers the requested number of constants. A second directive turns sharing off before one final assignment.

The driver checks both reports against RuboCop 1.93.0 before sampling each input. It requires identical Fuz JSON and exit status throughout, alternates which build goes first and keeps every sample. A change in instruction count can help locate work that grows with file size. Use the full benchmarks above to make claims about wall time.

### Profile-guided optimization on macOS and Linux

The [PGO experiment](compatibility/build_pgo.rb) is opt-in. Use the [pinned Blood version](../package.blood), Clang with the profile runtime and a matching `llvm-profdata`. On macOS the driver finds Apple's tool with `xcrun`. Set `LLVM_PROFDATA` if you use a different compiler.

To reproduce the M2 training set, run this from the repository root with Ruby 3.4.3. The driver copies Ruby files from the installed standard library's `net`, `uri` and `json` directories into a temporary project with pending rules disabled. Supply a separate evaluation project with a `.rubocop.yml` and a new output directory.

```sh
ruby benchmarks/compatibility/build_pgo.rb --stdlib /path/to/evaluation /path/to/new-output
```

For a custom training project, pass its directory in place of `--stdlib`. The following example uses Clang 19 on Linux.

```sh
BLOOD_CPU=generic BLOOD_CC=clang-19 LLVM_PROFDATA=llvm-profdata-19 \
  ruby benchmarks/compatibility/build_pgo.rb /path/to/training /path/to/evaluation /path/to/new-output
```

Both commands build with `--release --opt 3 --lto thin`. The driver rejects partial reports, syntax errors, inspection warnings and identical files shared between training and evaluation. It checks the instrumented binary's training output and the profile-guided binary's evaluation output against the unprofiled build, then smoke-tests both standalone executables. It keeps `release` and `pgo` in the requested directory and removes the temporary profile. The normal release build stays unchanged. See the [performance review](../docs/engineering/performance.md) for measurements and limitations.

### Independent project checks

The [review driver](compatibility/review_corpus.rb) reads Ruby files from an installed Homebrew tree. It copies source into temporary directories and supplies its own Ruby 3.4 configuration. The original sample includes seven vendored gems, library code and specs. `--holdout` selects separate nested files. `--metrics` sets seven complexity and length limits to zero to expose the calculated values. These checks run without timing. A changed file count stops the run. Compare the source digests when counts agree.

```sh
brew_src="$(brew --repository)/Library/Homebrew"
./benchmarks/compatibility/full_bench review "$brew_src" > /tmp/fuz-review.json
./benchmarks/compatibility/full_bench review --holdout "$brew_src" > /tmp/fuz-nested.json
./benchmarks/compatibility/full_bench review --metrics "$brew_src" > /tmp/fuz-metrics.json
```

Set `BASE_FUZ_BIN` to include an earlier build in the same comparison. The archived review used Homebrew revision `5b90e281d4e0c8fbd6ca4d8358276fb305b8d0bd` with the dependency versions listed in the driver. The source trees and binaries stay outside this repository.

## What should match RuboCop?

Treat a pinned RuboCop release as the reference for each supported rule. Let projects keep their existing configuration, including nested files, inherited rules, exclusions, the TODO file, target Ruby version and inline suppressions. Test the effective configuration and the exact paths inspected. Report enabled but unsupported rules, options, plugins or dynamic configuration with their source locations. An incomplete check must be distinguishable from a clean run. In strict CI mode, fail on incomplete coverage. Keep RuboCop in CI for uncovered cases until they are verified.

Keep Fuz’s own commands. Offer compatible diagnostics and exit behavior for adoption. Compare rule ID, path, severity, complete span, suppression behavior, outcome and the resulting bytes of safe fixes. Require a second fix pass to be a no-op. Keep unsafe edits opt-in. Check formatters separately for idempotence and semantic preservation. Never count skipped checks as successful matches.

## Initial results

Archived reports retain their original names, keys and hashes. The [reader](compatibility/full_report.rb) handles both old and current executable names.

[Raw samples](baseline.json) cover 20 measured rounds per scenario on an Apple M2 running Ruby 3.4.3. The full project has 1,010 files and 1,570 matching findings. Of these, 1,530 are Style/StringLiterals. This distribution makes it especially important to repeat the work on additional applications. The machine was in normal use, so treat these as local observations.

The original measurements and earlier multi-tool experiments remain in the raw data. The current comparisons use Fuz and RuboCop. The legacy `shared` and `matched` modes remain available to reproduce archived selections.

## Running this baseline

Run these commands from the `benchmarks/` directory.

Use a Ruby development environment with Bundler. The snapshot used Ruby 3.4.3 and Bundler 2.6.8 on Apple Silicon. The launcher keeps gems under the local vendor directory and reuses bundled copies of JSON and Racc where available. It falls back to Homebrew Ruby on Apple Silicon if the shell has an older Ruby. Compiling missing native extensions on other setups may require a working compiler.

```sh
FUZ_BIN="$PWD/../fuz" RUNS=20 ./bench > run.json
```

Use `RUNS=1` for a quick smoke test. Each scenario includes one untimed conditioning round. Tools run sequentially in rotating order. Wall time includes startup, stdout capture and JSON generation. Parsing and comparison by the harness, source preparation and server start/stop are outside the timer. Server mode uses a temporary project and a loopback server. The harness stops it at the end of each scenario.

The optional FUZ_BIN must name a trusted standalone executable. The adapter expects `check --format json --only COP1,COP2,... .` and RuboCop-style JSON containing all inspected files. Change the adapter if the CLI design changes.

```sh
FUZ_BIN=/absolute/path/to/base/fuz RUNS=20 ./bench > base.json
FUZ_BIN=/absolute/path/to/head/fuz RUNS=20 ./bench > head.json
ruby compare.rb base.json head.json
```

To compare two reference runs, pass a third argument such as `rubocop`. The comparator exits 1 for incompatible reports and 2 for a potential slowdown over both 10% and 2 ms in a scenario median. These are initial review thresholds. Repeat on a quiet, fixed machine before treating a result as a regression. Run both binaries with the same harness, lockfile, Ruby and hardware. Store raw JSON per revision. Timings between unrelated machines are not comparable.

## What the numbers mean

| Scenario | Workload |
| --- | --- |
| One file | One small file with a changed value and shifted diagnostics on each run. This is a standalone project. |
| One edit | Rerun the whole project with warm caches after changing one file each time. |
| Unchanged | Rerun the whole project without edits and with warm caches. |
| Empty cache | Use a new tool cache per invocation, retain default parallelism and allow ordinary OS filesystem caching. No persistent RuboCop server. |

The corpus is built from the locked RuboCop and Rack gems’ Ruby library files plus one generated probe with one finding per rule. It runs no application code. The eight explicit rules are in the runner. The harness checks discovered file paths, inspected file counts, exit status and a sorted list of rule IDs, paths, severity initials and starting positions. The probe changes line numbers to catch stale results. It rejects mismatches, skips and unexpected diagnostics on stderr. The digest normalizes the intentional shift in probe line numbers.

This is a narrow smoke benchmark. It does not establish full compatibility, end-range or message parity, correction quality, or Rails plugin support. The corpus is dominated by string-literal style findings.

## Comparing edits on real Ruby sources

The [corpus driver](compatibility/corpus.rb) runs each tool on a separate copy and compares reports, corrected bytes, permissions, and an independent recheck. Some Ruby installations distribute read-only files. The driver adds owner write access only to regular files in its temporary baseline before making the two copies. The report records how many permissions were adjusted in `prepared_writable`. No files under the Ruby installation are edited.

```sh
./benchmarks/compatibility/corpus --stdlib --autocorrect
./benchmarks/compatibility/corpus --stdlib --autocorrect-all
./benchmarks/compatibility/corpus --stdlib --only Lint/UselessAssignment,Lint/UselessTimes --autocorrect
```

A difference exits with status 1. Check `corrected`, `sources` and `recheck` separately. The same findings can lead to different writes when one tool withholds a risky correction. See [the safety example](../docs/engineering/review.md#a-valid-edit-can-still-break-a-program) and [the compatibility report](../docs/compatibility.md#earlier-correction-comparisons).

## Single-rule benchmark

The [23 fixtures](duplicate_hash_key/fixtures/) exercise
`Lint/DuplicateHashKey` with nesting, comments, directives, multibyte text,
different key types and partial edits. The [reference](duplicate_hash_key/reference.json)
uses one-based positions with an exclusive end. In
`{ timeout: 5, timeout: 30 }` the second key spans columns 15 through 21.

```sh
ruby tests/cli.rb
./benchmarks/duplicate_hash_key/parity --json
RUNS=30 ./benchmarks/duplicate_hash_key/bench --output "$(mktemp -d)/single.json"
```

The benchmark checks all 23 fixtures before timing. The 20 valid files
include five clean cases and 23 warnings. Malformed input must produce
`complete: false` and status 2 in Fuz. An unterminated string has different
parser diagnostics in the two tools. None of the three malformed files
contributes to a timing.

Use `parity --reference-only` to check the pinned reference alone.
The benchmark accepts `--cases all`, a comma-separated list such as
`--cases nested_hashes.rb,comments.rb`, and `--no-edit-probe`.
The edit case changes values and moves the reported line each round.
Each scenario uses its own temporary project and cache, one warm-up,
rotating launch order and validation after every run. Timings cover startup
through JSON capture and exit, including Bundler for the reference.
[Earlier samples](duplicate_hash_key/results.json) retain their original
tool selection.

## Rule examples

The [core](compatibility/probes/) and [extension](compatibility/plugins/probes/)
drivers generate isolated Ruby snippets from the installed gems' examples.
Core cases include hand-written examples for missing documentation,
encodings, heredocs and directives. Both drivers preserve indentation and
split good and bad snippets. A snippet labeled “bad” can have zero findings
in isolation. The reference tool determines the expected result.

Run each command from the appropriate probe directory. Prepare the
[extension bundle](#full-rule-benchmarks) before using the second driver.

```sh
export FUZ_BIN="$PWD/fuz"
(
  cd benchmarks/compatibility/probes
  ./probe overview
  ./probe oracle
  ./probe compare --only Lint/DuplicateHashKey --max-samples 10
  ./probe compare --dept Lint --check-fixes --jobs 4 --results .generated/lint.json
  ./probe selftest --live
)
(
  cd benchmarks/compatibility/plugins/probes
  ./probe overview --dept Rails --json
  ./probe oracle --jobs 4
  ./probe compare --only RSpecRails/HttpStatus --check-fixes --json
  ./probe selftest --live
)
```

Each driver keeps fixtures and reference results under its ignored
`.generated/` directory. `oracle` builds the reference without running Fuz.
`compare` rebuilds missing or stale reference data unless you pass
`--no-build`. Use `--only` or `--dept` with comma-separated names, `--json`
for a summary and `--results PATH` for per-case data. Unknown filters exit 2.

Both tools use the same relative paths and settings. Each case enables one
rule, targets Ruby 3.4 and disables pending rules. Valid documented overrides
apply to both sides. Check `ignored_headers` and `config_fallback` for skipped
settings. Use `--no-config` only to investigate the behavior without generated
settings. Names such as `Gemfile`, `spec/sample_spec.rb` and `sample.rake`
exercise the rule's path filters.

| Result | Meaning |
| --- | --- |
| `match` | Complete report with the expected status, path, rule, severity, message and exact range. |
| `rejected` | Both parsers rejected the input at the same ranges. Tracked separately from valid inputs. |
| `mismatch` | A valid response disagrees with the reference. |
| `unsupported` | Fuz explicitly reports incomplete coverage. |
| `invalid` | An inconsistent or unusable response, or an unverifiable reference case. |

`--check-fixes` applies safe fixes with `--fix` and other fixes with `-A` on
disposable copies. It compares the final byte digest and remaining finding
count, running the reference to convergence when a second pass changes the
result. Cases with no applicable fix count separately. The original fixtures
must keep their digests. Exit 0 requires matching or jointly rejected inputs
and matching applicable fixes. Exit 1 means a comparison failed. Exit 2
indicates a driver or input error.

### Bundled extensions

The [lockfile](compatibility/plugins/Gemfile.lock) pins the development
reference for each native extension. Workers verify the installed versions
and paths, load one extension per department and check the registered rules.
RSpecRails also uses the pinned RSpec language settings and helpers.

| Department | Gem | Pinned version | Cops | Fixtures |
| --- | --- | --- | ---: | ---: |
| Rails | rubocop-rails | 2.38.0 | 138 | 519 |
| RSpec | rubocop-rspec | 3.11.0 | 116 | 461 |
| RSpecRails | rubocop-rspec_rails | 2.34.0 | 11 | 54 |
| Performance | rubocop-performance | 1.27.0 | 52 | 151 |
| Minitest | rubocop-minitest | 0.42.0 | 56 | 138 |
| Capybara | rubocop-capybara | 3.1.0 | 25 | 77 |
| FactoryBot | rubocop-factory_bot | 2.28.0 | 11 | 60 |
| ThreadSafety | rubocop-thread_safety | 0.8.0 | 10 | 30 |
| Rake | rubocop-rake | 0.7.1 | 5 | 14 |
| Packaging | rubocop-packaging | 0.6.0 | 4 | 21 |
| I18n | rubocop-i18n | 3.3.0 | 6 | 19 |
| **Total** | | | **434** | **1,544** |

Run `bundle exec ruby native_examples.rb` in `benchmarks/compatibility/plugins`
for the Packaging and I18n reference assertions. These include
`I18n/GetText/DecorateFunctionMessage`, which has no upstream example block.
The fixture counts measure extraction, not native parity.

### Upstream specification inputs

The [extractor](compatibility/probes/lib/spec_corpus.rb) verifies the archive
digest and reads literal `expect_offense` and `expect_no_offenses` inputs,
bounded loops and shared examples. It strips caret annotations, preserves
static filenames and applies supported literal settings. It never runs
upstream setup hooks. Unresolved settings use the reference defaults.

```sh
export FUZ_BIN="$PWD/fuz"
archive=$(mktemp)
curl -fL https://codeload.github.com/rubocop/rubocop/tar.gz/refs/tags/v1.93.0 -o "$archive" &&
(
  cd benchmarks/compatibility/probes
  ./probe specs "$archive" overview
  ./probe specs "$archive" oracle
  ./probe specs "$archive" compare --check-fixes --jobs 2 --results .generated/specs/comparison.json
)
```

### Upstream extension tests

Set `archives` to the absolute directory containing the eleven release
tarballs listed in [archives.sha256](compatibility/plugins/probes/archives.sha256).
The driver checks these digests before extracting examples.

```sh
export FUZ_BIN="$PWD/fuz"
(
  cd benchmarks/compatibility/plugins/probes
  ./probe specs "$archives" overview
  ./probe specs "$archives" oracle
  ./probe specs "$archives" compare --no-build --check-fixes
)
```

For all four comparisons in one report, see
[reproducing the comparisons](../docs/compatibility.md#reproducing-the-comparisons).

## Rails schema comparison

Use two release binaries and a representative Rails checkout with multiple
models, a Ruby schema and at least one finding from either schema rule.

```sh
RUNS=5 ruby benchmarks/rails_schema.rb /path/to/baseline /path/to/candidate /path/to/rails-app
```

The script copies the models and schema into a temporary project with a
fixed Ruby target. It compares serial and parallel reports and corrected
model bytes across both binaries before timing uncached parallel checks.
A temporary model with trailing whitespace verifies that each fix pass
actually writes a correction. The probe is removed before timing.
The JSON samples are in seconds, in baseline then candidate order.

On 2026-12-31 the packaged macOS arm64 0.5.5 binary and a release build
of `a833806` matched on Mastodon at `aa681189f3ef03f319cdb8674c3bdb623f6da4f1`.
The 264 original models produced no schema findings. To exercise the rule,
the disposable copy also contained `app/models/fuz_schema_probe.rb` with
`class AccountAlias < ApplicationRecord`, `self.ignored_columns = [:fuz_removed_column]`
and `end` on separate lines. Both modes reported the missing column and
produced identical corrected files. Five uncached parallel runs had medians
of 4.586 s and 0.081 s respectively. The machine was busy and the builds
differ in more than schema indexing, so these timings describe this workload
only. The executable hashes are recorded in `compatibility/lsp_dense.rb`.
