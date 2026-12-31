# Where Fuz spends time

Checking one edited file, linting a whole project in CI and analyzing one very large Ruby class exercise different parts of Fuz. For CI, the most useful number is **time from starting the linter to receiving its complete report**. To improve a rule, counting CPU instructions helps isolate repeated work without charging the rule for time the machine spent on other jobs.

## Performance roadmap

Aim for **50× RuboCop's throughput** on a full project with an empty result
cache. That sits in the middle of the 40–60× range we think a redesigned
rule engine could reach. **100× is a stretch goal.** Starting at 20×,
reaching 50× means cutting elapsed time by 60%. Reaching 100× takes an 80% cut.

Compare only runs with identical findings. Measure from startup through
JSON output and exit, with each tool using its normal parallelism.

### Time budgets

These budgets divide RuboCop 1.93.0's recorded median by each target.
Only the Fuz 0.5.0 column contains measured Fuz times. The [Apple M2](../../benchmarks/results/2026-12-30-large-projects.json)
and [Linux with four vCPUs](../../benchmarks/results/2026-12-30-large-projects-linux.json)
runs used the same files and default rules. All times are in milliseconds.

| Host | Project | Fuz 0.5.0 | Budget for 50× | Budget for 100× |
| --- | --- | ---: | ---: | ---: |
| M2 | RuboCop and Rack, 1,000 files | 606 | 255 | 127 |
| M2 | Mastodon | 456 | 194 | 97 |
| M2 | GitLab | 3,430 | 1,553 | 777 |
| Linux | RuboCop and Rack, 1,000 files | 398 | 148 | 74 |
| Linux | Mastodon | 314 | 119 | 59 |
| Linux | GitLab | 2,125 | 878 | 439 |

Recalculate the budgets on the machine used for each experiment. In a
separate four-round check on a busy Mac, Fuz 0.5.4 and RuboCop matched all
4,318 findings on the 1,000-file sample. Their medians were 1,025 ms and
26,886 ms. That puts the 100× budget at 269 ms for that run. Fuz already
spent 137 ms with only `Lint/Syntax` enabled, including startup, file
discovery and cache writes. If that time held steady, the remaining work
would need to fall from roughly 888 ms to 132 ms. These timings varied too
much to use as a baseline.

### Why start with shared syntax?

On the same sample, six checks that reported no findings took 2.62 billion
CPU instructions together, compared with 1.42 billion for syntax alone.
Yet excluding all six from the default run changed the median instruction
count by less than 0.1%, with the same 4,318 findings. Other rules still
needed the shared setup. Adding up isolated rule costs would overstate the
available savings.

To repeat this Fuz 0.5.4 probe on macOS, use `/usr/bin/time -l` with
`fuz --no-parallel --cache false --format json`. Compare `--only Lint/Syntax`,
`--only` with the six rules, defaults and `--except` with the same six rules.
Run a second round in reverse order. The six rules were
`Lint/EmptyEnsure`, `Layout/InitialIndentation`, `Lint/BooleanSymbol`,
`Naming/AsciiIdentifiers`, `Lint/CircularArgumentReference` and
`Lint/DuplicateRequire`.

### Experiments in priority order

The ranges below are estimates for choosing experiments. They overlap and
use different denominators. Measure each change against the full run.

| Experiment | Potential reduction | First change to try |
| --- | --- | --- |
| Share syntax across rules | 25–40% of rule work | Have [flow](../../src/rules/lint/flow/flow_parse.blood) and [alignment](../../src/rules/layout/alignment/alignment_model.blood) reuse Mainspring's token positions, line starts and block boundaries. |
| Reuse [interpolation](../../src/engine/interpolation.blood) data | 10–25% of rule work | Keep embedded expressions in the file's indexes and visit only relevant checks, preserving source offsets and directives. |
| Resolve names and settings once | 8–20% of total instructions | Give known selectors and rules integer IDs. Preserve per-file overrides and run checks whenever the filter is uncertain. |
| Reuse memory between files | 5–20% of total instructions | Give each worker reusable token and syntax buffers. Track peak memory after an unusually large file. |

