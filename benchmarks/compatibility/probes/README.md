# Sweep differential probes

Development-only differential harness for Sweep. It lives under
`benchmarks/compatibility/probes/` and never changes the shared baseline,
Gemfiles, or production code. Generated fixtures and the oracle live in the
ignored `.generated/` directory.

The corpus is built at run time from the installed
`benchmarks/vendor/gems/gems/rubocop-1.93.0`:

- `@example` comments from 611 cops (1,174 documentation blocks), split into
  bad/good/example sample groups, with documented config headers applied when
  they are valid.
- Hand-written cases for the eight rules in `benchmarks/baseline.json`, plus
  hard cases (unicode columns, CRLF, directives, heredocs/interpolation,
  malformed syntax, filename-sensitive cops, and the two cops without examples:
  `Lint/Syntax` and `Style/Copyright`).

Every fixture is isolated in its own path. The oracle evaluates all samples in
one Ruby process through RuboCop's API with an isolated config
(`TargetRubyVersion: 3.4`, `DisabledByDefault: true`, `NewCops: disable`).
Only the cop under test is enabled, source is parsed as data, no project code
is executed, and no project config is loaded. The oracle records normalized
offenses (`code`, `message`, `severity`, one-based start and exclusive end),
per-offense correction edits, safe flags, and one-pass fix metadata.

## Usage

Run from this directory. No working Sweep is needed to build the oracle.

```sh
./probe overview [--only COPS] [--dept DEPTS] [--json]
./probe oracle [--only COPS] [--dept DEPTS] [--output PATH] [--no-progress] [--json]
./probe compare [--sweep-bin PATH] [--only COPS] [--dept DEPTS] [--oracle PATH]
                [--json] [--results PATH] [--max-samples N] [--jobs N]
                [--no-config] [--check-fixes] [--no-build] [--no-progress]
./probe selftest [--live]
```

`--only` accepts comma-separated cop names or department names; `--dept`
accepts commas. Filters are repeatable and are validated: unknown names exit 2
rather than producing an empty pass.

Examples:

```sh
# Corpus coverage and per-department/per-cop counts
./probe overview

# Build the compact ignored oracle (default .generated/oracle.json)
./probe oracle

# Compare filtered rules quickly against ./sweep
./probe compare --only Lint/DuplicateHashKey --max-samples 10

# Department filter, machine-readable summary, full per-fixture results
./probe compare --dept Lint --json --results .generated/lint-results.json

# Use an explicit executable or SWEEP_BIN; parallelize a full run if useful
SWEEP_BIN=/path/to/sweep ./probe compare --only Style/StringLiterals
./probe compare --jobs 8 --results .generated/all-results.json

# Legacy optionless invocation for Sweep builds without --config
./probe compare --no-config --only Lint/DuplicateHashKey

# Also compare --fix/-A corrections on disposable copies
./probe compare --only Lint/RedundantCopEnableDirective --check-fixes --jobs 4

# Verify harness behavior and, optionally, live pinned-RuboCop API checks
./probe selftest --live
```

`compare` invokes exactly:

```sh
SWEEP_BIN check --config fixtures/.sweep-config-<sha256>.yml --only COP --format json RELATIVE_FIXTURE_PATH
```

with the `.generated/` directory as cwd and a minimal environment. With
`--no-config`, it preserves the original optionless command:

```sh
SWEEP_BIN check --only COP --format json RELATIVE_FIXTURE_PATH
```

Every fixture is a separate process. The generated config is content-addressed
under `.generated/fixtures/` (the same base directory as the oracle's config
path) and is only rewritten when its bytes change. It reproduces Oracle's
isolated config: `Oracle::BASE_ALL_COPS` (`TargetRubyVersion: 3.4`,
`DisabledByDefault: true`, `NewCops: disable`, etc.), the fixture's documented
AllCops overrides and cop settings, the cop under test with `Enabled: true`,
and the same relative fixture path. A fixture whose oracle record has
`config_fallback` omits its rejected header settings so both sides see the
fallback defaults. If the oracle is missing or stale, `compare` builds the full
oracle on demand unless `--no-build` is given; oracle generation never invokes
Sweep.

## Fix comparison (`--check-fixes`)

`--check-fixes` runs a separate comparison for every selected valid fixture
whose oracle record has a `fix` entry (`applicable_fixtures`). Fixtures without
an oracle fix are counted as `skipped_fixtures` and do not count as failures;
unsupported or invalid fix results are separate buckets and never pass.

For each applicable fixture the harness:

