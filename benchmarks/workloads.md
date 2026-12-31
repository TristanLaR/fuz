# Comparing two Fuz releases

Use one quiet Mac with Ruby 3.4 and Fiddle. Run from the checkout containing
this harness. Choose two commits that support the same Blood toolchain
(0.0.28 in this checkout), JSON format and v1 result cache. Use the same
Clang, generic CPU target, optimization level 3 and thin LTO for both.
Leave PGO disabled. Save the resolved revisions and compiler version with
the JSON. The driver records executable hashes but cannot infer build flags.

```sh
set -eu
work=$(mktemp -d)
export BLOOD_CC="${BLOOD_CC:-$HOME/.blood/local/clang}" BLOOD_CPU=generic
"$BLOOD_CC" --version > "$work/compiler.txt"
for rev in main HEAD; do
  git rev-parse "$rev" >> "$work/revisions.txt"
  mkdir "$work/$rev"
  git archive "$rev" | tar -x -C "$work/$rev"
  (cd "$work/$rev" && blood load . && blood build --release --opt 3 --lto thin -o fuz)
done
ruby benchmarks/compatibility/repository_sources.rb --workloads "$work/archives"
BASE_FUZ_BIN="$work/main/fuz" FUZ_BIN="$work/HEAD/fuz" RUNS=20 \
  ruby benchmarks/compatibility/workloads.rb "$work/archives" > "$work/pair.json"
ruby benchmarks/compatibility/workload_report.rb "$work/pair.json"
```

The [source loader](compatibility/repository_sources.rb) pins commits,
file counts and SHA-256 hashes of paths, contents and executable flags.
Small is Rack lib (49 files), medium is Mastodon app (1,301), and large
is GitLab app (6,882). The applications reuse the [#9](https://github.com/TristanLaR/fuz/pull/9)
corpora. Compare changes within each row to see whether costs grow on larger
projects. Different code and finding densities make this an imperfect
scaling test. Use the [single-class experiment](README.md#cache-pressure-and-large-classes)
to vary size alone.

Both releases use core defaults with pending rules and project indexing
disabled. Before timing any project, both must inspect every expected path,
pass summary and exit checks and emit byte-identical JSON including edits
on all projects. Debug traces must show every miss then every hit. Each
subsequent sample repeats the output checks. A discrepancy aborts the report.
This tests agreement between revisions. Use the [repository comparison](README.md#repository-benchmarks)
for independent RuboCop validation.

Cold starts with a fresh result directory each time. Warm reuses a primed
directory per build and project. Filesystem caches remain warm. Each pair
alternates launch order across rounds. The monotonic timer includes startup,
JSON capture and exit. The [memory sampler](compatibility/macos_memory.rb)
runs four additional pairs per state, sampling concurrent group footprint
every 5 ms and recording process peak RSS separately. Brief peaks can be missed.
Keep the raw JSON with host details, load averages before and after, input sizes, output hashes and all samples.

## Illustrative report excerpt

Synthetic values only. Each cell shows median ± median absolute deviation
(MAD). Change uses wall time. MiB refers to peak group footprint.

| Project | Files | Bytes | Cache | Findings | Base ms | Head ms | Change | Base MiB | Head MiB |
|---|---:|---:|---|---:|---:|---:|---:|---:|---:|
| rack | 49 | 300000 | cold | 20 | 20.00 ± 0.40 | 24.00 ± 0.50 | +20.0% | 15.0 ± 0.2 | 15.2 ± 0.3 |
| rack | 49 | 300000 | warm | 20 | 5.00 ± 0.20 | 5.10 ± 0.30 | +2.0% | 9.0 ± 0.1 | 9.0 ± 0.1 |
| mastodon | 1301 | 4000000 | cold | 900 | 200.00 ± 4.00 | 204.00 ± 5.00 | +2.0% | 40.0 ± 1.0 | 41.0 ± 1.0 |
| mastodon | 1301 | 4000000 | warm | 900 | 40.00 ± 1.00 | 40.00 ± 1.00 | +0.0% | 24.0 ± 0.5 | 24.0 ± 0.5 |
| gitlab | 6882 | 24000000 | cold | 5000 | 1500.00 ± 25.00 | 1515.00 ± 22.00 | +1.0% | 160.0 ± 3.0 | 162.0 ± 3.0 |
| gitlab | 6882 | 24000000 | warm | 5000 | 300.00 ± 6.00 | 303.00 ± 5.00 | +1.0% | 90.0 ± 2.0 | 91.0 ± 2.0 |

Investigate a median increase above both 10% and three times the larger
MAD in that row and metric. For time also require more than 2 ms. Here only
Rack cold time crosses those thresholds. This heuristic is a screening rule.
Inspect paired samples for outliers and order effects, then repeat on the
same idle machine with build order reversed. Confirm the same build loses
again before calling a regression, especially with only four memory pairs.
