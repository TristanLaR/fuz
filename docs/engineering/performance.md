# Where Fuz spends time

Checking one edited file, linting a whole project in CI and analyzing one very large Ruby class exercise different parts of Fuz. For CI, the most useful number is **time from starting the linter to receiving its complete report**. To improve a rule, counting CPU instructions helps isolate repeated work without charging the rule for time the machine spent on other jobs.

The [earlier benchmarks](../performance.md#fresh-ci-run-with-default-rules) compare Fuz and RuboCop. This review compares **Fuz against earlier versions of itself**. It combines the December 30 code review with two follow-up experiments. At the time of the review, the production changes were on `main` through `a73de1f` and the alpha build was at `3df6e46`.

## How close is another 10×?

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
