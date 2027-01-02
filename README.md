# Fuz

Fuz is a native Ruby linter and formatter. It reads your RuboCop
configuration and runs without starting Ruby or loading your application.

**Fuz is in alpha.** Keep RuboCop as your required CI check while you
[compare results](#coming-from-rubocop). See the [wiki](https://github.com/TristanLaR/fuz/wiki) and [releases](https://github.com/TristanLaR/fuz/releases).

- 💎 **1,047 built-in rules** covering Ruby, Rails, RSpec and more.
- ⚙️ **Keep your RuboCop setup** with support for `.rubocop.yml` and inline directives.
- ⌨️ **Use the RuboCop flags you know**, including `--only`, `--except` and `--format json`.
- 🎯 **Check your changes** with `--changed`, including untracked files.
- 🛠️ **Review fixes** with `--diff` before applying them with `--fix`.
- 📦 **Reuse cached results** for files whose contents and settings haven’t changed.

## Benchmarks

Fuz ran **more than 20× faster than RuboCop** on all five projects
and used **80–94% less peak memory**.\*

![Median lint time for Fuz 0.6.0 versus RuboCop 1.93.0. GitLab 1.33 s vs 37.49 s (28.1×). Mastodon 193 ms vs 4.96 s (25.7×). Discourse 351 ms vs 8.38 s (23.9×). Homebrew 562 ms vs 12.74 s (22.7×). Rails 415 ms vs 8.75 s (21.1×).](docs/assets/benchmarks.svg)

![Median peak memory for Fuz 0.6.0 versus RuboCop 1.93.0. GitLab 193 MiB vs 1,073 MiB (82% less). Mastodon 40 MiB vs 632 MiB (94% less). Discourse 111 MiB vs 770 MiB (86% less). Homebrew 168 MiB vs 850 MiB (80% less). Rails 157 MiB vs 805 MiB (80% less).](docs/assets/memory.svg)

<details>
<summary>* Benchmark details</summary>

Fuz 0.6.0 and RuboCop 1.93.0 matched all 155,695 findings and their
autofix availability across 12,492 Ruby files.

Apple M2, same rules, fresh caches. Median of five timed runs after two
warm-ups. Peak memory includes workers and is the median of four separate runs.

[View benchmark data](benchmarks/results/2027-01-01-five-projects-m2-autofix.json)

</details>

## Getting started

Install with `gem install fuz` on Apple Silicon (macOS 15+) or x86-64 Linux
(glibc 2.36+). See [installation](https://github.com/TristanLaR/fuz/wiki/Installation) for standalone packages
and [development](https://github.com/TristanLaR/fuz/wiki/Development) for source builds.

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

## For your agents

Your coding agent can run Fuz from the terminal after each edit. Once you’ve installed Fuz, add this to your project’s `AGENTS.md` so the agent can catch mistakes before it hands the work back to you.

```markdown
After editing Ruby files, run `fuz check --changed` from the project root.
Preview fixes with `fuz check --diff --changed`.
Fix only the issues you introduced, then run the check again.
```

[Claude Code](https://code.claude.com/docs/en/memory#agentsmd) can read `AGENTS.md` directly. If you already use `CLAUDE.md`, add `@AGENTS.md` on its own line there to share the same instructions.

[MCP](https://github.com/TristanLaR/fuz/wiki/Editors#mcp) is optional.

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
[compatibility guide](https://github.com/TristanLaR/fuz/wiki/RuboCop) for details.

## Contributing

[Report a bug or request a feature](https://github.com/TristanLaR/fuz/issues/new/choose)
with a small Ruby example. For suspected vulnerabilities, follow the
[private reporting instructions](SECURITY.md).

See the [development guide](https://github.com/TristanLaR/fuz/wiki/Development) for setup and tests.

## Acknowledgements

- [Charlie Marsh](https://github.com/charliermarsh) and the team at [Astral](https://astral.sh/)
  for [Ruff](https://github.com/astral-sh/ruff), the inspiration for Fuz’s focus on speed and a single CLI.
- The [RuboCop](https://github.com/rubocop/rubocop) community and
  [extension maintainers](RUBOCOP-PLUGIN-LICENSES.txt) for the rules, configuration
  conventions and test cases that guide Fuz’s compatibility work.
- The [Blood project](https://github.com/anomalyco/blood) for the compiler and runtime behind Fuz’s native binary.

## License

[MIT](LICENSE)
