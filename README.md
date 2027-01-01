# Fuz

Fuz is a native Ruby linter and formatter. It reads your RuboCop
configuration and runs without starting Ruby or loading your application.

**Fuz is in alpha.** Keep RuboCop as your required CI check while you
[compare results](#coming-from-rubocop). See the [release notes](RELEASE_NOTES.md)
for known differences and the [changelog](CHANGELOG.md) for recent changes.

- 💎 **1,047 built-in rules** covering Ruby, Rails, RSpec and more.
- ⚙️ **Keep your RuboCop setup** with support for `.rubocop.yml` and inline directives.
- ⌨️ **Use the RuboCop flags you know**, including `--only`, `--except` and `--format json`.
- 🎯 **Check your changes** with `--changed`, including untracked files.
- 🛠️ **Review fixes** with `--diff` before applying them with `--fix`.
- 📦 **Reuse cached results** for files whose contents and settings haven’t changed.

## Benchmarks

Fuz 0.5.5 delivered a **30×+ speedup over RuboCop**<sup>*</sup> in all three
benchmarks, measured by median lint time with empty result caches.

We checked the `app/` directories of GitLab and Mastodon and 1,000 files from
the RuboCop and Rack gems. Both tools agreed on all **52,503 findings**.

![Median lint time for Fuz versus RuboCop. GitLab 1.57 s vs 69.64 s (44.2×). Mastodon 218 ms vs 7.33 s (33.6×). Ruby libraries 283 ms vs 9.97 s (35.3×).](docs/assets/benchmarks.svg)

![Median peak memory for Fuz versus RuboCop. GitLab 166 MiB vs 1,148 MiB (86% less). Mastodon 41 MiB vs 630 MiB (93% less). Ruby libraries 37 MiB vs 681 MiB (95% less).](docs/assets/memory.svg)

<details>
<summary>* Benchmark results and methodology</summary>

| Sample | Files | Fuz median | RuboCop median | Speedup | Pairs ≥30× |
| --- | ---: | ---: | ---: | ---: | ---: |
| GitLab | 6,882 | 1.57 s | 69.64 s | **44.2×** | 5 of 6 |
| Mastodon | 1,301 | 218 ms | 7.33 s | **33.6×** | 5 of 6 |
| Ruby libraries | 1,000 | 283 ms | 9.97 s | **35.3×** | 5 of 6 |

Speedup is RuboCop’s median wall time divided by Fuz’s, using unrounded
times. Each bar pair uses RuboCop’s time for that sample as its scale.

We timed six runs per tool per sample on an Apple M2 Mac with little
background activity, alternating which tool ran first.
Timing covered startup through JSON output and exit. Each run used an empty
result cache and a warm filesystem cache. We paused Spotlight indexing
(`corespotlightd`) and crash reporting (`ReportCrash`) and waited for at least
85% idle CPU over one second before each command. Median estimated background CPU
usage was 5.8% of total capacity for GitLab and 5.9% across the other two
samples.

We used release builds of Fuz 0.5.5 (`e42c28f` for GitLab and `26dd466` for
the other samples) and RuboCop 1.93.0 with Ruby 3.4.3. Both tools used the
same default core rules, their usual parallelism and JSON output. RuboCop
ran without its server.

We compared each finding’s file, rule, source range, message, severity and
correctability before timing and on every run. We normalized paths and rule
prefixes in messages. Both tools agreed on 42,099 findings in GitLab, 6,086
in Mastodon and 4,318 in the libraries.

For memory, we sampled each tool and its workers together every 5 ms and
took the median peak across four separate runs. GitLab used the same build
as its timing runs. The other two memory measurements came from an earlier
Fuz 0.5.5 build with other workloads active.

[GitLab timings and memory](benchmarks/results/2026-12-31-mac-m2-gitlab.json) ·
[Mastodon and library timings](benchmarks/results/2026-12-31-mac-m2.json) ·
[Earlier timings and memory results](benchmarks/results/2026-12-31-large-projects.json) ·
[Run the benchmarks](benchmarks/README.md#repository-benchmarks)

</details>

## Getting started

Choose a [platform package](ALPHA.md) for Apple Silicon or x86-64 Linux,
or [build from source](docs/development.md#build-from-source). For versions
published on RubyGems, run `gem install fuz`.

Start with a read-only check and preview fixes before applying them.

```sh
fuz check .
fuz check --diff
```

Commit your changes or keep a backup before applying fixes or formatting files.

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
and matching delimiters as it parses Ruby. Layout and method rules can look
up a closing parenthesis without scanning the same tokens again.

⚙️ **Your configuration determines the work.** Fuz selects the common set of
rules once per configuration, then applies file-specific exclusions. It skips
inactive rule groups and builds some indexes only when a check needs them.

⚡ **Repeat runs skip unchanged files.** The cache stores findings, so Fuz can
report them again without parsing the file. The benchmarks above start with
that cache empty.

## Coming from RuboCop

Run both tools on the same files with the same rule selection. Compare
the findings, exit status and any configuration warnings.

```sh
rubocop --only Lint,Layout --format json lib
fuz --only Lint,Layout --format json lib
```

Fuz targets RuboCop 1.93.0. It currently includes **613 core rules** and
**434 rules from eleven extensions** covering Rails, RSpec, RSpec Rails,
Performance, Minitest, Capybara, Factory Bot, Rake, Thread Safety, Packaging and I18n.

Fuz treats configuration as data. It cannot execute custom Ruby plugins or
configuration code. Some fixes are more conservative. See the
[compatibility guide](docs/compatibility.md) for details.

## Contributing

[Report a bug or request a feature](https://github.com/TristanLaR/fuz/issues/new/choose)
with a small Ruby example. For suspected vulnerabilities, follow the
[private reporting instructions](SECURITY.md).

The [contributor guide](CONTRIBUTING.md) covers setup and review.
[Follow a file through Fuz](docs/architecture.md) or
[trace your first rule](docs/first-rule.md) from Ruby input to a regression test.

## Acknowledgements

- [Charlie Marsh](https://github.com/charliermarsh) and the team at [Astral](https://astral.sh/)
  for [Ruff](https://github.com/astral-sh/ruff), the inspiration for Fuz’s focus on speed and a single CLI.
- The [RuboCop](https://github.com/rubocop/rubocop) community and
  [extension maintainers](RUBOCOP-PLUGIN-LICENSES.txt) for the rules, configuration
  conventions and test cases that guide Fuz’s compatibility work.
- The [Blood project](https://github.com/anomalyco/blood) for the compiler and runtime behind Fuz’s native binary.

## License

[MIT](LICENSE)
