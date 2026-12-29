# Sweep plugin differential probes

Development-only differential oracle and comparison harness for the 424 cops
in the nine RuboCop plugins locked by
[`Gemfile.lock`](Gemfile.lock). It lives in `benchmarks/compatibility/plugins/probes/`
and never changes the shared core probes, Gemfiles, plugin catalogs, registry,
or production code. All generated fixtures and oracles live in
`probes/.generated/` (gitignored).

## Locked environment

The harness loads only the pinned development bundles already present in this
repository. It does not install anything from the network and does not invoke
Bundler installation.

- Core and RuboCop dependencies load from `benchmarks/vendor/gems/`
  (`rubocop 1.93.0`, `rubocop-ast 1.54.0`, parser/prism/etc.).
- The nine plugins and their runtime dependencies load from
  `benchmarks/vendor/plugins/`.
- Pinned versions are read from [`Gemfile.lock`](Gemfile.lock) and verified
  against the loaded gemspecs (including exact gem paths under the two vendor
  trees) before any fixture is evaluated:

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
| **Total** | | | **424** | **1,504** |

The launcher (`probes/probe`) uses Ruby 3.4 (falling back to Homebrew Ruby on
Apple Silicon if the shell's Ruby is older), puts the two vendor gem trees on
`GEM_PATH`, and aborts if the pinned gems are missing rather than downloading
them.

## Usage

Run from `benchmarks/compatibility/plugins/probes/`. A working Sweep is not
needed to extract the corpus or build the oracle.

```sh
./probe overview [--only COPS] [--dept DEPTS] [--json]
./probe oracle [--only COPS] [--dept DEPTS] [--output PATH] [--jobs N]
               [--no-progress] [--json]
./probe compare [--sweep-bin PATH] [--only COPS] [--dept DEPTS] [--oracle PATH]
                [--json] [--results PATH] [--max-samples N] [--jobs N]
                [--no-config] [--check-fixes] [--no-build] [--no-progress]
./probe selftest [--live]
```

`--only` accepts comma-separated plugin cop or department names; `--dept`
accepts comma-separated plugin departments. Filters are repeatable and
validated (unknown names exit 2).

Examples:

```sh
# Plugin/cop coverage and per-department counts
./probe overview
./probe overview --dept Rails --json

# Build the ignored plugin oracle (default .generated/oracle.json)
./probe oracle --jobs 4

# Compare one plugin cop against ./sweep
./probe compare --only RSpecRails/HttpStatus --no-config --max-samples 3

# Compare corrections/fixes on disposable copies
./probe compare --only RSpecRails/HttpStatus --no-config --check-fixes --json

# Check extraction, config isolation, buckets, corrections, and (with --live)
# the pinned RuboCop runtime
./probe selftest --live
```

## Corpus extraction

`probes/lib/corpus.rb` extends the shared core `Probes::Corpus` extractor and
reuses its doc-comment grouping, `bad`/`good` marker splitting, header config
parsing, and fixture validation. For each plugin it reads the gem's
`config/default.yml`, selects the `Description`-bearing cop entries in that
plugin's department (excluding department/namespace entries such as
`Capybara/RSpec`), and scans the gem's cop source files for contiguous
`# @example` documentation blocks.

The current extraction produces:

- **424 cops** covered, all from `@example` docs; **658 example blocks**
- **1,504 fixtures** (`bad=691`, `good=751`, plain `example=62`)
- **218 fixtures** with documented header config overrides
- **97 unique ignored `@example` headers** reported by `overview`

Department-specific fixture paths are used so plugin `Include`/`Exclude`
patterns apply in isolation:

| Department | Fixture path suffix |
| --- | --- |
| Rails / Performance / ThreadSafety | `sample.rb` |
| RSpec / RSpecRails / Capybara | `spec/sample_spec.rb` |
| Minitest | `test/sample_test.rb` |
| FactoryBot | `spec/factories/sample.rb` |
| Rake | `sample.rake` |

Plugin docs sometimes put YARD tags (`@param`, `@yield`, `@return`, etc.)
contiguously after `@example` code. The plugin extractor strips those metadata
lines before splitting groups; they are not Ruby source. Three documentation
snippets remain genuinely invalid Ruby and are reported honestly as
`valid: false` with `parse_errors` rather than dropped:

- `Capybara/RSpec/PredicateMatcher` — pseudo-code with ASCII caret annotation
- `Performance/Size` — prose `TODO:` line inside an `@example`
- `RSpec/EmptyExampleGroup` — a quoted example with an unquoted apostrophe

## Oracle isolation and schema

`probes/lib/oracle.rb` extends the core RuboCop API oracle. Oracle builds spawn
one fresh Ruby worker per plugin department (`--jobs` controls how many workers
run concurrently). Each worker:

1. Loads pinned RuboCop 1.93.0 from `benchmarks/vendor/gems` and validates the
   lockfile versions/paths of all loaded gems.
2. Activates **exactly one plugin** through RuboCop's plugin loader using a
   generated bootstrap config at
   `.generated/fixtures/.rubocop.plugin-<department>.yml`. It verifies that the
   registry gained exactly the locked plugin's cops (e.g. 11 for RSpecRails)
   and no cops from the other eight plugins.
3. Splits each fixture into its own **isolated config** using the same
   `AllCops` defaults as the core oracle (`TargetRubyVersion: 3.4`,
   `DisabledByDefault: true`, `NewCops: disable`, `UseCache: false`, etc.),
   documented `AllCops`/cop header overrides, and only the cop under test
   enabled. Plugin department `Include`/`Exclude` path patterns are resolved
   against the plugin `.generated/fixtures` tree.
