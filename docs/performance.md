# Fuz performance

## Direct CLI comparison

We ran Fuz 0.5.0 and RuboCop 1.93.0 on the same Apple M2 with eight
logical CPUs. Each command started in the same project directory with
its own empty result cache.

```sh
fuz --format json .
rubocop --no-server --format json .
```

Both commands ran directly, without `bundle exec`, using their usual
parallelism. Each project used one shared configuration targeting Ruby 3.4
with pending rules and project indexing disabled. The source projects’ own
configuration, extensions and dependencies were excluded. Timings cover CLI
startup, file discovery, checks, writing the cache, capturing JSON and exit.
The filesystem was warm. Installation and checkout were outside the timer.

Times are medians of ten runs per command after one untimed comparison.
We alternated which tool ran first and kept every sample. Speedup divides
the reference median by the Fuz median. Memory is the median of four
separate [sampled peak footprints](#how-to-read-the-measurements) for the
whole process group in MiB. Short spikes can fall between samples.

### Default core rules

Each row below matched the reference on every run. The library project
contains 128,200 lines from RuboCop 1.93.0, Rack 3.2.9 and one generated
file. The separate Rack row reuses some of those files.

| Source | Files | Findings | Fuz | RuboCop | Speedup | Peak MiB, Fuz / RuboCop |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Library project | 1,010 | 4,350 | 654.31 ms | 13,019.16 ms | 19.9× | 37.82 / 706.87 |
| Rails · Active Support `lib/` | 289 | 5,215 | 201.45 ms | 4,142.08 ms | 20.6× | 35.74 / 587.98 |
| Rack `lib/` | 49 | 3,387 | 87.10 ms | 2,880.10 ms | 33.1× | 24.56 / 546.33 |

On the library project, the sampler observed one Fuz process and a
RuboCop parent with eight workers in every memory run. Across the full
group, Fuz used **94.6% less memory** at the median sampled peak.

### Lint rules only

We repeated the comparison on **all nine projects**, adding
`--lint` to both commands. These timings cover just the Lint department.
For example, the Mastodon sample has 28 findings under `--lint` and 6,086
under the default rules.

| Source | Files | Findings | Fuz | RuboCop | Speedup | Peak MiB, Fuz / RuboCop |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mastodon `app/` | 1,301 | 28 | 183.70 ms | 3,531.09 ms | 19.2× | 20.77 / 492.21 |
| RubyGems.org `app/` | 529 | 7 | 102.84 ms | 2,041.40 ms | 19.9× | 17.17 / 443.25 |
| Rails · Active Support `lib/` | 289 | 194 | 95.89 ms | 1,875.60 ms | 19.6× | 17.48 / 438.46 |
| RSpec Core `lib/` | 73 | 12 | 54.10 ms | 1,319.36 ms | 24.4× | 18.56 / 418.14 |
| Rack `lib/` | 49 | 80 | 51.16 ms | 1,180.09 ms | 23.1× | 16.33 / 408.14 |

### All nine projects

Fuz 0.5.4 matched all 32,125 default-rule findings and 486 Lint findings in
an [untimed replay](compatibility.md#project-checks). The measurements and
differences below are from the original 0.5.0 run.

The nine directories contain 2,788 regular `.rb` files. Each link goes to
the exact commit tested. Read each cell as **matching findings / missing
from Fuz / extra in Fuz**. Bold cells matched completely. A changed message
or range can count as both a missing finding and an extra one.

| Source | Ruby files | Defaults | `--lint` |
| --- | ---: | ---: | ---: |
| [Fizzy · `app/`](https://github.com/basecamp/fizzy/tree/09537ed92f83f42ba401654fc8f827c10d350e09/app) | 382 | 6,329 / 4 / 8 | 61 / 0 / 1 |
| [Jekyll · `lib/`](https://github.com/jekyll/jekyll/tree/97c3bdc822df9d5bea4c269b29a28de5a5e29d70/lib) | 89 | 2,185 / 1 / 6 | 12 / 1 / 0 |
| [Mastodon · `app/`](https://github.com/mastodon/mastodon/tree/aa681189f3ef03f319cdb8674c3bdb623f6da4f1/app) | 1,301 | 6,082 / 4 / 4 | **28 / 0 / 0** |
| [RSpec Core · `rspec-core/lib/`](https://github.com/rspec/rspec/tree/16ab9026d72f69bd428a9662a1bf8e6cea947e4c/rspec-core/lib) | 73 | 1,214 / 0 / 2 | **12 / 0 / 0** |
| [Rack · `lib/`](https://github.com/rack/rack/tree/52941a02842fd956e3c5532147116354a0240149/lib) | 49 | **3,387 / 0 / 0** | **80 / 0 / 0** |
| [Rails · Active Support · `activesupport/lib/`](https://github.com/rails/rails/tree/3f290b759c8e2ffe7c257951b1255740751355e4/activesupport/lib) | 289 | **5,215 / 0 / 0** | **194 / 0 / 0** |
| [RubyGems.org · `app/`](https://github.com/rubygems/rubygems.org/tree/a6032cae17084387d2cb18e9bf39123ccd53e215/app) | 529 | 4,849 / 0 / 2 | **7 / 0 / 0** |
| [Sidekiq · `lib/`](https://github.com/sidekiq/sidekiq/tree/db3a06ee152973b885abeac2c5d8045e3d12c58c/lib) | 69 | 2,623 / 8 / 4 | 80 / 1 / 2 |
| [Sinatra · `lib/`](https://github.com/sinatra/sinatra/tree/2e3f79139154b8bfdaad7ad516f35dcb0e70446a/lib) | 7 | 224 / 0 / 1 | 10 / 0 / 1 |

With the default rules, Fuz 0.5.0 matched **32,108 of 32,125** reference findings,
missed **17** and reported **27** extra. Two of nine directories matched
in full. The other seven have no default-rule timing. Equal totals alone
can hide differences. On Mastodon, for example, both tools reported 6,086
findings, but only 6,082 agreed in every field.

The [comparison](../benchmarks/compatibility/full_diagnostics.rb) checks
the file list, exit status and every finding’s rule, severity, message,
start and end positions, length and correctability. It retains duplicates
and ignores ordering, a leading `./` in paths and a redundant rule name
prefix in messages. These are lint checks. They don’t compare the edits a
fix would make or measure any project’s own CI workflow.

[Raw results and per-rule differences](../benchmarks/results/2026-12-30-repositories.json) ·
[Run it yourself](../benchmarks/README.md#repository-benchmarks)

### Fuz 0.5.4 upgrade check

On the Apple M2, Fuz 0.5.3 and 0.5.4 both matched all 4,318 recorded
RuboCop findings on the 1,000-file sample from RuboCop and Rack. We
alternated the two Fuz versions over [ten runs per cache state](../benchmarks/results/2026-12-30-fuz-0.5.4-toolchain.json).
The median fell from 561 to 542 ms with an empty result cache and
from 49 to 47 ms with a populated cache. The runs overlap in both
cases, so small differences may reflect normal variation.

## Linting, parsing and syntax checks

This earlier 24-run experiment used the same Fuz binary, sources, settings
and 4,350 findings as the library project above. The [control test](../benchmarks/compatibility/repository_report_test.rb)
compares the recorded digests. Here we ran `fuz check` directly, launched
RuboCop through Bundler and included two syntax tools in the rotation.
The difference between experiments cannot be attributed to Bundler alone.

Fuz 0.5.0 checked **128,200 lines of Ruby in 640 ms** on an Apple M2.
RuboCop 1.93.0 took **13.16 s**. Both reported the same 4,350 offenses
across 1,010 files. This saved **12.52 seconds** on the lint step for
this workload. A CI job that waits longer on other steps may see a smaller
change in overall build time.

### Linting with an empty result cache

![Median times and sampled peak memory with Bundler on the reference side. Fuz used 640 ms and 38 MiB. RuboCop used 13.16 s and 770 MiB.](assets/fresh-lint.svg)

| Command | Median | p95 | Peak group footprint | Peak process RSS |
| --- | ---: | ---: | ---: | ---: |
| Fuz 0.5.0 | 640.22 ms | 987.49 ms | 38.45 MiB | 48.69 MiB |
| RuboCop 1.93.0 | 13,162.84 ms | 13,850.69 ms | 770.23 MiB | 106.76 MiB |

Fuz ran **20.6× faster** and its sampled peak footprint was **95% lower**
across the whole job. In all four memory trials, the sampler saw one Fuz
process and a RuboCop parent with eight workers. Looking only at the
largest individual process would miss most of that difference.

The project contains the library sources from RuboCop 1.93.0 and Rack 3.2.9
plus one test file. It targets Ruby 3.4 with pending cops and project
indexing disabled. Of 394 enabled cops, 382 applied and 141 reported
offenses. Every scan had to match the complete file list, exit status and
all diagnostics, including duplicates, severity, message, exact range,
length and correctability.

RuboCop used its usual parallel workers without a server. Both tools
started with an empty results directory and populated their caches.
OS file caches stayed warm. Timings include startup, configuration,
discovery, linting, JSON output and exit. They exclude installation,
checkout and the comparison itself.

### How long does parsing alone take?

| Workload | Median | p95 | Peak group footprint | Peak process RSS |
| --- | ---: | ---: | ---: | ---: |
| `Prism.parse_file` | 354.06 ms | 449.20 ms | 19.27 MiB | 26.66 MiB |
| `ruby -wc` (8 workers) | 2,989.88 ms | 3,399.20 ms | 27.37 MiB | 10.48 MiB |

Both baselines received the same file list up front. All 1,010 files
passed both syntax checks.

- **Prism 2.3.0** ran in one Ruby 3.4.3 process. It built a syntax tree
  for each file with [`Prism.parse_file`](https://docs.ruby-lang.org/en/3.4/Prism.html#method-c-parse_file),
  checked for errors and counted warnings. It loaded the pinned native
  extension directly, without Bundler.
- **`ruby -wc`** used Ruby 3.4.3's built-in parser with warnings enabled.
  [Ruby checks one script per invocation](https://docs.ruby-lang.org/en/3.4/ruby/options_md.html).
  We ran one interpreter per file, up to eight at a time. Those 1,010
  startups contribute to the elapsed time.

Fuz finished the full lint job in about **1.8× the wall time** of
the single-process Prism pass. Fuz checks files concurrently, so the
difference cannot tell us the cost of running the rules alone. The
per-file `ruby -wc` workflow took **4.7× as long as Fuz**, including the
cost of starting each interpreter.

### How to read the measurements

Each tool ran once to warm up, then 24 times in all 24 possible orders.
The table shows the median and nearest-rank p95. Every sample counts,
including outliers. These are local macOS measurements on eight logical
CPUs, with no claim about other machines or repositories.

Memory comes from four additional runs per tool, with the starting order
rotated. Each column shows the median of the four peaks.

- **Peak group footprint** estimates the memory of the whole command.
  We sampled the [macOS physical footprint](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/resource.h)
  of each live process with a target interval of 5 ms and kept the largest
  simultaneous sum. This includes workers and excludes the measuring tools.
  Brief spikes and shared pages can affect the estimate.
- **Peak process RSS** is the largest individual resident set reported
  by [`/usr/bin/time -l`](https://github.com/apple-oss-distributions/shell_cmds/blob/main/time/time.c).
  [macOS retains the largest peak](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_resource.c#L1756)
  across reaped descendants. This figure can miss the combined memory
  needs of parallel workers. RSS and footprint account for memory differently.

[Raw samples, versions and hashes](../benchmarks/results/2026-12-30-resources.json) ·
[Reproduce the comparison](../benchmarks/README.md#project-timing-and-memory)

## Earlier development builds

The following measurements predate the rename to Fuz. The linked reports
preserve their original binary names and hashes. The [engineering
notes](engineering/performance.md) cover the rule indexes and Linux
profile-guided optimization experiments.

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
