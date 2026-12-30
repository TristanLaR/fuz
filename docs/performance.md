# Fuz performance

The [latest default run](../benchmarks/results/2026-12-30-default-ci.json) checked 1,010 files with an empty result cache in **608 ms**. RuboCop 1.93.0 took **11.89 s** for the same 4,350 findings. That saves **11.29 s per lint step** on this Apple M2. If tests run alongside lint and take longer than 11.89 s, the faster lint step alone won’t make this build finish sooner.

These measurements predate the rename to Fuz. The linked reports preserve the original binary names and hashes. The [development performance review](engineering/performance.md) covers the later rule indexes, experiments with profile-guided optimization on Linux and the distinction between CPU work and elapsed time.

## Fresh CI run with default rules

The project contains RuboCop and Rack sources plus one editable probe, totaling 128,200 lines. Of 394 enabled rules, 382 applied to these paths and 141 produced findings. Both Fuz builds produced identical JSON for each revision. The reference comparison checks paths, rule, severity, message, positions, length and whether a correction is available.

Each cell shows **median / p95 in milliseconds** for startup through JSON output and exit. Here Fuz is `5d5da42` and Earlier Fuz is `65888d6`. RuboCop uses its normal parallel mode with caching enabled.

| 24 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 607.73 / 916.84 | 1,089.56 / 1,727.08 | 11,893.27 / 16,015.78 |
| Unchanged | 57.35 / 69.56 | 56.59 / 90.85 | 1,747.52 / 2,697.92 |
| One file edited | 55.59 / 61.35 | 56.34 / 66.64 | 1,529.12 / 2,116.49 |
| Cache disabled | 443.08 / 1,957.83 | 893.41 / 4,512.92 | 30,181.33 / 157,508.27 |

The release shares source positions across rules and reuses earlier analysis. The combined changes cut the fresh median by 44%. The two Fuz builds finished within 1 ms of each other on both warm medians. RuboCop runs serially when caching is disabled. Other work on the machine affected that last scenario, which has large outliers. All samples are included.

## Earlier measurements of the cache changes

On the 1,010-file project with all 613 core rules enabled, Fuz took **94 ms on an unchanged project and 95 ms after one edit**. The earlier Fuz build took 396 ms and 394 ms, respectively. Both builds returned the same JSON for every revision. RuboCop 1.93.0 took 2.26 s and 2.64 s for the same checks.

