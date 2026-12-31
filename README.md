# Fuz

**A lightning-fast Ruby linter and formatter.**

- ⚡ **1,000 Ruby files in under a second** on macOS and Linux, even with an empty cache.
- 💎 **One native binary** for linting, formatting and autofixes. Install it with `gem install fuz`.
- 📏 **1,037 built-in rules**, including native ports of Rails, RSpec and Performance checks.
- 🛠️ **Preview fixes** with `--diff` or apply safe fixes with `--fix`.
- 🎯 **Check just your changes** with `--changed`, including untracked files.
- 📦 **Built-in caching** skips analysis when your code and settings stay the same.
- 🤝 **RuboCop compatibility** lets you keep your rule names, configuration and inline directives.

Fuz aims to make a full project check quick enough to run before every push.
The same command works in CI, even on a fresh runner without your app’s gems.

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

## Getting started

```sh
gem install fuz
fuz check .
```

> [!IMPORTANT]
> Fuz is in alpha. Commit your changes or keep a backup before applying fixes or formatting files.

The gem supports Apple Silicon on macOS 15+ and x86-64 Linux with glibc 2.36+.

> [!TIP]
> For the fastest startup, use the latest RubyGems with plugins enabled
> (tested with 4.1.4). With one Fuz version installed, the plugin can run
> the binary directly. Other setups use a Ruby launcher.

## Usage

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

## Why it’s fast

Fuz compiles to native code and checks files in parallel in one process.
The linter doesn’t need to boot Ruby, load your application or keep a server running.

**Rules share the parser’s work.** Fuz indexes method calls, definitions
and source locations as it parses Ruby. A rule that checks method calls can
go straight to that index instead of walking the entire syntax tree again.

**Your configuration determines the work.** Fuz selects the common set of
rules once per configuration, then applies file-specific exclusions. It skips
inactive rule groups and builds some indexes only when a check needs them.

**Repeat runs skip unchanged files.** The cache stores findings, so Fuz can
report them again without parsing the file. The benchmarks above start with
that cache empty.

## Coming from RuboCop

Keep your `.rubocop.yml`, inline directives and rule names. For a CI job
that collects JSON, the change can be one word.

```diff
-rubocop --only Lint,Layout --format json lib
+fuz --only Lint,Layout --format json lib
```

Fuz targets RuboCop 1.93.0 with **613 core rules** and **424 rules** from
nine extensions covering Rails, RSpec, RSpec Rails, Performance, Minitest,
Capybara, Factory Bot, Rake and Thread Safety.

Fuz can’t execute arbitrary Ruby plugins or configuration code. Some fixes
are more conservative, so compare results on your project before switching CI.

## Contributing

Want support for a plugin or custom rule? [Open an issue](https://github.com/TristanLaR/fuz/issues/new)
with a small example and the expected result. Native rule ports are welcome as pull requests.

For bug reports, include a small Ruby example, the command you ran,
`fuz --version`, relevant settings and what you expected.

For pull requests, add a regression test and run `blood check`, `blood test`
and `blood lint`. The parser lives in `src/mainspring/` and the rules in
`src/rules/`.

## Acknowledgements

- [Charlie Marsh](https://github.com/charliermarsh) and the team at [Astral](https://astral.sh/)
  for [Ruff](https://github.com/astral-sh/ruff), the inspiration for Fuz’s focus on speed and a single CLI.
- The [RuboCop](https://github.com/rubocop/rubocop) community and
  [extension maintainers](RUBOCOP-PLUGIN-LICENSES.txt) for the rules, configuration
  conventions and test cases that guide Fuz’s compatibility work.
- The Blood project for the compiler and runtime behind Fuz’s native binary.

## License

[MIT](LICENSE)
