# Fuz

**A lightning-fast Ruby linter and formatter.**

Fuz linted **1,000 Ruby files in under a second** on both macOS and Linux,
with an empty cache. One native binary handles linting, autofixes and
formatting, from a quick check before a commit to a full Rails app in CI.

```sh
gem install fuz
fuz check .
```

> [!IMPORTANT]
> Fuz is in alpha. Commit your changes or keep a backup before applying fixes or formatting files.

## Benchmarks

Fuz ran **18.6–22.6× faster than RuboCop** across three samples on two
platforms. Both tools reported the same findings, including all **42,099**
in GitLab’s `app/` directory.

![macOS lint times relative to RuboCop for each sample. Fuz was 22.6× faster on GitLab, 21.3× on Mastodon and 21.0× on 1,000 Ruby library files.](docs/assets/benchmarks.svg)

On the 1,000-file macOS run, Fuz used **38 MiB** of peak memory across
all processes. RuboCop used **714 MiB**.

<details>
<summary>Timings and methodology for macOS and Linux</summary>

| Platform | Sample | Fuz | RuboCop | Speedup |
| --- | --- | ---: | ---: | ---: |
| macOS | GitLab | 3.43 s | 77.66 s | 22.6× |
| macOS | Mastodon | 456 ms | 9.70 s | 21.3× |
| macOS | Ruby libraries | 606 ms | 12.74 s | 21.0× |
| Linux | GitLab | 2.12 s | 43.92 s | 20.7× |
| Linux | Mastodon | 314 ms | 5.95 s | 18.9× |
| Linux | Ruby libraries | 398 ms | 7.42 s | 18.6× |

Each time is the median of four runs from startup through JSON output,
with empty result caches. Fuz 0.5.0 and RuboCop 1.93.0 ran the same core
defaults on GitLab and Mastodon’s `app/` directories and a fixed sample of
1,000 library files from the RuboCop and Rack gems. The chart scales each
pair to RuboCop’s time for that sample. Memory figures are medians of
separately sampled peak process-group footprints.

Raw results for [macOS on Apple M2](benchmarks/results/2026-12-30-large-projects.json)
and [Linux on x86-64](benchmarks/results/2026-12-30-large-projects-linux.json).

</details>

## Why it’s fast

- **Native execution.** The linter runs without a Ruby VM or a background server.
- **Parallel checks.** A single process checks multiple files concurrently.
- **Shared indexes.** Rules reuse the parser’s index of calls, definitions and source locations.
- **Incremental checks.** Fuz reuses cached results when file contents and settings are unchanged.

## Usage

The gem supports Apple Silicon on macOS 15+ and x86-64 Linux with glibc 2.36+.

> [!TIP]
> For the fastest startup, use the latest RubyGems with plugins enabled
> (tested with 4.1.4). With one Fuz version installed, the plugin can run
> the binary directly. Other setups use a Ruby launcher.

```sh
fuz check .                # Lint the project
fuz check --changed        # Check modified and untracked files
fuz check --diff           # Preview fixes
fuz check --fix            # Apply safe fixes
fuz fmt --check            # Check formatting without writing files
fuz fmt lib                # Format files in lib/
fuz check --format json .  # Get machine-readable results
```

By default, `fuz check` exits with `0` for a clean run, `1` for findings and `2`
for an error or incomplete check.

## Coming from RuboCop

Keep your `.rubocop.yml`, inline directives and rule names. For a CI job
that collects JSON, the change can be one word.

```diff
-rubocop --only Lint,Layout --format json lib
+fuz --only Lint,Layout --format json lib
```

Fuz targets RuboCop 1.93.0 with 613 core rules and 424 rules from nine
bundled extensions. It can't run custom Ruby rules or executable
configuration. Some fixes are more conservative, so compare the results
on your project before switching CI.

## Contributing

Want support for a plugin or custom rule? [Open an issue](https://github.com/TristanLaR/fuz/issues/new)
with a small example and the expected result. Native rule ports are welcome as pull requests.

For bug reports, include a small Ruby example, the command you ran,
`fuz --version`, relevant settings and what you expected.

For pull requests, add a regression test and run `blood check`, `blood test`
and `blood lint`. The parser lives in `src/mainspring/` and the rules in
`src/rules/`.

## License

MIT
