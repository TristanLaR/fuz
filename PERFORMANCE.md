# Sweep performance

These are local release measurements on an Apple M2 with 8 logical CPUs, macOS arm64 and Blood 0.0.19. They cover startup, loading project settings, checking files, capturing JSON and process exit. The candidate is the native build from `d15282f`, identified in the reports by SHA-256 `ac55350f5004905a05a5a9537482b98c120804e9511e38150975ba069b40292d`. The [benchmark guide](benchmarks/README.md#full-rule-benchmarks) gives reproduction commands.

Each timing cell shows **median / p95 in milliseconds**. Lower is faster. Each scenario has one untimed warmup followed by rotating tool order. The reports include all measured samples, including outliers. An empty cache means a fresh directory for persisted results. The operating system's filesystem caches remain in use.

## All core rules on one file

The [single-file run](benchmarks/results/2026-12-29-core-single.json) enabled all 613 core rules with Ruby 3.4 as the target. RuboCop considered 591 rules eligible for this path and target version. Eleven rules produced 13 findings. The probe changes line numbers on each edit. Both tools matched the reference at every revision, including the last column, length and correctability of each finding.

| One file, 30 rounds | Sweep | RuboCop |
| --- | ---: | ---: |
| Empty cache | 12.50 / 22.85 | 1,243.79 / 1,590.90 |
| Unchanged | 9.23 / 11.17 | 997.87 / 1,327.83 |
| Edited | 10.88 / 12.79 | 1,033.00 / 1,267.47 |
| Cache disabled | 9.94 / 10.85 | 1,018.17 / 1,073.36 |

All four Sweep medians met the 20 ms startup-through-output target. Empty-cache p95 exceeded it. This small probe measures interactive latency. A long source file can take considerably more time.

## Cache changes

[Paired results](benchmarks/results/2026-12-29-cache-paired.json) compare the original Sweep release at `4901603` with the candidate. Both builds ran the same eight rules on 1,010 files for 30 rounds per scenario. Each invocation matched the [original finding digest](benchmarks/baseline.json) for 1,570 findings. The driver also checked that the two builds returned identical detailed reports for each file.

| Workload | Original Sweep | Current Sweep | Median change |
| --- | ---: | ---: | ---: |
| Empty cache | 197.54 / 317.65 | 96.78 / 142.11 | 51.0% less time |
| Unchanged project | 42.76 / 48.00 | 33.97 / 38.38 | 20.5% less |
| One file edited | 42.48 / 45.68 | 34.61 / 38.99 | 18.5% less |
| Cache disabled | 68.58 / 88.04 | 68.67 / 98.68 | 0.1% more |

The first scan creates 64 result files instead of 1,010. The [batch writer](cache/batch.blood) groups records by project and path, merges results in target order and writes each changed group once. The uncached median was almost unchanged and its p95 increased. A one-off run that will never reuse these results is still faster with `--no-cache` on this workload. These are comparisons of two complete releases, including changes outside the cache.

### Unrelated projects

The [cache pressure test](benchmarks/results/2026-12-29-population.json) isolates a second problem. The early batch implementation at `e4d77f1` could read a large amount of unrelated data to retrieve one project's results. Four other projects added 10,000 files and about 176 MiB of results to each cache. All timed entries were still present. Both versions also retained the 10,000 other files. The checks validated 42 known findings per file and verified that warm checks did not change the cache footprint.

| Warm check, 30 rounds | Shared files across projects | Project-specific files |
| --- | ---: | ---: |
| One file before population | 7.31 / 7.65 | 7.35 / 8.43 |
| One file after population | 15.06 / 20.68 | 7.98 / 10.35 |
| 50 files before population | 12.64 / 14.83 | 12.75 / 13.44 |
| 50 files after population | 65.20 / 72.95 | 13.67 / 15.28 |

After population, the current build used 293 cache files across five projects. The earlier design used 64 shared files. Keeping projects separate reduced the 50-file median by 79% on the populated cache. Sweep still enforces a shared entry budget. A project can lose cached entries when that budget is exceeded.

## All 613 core rules on the project

The project combines 1,009 Ruby files from Rack and RuboCop with the same changing probe. The Sweep and RuboCop reports matched at every measured revision. RuboCop ran via Bundler without its server. Sweep launched directly.

The [raw samples](benchmarks/results/2026-12-29-core-full.json) cover 1,010 files and 20,930 findings. Of 613 enabled rules, 591 were eligible and 211 reported findings.

| 20 rounds | Sweep | RuboCop |
| --- | ---: | ---: |
| Empty cache | 2,043.58 / 2,658.74 | 17,777.04 / 23,705.81 |
| Unchanged | 462.63 / 550.93 | 3,651.94 / 4,325.83 |
| One file edited | 466.69 / 744.72 | 3,479.32 / 5,105.78 |
| Cache disabled | 1,665.53 / 2,170.04 | 33,564.37 / 34,964.64 |

RuboCop took 8.7 times as long from an empty cache and 7.5 times as long after a single edit. An independent Sweep trace found 1,010 hits unchanged and 1,009 after one edit. Every measured unchanged run replaced zero cache files and every one-edit run replaced one. RuboCop 1.93.0 uses its default parallel mode on cached projects and switches to serial execution with `--cache false`. That switch contributes to the difference between the last row and the first.

## All nine extensions on a mixed project

The same library files and probe are joined by [36 application files](benchmarks/compatibility/mixed_project.rb) under Rails, RSpec, Minitest and other conventional paths. The target Rails version is 8.0. This covers rules that only activate on particular paths, including Gemfiles and gemspecs.

The [raw samples](benchmarks/results/2026-12-29-mixed.json) cover 1,046 files and 23,064 findings. Of 1,037 enabled rules, 1,032 were eligible and 618 reported findings.

| 20 rounds | Sweep | RuboCop |
| --- | ---: | ---: |
| Empty cache | 3,384.70 / 3,534.81 | 19,532.43 / 20,949.02 |
| Unchanged | 466.02 / 473.70 | 3,689.92 / 3,866.52 |
| One file edited | 471.26 / 599.78 | 3,730.65 / 4,095.97 |
| Cache disabled | 2,260.68 / 3,273.61 | 40,635.70 / 40,930.05 |

All 23,064 diagnostics matched. Sweep hit all 1,046 cached results on an unchanged scan. After editing the probe, it reused 1,045 and recomputed one. These numbers measure normal policy and path filtering. They do not imply that every enabled rule saw a violation.

## Three tools on the same findings

Sweep matched RuboCop on the [592 names shared with NitroCop](benchmarks/results/2026-12-29-shared.json). NitroCop missed 2,434 findings and added 1,747 across 74 rules. Excluding those whole rules exposed 339 missing and five extra findings across three more rules. Only after excluding all 77 did the three tools agree. No rule was removed for a difference in Sweep.

The [raw samples](benchmarks/results/2026-12-29-common.json) cover 1,010 files and 16,583 findings. Of 515 enabled rules, 493 were eligible and 135 reported findings.

| 24 rounds | Sweep | NitroCop | RuboCop |
| --- | ---: | ---: | ---: |
| Empty cache | 1,598.88 / 1,721.78 | 1,284.38 / 1,415.01 | 10,858.83 / 12,033.64 |
| Unchanged | 324.68 / 331.58 | 85.79 / 89.40 | 1,863.41 / 1,929.92 |
| One file edited | 325.83 / 329.15 | 94.59 / 99.07 | 1,911.44 / 2,249.55 |
| Cache disabled | 1,528.30 / 1,739.67 | 1,216.41 / 1,384.50 | 23,114.63 / 23,306.71 |

NitroCop was fastest on this subset. The comparison includes rule, path, severity, message and starting line and column. NitroCop reports no end position in this format. Sweep additionally had to match RuboCop’s end positions, lengths and correctability. All three tools kept their normal JSON output, so the amount of data each process wrote differs. This selection measures performance on matching work for this project and cannot predict parity across all rules.
