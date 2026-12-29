# RuboCop compatibility

Sweep targets **RuboCop 1.93.0**. The December 29, 2026 development builds cover 613 core cops and 424 cops from [nine pinned extensions](benchmarks/compatibility/plugins/README.md). Sweep runs without Ruby. Projects that rely on executing custom Ruby cops, formatter classes or configuration code still need RuboCop for those features.

## Rule behavior

The [release recheck](benchmarks/results/2026-12-29-verified-examples.json) records **37,066 of 37,066** comparable diagnostic inputs and **14,363 of 14,365** comparable correction inputs matching RuboCop. It includes the executable digest and the fixture names of every exception. The exceptions are unchanged from the [earlier run](benchmarks/results/2026-12-29-examples.json). These results apply to the specified inputs. They cannot establish compatibility with every Ruby program or plugin.

The comparison uses the actual pinned gems as the reference. For each input it checks the rule name, message, severity and source range, including cases where the correct result is no finding. For corrections it compares the final bytes and remaining finding count. It uses `--fix` when RuboCop classifies all the edits as safe and `-A` otherwise.

| Inputs | Comparable diagnostic cases matched | Comparable corrections matched |
| --- | ---: | ---: |
| [Core upstream specs](benchmarks/compatibility/probes/README.md#upstream-specification-inputs) | 22,911 / 22,911 | 10,091 / 10,093 |
| [Extension upstream specs](benchmarks/compatibility/plugins/README.md#upstream-extension-tests) | 9,467 / 9,467 | 2,862 / 2,862 |
| Core examples and hand-written fixtures | 3,185 / 3,185 | 1,046 / 1,046 |
| Extension examples | 1,503 / 1,503 | 364 / 364 |

The examples cover all 1,037 rule names. Static extraction from the upstream specs covers 608 core and 418 extension rules. The extractor expands supported literal loops and shared examples without running the upstream test suites. The counts measure those inputs only.

**Two corrections differ in safe mode.** In two `Style/RedundantSelf` examples, a pattern match binds a local variable with the same name as a method. Removing `self.` changes which value Ruby reads. Sweep reports the same offense and requires `-A` for that change. With `-A` both examples produce RuboCop's bytes.

The spec probes still report a failing overall status. RuboCop rejected 10 core and one extension input. The reference could not produce valid results for another three core and six extension cases. Two reference corrections also produced invalid Ruby by changing `self.it` to `it` in blocks with explicit parameters on Ruby 3.4. Sweep preserves the receiver, including under `-A`. The example runs had three core and one extension rejection. These cases are outside the comparable totals.

## New project checks

The [engineering review](REVIEW.md) used source from Homebrew and seven of its dependencies outside the original project set. A second sample used different, nested Homebrew files after the first round of fixes. The reports retain both the starting result on each sample and the recheck with the release build from `d15282f`. The samples now serve as regression tests.

| Ruby 3.4 default policy | Files | RuboCop findings | First missing / extra | First differing files | Final missing / extra |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Review sample](benchmarks/results/2026-12-29-review.json) | 662 | 39,700 | 246 / 234 | 96 | 0 / 0 |
| [Additional nested files](benchmarks/results/2026-12-29-nested.json) | 1,259 | 55,298 | 28 / 28 | 10 | 0 / 0 |

Equal counts on the nested files initially hid 28 wrong results. One valid spec with `it %Q(description) do` accounted for 26 missing findings. Other cases included alignment in heredoc interpolations, forwarding via `super` and a delegated method alias on a continuation line.

On the recheck, all 94,998 findings matched by file, rule, severity, message, exact range, length and correctability, including duplicate reports. No scan was incomplete. A [separate test](benchmarks/results/2026-12-29-metrics.json) set seven metrics limits to zero and matched 39,097 reports on the 662 review files. This checks scores in messages and does not add unique files. See [reproduction instructions](benchmarks/README.md#independent-project-checks).

## Project comparisons

The [corpus driver](benchmarks/compatibility/corpus.rb) uses a Ruby 3.4 target with pending cops and the project index disabled. The correction runs compare reports, rewritten bytes, file permissions and independent rechecks of separate copies. All counts below matched on the indicated projects.

| Project | Ruby files | Findings before edits | Corrected with `-a` | Corrected with `-A` |
| --- | ---: | ---: | ---: | ---: |
| RuboCop and Rack | 1,010 | 4,350 | 4,028 | 4,259 |
| Nine other libraries | 661 | 12,989 | 14,475 | 16,210 |
| ActiveSupport and four dependencies | 507 | 9,904 | 9,664 | 10,968 |
| The same dependencies with Rails enabled | 507 | 10,050 | 9,771 | 11,101 |
| Extension sources | 551 | 410 | 171 | 217 |
| Ruby 3.4.3 standard library | 975 | 82,458 | 84,260 | 108,467 |

A fix can expose more findings on a subsequent pass. On the standard library the rechecks matched all 20,608 remaining findings after `-a` and all 15,510 after `-A`. No corrected file differed in bytes or permissions.

The 3,153 files in the first three projects and the standard library also matched with `--enable-pending-cops` (115,589 findings) and `--preview` (83,306 findings). The separate [project index matrix](benchmarks/compatibility/index_matrix.rb) matched 61 of 61 cases using the optional Rubydex reference gem.

## Syntax, configuration and integrations

The [parser results](benchmarks/results/2026-12-29-syntax.json) collect the `summary` objects from the four syntax comparisons below, including the names of mismatched inputs, with the executable and input digests.

- The [mutation matrix](benchmarks/compatibility/mutation_matrix.rb) removes individual Ruby tokens and compares validity and exact diagnostics. It matched all 796 cases for Ruby 3.4.
- [Syntax checks](benchmarks/compatibility/syntax_matrix.rb) matched 183 of 183 cases. The [editing comparison](benchmarks/compatibility/edit_matrix.rb) matched 376 of 376 cases, including partial Ruby input.
- The [version matrix](benchmarks/compatibility/version_matrix.rb) covers Ruby 2.7, 3.0 through 3.4, and 4.0. Its extended run matched 4,269 of 4,305 cases, including all 615 cases for each of the 3.3, 3.4 and 4.0 targets. For targets before 3.3, Sweep reports invalid `retry` placements, a void expression and illegal pattern captures that RuboCop's older parser accepts. The Ruby 3.4.3 compiler rejected those nine inputs.
- The CLI comparison matched 71 scenarios. Separate checks matched 61 commands, 64 file discovery cases, 108 configuration cases, 58 directive cases, 40 preview cases and 31 TODO scenarios.
- The [multibyte comparison](benchmarks/compatibility/multibyte_matrix.rb) matched 24 valid and 99 malformed files across 20 encodings and aliases. Both correction modes preserved the original encoding on 48 valid files, including 24 with data after `__END__`. Each withheld all writes when the batch also contained invalid files. The [round-trip check](benchmarks/compatibility/multibyte_roundtrip.rb) compared the decoded diff and corrected bytes for 1,335,511 reversible non-ASCII mappings against Ruby 3.4.3.
- The [editor tests](benchmarks/compatibility/editor_matrix.rb) matched 248 responses across eight configurations. All 22 language server checks in the [protocol matrix](benchmarks/compatibility/protocol_matrix.rb) matched, including diagnostics, UTF-16 edits, quick fixes and formatting.
- The [MCP request matrix](benchmarks/compatibility/mcp_matrix.rb) matched all 24 responses with the optional `mcp` 1.15.0 gem. The separate protocol comparison matched inspection, correction and exit. Initialization and tool discovery differ because Sweep identifies itself, has a fixed tool list and documents an additional write safeguard. MCP corrections preview by default and require `apply: true` for a disk write.

## Boundaries

- Passing the catalog and project checks does not establish universal compatibility. Syntax ownership in embedded expressions, dynamic configuration and automatic edits all need project-specific testing. For example, `Lint/UselessAssignment` does not run independently inside every interpolation. See the [review](REVIEW.md) for examples and suggested checks.

- Unsupported syntax or configuration prevents an ordinary check from reporting clean. Native JSON uses exclusive end positions. RuboCop JSON identifies Sweep and uses RuboCop's location fields.
- The encoding comparison matched 71 of 78 runs. Both tools exit 2 on an incompatible UTF-16LE declaration. Sweep includes an explicit incomplete result for the file in all three modes. In four correction runs Sweep preserved ISO-8859-1 bytes or CRLF data following `__END__` where RuboCop changed them.
- The output comparison matched 37 of 38 cases. When two formatters target one file, Sweep writes the final report atomically. RuboCop left part of the previous report at the end of that file. Use a separate output path for each report.
- The language server and MCP run in the foreground over stdio. Sweep never starts a Ruby VM or a RuboCop server daemon.

## Reproducing the comparisons

[Build the release executable](README.md#develop) and install the pinned [development dependencies](benchmarks/README.md). The [core](benchmarks/compatibility/probes/README.md#upstream-specification-inputs) and [extension](benchmarks/compatibility/plugins/README.md#upstream-extension-tests) guides describe the pinned upstream archives. With `archive` set to the core tarball and `archives` set to the extension archive directory, run all four comparisons from the project root.

```sh
ruby benchmarks/compatibility/verify_examples.rb --core-specs "$archive" \
  --plugin-specs "$archives" --sweep-bin "$PWD/sweep" > /tmp/sweep-examples.json
```

The [runner](benchmarks/compatibility/verify_examples.rb) checks the binary digest after each comparison. The JSON includes separate diagnostic and correction totals plus the fixture name and rule for each exception. Exit 0 requires every result to match. Exit 1 includes the known differences, reference failures and rejected inputs above. Exit 2 indicates a harness error. Add `--results-dir NEW_DIRECTORY` to keep the per-fixture reports. Use `--no-build` when the reference data is already prepared.

Run the standalone, encoding and project checks from the same directory.

```sh
export SWEEP_BIN="$PWD/sweep"
ruby tests/cli.rb
ruby tests/multibyte.rb
ruby benchmarks/compatibility/encoding_tables.rb --check
ruby benchmarks/compatibility/multibyte_tables.rb --check
ruby benchmarks/compatibility/multibyte_roundtrip.rb
./benchmarks/compatibility/corpus --sweep-bin "$SWEEP_BIN"
./benchmarks/compatibility/corpus --extra --sweep-bin "$SWEEP_BIN"
./benchmarks/compatibility/corpus --stdlib --sweep-bin "$SWEEP_BIN"
./benchmarks/compatibility/plugins/corpus --sweep-bin "$SWEEP_BIN"
./benchmarks/compatibility/plugins/dependencies --sweep-bin "$SWEEP_BIN"
./benchmarks/compatibility/plugins/dependencies --rails --sweep-bin "$SWEEP_BIN"
```

Add `--autocorrect` or `--autocorrect-all` to compare writes and recheck the copies. The core and dependency drivers also support `--enable-pending-cops` and `--preview`. The standard library source comes from the Ruby installation running the reference. Its file count varies with that installation.

```sh
(
  export HERE="$PWD/benchmarks/duplicate_hash_key"
  . "$HERE/_env.sh"
  bundle exec ruby benchmarks/compatibility/multibyte_matrix.rb
  bundle exec ruby benchmarks/compatibility/mutation_matrix.rb
  bundle exec ruby benchmarks/compatibility/version_matrix.rb --extended
)
```

## Comparing the shared rule names

In the [unfiltered comparison](benchmarks/results/2026-12-29-shared.json), Sweep and RuboCop produced the same 20,924 findings on 1,010 files with all 592 shared rule names enabled. NitroCop reported 20,237. Against RuboCop, 2,434 were missing and 1,747 were extra across 74 rules. This run exited 1 and recorded no timings. The [benchmark guide](benchmarks/README.md#full-rule-benchmarks) explains the separate three-way timing policy.

## Release timings

See [current performance measurements](PERFORMANCE.md) for the paired cache comparison and current release benchmarks. The numbers below preserve the earlier development baseline.

### Earlier development measurements

The [single-rule benchmark](benchmarks/duplicate_hash_key/README.md) ran on an Apple M2 with the release executable, RuboCop 1.93.0 and NitroCop 0.0.1.pre12. Each cell shows **median / p95 milliseconds** over 30 runs after one warmup. The timer includes process startup, JSON output and exit. RuboCop used Bundler with its server disabled. NitroCop and Sweep launched directly.

| Lint/DuplicateHashKey input | Sweep | NitroCop | RuboCop |
| --- | ---: | ---: | ---: |
| Second `timeout` | 6.86 / 7.40 | 19.56 / 19.83 | 508.86 / 536.30 |
| Clean file | 7.13 / 8.30 | 19.62 / 21.30 | 512.41 / 562.67 |
| Changed file | 7.86 / 11.05 | 21.20 / 29.94 | 538.06 / 614.09 |

[Raw single-rule samples](benchmarks/results/2026-12-29-single.json) cover 17 fixed files and one changing file. All 18 medians were below 8 ms. The harness excluded three files with key-normalization differences and three malformed files that NitroCop treated as clean. It checked each changed revision before timing, then checked every measured result. Reproduce with `RUNS=30 ./benchmarks/duplicate_hash_key/bench --cases all --sweep-bin "$PWD/sweep"`.

The [eight-rule run](benchmarks/results/2026-12-29-eight.json) used 20 measured rounds per scenario. File lists, exit codes and normalized findings were checked on every invocation. All findings matched the [original baseline](benchmarks/baseline.json), which is unchanged. These are median / p95 milliseconds from the new run.

| Eight-rule scenario | Sweep | Native NitroCop | RuboCop without server |
| --- | ---: | ---: | ---: |
| One file | 8.59 / 56.42 | 32.25 / 68.87 | 595.78 / 1,836.33 |
| Project with one edit | 44.18 / 78.48 | 51.07 / 72.12 | 706.03 / 981.31 |
| Unchanged project | 68.89 / 119.50 | 89.45 / 222.61 | 988.54 / 1,806.84 |
| Empty cache | 318.30 / 6,267.36 | 260.87 / 405.10 | 3,350.47 / 5,787.31 |

The project has 1,010 files and 1,570 findings. The eight-rule run had substantial variation. Two empty-cache Sweep invocations took 6.27 and 8.07 seconds. Both are included. The separate single-rule measurements describe small-file latency only.

A [Sweep-only follow-up](benchmarks/results/2026-12-29-cache.json) alternated 30 fresh-cache runs with 30 runs using `--no-cache`. Every run matched the baseline finding digest. A fresh cache populated 1,010 records and took 240.80 / 336.32 ms. With caching disabled, latency was 80.69 / 160.92 ms. The longest fresh-cache repeat was 337.85 ms. This isolates the cost of populating a cache for a single check. The cause of the earlier multi-second runs remains unknown.

```sh
(
  export HERE="$PWD/benchmarks/duplicate_hash_key"
  . "$HERE/_env.sh"
  SWEEP_BIN="$PWD/sweep" RUNS=30 bundle exec ruby benchmarks/compatibility/cache_probe.rb
)
```
