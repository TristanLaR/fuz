# How RuboCop and Fuz find the same bug

What timeout will this Ruby code use?

```ruby
options = { timeout: 5, timeout: 30 }
```

**30.** Both entries use the symbol `:timeout`. Ruby warns about the duplicate
and keeps the last value. The program can still run, so you might only notice
when a request takes six times longer than you expected.

A **linter** reads code and points out likely mistakes without running the
program. Let's follow this one through both linters.

## Try it in a minute

Save the line above as `settings.rb` in a scratch directory. With
[Fuz on your path](ALPHA.md), run the following command.

```sh
fuz check --only Lint/DuplicateHashKey settings.rb
```

```text
settings.rb:1:25: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  options = { timeout: 5, timeout: 30 }
                          ^^^^^^^
```

RuboCop calls a rule a **cop** and a finding an **offense**. That's where
Fuz gets its name. Fuzz is lint, and “the fuzz” is slang for the police.

If you have RuboCop 1.93.0 installed, try the same cop.

```sh
rubocop _1.93.0_ --only Lint/DuplicateHashKey settings.rb
```

Both underline the second `timeout` on line 1, columns 25–31. Both exit
with status `1`. Neither can tell which timeout you intended. Delete the
unwanted entry and run the commands again. Both should exit with `0`.

## How RuboCop sees the code

RuboCop parses the file into an **abstract syntax tree** (AST). Imagine
expanding the assignment to see the pieces inside it.

```text
Assign to options
└── Hash
    ├── Pair   symbol :timeout  →  integer 5
    └── Pair   symbol :timeout  →  integer 30
```

The tree still has **both pairs**. If you inspected the hash after Ruby
ran the assignment, the first one would already be gone.

A cop is a Ruby class that can ask to see particular kinds of nodes.
RuboCop [walks the tree](https://github.com/rubocop/rubocop/blob/v1.93.0/lib/rubocop/cop/commissioner.rb)
and calls the interested cops as it goes. At this hash it calls
[`on_hash`](https://github.com/rubocop/rubocop/blob/v1.93.0/lib/rubocop/cop/lint/duplicate_hash_key.rb)
on the duplicate key cop. The cop compares the keys and reports the
repeated one. Many cops share that walk.

## How Fuz sees the code

Fuz ships as one native executable compiled from Blood. Its Ruby parser,
**Mainspring**, records what it finds in lists that rules can reuse. Each
entry points back to the original text. Here's a simplified view of the
keys in our example.

| Which hash? | Key kind | Key name | Columns |
| --- | --- | --- | --- |
| 1 | Symbol | timeout | 13–19 |
| 1 | Symbol | timeout | 25–31 |

[Fuz's rule](duplicate_hash_key.blood) keeps a set of keys it has seen.
The first entry goes into the set. The second is already there, so Fuz
reports its recorded location. The key kind matters because `"timeout"`
and `:timeout` are different Ruby keys. The hash number matters because
two **separate** hashes can each have a `:timeout`.

## Where the speed comes from

- **Starting up.** Fuz can begin reading files without starting Ruby and
  loading gems. That matters most when an editor checks a single file.
- **Checking a file.** Rules share [source positions and token indexes](mainspring/source_index.blood).
  For example, a rule can jump to the first token in a method and stop at
  its end. Scanning a 10,000-line file for each of 100 methods would visit
  a million lines.
- **Checking a project.** Both tools can spread files across CPU cores and
  [reuse cached results](https://github.com/rubocop/rubocop/blob/v1.93.0/lib/rubocop/result_cache.rb).
  Fuz still reads the contents to catch edits that preserve the timestamp.

In [24 rounds on an Apple M2](PERFORMANCE.md#fresh-ci-run-with-default-rules),
both tools checked 1,010 files with the default rules and reported the
same **4,350 findings**. These are median times from launch through JSON
output and exit.

| Project check | Fuz | RuboCop 1.93.0 |
| --- | ---: | ---: |
| Empty result cache | 0.61 s | 11.89 s |
| Nothing changed | 0.057 s | 1.75 s |
| One file changed, whole project checked | 0.056 s | 1.53 s |

That first run saved **11.29 seconds on the lint step**, a **19.6×**
speedup. A CI job running slower tests in parallel might finish at the
same time. The benchmark measures the combined effect of all the design
choices. It can't assign a share of the saving to any one of them.

On save, an editor can check just the current file. In a
[separate single-file test](PERFORMANCE.md#default-rules-on-one-file),
an earlier Fuz build took 10 ms and RuboCop took 834 ms. Each command
started fresh. RuboCop server mode can avoid much of that startup cost
and wasn't tested here.

## What to keep in mind

Fuz reimplements rules in Blood. It can't load your team's custom Ruby
cops or run Ruby configuration code. Even built-in rules can differ on
[edge cases](COMPATIBILITY.md). For the [private alpha](ALPHA.md), keep
RuboCop as the required CI check and compare reports with automatic fixes
off.