Each cell shows **median / p95 in milliseconds**. Lower is faster. The timer covers startup, configuration, checking, JSON capture and process exit on an Apple M2 with 8 logical CPUs and macOS arm64. The [benchmark guide](../benchmarks/README.md#full-rule-benchmarks) includes reproduction commands and an [offline check](../benchmarks/README.md#check-an-archived-result) for the tables.

- **Fuz** is the Blood 0.0.19 release from `65888d6`, SHA-256 `d9eba18e1dd38cb0d5bbbd8848b97dcf1612235ded54c0d605a797f4cb32a31e`.
- **Earlier Fuz** is `d15282f`, before the position lookup changes. Both builds use the same on-disk cache layout. Separate cache tests below compare against two older builds.
- **RuboCop** runs through Bundler without a server. On projects with multiple files its normal cached mode uses parallel workers. With `--cache false` it switches to serial execution. That contributes to the longer uncached times. Fuz launches directly.

Every full-rule run checks the paths, status and diagnostic details against RuboCop. The comparison preserves duplicate findings and includes severity, message, start and end positions, length and correctability. Each edit changes the probe's line numbers. An independent uncached reference checks that revision. The two Fuz builds must also emit byte-identical JSON, including proposed edits.

Each scenario has one untimed warmup. Timed runs cycle through every tool order. The samples include outliers. An empty cache means a fresh directory for stored results. OS filesystem caches remain in use. All projects target Ruby 3.4 with project indexing disabled.

## What this can save in CI

A job with no restored lint results starts from an empty cache. These medians include the lint command itself. They exclude VM startup, checkout, dependency installation, cache transfer and any other jobs.

| Fresh cache | Fuz | RuboCop | Time saved per lint step | Speedup |
| --- | ---: | ---: | ---: | ---: |
| [Default core policy](../benchmarks/results/2026-12-29-default.json) | 1.13 s | 12.79 s | 11.66 s | 11.4× |
| [All core rules](../benchmarks/results/2026-12-29-core-full-positions.json) | 1.51 s | 15.36 s | 13.85 s | 10.2× |
| [Core and extensions on libraries](../benchmarks/results/2026-12-29-extensions.json) | 3.16 s | 22.64 s | 19.48 s | 7.2× |
| [Core and extensions on mixed paths](../benchmarks/results/2026-12-29-mixed-positions.json) | 2.97 s | 19.27 s | 16.30 s | 6.5× |

If lint blocks the next step, the difference can shorten the build. If tests run in parallel and always finish later, changing the linter alone saves no developer waiting time. Use timings from your own runner and configuration before switching. These were local macOS runs. A project that restores lint results should also look at the unchanged and one-edit rows below.

## Default core rules on the library project

This run leaves pending rules disabled. It uses the same source files and Ruby target as the full core test.

The [measurements](../benchmarks/results/2026-12-29-default.json) cover 1,010 files and 4,350 findings. Of 394 enabled rules, 382 were eligible and 141 produced findings.

| 24 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 1,126.60 / 1,240.82 | 1,265.16 / 1,360.98 | 12,788.63 / 13,249.22 |
| Unchanged | 51.68 / 57.88 | 171.78 / 187.05 | 1,409.50 / 1,476.89 |
| One file edited | 51.52 / 57.68 | 173.23 / 188.05 | 1,425.78 / 1,540.48 |
| Cache disabled | 826.27 / 1,389.70 | 860.06 / 1,907.46 | 28,838.69 / 32,956.04 |

The driver confirmed 1,010 cache hits on the unchanged project and exactly one miss on the edit. A warm scan still reads each source to invalidate entries by content. These timings include JSON output for all 1,010 paths.

## All 613 core rules on the project

The project contains 1,009 Ruby files from the pinned RuboCop and Rack libraries plus a probe that changes once per edit.

The [measurements](../benchmarks/results/2026-12-29-core-full-positions.json) cover 1,010 files and 20,930 findings. Of 613 enabled rules, 591 were eligible and 211 produced findings.

| 24 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 1,511.12 / 1,679.76 | 1,880.09 / 1,993.04 | 15,359.99 / 16,034.26 |
| Unchanged | 94.28 / 104.68 | 395.78 / 409.63 | 2,259.84 / 2,666.35 |
| One file edited | 95.03 / 110.24 | 394.12 / 426.45 | 2,639.84 / 3,117.50 |
| Cache disabled | 1,375.99 / 1,503.55 | 1,661.17 / 1,869.26 | 33,490.16 / 33,752.70 |

### Where the warm time went

The cache already hit on all 1,010 files before the optimization. Generating a 7,836,944-byte JSON report still required converting byte offsets to positions for overlapping findings and edits. Moving backward could rescan the same prefix many times.

[Source position lookups](../src/output/diagnostic.blood) now save a checkpoint at a character boundary every 256 bytes. [JSON output](../src/output/json.blood) uses the difference between normalized positions to measure multiline ranges, and suppression checks reuse locations computed during annotation. The [position tests](../src/output/diagnostic_tests.blood) cover multibyte characters, CRLF, overlapping ranges and backward lookups.

Both Fuz builds used 64 cache files. An untimed trace showed 1,010 hits for the unchanged project and 1,009 after an edit. Every timed warm check replaced zero cache files, and every one-edit check replaced one. The median time for both workloads fell by about 76%. The builds also differ in parser and rule fixes, so this comparison measures the combined change.

## All core rules and nine extensions on a mixed project

The original library project gains [36 application files](../benchmarks/compatibility/mixed_project.rb) in Rails, RSpec, Minitest and other conventional locations. Gemfiles and gemspecs exercise rules that only apply to certain paths. The target Rails version is 8.0.

The [measurements](../benchmarks/results/2026-12-29-mixed-positions.json) cover 1,046 files and 23,064 findings. Of 1,037 enabled rules, 1,032 were eligible and 618 produced findings.

| 24 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 2,965.27 / 3,142.58 | 3,321.58 / 3,497.50 | 19,269.21 / 20,004.01 |
| Unchanged | 160.69 / 170.13 | 470.52 / 475.11 | 3,227.25 / 3,934.09 |
| One file edited | 162.67 / 168.46 | 474.13 / 479.45 | 3,223.86 / 3,786.21 |
| Cache disabled | 2,876.25 / 3,205.12 | 2,609.86 / 3,648.33 | 41,496.01 / 42,084.85 |

On the warm project Fuz reused all 1,046 results. On an edit it reused 1,045 and recomputed one. With caching disabled, the new build’s median was 10.2% slower even though it beat the earlier build in 16 of 24 rounds. The two distributions were uneven. The median of per-round differences favored the newer build by 294 ms. These statistics answer different questions, so we repeated the comparison.

## Repeat on the mixed project

A repeat checks the noisy cache-disabled comparison with the same two executables, source files and rule configuration. Each tool order occurs five times.

The [measurements](../benchmarks/results/2026-12-29-mixed-repeat.json) cover 1,046 files and 23,064 findings. Of 1,037 enabled rules, 1,032 were eligible and 618 produced findings.

| 30 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 3,033.28 / 3,512.46 | 3,508.73 / 5,073.10 | 20,463.65 / 22,589.05 |
| Unchanged | 161.65 / 172.03 | 471.61 / 488.50 | 3,328.17 / 4,949.78 |
| One file edited | 166.10 / 177.47 | 474.75 / 508.70 | 3,537.01 / 4,456.87 |
| Cache disabled | 2,855.44 / 3,171.78 | 2,852.28 / 3,531.25 | 40,703.52 / 41,137.90 |

The repeat put the two uncached medians within 3.2 ms of each other. Fuz finished first among the two builds in 23 of 30 paired rounds, with a median paired saving of 325 ms. The change in each build’s median varied between runs, so the data does not establish a stable uncached speedup for the position changes. The warm improvement held across both experiments.

## All core rules and nine extensions on the library project

This run keeps the same paths as the core test and enables all nine extensions. Many extension rules require an application path, which limits their coverage on the library sources.

The [measurements](../benchmarks/results/2026-12-29-extensions.json) cover 1,010 files and 21,543 findings. Of 1,037 enabled rules, 730 were eligible and 244 produced findings.

| 24 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 3,162.83 / 3,630.12 | 3,487.42 / 3,874.69 | 22,643.87 / 24,852.71 |
| Unchanged | 153.34 / 188.08 | 458.36 / 548.22 | 4,162.68 / 4,716.99 |
| One file edited | 155.60 / 171.60 | 461.90 / 596.35 | 3,876.92 / 4,309.90 |
| Cache disabled | 2,354.46 / 3,056.25 | 3,192.50 / 3,419.14 | 47,681.99 / 48,430.50 |

## All 613 core rules on one file

The probe is a small Ruby file with a changing line offset. This run measures interactive latency from process startup through JSON output and exit.

The [measurements](../benchmarks/results/2026-12-29-core-single-positions.json) cover one file and 13 findings. Of 613 enabled rules, 591 were eligible and 11 produced findings.

| 30 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 10.55 / 11.61 | 11.06 / 11.82 | 1,030.88 / 1,055.59 |
| Unchanged | 8.50 / 10.41 | 8.92 / 10.96 | 969.91 / 983.46 |
| One file edited | 10.45 / 12.27 | 10.98 / 12.73 | 1,016.52 / 1,035.82 |
| Cache disabled | 9.75 / 10.37 | 9.80 / 10.27 | 1,009.73 / 1,028.53 |

All four medians and p95s were below the 20 ms single-file startup target. A large or complicated source file can take substantially longer.

## Default rules on one file

The same probe runs with pending rules disabled.

The [measurements](../benchmarks/results/2026-12-29-default-single.json) cover one file and 8 findings. Of 394 enabled rules, 382 were eligible and 8 produced findings.

| 30 rounds | Fuz | Earlier Fuz | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 10.59 / 12.11 | 10.94 / 11.73 | 844.04 / 860.00 |
| Unchanged | 8.75 / 10.49 | 9.18 / 9.66 | 796.42 / 813.38 |
| One file edited | 10.35 / 11.10 | 10.87 / 11.46 | 833.63 / 844.99 |
| Cache disabled | 9.87 / 10.63 | 10.13 / 10.91 | 835.81 / 850.38 |

## What changed in the cache

The [paired comparison](../benchmarks/results/2026-12-29-cache-paired-positions.json) runs the original eight rules on 1,010 files against commit `4901603`. Every run matched the [original digest](../benchmarks/baseline.json) for 1,570 findings. The driver also checked that both Fuz builds produced the same detailed per-file reports.

| Workload, 30 rounds | Original Fuz | Fuz | Median time saved |
| --- | ---: | ---: | ---: |
| Empty cache | 209.29 / 341.08 | 96.92 / 154.02 | 53.7% |
| Unchanged | 46.40 / 100.16 | 36.08 / 59.85 | 22.2% |
| One file edited | 43.63 / 55.60 | 36.84 / 42.99 | 15.6% |
| Cache disabled | 88.04 / 168.74 | 87.11 / 151.47 | 1.1% |

The [batch writer](../src/cache/batch.blood) groups records by project and path. It merges results in target order and writes each changed group once. For this corpus the first scan creates 64 cache files instead of 1,010. One-off checks with no chance of reuse still benefit from `--no-cache`. The uncached median changed by about 1%, which is small compared with the spread of the samples.

### Unrelated projects

The [cache pressure test](../benchmarks/results/2026-12-29-population-positions.json) measures the overhead of an earlier version that shared the same 64 files across projects. Retrieving the results for one project could involve reading megabytes of unrelated data. The test compares that build (`e4d77f1`) and the current build on warm checks before and after four other projects added 10,000 files to each cache. Every file had 42 known findings.

| Warm checks, 30 rounds | Shared files | Project-specific files |
| --- | ---: | ---: |
| One file before population | 7.10 / 7.30 | 7.12 / 7.31 |
| One file after population | 16.86 / 20.73 | 9.28 / 12.67 |
| 50 files before population | 12.17 / 14.13 | 12.12 / 12.72 |
| 50 files after population | 75.54 / 102.63 | 15.66 / 25.29 |

After population, each cache held about 176 MiB of results. Neither build evicted a test file or an outside file. The current build used 288 cache files across five projects and took 79% less time on the 50-file scan. Both builds kept a stable cache footprint during warm checks. Fuz still enforces a shared entry budget, so an over-budget cache can evict results.

## Earlier measurements

The repository retains the [original eight-rule baseline](../benchmarks/baseline.json), [early cache probe](../benchmarks/results/2026-12-29-cache.json) and [earlier single-rule](../benchmarks/results/2026-12-29-single.json) and [eight-rule](../benchmarks/results/2026-12-29-eight.json) runs. The previous release also has [paired cache](../benchmarks/results/2026-12-29-cache-paired.json), [population](../benchmarks/results/2026-12-29-population.json), [single-file](../benchmarks/results/2026-12-29-core-single.json), [core project](../benchmarks/results/2026-12-29-core-full.json) and [mixed project](../benchmarks/results/2026-12-29-mixed.json) results. Use the paired samples above to compare builds under the same conditions.
