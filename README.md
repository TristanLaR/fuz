# Fuz

**A fast, lightweight Ruby linter and formatter.** Built as a drop-in
replacement for everyday RuboCop workflows.

[**0.5.0 alpha**](RELEASE_NOTES.md) · [Install](#try-fuz) · [CLI guide](docs/cli.md) · [Compatibility](docs/compatibility.md) · [Benchmarks](docs/performance.md)

I built Fuz because I wanted to keep my `.rubocop.yml` and get my CI minutes back.

Fuz checked 1,010 Ruby files in **608 ms**, **19.6× faster** than
RuboCop 1.93.0. Both reported the same 4,350 offenses, down to the column.

![Time to lint with an empty result cache. Fuz took 608 ms and RuboCop took 11.89 seconds.](docs/assets/fresh-lint.svg)

_Median of 24 runs on an Apple M2 with development build `5d5da42`, default
rules and empty result caches. Timing includes startup, JSON output and exit.
[Methodology](docs/performance.md#fresh-ci-run-with-default-rules) · [Raw results](benchmarks/results/2026-12-30-default-ci.json)_

Fuz’s [native parser](docs/development.md#runtime) indexes method calls,
definitions and source locations so rules can share that work. Repeat runs
reuse results for unchanged files. The standalone binary needs no Ruby
installation, gems or background server.

## Try Fuz

> [!NOTE]
> **Fuz is in alpha.** Keep RuboCop as your required CI check while you
> [compare reports](ALPHA.md#compare-with-rubocop) on your own code.

[Install a local gem or standalone binary](ALPHA.md#choose-your-platform)
for Apple Silicon Macs (macOS 15+) or x86-64 Linux (glibc 2.36+).
You can also [build from source](docs/development.md#build-from-source).
Once Fuz is on RubyGems, you’ll be able to run `gem install fuz`.

From your Ruby project, try a few read-only commands.

```sh
fuz check .             # Lint the project
fuz check --changed     # Just the files you've touched
fuz check --diff        # Preview fixes
fuz fmt --check         # Check formatting
```

Or try a tiny bug. One timeout is plenty.

```sh
printf '%s\n' '{ timeout: 5, timeout: 30 }' |
  fuz check --only Lint/DuplicateHashKey --stdin settings.rb
```

```text
settings.rb:1:15: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  { timeout: 5, timeout: 30 }
                ^^^^^^^
```

## Coming from RuboCop?

Keep your `.rubocop.yml`, inline directives and cop names. Fuz accepts
RuboCop flags directly, including the JSON report format.

```diff
-rubocop --only Lint,Layout --format json lib
+fuz --only Lint,Layout --format json lib
```

With [Bundler](ALPHA.md#bundler-and-ci), keep `bundle exec` in front of
both commands. Use `fuz rubocop` to select RuboCop mode explicitly.

Fuz targets **RuboCop 1.93.0** with **613 core cops** and **424 more from
nine bundled extensions**. It can’t run custom Ruby cops, executable
configuration or Ruby formatter classes. Some automatic fixes are more
conservative. See [what matches and where Fuz differs](docs/compatibility.md).

## Guides

- [Configure a project and preview fixes](docs/cli.md#inspect-a-project)
- [Connect an editor or coding agent](docs/cli.md#editors-and-coding-agents)
- [Build Fuz and explore the Blood source](docs/development.md)

Made by [Tristan La Rusic](https://github.com/TristanLaR) · [MIT license](LICENSE) · [Third-party notices](licenses/README.md)
