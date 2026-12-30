# How RuboCop and Fuz find the same bug

What timeout will this Ruby code use?

```ruby
options = { timeout: 5, timeout: 30 }
```

**30.** Ruby warns about the duplicate and keeps the last value. By the time
you inspect `options`, the first entry is gone. A linter gets to see both
because it reads the program before it runs.

On a [1,010-file project](PERFORMANCE.md#fresh-ci-run-with-default-rules),
Fuz took **0.61 seconds** and RuboCop took **11.89 seconds** to report the
same 4,350 findings. Fuz saves time at startup, then keeps saving time by
recording facts about the code once and reusing them across checks.

## From text to a tree

A **lexer** splits the line into pieces called *tokens*. Leaving out the
spaces, here are the pieces Fuz sees.

```text
options  =  {  timeout  :  5  ,  timeout  :  30  }
```

Counting occurrences of `timeout` would get this example right by luck.
Try these two lines. Each contains the word twice. Neither has a duplicate.

```ruby
{ timeout: 5, "timeout" => 30 }
{ timeout: 5, retry_options: { timeout: 30 } }
```

The first line has a symbol key and a string key. The second has two
different hashes. The **parser** works out what each token means and
which pieces belong together.

RuboCop represents those relationships as an **abstract syntax tree**
(AST). Here is the tree RuboCop 1.93.0 produced for the original line,
with the indentation condensed.

```text
(lvasgn :options
  (hash
    (pair (sym :timeout) (int 5))
    (pair (sym :timeout) (int 30))))
```

Read each pair of parentheses as one [node](https://docs.rubocop.org/rubocop-ast/latest/node_types.html).
The outer `lvasgn` means “assign to a local variable.” Its value is a
`hash`. Each `pair` has two children, the key and its value. Follow both
`sym` nodes up through their parents and you reach **the same hash**.
In the nested example the second key would reach a different hash first.

That's what *abstract* buys you. A comma separates pairs in the source,
but the tree already tells us where one pair ends and the next begins.
The comma needs no node of its own. The parser also keeps source locations
so a linter can still point to the right seven characters.

## How a RuboCop rule gets called

RuboCop calls a rule a **cop** and a finding an **offense**. That's the
pun behind Fuz. Fuzz is lint, and “the fuzz” is slang for the police.

RuboCop's
[commissioner](https://github.com/rubocop/rubocop/blob/v1.93.0/lib/rubocop/cop/commissioner.rb)
builds a list of cops interested in each kind of node. As it walks down
the tree, reaching `hash` triggers `on_hash` on the interested cops.
Many cops share that walk. Enabling 394 rules doesn't mean parsing the
file 394 times.

[`Lint/DuplicateHashKey`](https://github.com/rubocop/rubocop/blob/v1.93.0/lib/rubocop/cop/lint/duplicate_hash_key.rb)
selects keys it can compare, including these literal symbols. Its
[duplicate check](https://github.com/rubocop/rubocop/blob/v1.93.0/lib/rubocop/cop/mixin/duplication.rb)
compares the number of keys with the number of unique keys. Two keys,
one unique. It groups the matching nodes, skips the first occurrence
and reports the second.

That design makes a new rule easy to plug in. Write a Ruby class and
implement the callbacks you need. The cost is that the running Ruby
process must load those classes, dispatch callbacks and manage the Ruby
objects that the checks create, including temporary arrays and groups.

## How Fuz answers the same question

Fuz's parser, [Mainspring](src/mainspring/parser.blood), records the structure
as it parses. It keeps the full token stream, including spaces and comments,
alongside [separate lists](src/mainspring/syntax.blood) of calls, definitions,
assignments, hash keys and other constructs. An assignment check can start
with the assignments. A spacing check can still examine the original text.

Here are the relevant fields from the [hash key records](src/mainspring/hashes.blood)
for our example. The first hash gets ID zero.

| Hash ID | Kind | Value | Byte range | Underlined columns |
| --- | --- | --- | --- | --- |
| 0 | Symbol | timeout | `[12, 19)` | 13–19 |
| 0 | Symbol | timeout | `[24, 31)` | 25–31 |

A range starts at the first byte and stops **just before** the second
offset. In Ruby, `line.byteslice(24...31)` gives you `"timeout"`, without
the colon. The terminal counts columns from one. Fuz also accounts for
multibyte characters when converting byte offsets to columns.

[Fuz's rule](src/rules/lint/duplicate_hash_key.blood) puts each key's identity into a
set. For these plain symbols, the interesting part is just three values.

```text
insert (0, Symbol, "timeout")  → new, keep going
insert (0, Symbol, "timeout")  → already present, report [24, 31)
```

Replace the second key with `:timeout => 30` and it still matches. Change
it to `"timeout" => 30` and the kind changes. Move it inside another hash
and the ID changes. The same operation handles all three cases.

Try the original line in `settings.rb` with [Fuz installed](ALPHA.md).

```sh
fuz check --only Lint/DuplicateHashKey settings.rb
```

```text
settings.rb:1:25: warning: Lint/DuplicateHashKey: Duplicated key in hash literal.
  options = { timeout: 5, timeout: 30 }
                          ^^^^^^^
```

Run `rubocop _1.93.0_ --only Lint/DuplicateHashKey settings.rb` to compare.
Both exit with status 1. Remove the unwanted pair and both exit with 0.

## Why the difference grows across a project

**Once per command.** The direct Fuz executable starts without loading Ruby,
Bundler or the cop classes. On an [earlier single-file test](PERFORMANCE.md#default-rules-on-one-file),
a whole check after an edit took 10 ms for Fuz and 834 ms for RuboCop.
Those times include the actual check. [RuboCop server mode](https://docs.rubocop.org/rubocop/latest/usage/server.html)
can reuse a running Ruby process and was off here. Fuz's gem fallback and
`bundle exec` also pay Ruby startup once per command.

**Inside the rules.** RuboCop already uses a native parser,
[Prism](https://github.com/rubocop/rubocop-ast/blob/v1.54.0/lib/rubocop/ast/processed_source.rb#L87-L104),
with the Ruby 3.4 target and gems in our comparison. What happens *after*
parsing matters. Blood compiles the parser and the checks together
into machine code. For a plain key, the compiled loop knows where to find
the hash ID and kind in each record. It can read those fields, try one
insertion and continue. RuboCop's Ruby code asks nodes for their keys and
uses Ruby collection operations to select, deduplicate and sometimes group
them. Both approaches can do work proportional to the number of keys.
The amount of work per key differs. This tiny rule illustrates the
difference but can't explain the whole timing gap by itself.

**Across rules.** Consider two uses of braces in one expression.

```ruby
items.map { |item| { name: item.name } }
```

The outer braces belong to a block. Only the inner braces introduce a
hash. An earlier Fuz rule could search the list of calls every time it saw
a `{` to decide whether the brace opened a block. With 800 calls and 800
opening braces that could take **640,000 comparisons**. Today's
[hash syntax rule](src/rules/style/collections/stylecollections_final.blood) visits the 800 calls
once, saves block starts in a set, then makes 800 membership checks.
The parser already knew where the blocks started.

The same idea applies to [line numbers and token positions](src/mainspring/source_index.blood).
Fuz computes them once and shares them among rules. Both builds in the
next comparison were compiled from Blood. A batch of changes that shared
this work and narrowed searches cut the empty-cache median by **44%**.

| 1,010 files, default rules | Earlier Fuz | Later Fuz | RuboCop 1.93.0 |
| --- | ---: | ---: | ---: |
| Empty result cache | 1,090 ms | 608 ms | 11,893 ms |
| Nothing changed | 57 ms | 57 ms | 1,748 ms |
| One edit, whole project checked | 56 ms | 56 ms | 1,529 ms |

**How much can startup explain?** Compare the first two rows. Both start
a new process. An empty cache added **10.15 seconds** to RuboCop's median
and **0.55 seconds** to Fuz's. That extra work includes parsing, running
rules and saving results. Skipping Ruby startup alone can't explain the gap.

**Why did the second row barely move?** When a file's content and settings
still match the [cache](src/cache/batch.blood), Fuz can reuse its findings.
Making a skipped rule faster saves nothing. On the one-edit run, Fuz
reused 1,009 results and checked one file again. It still read every file
and wrote the full report. Both tools can use multiple CPU cores and both
cache results.

Even printing the report can get expensive. Imagine reporting a warning
near the end of a file, then an edit that starts 20 lines earlier. Counting
characters from the beginning every time wastes work. Fuz now saves
[a position every 256 bytes](src/output/diagnostic.blood), aligned to a character
boundary. It can resume counting near the edit. In a [separate run with
all 613 core rules](PERFORMANCE.md#where-the-warm-time-went), both Fuz builds
hit the cache on every file. The batch of changes including those lookups
cut the warm median from **396 ms to 94 ms** for a 7.8 MB JSON report.

## What the numbers establish

The [default comparison](PERFORMANCE.md#fresh-ci-run-with-default-rules)
used 24 rounds on an Apple M2, from process start through JSON output and
exit. The empty-cache run was **19.6× faster**, saving **11.29 seconds**
on the lint step. Our checks compared paths, rules, messages, severity,
ranges and correctability. These measurements used earlier direct builds.
They do not tell us exactly how many seconds came from the compiler,
the parser or any individual rule.

The tradeoff is flexibility. Fuz ships its rules together and cannot load
custom Ruby cops or execute Ruby configuration. Built-in checks can still
differ on [edge cases](COMPATIBILITY.md). Keep RuboCop as the required
check while you [compare results](ALPHA.md#compare-with-rubocop). For more on what helped on
large files and what barely moved, see the [performance review](PERFORMANCE_REVIEW.md).
