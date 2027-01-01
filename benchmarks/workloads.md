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

## Control run

The [recorded control](results/2026-12-31-workload-control.json) used two copies
of the same `a833806` executable. Both returned identical JSON in every cache
state. This measures noise on a busy Apple M2 during local verification.
Each cell shows median ± median absolute deviation (MAD). The change column
uses wall time. Memory is the peak footprint of the process group.

| Project | Files | Bytes | Cache | Findings | Base ms | Head ms | Change | Base MiB | Head MiB |
|---|---:|---:|---|---:|---:|---:|---:|---:|---:|
| rack | 49 | 300222 | cold | 3386 | 152.11 ± 68.87 | 165.68 ± 75.93 | +8.9% | 25.0 ± 0.5 | 24.2 ± 0.2 |
| rack | 49 | 300222 | warm | 3386 | 80.48 ± 18.82 | 91.73 ± 25.27 | +14.0% | 15.6 ± 0.3 | 15.4 ± 0.1 |
| mastodon | 1301 | 1938681 | cold | 6086 | 1555.68 ± 242.55 | 1579.33 ± 174.53 | +1.5% | 41.9 ± 0.1 | 42.5 ± 0.2 |
| mastodon | 1301 | 1938681 | warm | 6086 | 400.98 ± 69.44 | 387.85 ± 100.59 | -3.3% | 36.1 ± 0.2 | 35.8 ± 0.3 |
| gitlab | 6882 | 13929738 | cold | 42099 | 5185.26 ± 847.77 | 5529.55 ± 1253.26 | +6.6% | 177.3 ± 0.6 | 175.0 ± 1.6 |
| gitlab | 6882 | 13929738 | warm | 42099 | 817.38 ± 77.32 | 783.58 ± 75.70 | -4.1% | 161.0 ± 0.1 | 160.9 ± 0.3 |

Investigate a median increase above both 10% and three times the larger
MAD in that row and metric. For time also require more than 2 ms. The
warm Rack difference exceeds 10% here but falls within normal variation.
Inspect paired samples for outliers and order effects, then repeat on an
idle machine with build order reversed before calling a regression.