- copies the fixture bytes into a run-unique disposable tree under
  `.generated/fix-runs/` (mirroring the fixture's relative path), runs
  `SWEEP_BIN check [--config ...] --fix|-A --only COP --format json
  RELATIVE_FIXTURE_PATH` there, then removes the copy;
- uses `--fix` when the oracle says all replacements are safe and `-A` when the
  oracle says the fix is unsafe/all;
- verifies the final corrected bytes by SHA-256 against RuboCop's result: the
  oracle's `fix.sha256` when `fix.idempotent` is true, or the pinned RuboCop
  API's converged multi-pass result for non-idempotent oracle fixtures
  (computed on demand, never writing the shared oracle), and checks the
  post-fix diagnostic count;
- checks that the original fixture bytes still match the oracle digest.
  Original fixtures are never passed to Sweep in fix mode and are never
  modified.

`--check-fixes` verifies final corrected text, not JSON correction edits
(Sweep's RuboCop JSON currently exposes `corrected`/`correctable` but no
replacement payload). Exit status is `0` only when the diagnostic comparison
passes and, when requested, every applicable fix matches; otherwise `1`.
Machine-readable reports keep the existing `summary`/`results` schema and add
`config_mode`, `overall_pass`, and, with `--check-fixes`, `fixes.summary` (JSON)
and `fix_results` (`--results`).

## Result buckets and exit codes

| Bucket | Meaning |
| --- | --- |
| `match` | Valid complete Sweep report, matching exit status, `file`, code, severity, message, and start/end positions for every diagnostic. |
| `mismatch` | Valid complete report but a different exit status or diagnostic list. Samples include expected/actual plus missing/extra diagnostics. |
| `unsupported` | Sweep exits 2 with `complete: false` and an unsupported/incomplete diagnostic (`UnsupportedRule`, `UnsupportedSyntax`, `Unsupported*`, `SyntaxError`). Never a pass. |
| `rejected` | The pinned parser reports a syntax error and Sweep returns exit 2, `complete: false` and exactly the same error ranges with nonempty `SyntaxError` diagnostics. Tracked separately from valid-source matches. Error wording can differ. |
| `invalid` | The reference failed without a verifiable syntax error, or Sweep violates the JSON contract (bad JSON, wrong file, bad positions, inconsistent exit/complete fields, unexpected stderr, non-unsupported incomplete error). Never a pass. |

The oracle JSON is compact (`JSON.generate`, no duplicated source) and stores
source hashes; fixtures are regenerated/verified from the corpus. All oracle
offenses omit suppressed (`:disabled`/`:todo`) offenses like RuboCop's JSON
formatter. The comparison ignores oracle-only correction metadata when matching
Sweep diagnostics, but keeps it available in `.generated/oracle.json`.
`--check-fixes` uses the same buckets for corrected results: `match` means the
final bytes hash and post-fix diagnostic count match RuboCop; any mismatch,
unsupported response, or invalid report is never a pass.

Harness exit codes: `0` only when every selected fixture is `match` or `rejected` and, with
`--check-fixes`, every applicable fix is `match`; `1` when any selected fixture
or applicable fix is `mismatch`, `unsupported`, or `invalid`; `2` for
CLI, harness, or oracle errors. An unimplemented rule is reported as
`unsupported` so that missing coverage cannot count as agreement.

## Upstream specification inputs

A second corpus reads literal `expect_offense` and `expect_no_offenses` inputs
from the pinned RuboCop source archive. Run these commands in this directory
with `SWEEP_BIN` set to the absolute path of the compiled executable.

```sh
archive="$(mktemp)"
curl -fL https://codeload.github.com/rubocop/rubocop/tar.gz/refs/tags/v1.93.0 -o "$archive"
./probe specs "$archive" overview
./probe specs "$archive" oracle
./probe specs "$archive" compare --check-fixes --jobs 2 --results .generated/specs/comparison.json
```

The extractor checks the SHA-256 digest in [spec_corpus.rb](lib/spec_corpus.rb)
before reading archive members in memory. It uses Prism only in the development
harness. It never loads the spec files or runs their setup hooks. Each case
is an isolated Ruby input with its static filename and supported literal
`cop_config` settings. Caret annotations are removed. The installed RuboCop
1.93.0 gem computes the findings and corrected text under the same target
Ruby version and options used for Sweep.

The pinned archive yields 22,924 distinct inputs across 608 core cops.
The extractor expands bounded literal loops and shared examples. It skips
arbitrary Ruby evaluation and setup hooks. Settings that cannot be resolved
statically use the reference defaults. The harness lists oracle errors and
parser rejections separately. See [the compatibility report](../../../COMPATIBILITY.md)
for counts and limits.

The generated corpus and oracle live in `.generated/specs/`, separate from
the documentation examples, extension examples and original benchmark baseline.

## Notes on fixture generation

- Documentation lines are dedented by the doc-comment indent, preserving
  intentional indentation and trailing spaces/tabs that exist in the gem.
- `# bad`, `# good`, `# also good`, `# ok`, `# okay`, `# accepted`, and
  `# correct` sections become separate fixtures; extra doc-header config such
  as `EnforcedStyle`, `Max`, or `AllowInHeredoc` is applied only when the key
  and value are valid for that cop, otherwise it is listed under
  `ignored_headers` in `overview`. Oracle records mark any fixture whose
  header config failed to build and fell back to defaults with
  `config_fallback: true`; generated compare configs honor that fallback.
- Bundler cops use a `Gemfile` basename and Gemspec cops a `sample.gemspec`
  basename so their `Include` patterns apply; filename-sensitive hand-written
  cases can override the basename (`Naming/FileName`).
- Duplicate source bytes are hash-checked when compared; a stale/missing
  fixture file is regenerated from the corpus and a mismatched oracle digest is
  rejected/rebuilt.
- Some isolated samples legitimately produce zero offenses in the oracle:
  cops gated by `TargetRubyVersion` (e.g. `Security/YAMLLoad`), project-index
  cops without `rubydex` (`Lint/ArgumentMismatch`), and filename/prose-only docs
  (e.g. `Naming/FileName` prose). Hand-written cases cover important gaps, and
  the oracle records RuboCop's actual isolated behavior rather than forcing
  labeled "bad" examples to offend.