4. Evaluates the source as data through RuboCop's API and records normalized
   offenses: `code`, `severity`, `message`, one-based `start`/exclusive `end`,
   per-offense `corrections` (`start`, `end`, `replacement`), `safe` flags, and
   one-pass `fix` metadata (`sha256`, second-pass offense count/validity,
   `idempotent`, `safe`). Suppressed offenses are omitted like RuboCop's JSON
   formatter.

The resulting `.generated/oracle.json` uses the core oracle schema
(`schema: 1`, `rubocop_version`, `target_ruby`, `corpus_sha256`,
`fixture_set_sha256`, `filters`, `summary`, and `fixtures` keyed by fixture id)
plus an extra `plugin_manifest` mapping each selected department to its locked
gem version and path filters. Core fields are unchanged.

Current full oracle result (RuboCop 1.93.0, target Ruby 3.4, generated
2026-12-28):

| Metric | Count |
| --- | ---: |
| Fixtures | 1,504 |
| Cops | 424 |
| Valid / invalid fixtures | 1,501 / 3 |
| Offenses | 1,042 |
| Fixtures with offenses / clean | 539 / 962 |
| Offenses with corrections | 767 (safe=495, unsafe=272) |
| Severity distribution | convention=985, warning=57 |
| Fixtures with fix metadata | 364 (idempotent=359, non-idempotent=5) |
| Fix records marked safe / unsafe | 241 / 123 |

## Comparison and buckets

`probes/lib/compare.rb` subclasses the core `Probes::Compare` and reuses its
contract parser, multiset diagnostic matching (code, severity, message, start,
end), and `match` / `mismatch` / `unsupported` / `invalid` classification.
Only path-dependent operations are redirected to the plugin `.generated/`
tree. Generated per-fixture configs add the isolated plugin list:

```yaml
AllCops:
  DisabledByDefault: true
  NewCops: disable
  TargetRubyVersion: 3.4
  ...
RSpecRails/HttpStatus:
  Enabled: true
plugins:
  - rubocop-rspec_rails
```

Diagnostic comparisons require exact code, severity, message, and one-based
start/exclusive end positions for every diagnostic. Expected rows keep
oracle correction edits and safe flags for mismatch samples; `--check-fixes`
also compares the final corrected bytes by SHA-256 (oracle `fix.sha256` when
idempotent, or pinned RuboCop's multi-pass API resolved in a worker for the 5
non-idempotent fixtures) plus the post-fix diagnostic count. Unsupported and
invalid results are separate buckets and never count as matches. Exit status
is `0` only when every selected fixture (and applicable fix) matches; `1` when
any selected result is mismatch/unsupported/invalid; `2` for harness errors.

### Upstream extension tests

Sweep bundles the nine pinned extensions as native Blood rules. The
documentation examples above exercise all 424 names. The test archives
supply another 9,474 inputs for 418 of those rules. See the
[compatibility report](../../../COMPATIBILITY.md) for the latest results.

Place the nine release source archives in one directory using the filenames
in [archives.sha256](probes/archives.sha256). From `benchmarks/compatibility/plugins/probes`,
run the following commands with `archives` set to the absolute directory path.

```sh
./probe specs "$archives" overview
./probe specs "$archives" oracle
./probe specs "$archives" compare --sweep-bin "$PWD/../../../../sweep" --no-build --check-fixes
```

The extractor verifies each archive before reading the test files. It
uses the core probe's static extractor and never runs upstream test code.

### Harness limits

- `rubocop-rspec_rails 2.34.0` depends on `rubocop-rspec ~> 3.5` for mixins
  and `RSpec` language configuration, but its entrypoint does not load all of
  that dependency's helper library by itself. For RSpecRails only, the worker
  loads the dependency's support files and injects the pinned `RSpec`
  `Language` setting into the default config *without* registering or enabling
  RSpec cops; the registry check still requires exactly the 11 RSpecRails cops.
- No plugin hand-written fixtures were added (all 1,504 fixtures come from
  `@example` docs). Some docs examples are intentionally isolated fragments
  (e.g. `RSpecRails/AvoidSetupHook`'s bare `setup` block is not inside an
  example group), so RuboCop records zero offenses for those fixtures; the
  oracle records RuboCop's actual isolated behavior rather than forcing
  labeled "bad" examples to offend.
- `Capybara/RSpec` nested cop slugs/paths are covered, but only Capybara has
  nested departments in the locked plugin set.

## Tests

`./probe selftest` runs 33 stdlib-only checks covering lockfile pins, vendor
presence, 424-cop extraction counts, unique/in-tree fixture paths, path
conventions, nested Capybara source lookup, header config capture, YARD
stripping, ignored headers, manifest path filters, config isolation and
fallback, deterministic content-addressed config writes, contract validation,
message/severity/range mismatch buckets, unsupported/invalid separation, and
correction/fix classification.

`./probe selftest --live` adds 8 pinned-RuboCop checks (41 total) by building a
small multi-plugin oracle across all nine departments and verifying isolated
manifests, RSpecRails dependency support, message/severity/range/correction/fix
capture, matching idempotent fix classification, nested Capybara paths,
department path conventions, honest offense fields, and non-idempotent
multi-pass fix resolution through the pinned API.
