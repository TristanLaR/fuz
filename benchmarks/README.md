# Sweep compatibility and performance baseline

The [original baseline](baseline.json) measures RuboCop and NitroCop on eight rules. Set `SWEEP_BIN` to measure a local Sweep release on the same workload. The [single-rule benchmark](duplicate_hash_key/README.md) and [compatibility checks](../COMPATIBILITY.md) run separately.

## What should match RuboCop?

Treat a pinned RuboCop release as the reference for each supported rule. Let projects keep their existing configuration, including nested files, inherited rules, exclusions, the TODO file, target Ruby version and inline suppressions. Test the effective configuration and the exact paths inspected. Report enabled but unsupported rules, options, plugins or dynamic configuration with their source locations. An incomplete check must be distinguishable from a clean run. In strict CI mode, fail on incomplete coverage. Keep RuboCop in CI for uncovered cases until they are verified.

Keep Sweep’s own commands. Offer compatible diagnostics and exit behavior for adoption. Compare rule ID, path, severity, complete span, suppression behavior, outcome and the resulting bytes of safe fixes. Require a second fix pass to be a no-op. Keep unsafe edits opt-in. Check formatters separately for idempotence and semantic preservation. Never count skipped checks as successful matches.

## Initial results

[Raw samples](baseline.json) cover 20 measured rounds per scenario on an Apple M2 running Ruby 3.4.3. The full project has 1,010 files and 1,570 matching findings. Of these, 1,530 are Style/StringLiterals. This distribution makes it especially important to repeat the work on additional applications. The machine was in normal use, so treat these as local observations.

Each cell shows the median and p95 wall time in milliseconds. The first three columns of results include Bundler. The last uses the same NitroCop binary directly.

| Scenario | RuboCop 1.93.0 | RuboCop server | NitroCop pre12 gem | NitroCop pre12 native |
| --- | ---: | ---: | ---: | ---: |
| One file | 805.5 / 1,351.7 | 349.8 / 692.9 | 308.7 / 520.9 | 40.3 / 91.4 |
| One edit | 696.5 / 727.6 | 385.5 / 407.8 | 219.9 / 233.4 | 49.2 / 51.2 |
| Unchanged | 703.4 / 732.4 | 384.4 / 407.1 | 217.8 / 223.5 | 48.2 / 50.9 |
| Empty cache | 2,650.8 / 4,210.9 | — | 388.7 / 800.6 | 207.9 / 449.6 |

## Running this baseline

Use a Ruby development environment with Bundler. The snapshot used Ruby 3.4.3 and Bundler 2.6.8 on Apple Silicon. Use a supported native NitroCop package. The launcher keeps gems under the local vendor directory and reuses bundled copies of JSON and Racc where available. It falls back to Homebrew Ruby on Apple Silicon if the shell has an older Ruby. Compiling missing native extensions on other setups may require a working compiler.

```sh
RUNS=20 ./bench > run.json
```

For a quick smoke test use RUNS=1. Each scenario includes one untimed conditioning round. Tools run sequentially in rotating order. Wall time includes startup, stdout capture and JSON generation. Parsing and comparison by the harness, source preparation, initial NitroCop dependency discovery and server start/stop are outside the timer. Server mode uses a temporary project and a loopback server. The harness stops it at the end of each scenario.

The optional SWEEP_BIN must name a trusted standalone executable. The adapter expects `check --format json --only COP1,COP2,... .` and RuboCop-style JSON containing all inspected files. Change the adapter if the CLI design changes.

```sh
SWEEP_BIN=/absolute/path/to/base/sweep RUNS=20 ./bench > base.json
SWEEP_BIN=/absolute/path/to/head/sweep RUNS=20 ./bench > head.json
ruby compare.rb base.json head.json
```

To compare two reference runs, pass a third argument such as `rubocop` or `nitrocop_native`. The comparator exits 1 for incompatible reports and 2 for a potential slowdown over both 10% and 2 ms in a scenario median. These are initial review thresholds. Repeat on a quiet, fixed machine before treating a result as a regression. Run both binaries with the same harness, lockfile, Ruby and hardware. Store raw JSON per revision. Timings between unrelated machines are not comparable.

## What the numbers mean

| Scenario | Workload |
| --- | --- |
| One file | One small file with a changed value and shifted diagnostics on each run. This is a standalone project. |
| One edit | Rerun the whole project with warm caches after changing one file each time. |
| Unchanged | Rerun the whole project without edits and with warm caches. |
| Empty cache | Use a new tool cache per invocation, retain default parallelism and allow ordinary OS filesystem caching. No persistent RuboCop server. |

The corpus is built from the locked RuboCop and Rack gems’ Ruby library files plus one generated probe with one finding per rule. It runs no application code. The eight explicit rules are in the runner. The harness checks discovered file paths, inspected file counts, exit status and a sorted list of rule IDs, paths, severity initials and starting positions. It converts NitroCop’s zero-based columns to one-based positions. The probe changes line numbers to catch stale results. It rejects mismatches, skips and unexpected diagnostics on stderr. The digest normalizes the intentional shift in probe line numbers.

This is a narrow smoke benchmark. It does not establish full compatibility, end-range or message parity, correction quality, or Rails plugin support. The corpus is dominated by string-literal style findings. Both tools generate their own JSON formats, with different output sizes. Compare the two Bundler commands to assess a gem workflow. Compare NitroCop native to a release-mode Sweep binary to assess native CLI performance. The gap between the two NitroCop commands includes the Ruby launcher and Bundler. Do not attribute all of it to the linter.

## As Sweep grows

- On each performance-sensitive change, compare base and head on the same runner. Track median and p95 latency, peak process-tree memory, throughput and diagnostic deltas. This starter records timing and diagnostic checks only.
- Expand beyond the shared rules with pinned Rails, Bundler/RubyGems and application snapshots. Include clean and error-heavy code, a 50-file patch, syntax errors, inline directives, safe fix passes and a real editor or agent loop. Publish per-rule coverage and errors separately from timing.
- Maintain a separate workflow comparison using each tool’s full defaults. Include [RuboCop with caching](https://docs.rubocop.org/rubocop/latest/usage/caching.html), [server mode](https://docs.rubocop.org/rubocop/latest/usage/server.html), [NitroCop](https://github.com/6/nitrocop), [Standard Ruby](https://github.com/standardrb/standard) and, for formatting, [rubyfmt](https://github.com/fables-tales/rubyfmt). Do not claim equivalent work across different default policies.
