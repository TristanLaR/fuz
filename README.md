# Fuz

**A fast, lightweight linter and formatter for Ruby.**

Fuz checks the file you just saved and the whole Rails app you’re about
to ship. It reads your `.rubocop.yml` and runs as a single native binary.
No Ruby startup, no bundle install, no background service.

Give Ruby two timeouts and the last one wins. Fuz points to the duplicate.

```console
$ fuz check --only Lint/DuplicateHashKey settings.rb
settings.rb:1:15: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  { timeout: 5, timeout: 30 }
                ^^^^^^^
```

> **Fuz is in alpha.** Commit your changes or keep a backup before
> applying fixes or formatting files.

## Benchmarks

![Fuz linted 6,882 GitLab files in 3.43 seconds versus 77.66 seconds for RuboCop, a 22.6× speedup](docs/assets/gitlab.svg)

On the 1,000-file run, Fuz finished in **606 ms** and used **38 MiB**
of sampled peak memory, compared with **714 MiB** for RuboCop.

| Project | Ruby files | Fuz | RuboCop | Speedup |
| --- | ---: | ---: | ---: | ---: |
| RuboCop and Rack libraries | 1,000 | 606 ms | 12.74 s | 21.0× |
| Mastodon `app/` | 1,301 | 456 ms | 9.70 s | 21.3× |
| GitLab `app/` | 6,882 | 3.43 s | 77.66 s | 22.6× |

Fuz 0.5.0 and RuboCop 1.93.0 ran the same default rules and reported
identical findings. [Median times](benchmarks/results/2026-12-30-large-projects.json) cover
four runs on an Apple M2 with empty result caches, from startup through JSON output.

## Why it's fast

Fuz is written in Blood and compiled to native code. It skips Ruby
startup and checks files in parallel inside one process.

Rules share the parser's index of calls, definitions and source locations.
For example, the duplicate-key rule walks the keys in each hash once,
keeping a set of the keys it's seen. On later runs, Fuz reuses results
for files whose contents and settings haven't changed.

The performance roadmap focuses on making full-project checks much faster,
especially on a fresh CI runner.

## Install

Once Fuz is on RubyGems, run `gem install fuz`. For the local 0.5.5 alpha,
save the gem in `~/Downloads` and run the command for your platform from
your project directory.

```sh
# Apple Silicon, macOS 15+
gem install --local ~/Downloads/fuz-0.5.5-arm64-darwin.gem

# Linux x86-64, glibc 2.36+
gem install --local ~/Downloads/fuz-0.5.5-x86_64-linux-gnu.gem
```

For the fastest startup, use the latest RubyGems with plugins enabled
(tested with 4.1.4). With one Fuz version installed, the plugin can point
`fuz` straight at the native binary. Other setups use a Ruby launcher.

You can also put the standalone `fuz` binary on your `PATH` or build it
from source with Blood 0.0.28.

```sh
blood build --release -o fuz
./fuz check .
```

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

Run `fuz rule Lint/DuplicateHashKey` to explore the timeout example. By default,
`fuz check` exits with `0` for a clean run, `1` for findings and `2`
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

For bug reports, include a small Ruby example, the command you ran,
`fuz --version`, relevant settings and what you expected.

For pull requests, add a regression test and run `blood check`, `blood test`
and `blood lint`. The parser lives in `src/mainspring/` and the rules in
`src/rules/`.

## License

MIT
