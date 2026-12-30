# Fuz

**A fast, lightweight linter and formatter for Ruby.**

Check just the files you’ve changed before a commit, or lint an entire
checkout in CI. Written in [Blood](docs/development.md#runtime), Fuz ships
as a single native executable that runs without Ruby or your project’s gems.
It can also [drop into an existing RuboCop workflow](#coming-from-rubocop).

> [!NOTE]
> **[Fuz 0.5.0](RELEASE_NOTES.md) is in alpha.** Commit your changes or keep
> a backup before applying fixes or formatting files.

## Installation

[Install a local gem or standalone binary](ALPHA.md#choose-your-platform)
for Apple Silicon (macOS 15+) or x86-64 Linux (glibc 2.36+), or
[build from source](docs/development.md#build-from-source).
`gem install fuz` will be available once the gem is published.

For the fastest startup from the gem, use the latest RubyGems with plugins
enabled. We tested [RubyGems 4.1.4](https://rubygems.org/gems/rubygems-update/versions/4.1.4)
(Ruby 3.2+). With one version of Fuz installed, the `fuz` command can
[skip Ruby startup](ALPHA.md#how-the-command-starts).

## Quick start

```sh
fuz check .            # Lint the project
fuz check --changed    # Check changed and untracked files
fuz check --diff       # Preview fixes
fuz fmt --check        # Check formatting without writing files
```

Give Ruby two timeouts and the last one wins. Fuz points to the duplicate.

```console
$ fuz check --only Lint/DuplicateHashKey settings.rb
settings.rb:1:15: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  { timeout: 5, timeout: 30 }
                ^^^^^^^
```

[CLI guide](docs/cli.md) · [Configuration](docs/cli.md#inspect-a-project) ·
[Editors and coding agents](docs/cli.md#editors-and-coding-agents)

## Performance

Fuz checked **128,200 lines of Ruby in 654 ms** on an Apple M2.
Across all workers, its sampled peak memory was **94.6% lower**
on that project (38 MiB vs. 707 MiB).

| Source | Files | Findings | Fuz | RuboCop | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Library project](docs/performance.md#default-core-rules) | 1,010 | 4,350 | 654 ms | 13.02 s | 19.9× |
| Rails Active Support `lib/` | 289 | 5,215 | 201 ms | 4.14 s | 20.6× |
| Rack `lib/` | 49 | 3,387 | 87 ms | 2.88 s | 33.1× |

Both tools ran directly with the same files, default core rules, empty
result caches and JSON output. Times are medians of ten runs. Memory is
the median of four separately measured peaks.

We timed only projects where every finding matched, down to the column.
That held for the library project and two of [nine public source trees](docs/performance.md#all-nine-projects).

Fuz checks files in parallel. Rules share an
[index of method calls, definitions and source locations](docs/engineering/performance.md).
On later runs, Fuz [reuses results](docs/cli.md#inspect-a-project) for unchanged files.

[Benchmark method](docs/performance.md#direct-cli-comparison) ·
[Raw results](benchmarks/results/2026-12-30-repositories.json) ·
[Reproduce the benchmarks](benchmarks/README.md#repository-benchmarks)

## Coming from RuboCop

Keep your `.rubocop.yml`, inline directives and rule names. For a CI job
that collects JSON, the change can be one word.

```diff
-rubocop --only Lint,Layout --format json lib
+fuz --only Lint,Layout --format json lib
```

Fuz targets RuboCop 1.93.0 with 613 core rules and 424 more from
[nine bundled extensions](benchmarks/README.md#bundled-extensions).
Custom Ruby rules and executable configuration aren’t supported, and some
fixes are more conservative. [Compare reports](ALPHA.md#compare-with-rubocop)
on your project and check the [known differences](docs/compatibility.md).

## Contributing

Found a missed warning or an unexpected fix? Open an issue with a small
Ruby example, the command you ran, `fuz --version` and what you expected.
For code changes, [build and test locally](docs/development.md) and
include a regression test in your pull request.

[MIT license](LICENSE) · [Third-party notices](licenses/README.md)
