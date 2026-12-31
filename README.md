# Fuz

**A lightning-fast Ruby linter and formatter.**

Fuz brings linting, autofixes and formatting together in one native binary.
Run it on the files you’ve touched, then check the whole project in CI.

- 💎 **1,037 built-in rules** covering Ruby, Rails, RSpec and more.
- ⚙️ **Keep your RuboCop setup** with support for `.rubocop.yml` and inline directives.
- ⌨️ **Swap `rubocop` for `fuz`** in your scripts. Keep flags like `--only`, `--except` and `--format json`.
- 🎯 **Check your changes** with `--changed`, including untracked files.
- 🛠️ **Review fixes** with `--diff` before applying them with `--fix`.
- 📦 **Reuse cached results** for files whose contents and settings haven’t changed.

## Benchmarks

We benchmarked Fuz on two popular open-source Ruby projects, GitLab and
Mastodon, and a test set of 1,000 Ruby files from the RuboCop and Rack gems.

Fuz matched **all 52,503 findings** RuboCop reported across the three samples.\*

![macOS lint times relative to RuboCop for each sample. Fuz was 22.6× faster on GitLab, 21.3× on Mastodon and 21.0× on 1,000 Ruby library files.](docs/assets/benchmarks.svg)

Median peak memory on Apple M2 across four runs with empty result caches, including all workers.\*

| Sample | Fuz | RuboCop |
| --- | ---: | ---: |
| GitLab | 161 MiB | 1,143 MiB |
| Mastodon | 40 MiB | 634 MiB |
| 1,000 Ruby library files | 38 MiB | 714 MiB |

<details>
<summary>* How we measured speed, memory and accuracy</summary>

We ran Fuz 0.5.0 and RuboCop 1.93.0 with the same core defaults on an Apple M2.
Both tools reported 42,099 findings in GitLab’s `app/` directory, 6,086 in
Mastodon’s `app/` directory and 4,318 in the library test set.

Times are medians of four runs with empty result caches, from startup through
JSON output. Each pair of bars is scaled to RuboCop’s time for that sample.
For memory, we ran each tool four more times per sample with empty result
caches, alternating which tool ran first. We sampled the combined physical
memory of each tool and its workers every 5 ms and report the median peak.
Both tools wrote JSON. RuboCop ran without its server.

We compared each finding’s rule, file, source range, message, severity and
correctability after normalizing paths and rule prefixes in messages.
Raw results for [timing and findings](benchmarks/results/2026-12-30-large-projects.json) and [memory](benchmarks/results/2026-12-31-large-projects-memory.json).

</details>

## Getting started

```sh
gem install fuz
fuz check .
```

> [!IMPORTANT]
> Fuz is in alpha. Commit your changes or keep a backup before applying fixes or formatting files.

Prebuilt gems support Apple Silicon Macs and x86-64 Linux.
[Check system requirements](RELEASE_NOTES.md#get-started).

> [!TIP]
> For the fastest startup, use RubyGems **3.5.19+** with plugins enabled.
> With one Fuz version installed, `gem install fuz` can link directly to
> the native binary. Older RubyGems versions use a Ruby launcher.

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

## Why it’s fast

🚀 **Written in [Blood](https://blood-lang.org/).** Fuz compiles to native code
and checks files in parallel within a single process. The linter runs without
loading your app’s gems or starting a background server.

🗂️ **Rules share the parser’s work.** Fuz indexes method calls, definitions
and source locations as it parses Ruby. A rule that checks method calls can
go straight to that index instead of walking the entire syntax tree again.

⚙️ **Your configuration determines the work.** Fuz selects the common set of
rules once per configuration, then applies file-specific exclusions. It skips
inactive rule groups and builds some indexes only when a check needs them.

⚡ **Repeat runs skip unchanged files.** The cache stores findings, so Fuz can
report them again without parsing the file. The benchmarks above start with
that cache empty.

## Coming from RuboCop

**Replace `rubocop` with `fuz` in your CI command.** Keep the same flags,
rule names, `.rubocop.yml` and inline directives.

```sh
fuz --only Lint,Layout --format json lib
```

Fuz targets RuboCop 1.93.0. It currently includes **613 core rules** and
**424 rules from nine extensions** covering Rails, RSpec, RSpec Rails,
Performance, Minitest, Capybara, Factory Bot, Rake and Thread Safety.

Fuz can’t currently execute arbitrary Ruby plugins or configuration code.
Some fixes are more conservative, so compare results on your project before
switching CI.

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