Also measure JSON encoding and cache writes separately before changing
their scheduling. [Profile-guided optimization](#linux-timings-and-compiler-profiles)
already reduced elapsed time by about 10% on an older Linux build with
caching disabled. Repeat that comparison on the candidate release.

### When to expand the prototype

1. Keep the regression test for Rack 3.2.9's `lib/rack/etag.rb`
   at line 68. With `--except Lint/SafeNavigationChain`, RuboCop still reports
   `Style/SafeNavigation` on `digest && digest.hexdigest.byteslice(0,32)`.
   Fuz 0.5.4 dropped it. Fuz 0.5.5 keeps [configured rules](../../src/project/selection.blood)
   distinct from the checks scheduled for execution.
2. Prototype flow and alignment first. Compare diagnostics, ranges,
   correctability, exit status and the resulting edits against the old
   engine. Compare filtered runs against RuboCop. Include inline
   directives, interpolations and partial input.
3. Expand only if the prototype measurably improves full-project time.
   Run the [repository benchmark](../../benchmarks/README.md#repository-benchmarks)
   with `--large` on both the source downloader and benchmark command to
   select these three projects. Alternate release builds with fresh result
   caches. Recheck warm runs, single-file latency and peak memory.

## Shared rule data on the M2

The [December 31 samples](../../benchmarks/results/2026-12-31-rule-engine.json)
compare `1dceed7` with `ad8c855` using Blood 0.0.28 release builds with
symbols. **CPU work fell about 5%. The elapsed-time results were mixed.**
Other workloads were active on this eight-core Mac throughout the experiment.

On the 1,000-file library sample, a serial profile with caching disabled
put 2,392 of 3,030 main-thread samples in rule groups. Fragment checks
accounted for 238 samples, including 201 in fragment finding collection.
These counts overlap. A separate syntax-only invocation retired 1.36 billion
instructions against 10.21 billion for defaults. Syntax-only includes startup,
discovery, parsing and reporting, so it overstates the cost of parsing alone.

Flow checks now share one traversal per parse root and borrow source, token
text, comments and line offsets. Alignment shares heredoc scans and skips
single-line interpolation bodies where none of its expression rules can
fire. These changes lowered median serial instructions from 10.14 billion
to 9.85 billion. Sharing delimiter kinds and parameter regions across
spacing checks brought the median to 9.66 billion. Each build ran three times.

### Empty result caches

The runs used the [large suite](../../benchmarks/README.md#repository-benchmarks)
sources and default configuration. Each command ran with normal parallelism
through JSON capture and exit. We checked every file, finding, range, severity,
message, correctability and exit status before timing and again on each run.
Fuz stdout matched byte for byte across all three projects. Both builds
differed from RuboCop on the correctability of one GitLab finding at
`app/components/rapid_diffs/viewers/no_preview_component.rb:147:11`
(`Style/ExplicitBlockArgument`), so those runs omitted GitLab timings.
The [GitLab rerun](../../benchmarks/results/2026-12-31-mac-m2-gitlab.json)
at `e42c28f` matched all 42,099 findings after Fuz added parentheses when
forwarding anonymous blocks in command calls.

| Project and rotation | Rounds | Before ms | After ms | RuboCop ms | Before / after peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Libraries, all six command orders | 6 | 1,371.33 | 927.37 | 19,970.35 | 35.98 / 37.09 |
| Libraries, adjacent Fuz pairs | 16 | 785.27 | 802.61 | — | — |
| Mastodon, adjacent Fuz pairs | 8 | 694.34 | 566.20 | — | 40.67 / 40.25 |

Values are medians. The process-group footprint sampler ran separately
twice per tool on libraries and three times per build on Mastodon.
RuboCop peaked at a median 695.89 MiB on libraries. The three-tool rotation
gave 21.5× RuboCop throughput, short of 50× (399 ms) and 100× (200 ms).
The candidate won only eight of the 16 adjacent library pairs.

A separate 12-pair library run under `/usr/bin/time -l` reduced median
instructions from 10.59 billion to 10.06 billion and median user plus system
time from 2.875 to 2.730 seconds. Median wall time rose from 875 to 900 ms.
The evidence supports a reduction in CPU work, with no stable wall-time
gain on this host. Across 12 alternating pairs, warm library checks took
58.56 / 53.37 ms and fresh single-file checks of Rack's `etag.rb` took
13.79 / 13.69 ms before and after.

## Block indexes and method scores

The [follow-up samples](../../benchmarks/results/2026-12-31-block-indexes.json)
compare `38e9d02` with `4c70217` on the same M2. In a serial library profile
with result caching disabled, 1,151 of 1,439 main-thread samples landed in
rule groups and 132 in parsing. Metrics and naming accounted for 131 samples,
alignment for 121, variable checks for 117 and spacing for 111. The 103 samples
in fragment checks overlap the rule counts.

Four groups now visit a shared list of possible block boundaries. Each still
decides whether a keyword is a label, a selector, a modifier or a delimiter.
Variable checks use a token position to look up the closing scope. Layout
borrows token lines and indexes matching delimiters in both directions.
Metrics score cyclomatic and perceived complexity together, with separate
exemptions and pattern guards. Naming and metrics share rescue clause bounds.

Five serial rounds on the libraries rotated which build ran first. Median
retired instructions fell from 9.93 billion to 9.91 billion after the
complexity and nesting changes, 9.80 billion after the block index, 9.71 billion
after the layout changes and 9.62 billion after sharing rescue and memoization
work and skipping impossible range checks. These counters stop at `9470306`.
The final build also avoids copying method names and checking every token
for selector syntax during complexity scoring. The smaller differences
between adjacent stages are within the observed variation.

### Sibling conditionals

The old nesting check compared each construct with every other construct.
The new check sorts outer spans first and drops expired spans as it goes.
Live spans can cross, so the check still tests containment. Deeply overlapping
spans can still require quadratic work.

The [counter driver](../../benchmarks/README.md#where-a-rule-spends-cpu-time)
generated disjoint conditionals followed by one offense four levels deep.
RuboCop and both releases agreed on that offense at each size. The counters
use five serial runs with caching disabled. Wall times use 12 alternating
pairs with empty result caches. These runs selected only `Metrics/BlockNesting`.

| Siblings | Before / after million instructions | Before / after ms | Faster pairs |
| --- | ---: | ---: | ---: |
| 2,000 | 123 / 58 | 31.64 / 20.09 | 12 of 12 |
| 6,000 | 699 / 119 | 110.66 / 29.94 | 12 of 12 |

Tripling the number of siblings multiplied the instruction count by 5.69
before the change and 2.04 after it. At 6,000 siblings median peak footprint
rose from 19.28 to 20.09 MiB. These ratios include process startup and parsing.

### Default rules with empty result caches

Both builds produced identical JSON, including edits, on 9,183 files.
RuboCop agreed on all 4,318 library findings and 6,086 Mastodon findings,
including messages, exact ranges, severity and correctability. The GitLab
check compared all 42,099 findings to baseline Fuz only. The known
correctability difference above still excludes that project from timing.

We alternated which release ran first in each pair. The table gives medians
for complete commands with default parallelism. Each invocation had an empty
result cache and a warm filesystem. We measured CPU counters and process-group
footprint separately, with eight counter pairs on libraries, six on Mastodon
and four memory pairs on each.

| Project | Before / after ms | Faster pairs | Before / after billion instructions | Before / after peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Libraries | 1,116.76 / 1,012.48 | 8 of 12 | 10.04 / 9.65 | 36.01 / 36.51 |
| Mastodon | 721.34 / 664.81 | 5 of 10 | 6.99 / 6.71 | 39.11 / 40.55 |

The two samples both used about **4% fewer instructions**. Median user plus
system time fell from 2.755 to 2.585 seconds on libraries and from 1.885 to
1.835 seconds on Mastodon. The elapsed-time gains are less certain, especially
on Mastodon where each release won half the pairs.

In a separate six-round library comparison, each permutation of the two Fuz
builds and RuboCop ran once. Medians were 1,554.42 ms before, 950.84 ms after
and 31,286.19 ms for RuboCop. That gives **32.9×** locally. The one-minute
load average ranged from 49 to 124 at the start of those rounds on an
eight-core host. The large difference between the two baseline medians
shows why this ratio is a weak predictor for CI. At the measured RuboCop
median, 50× would require 626 ms and 100× would require 313 ms.

## Compiler profiles and smaller rule scans

The [December 31 compiler experiment](../../benchmarks/results/2026-12-31-profile-guided.json)
separates changes to the rules from changes to the release build. On the
same source revision (`740a4a9`), the median serial library run retired
9.45 billion instructions with `--release --symbols`, 8.69 billion with
`--release --opt 3 --lto thin` and 7.56 billion with a profile and the
same optimization flags. Each build ran three times with fresh result caches.
The **20% reduction** measures instructions, including startup and reporting.

The [optional build](../../benchmarks/README.md#profile-guided-optimization-on-macos-and-linux)
trained on 45 files from Ruby 3.4.3's `net`, `uri` and `json` directories.
None shared a content hash with any Ruby file in the three projects.
The compiler reported 462 unprofiled live functions and no stale functions.
Building a profile requires an instrumented build, a training run and
matching LLVM tools. The executable still runs standalone. The standard
release flags are unchanged.

The Blood changes through `dd77dbf` collect punctuation and wide gaps
during token indexing, share brace classifications and record call operators
during block parsing. Variable checks pair brackets and index rescue and
ensure clauses while collecting token positions. With the standard flags
and four serial rounds, these changes together reduced median instructions
by 2.5% on the libraries and 1.5% on Mastodon. Most of the library saving
came from spacing. The differences between later stages are too small to
reliably attribute to individual rules.

### Parallel CLI results

For each build, Fuz produced byte-identical JSON including edits for
52,503 findings across 9,183 files. RuboCop 1.93.0 matched all 4,318 library
and 6,086 Mastodon findings, including ranges and correctability. GitLab's
42,099 findings were checked only against baseline Fuz. Its known
correctability difference excludes it from timings.

These are medians of eight rotating rounds on the M2 with a fresh result
cache, a warm filesystem and default parallelism, from process startup
through JSON output and exit. The last two columns use the updated rules
with `--opt 3 --lto thin`. Only the last column uses profile data.

| Project | Before (ms) | Updated rules (ms) | ThinLTO (ms) | ThinLTO + PGO (ms) |
| --- | ---: | ---: | ---: | ---: |
| Libraries | 648.93 | 640.01 | 612.72 | 591.94 |
| Mastodon | 465.91 | 445.96 | 427.18 | 383.66 |

The profiled build beat the baseline in seven of eight library rounds
and all eight Mastodon rounds. The median time fell by 8.8% and 17.7%
respectively. The updated standard build won five of eight rounds on
each project.

Separate runs measured instructions and CPU time over eight rounds and
peak process-group footprint over four. Each cell lists the baseline,
updated standard build and updated profile-guided build in that order.

| Project | Billion instructions | User + system (ms) | Peak MiB |
| --- | ---: | ---: | ---: |
| Libraries | 9.64 / 9.45 / 7.56 | 2,530 / 2,455 / 2,170 | 36.27 / 37.89 / 37.49 |
| Mastodon | 6.72 / 6.60 / 5.34 | 1,860 / 1,735 / 1,600 | 40.42 / 40.81 / 41.08 |

Compiler settings accounted for most of the reduction. With a profile
on both revisions, the library instruction count fell from 7.72 to 7.56
billion and Mastodon's from 5.43 to 5.34 billion. The profiled build used
about 14% less CPU time than the original standard build on both projects,
at a cost of 1.22 and 0.66 MiB more peak memory respectively.

With warm library caches the first 12 rounds took 53.04 / 61.20 / 57.70 ms.
The slowdown did not repeat over another 36 rounds, which took
44.62 / 44.62 / 43.19 ms. Twelve fresh checks of Rack's `etag.rb` took
10.51 / 10.51 / 9.95 ms.

### Distance to 50×

In a separate six-round library comparison, each order of baseline Fuz,
profile-guided Fuz and RuboCop ran once. Their medians were 1,118.46,
1,067.74 and 30,776.77 ms. That puts the optimized build at **28.8×**
locally, with 616 ms needed for 50× and 308 ms for 100×. Reaching 50×
would take another 42% off that Fuz median.

The one-minute load average ranged from 122 to 188 on eight logical CPUs
during those six rounds. The Fuz-only timings above came from a different
interval. Dividing RuboCop's time by the 592 ms result would inflate the
ratio. Repeat on a quiet Linux runner before changing release defaults.

## Shared delimiters and constant directives

The [shared analysis measurements](../../benchmarks/results/2026-12-31-shared-analysis.json)
start at `4cae43c` with the standard Blood 0.0.28 release flags and symbols.
On the serial library sample without result caching, rule groups accounted
for 587 of 747 main-thread samples. Fragment checks accounted for 72 samples
and parsing for 54. These counts overlap.

Mainspring now records matched parentheses, brackets and braces in
significant-token positions. Method rules use these positions directly,
line-break rules translate them to raw token positions, and call rules
add their own keyword pairs. With mismatched closers, the call rules
still discard unmatched openers during recovery.

Four alternating serial pairs with fresh result caches measured a 0.7%
instruction reduction on both the libraries and Mastodon from this step.
On the libraries with caching disabled, five selected rules using these
groups took 1.74 billion instructions before and 1.71 billion after.
The index also costs work when no rule uses it. With just `Lint/Syntax`,
the median rose from 1.258 to 1.266 billion instructions.

### Constants under a sharing directive

`Style/MutableConstant` searched back to the last sharing directive for each
value. The updated rule records changes in source order and looks up the
one in effect at each value, including when checking nested values for
corrections. It also reads the frozen string header once. This change alone
had less than 0.1% effect on the default serial project instruction counts.

The [scaling fixture](../../benchmarks/README.md#where-a-rule-spends-cpu-time)
places an increasing number of constants under a sharing directive, then
turns sharing off for one last assignment. RuboCop and both Fuz builds
found that assignment and agreed on its range and correctability. The
counters use four alternating serial pairs with caching disabled, comparing
the baseline to `e8492fe`. Times use 12 alternating pairs with fresh caches
comparing the baseline to the final build. Both select only this rule.

| Shared constants | Before / after million instructions | Before / after ms | Faster pairs |
| --- | ---: | ---: | ---: |
| 1,000 | 110.77 / 40.54 | 14.66 / 9.20 | 12 of 12 |
| 4,000 | 1,190.63 / 75.33 | 123.92 / 16.03 | 12 of 12 |

### Full-project comparison

The final build (`715c6c9`) also borrows lexer text for alignment, visits
possible block boundaries when checking modifiers and indexes punctuation
used by four spacing checks. These last changes lowered median serial
instructions by another 2.1% on the libraries and 1.8% on Mastodon in four
pairs against `e33d9ca`. The stages ran at different times. The direct
comparison below measures their combined effect.

Both releases produced identical JSON, including edits, on 9,183 files with
52,503 findings. RuboCop agreed on all 4,318 library and 6,086 Mastodon
findings, including locations and correctability. The GitLab comparison
covered 42,099 findings against baseline Fuz only. Its known correctability
difference still excludes it from timings.

Each command used default parallelism, an empty result cache and a warm
filesystem. Order alternated within pairs. The table gives medians from ten
pairs for wall time, six for CPU counters and four for peak process-group
footprint. Time includes producing JSON and exiting.

| Project | Before / after ms | Billion instructions | User + system ms | Peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Libraries | 1,016.51 / 987.99 | 9.46 / 9.27 | 2,455 / 2,430 | 37.02 / 36.66 |
| Mastodon | 552.04 / 525.52 | 6.59 / 6.44 | 1,745 / 1,695 | 39.80 / 39.54 |

The final build retired **about 2% fewer instructions** in both projects.
It used fewer instructions in all six pairs on each. The elapsed-time
signal was weaker on this busy eight-core M2. The final build finished first
in four of ten library pairs and six of ten Mastodon pairs.

The first 12 alternating warm library checks took 80.55 / 83.98 ms.
Fresh checks of Rack's `etag.rb` took 37.84 / 36.12 ms. A second set of
24 pairs gave 44.15 / 44.08 ms warm and 11.07 / 10.94 ms for the single
file. Neither series shows a consistent latency improvement.

A separate library comparison ran all six orders of baseline Fuz, final Fuz
and RuboCop 1.93.0 once each. The medians were 864.31, 984.09 and 25,973.15 ms.
The final build won four of six pairs but had the slower median. Load averages
at the start of the rounds ranged from 42 to 77. **26.4× RuboCop** is the local
result for this run. Reaching 50× at the same RuboCop time would require 519 ms.
All builds here used the standard release flags. These measurements do not
establish the effect on Linux CI or on a profile-guided build.

## Earlier optimization work

The [earlier benchmarks](../performance.md#fresh-ci-run-with-default-rules) compare Fuz and RuboCop. The following review compares **Fuz against earlier versions of itself**. It combines the December 30 code review with two follow-up experiments. At the time of the review, the production changes were on `main` through `a5978b8` and the alpha build was at `561cb94`.

### How close is another 10×?

One group of four rules took about a tenth of the instructions on a file designed to expose repeated scans. On that same file under the default policy, the saving was **20.5%**. On a real 1,010-file project the latest batch saved **2.3%** in one paired instruction sample. Different files trigger different checks. None of these observations establishes a tenfold reduction in overall lint time.

For a 10× speedup, the entire lint step would have to finish in 10% of its current time. Even if every rule became free, Fuz would still have to start, discover files, read and parse the source, and write the report. A useful next profile would measure how much of the total each of those stages takes on a clean CI worker.

## What changed in Blood

Imagine checking whether the braces in `items.map { |item| item.name }` belong to a block. The old hash-syntax check could examine every call in the file for each opening brace. With 800 braces and 800 calls that can mean 640,000 comparisons. The new [hash syntax check](../../src/rules/style/collections/stylecollections_final.blood) records the block openings once. It then looks up each brace in a set. That costs one pass over calls plus one lookup per brace.

Other changes follow the same principle.

- [Mainspring](../../src/mainspring/sites.blood) finds the first method selector in a source range by binary search. A receiver can begin long before its selector, so rules still compare the whole expression before accepting a match.
- [Interpolation lookup](../../src/mainspring/fragments.blood) starts at the relevant byte offset. [Literal checks](../../src/rules/lint/strings/lintstrings_extra.blood) reuse the parsed expression instead of parsing it again. Empty interpolations can have zero length.
- [Safe navigation](../../src/rules/style/meta/stylemeta_safe_index.blood) builds containment indexes on demand. Among spans that start before a position, only the furthest end can change the answer to “does one cover this expression?” Nested and overlapping spans still work.
- [Parentheses](../../src/rules/style/redundant/styleredundant_paren_index.blood) distinguish method and block parameters, statements, arguments, rescue clauses and endless methods. When parentheses only delimit ordinary calls, the rule can skip building the extra grouping tables.
- [Numeric operations](../../src/rules/lint/calls/lintcalls_simple.blood) test the operator and operands before resolving local names. [Number conversions](../../src/rules/lint/strings/lintstrings_calls.blood) look for a plausible conversion before scanning a rescue body. [Length comparisons](../../src/rules/style/meta/stylemeta_ops.blood) consider the opposite operand only when a literal can match.
- [Project rule selection](../../src/project/selection.blood) computes the unconditional rule set once for each configuration. Every file still gets its own options, and path-dependent rules still apply their include and exclude patterns. TODO generation can change the active rules, so it keeps dynamic selection.

## Mac results by workload

[Recorded counters and diagnostic hashes](../../benchmarks/results/2026-12-30-instructions.json) come from Apple M2 release binaries. Both sides used a single worker, disabled the result cache and produced identical JSON and exit status. RuboCop 1.93.0 supplied the reference findings. The comparison includes the path, severity, rule, message, full range, length and correctability, retaining duplicate findings.

The first batch covered expression, interpolation, spacing, block and safe-navigation indexes. The next batch added project selection, numeric, length, interpolation and grouping changes. Each percentage uses its own paired baseline. The early build was a development snapshot before cleanup. The results file identifies the binaries by SHA-256.

| Default policy | Findings | First batch, reduction | Next batch, reduction |
| --- | ---: | ---: | ---: |
| 1,010 files from Rack, RuboCop and a probe | 4,350 | 3.3% | 2.3% |
| One file with 400 mixed methods | 1,601 | 22.3% | 1.5% |
| One file with 800 mixed methods | 3,201 | 33.4% | 2.9% |
| One file with 1,600 mixed methods | 6,401 | 45.5% | 4.9% |
| One file with 3,200 interpolated statements | 0 | 13.9% | 10.5% |

The first comparison uses the median of three observations per build. The next uses one observation per build, so small differences deserve caution. The large methods example repeats a method containing branches, chained calls, blocks, hashes and interpolated strings.

### Why a four-rule result can look so different

In the branch fixture, each method compares a local with a parameter, then checks a collection's length. In the service fixture, a conditional call sits in a rescue block. The four focused checks were `Lint/NumericOperationWithConstantResult`, `Style/ZeroLengthPredicate`, `Lint/SuppressedExceptionInNumberConversion` and `Style/RedundantParentheses`. RuboCop 1.93.0 marks both Lint rules as pending, so the default experiment omits them.

| 800 methods, two rounds per build | Findings | Earlier, million instructions | Current, million instructions | Reduction |
| --- | ---: | ---: | ---: | ---: |
| Branches, four checks | 800 | 1,780 | 177 | 90.0% |
| Branches, default | 3,201 | 1,652 | 1,314 | 20.5% |
| Rescue blocks, four checks | 0 | 321 | 97 | 69.9% |
| Rescue blocks, default | 1,601 | 602 | 590 | 2.0% |

Doubling the branch fixture from 400 to 800 methods grew the four checks' instruction count by 3.52× before the change and 1.70× after it. Two sizes give a useful regression case, but they cannot prove an asymptotic bound for the whole linter. The [counter driver](../../benchmarks/README.md#where-a-rule-spends-cpu-time) generates all four shapes.

## Linux timings and compiler profiles

The Linux experiment measured an **earlier snapshot** of the indexes, before the last batch of Mac changes. The host ran Debian 13 on four x86-64 AMD EPYC virtual CPUs. The library project had 1,009 files and 4,342 findings. It omitted the Mac edit probe. Each run started a new native process and captured JSON through exit. All three builds produced the same bytes and status with empty stderr.

Profile-guided optimization (PGO) teaches the compiler which branches and functions run most often. Training used 45 files from Ruby 3.3.8's `net`, `uri` and `json` libraries. The [build script](../../benchmarks/compatibility/build_pgo.rb) rejects shared input files between training and evaluation. No profiling or Ruby runtime is needed by the resulting binary.

[12 interleaved rounds](../../benchmarks/results/2026-12-30-linux-indexes.json) after one warm-up per binary. Cells show **median / p95 milliseconds**. With 12 observations the nearest-rank p95 is the largest sample.

| Workload | Original | Early indexes | Early indexes and PGO |
| --- | ---: | ---: | ---: |
| Project, cache disabled | 458.59 / 515.56 | 448.24 / 494.44 | 403.55 / 427.62 |
| Same, one worker | 1,667.77 / 1,687.19 | 1,606.56 / 1,654.52 | 1,444.44 / 1,478.11 |
| Project, warm cache | 33.93 / 46.16 | 34.26 / 44.58 | 33.46 / 40.73 |
| One file, 400 nested methods | 91.96 / 109.24 | 80.49 / 87.39 | 71.86 / 80.01 |
| One small file | 3.90 / 4.86 | 4.03 / 6.68 | 4.12 / 6.12 |

The combined change saved about **55 ms (12%)** on the uncached project. The small file became 0.22 ms slower. The warm project changed by under 0.5 ms. In a separate serial profile the early indexes cut total allocation traffic from 2,488 to 1,867 MiB, while peak live heap stayed at 14.1 MiB. Allocation traffic counts every allocation over time.

A [separate experiment on the original code](../../benchmarks/results/2026-12-30-linux-pgo-cache.json) isolated PGO. The uncached median went from 432.57 to 387.81 ms. With PGO off, the disk cache cost 488.83 ms when empty, 481.99 ms when disabled and 32.39 ms when warm. The cold-cache difference was modest on this host. An earlier Mac timing gap alone is weak evidence for changing the cache format. PGO remains an optional build experiment.

## What to borrow from Ruff

- **Keep shared indexes close to the parser.** Ruff [indexes ranges once](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff_python_index/src/indexer.rs#L17-L31) and [dispatches checks as it visits syntax](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff_linter/src/checkers/ast/mod.rs#L1-L22). Fuz already has ordered syntax tables. A useful next experiment is sharing one selector lookup across checks interested in the same method, as in [Ruff's call analysis](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff_linter/src/checkers/ast/analyze/expression.rs#L1730).
- **Make common checks cheap.** Ruff stores [enabled rules in a bit set](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff_linter/src/registry/rule_set.rs#L8-L14) and gives [operators and keywords distinct token kinds](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff_python_ast/src/token.rs#L135). Test a small group first. Fuz supports extension rules and Ruby keywords used as method names. Any faster representation needs to preserve both.
- **Keep the cache contract.** Ruff [uses file metadata](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff/src/cache.rs#L73-L82). Fuz hashes content so same-size edits with preserved timestamps still invalidate the result. Both tools can [process files in parallel](https://github.com/astral-sh/ruff/blob/0.17.8/crates/ruff/src/commands/check.rs#L82). Increasing worker counts does little for the one-large-file case.

The best next test is a second, unrelated Ruby application with a realistic configuration. Check diagnostic equality first. Then compare complete lint steps with new and restored caches separately, including small files and peak memory.
