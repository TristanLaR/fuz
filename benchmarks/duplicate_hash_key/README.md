# Single-file Lint/DuplicateHashKey comparison

The [original baseline](../baseline.json) covers eight rules. This separate
comparison enables only `Lint/DuplicateHashKey` and uses one source file per
project. The Ruby scripts and both reference tools are for development.
Sweep runs as a native executable.

## Local results

[Raw timings](results.json) cover 30 measured launches per tool per
scenario on an Apple M2 with Blood 0.0.19, Ruby 3.4.3 and Bundler 2.6.8.
Each cell shows median / p95 wall time in milliseconds.

| One file | Sweep 0.1.0 | NitroCop pre12 native | RuboCop 1.93.0 via Bundler |
| --- | ---: | ---: | ---: |
| Changed every run | 4.536 / 5.186 | 21.180 / 21.495 | 516.467 / 529.461 |
| Unchanged duplicate | 4.536 / 5.502 | 19.999 / 21.080 | 514.777 / 530.694 |
| Unchanged clean | 4.490 / 4.958 | 20.010 / 20.304 | 516.001 / 531.177 |

Sweep met the 20 ms median target on the changed file. The machine was
in normal use. Treat these as local observations and repeat measurements
on the same machine to assess a regression.

## Reproduce

Build the [release executable](../../README.md#develop) first. With Ruby 3.4
or later and Bundler available, run the following from the Sweep package
root. The launchers use the existing [lockfile](../Gemfile.lock) and install
missing dependencies in `benchmarks/vendor/`.

```sh
ruby tests/cli.rb
./benchmarks/duplicate_hash_key/parity
./benchmarks/duplicate_hash_key/parity --json
RUNS=30 ./benchmarks/duplicate_hash_key/bench --output /tmp/sweep-run.json
```

The default executable is `./sweep`. Set `SWEEP_BIN` to test another trusted
build. Use `parity --reference-only` to check the pinned tools without Sweep.
The benchmark writes JSON to stdout unless given a new path with `--output`.
It refuses to overwrite an existing file. Use `--cases all` to measure all
eligible fixed inputs or `--cases nested_hashes.rb,comments.rb` to choose a
subset. The changed-file scenario runs unless you pass `--no-edit-probe`.

## Compatibility

The [23 fixtures](fixtures/) cover key spellings, primitive keys, nesting,
method arguments, comments, inline directives, multibyte columns, repeated
keys, multiline strings, clean files and partial edits. The compact
[reference data](reference.json) records the observations for RuboCop
1.93.0 targeting Ruby 3.4. Each range contains start line, start column, end
line and end column. All four numbers are one-based. The endpoint is
exclusive, so RuboCop's inclusive last column increases by one. Sweep and
RuboCop both report `[1, 15, 1, 22]` for the second key in
`{ timeout: 5, timeout: 30 }`.

* Sweep matched all 23 warnings across 20 valid files, including five
  clean files. The comparison checks path, rule, severity, message, both
  endpoints, exit status and completion.
* All three malformed files produced `complete: false` and status 2 from
  Sweep. For an unclosed hash and a truncated pair, both parsers point to
  the opening brace. For an unterminated string, Sweep points to its
  opening quote. RuboCop reports two parser errors and exits 1.
* Native NitroCop 0.0.1.pre12 supplies a line and zero-based column without
  an end position. The runner checks the converted start, path when present,
  rule, severity, message, counts, skipped rules and status. NitroCop missed
  four warnings on three files with equivalent keys spelled differently
  and returned 0 on the three malformed files. The runner excludes those
  six files from timing. The other 17 fixtures agree on the fields available
  from all three tools.

The offline CLI suite tests the recorded ranges. The live comparison also
checks the pinned tools against those expectations. An unexpected diagnostic,
status, skipped check or message on stderr aborts the comparison.

## Measurement

Each tool reads the same path and bytes. Two fixed inputs exercise a clean
check and the duplicate `timeout` example with warm caches. The third
scenario edits the file on every invocation by changing values and shifting
the reported line. Before measuring, the runner checks every fixture and
every revision of the changed file in fresh projects. It validates the
output of every measured invocation too.

Each scenario gets a separate temporary project, isolated tool caches,
one untimed warmup and rotating sequential tool order. A monotonic clock
measures launch through JSON capture and exit. Preparing files, initializing
NitroCop, and parsing and comparing output in the harness happen outside the
timer. RuboCop uses `bundle exec rubocop --no-server`. NitroCop and Sweep
run their native binaries directly. The different launchers and JSON
formats contribute to the measured times.

The median averages the two central values for an even sample count. P95
uses the nearest rank. These small inputs measure single-file CLI latency.
They do not establish project throughput, memory usage, full Ruby syntax
coverage or compatibility with project configuration and plugins.
