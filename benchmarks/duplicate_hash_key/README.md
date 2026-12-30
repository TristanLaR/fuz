# Single-file Lint/DuplicateHashKey comparison

The [original baseline](../baseline.json) covers eight rules. This separate
comparison enables only `Lint/DuplicateHashKey` and uses one source file per
project. The Ruby scripts and reference tools are for development.
Fuz runs as a native executable.

Parity and timing default to pinned RuboCop with its server disabled and
native Fuz. Set `WITH_NITROCOP=1` on either launcher to include NitroCop
and reproduce the historical comparison.

See [current timings](../../docs/performance.md) for the release measurements.
[Earlier samples](results.json) used the original tool selection.

## Reproduce

Build the [release executable](../../docs/development.md#build-from-source) first. With Ruby 3.4
or later and Bundler available, run the following from the Fuz package
root. The launchers use the existing [lockfile](../Gemfile.lock) and install
missing dependencies in `benchmarks/vendor/`.

```sh
ruby tests/cli.rb
./benchmarks/duplicate_hash_key/parity
./benchmarks/duplicate_hash_key/parity --json
RUNS=30 ./benchmarks/duplicate_hash_key/bench --output /tmp/fuz-run.json
```

The default executable is `./fuz`. Set `FUZ_BIN` to test another trusted
build. Use `parity --reference-only` to check RuboCop alone by default.
The benchmark writes JSON to stdout unless given a new path with `--output`.
It refuses to overwrite an existing file. Use `--cases all` to measure all
20 valid fixtures by default or `--cases nested_hashes.rb,comments.rb` to choose a
subset. The changed-file scenario runs unless you pass `--no-edit-probe`.

## Compatibility

The [23 fixtures](fixtures/) cover key spellings, primitive keys, nesting,
method arguments, comments, inline directives, multibyte columns, repeated
keys, multiline strings, clean files and partial edits. The compact
[reference data](reference.json) records the observations for RuboCop
1.93.0 targeting Ruby 3.4. Each range contains start line, start column, end
line and end column. All four numbers are one-based. The endpoint is
exclusive, so RuboCop's inclusive last column increases by one. Fuz and
RuboCop both report `[1, 15, 1, 22]` for the second key in
`{ timeout: 5, timeout: 30 }`.

* Fuz matched all 23 warnings across 20 valid files, including five
  clean files. The comparison checks path, rule, severity, message, both
  endpoints, exit status and completion.
* All three malformed files produced `complete: false` and status 2 from
  Fuz. For an unclosed hash and a truncated pair, both parsers point to
  the opening brace. For an unterminated string, Fuz points to its
  opening quote. RuboCop reports two parser errors and exits 1.

Only the 20 valid files participate in the default timing run. All three
malformed files are checked before timing.

The offline CLI suite tests the recorded ranges. The live comparison also
checks the pinned RuboCop release against those expectations. An unexpected diagnostic,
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
measures launch through JSON capture and exit. File preparation and output validation happen outside the timer.
RuboCop uses `bundle exec rubocop --no-server`. NitroCop and Fuz
run their native binaries directly. The different launchers and JSON
formats contribute to the measured times.

The median averages the two central values for an even sample count. P95
uses the nearest rank. These small inputs measure single-file CLI latency.
They do not establish project throughput, memory usage, full Ruby syntax
coverage or compatibility with project configuration and plugins.
