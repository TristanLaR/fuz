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

Run the same binary on both sides first to estimate measurement noise.

Investigate a median increase above both 10% and three times the larger
median absolute deviation (MAD) for that metric. For time also require more than 2 ms. Inspect paired samples for outliers and order effects, then repeat on an
idle machine with build order reversed before calling a regression.
