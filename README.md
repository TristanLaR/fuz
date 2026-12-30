# Fuz

A fast, lightweight Ruby linter and formatter.

Fuz is designed to drop into an existing RuboCop workflow. You can keep
your `.rubocop.yml`, inline comments like `# rubocop:disable`, and the
cop names and report formats your tools already understand.

Written in [Blood](docs/development.md#runtime), Fuz ships as a single
native binary. In CI, you can [lint a fresh checkout](#performance)
without installing Ruby or your project’s gems. Locally, Fuz reuses
results for unchanged files and can check just the files you’ve touched
since your last commit.

> [!NOTE]
> **[Fuz 0.5.0](RELEASE_NOTES.md) is in alpha.** Keep RuboCop as your
> required CI check while you [compare reports](ALPHA.md#compare-with-rubocop)
> on your project.

## Get started

[Install a local gem or standalone binary](ALPHA.md#choose-your-platform)
for macOS 15+ on Apple Silicon or x86-64 Linux with glibc 2.36+.
You can also [build from source](docs/development.md#build-from-source).
Once the gem is [published to RubyGems](ALPHA.md#rubygems), you’ll be able
to run `gem install fuz`.

### Coming from RuboCop

Fuz accepts RuboCop flags directly. For a CI job that collects JSON
reports, the change can be one word.

```diff
-rubocop --only Lint,Layout --format json lib
+fuz --only Lint,Layout --format json lib
```

With [Bundler](ALPHA.md#bundler-and-ci), keep `bundle exec` in front of both
commands. You can also select RuboCop mode explicitly with `fuz rubocop`.

### Checking your code

Use `fuz check` for a concise report in the terminal. These commands
leave your source files untouched.

```sh
fuz check .             # Lint the project
fuz check --changed     # Check changed and untracked files
fuz check --diff        # Preview fixes
fuz fmt --check         # Check formatting
```

Give Ruby two timeouts and the last one wins. Fuz shows you where.

```sh
printf '%s\n' '{ timeout: 5, timeout: 30 }' |
  fuz check --only Lint/DuplicateHashKey --stdin settings.rb
```

```text
settings.rb:1:15: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  { timeout: 5, timeout: 30 }
                ^^^^^^^
```

## Performance

Fuz checks files in parallel. Within each file, the rules share an
[index of method calls, definitions and source locations](docs/engineering/performance.md)
so they can look up the same information without scanning the file again.

Fuz linted **128,200 lines of Ruby in 640 ms**. Across 1,010 files, it
matched all 4,350 RuboCop offenses, down to the column.

On this project, that’s a **20.6× speedup** over RuboCop 1.93.0 with
**95% lower sampled peak memory** across all workers.

![Lint time and sampled peak memory for the whole job. Fuz took 640 ms and used 38 MiB. RuboCop took 13.16 s and used 770 MiB.](docs/assets/fresh-lint.svg)

For context, a single Ruby process parsed the same files with Prism in
354 ms. Running `ruby -wc` once per file with eight parallel workers took
2.99 s, including the cost of starting Ruby 1,010 times.

_Apple M2, default rules, empty result caches. Times are medians of 24
runs. Memory figures are median peaks from four separate runs._

[Benchmark details](docs/performance.md#linting-parsing-and-syntax-checks) ·
[Raw results](benchmarks/results/2026-12-30-resources.json)

## Compatibility

Fuz targets **RuboCop 1.93.0** with 613 core cops and 424 more from
[nine bundled extensions](benchmarks/compatibility/plugins/README.md).

It can’t run custom Ruby cops, executable configuration, or Ruby formatter
classes. Some automatic fixes are more conservative.
[See the compatibility report](docs/compatibility.md).

## Documentation

- [Configure a project and preview fixes](docs/cli.md#inspect-a-project)
- [Connect an editor or coding agent](docs/cli.md#editors-and-coding-agents)
- [Build Fuz and explore the Blood source](docs/development.md)

Made by [Tristan La Rusic](https://github.com/TristanLaR) · [MIT license](LICENSE) · [Third-party notices](licenses/README.md)
