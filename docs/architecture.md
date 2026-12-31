# How Fuz checks Ruby

Follow a file from [main](../src/main.blood) to the [CLI](../src/cli/).
[Discovery](../src/discovery/) selects files and the [configuration
loader](../src/config/loader.blood) resolves settings. Treat project files
as data. Report unsupported input explicitly and never evaluate project
code to resolve it.

## Syntax and policy

[Mainspring](../src/mainspring/parser.blood) parses decoded UTF-8 text.
Its [tokens and syntax](../src/mainspring/syntax.blood) preserve comments,
whitespace and unparsed input. Ranges count bytes from zero and exclude
the end offset. Keep reusable syntax here so rules agree on what Ruby
constructs mean.

The [source index](../src/mainspring/source_index.blood) maps arbitrary
byte offsets to zero-based line indices or one-based line numbers. Use
`span_lower_bound` for sorted comments and interpolation ranges. Use
`body_opened_at` for the primary body of a branch chain. The parser
records postfix conditions in [condition sites](../src/mainspring/conditions.blood).
Alignment and conditional style checks share those offsets and the
[block boundaries](../src/mainspring/control.blood) for brace blocks and
endless methods. Use `structural_pairs()` when a rule needs matching token positions for
both delimiters and keyword bodies. In `for x in items do ... end`, the
`end` matches `for`. The optional `do` opens no additional block.

[Control-flow rules](../src/rules/lint/flow/flow.blood) use the bodies,
conditions and jumps recorded by Mainspring. Follow `parent` for lexical
nesting and `next_branch` for sibling clauses. The first branch owns the
case subject. Each `when` records its individual values, and each `in`
records its pattern separately from its guard. Returns and other jumps
point to their enclosing body and exclude any postfix condition.

Use [contexts(span)](../src/mainspring/contexts.blood) to find the syntax
that contains a whole byte range. The index visits the innermost sites
first and skips unrelated siblings. One range can have several roles.
For example, `f(x)` can be both a call and the entire statement.
`statement_containing` selects the first statement on that path.

For a leading expression, [operand_owners](../src/mainspring/operands.blood)
maps its start offset to the enclosing syntax site. In `x = f(a + b)`,
`b` leads back to the addition, `a` to the call argument, and `f` to the
assignment. Each lookup moves to an earlier offset. Calls in a chain such
as `items.first.name` share a start, so use the [receiver span](../src/mainspring/sites.blood)
to distinguish them. Use `site_at_span` to match a receiver or send up
to its arguments and `site_for_expression` to include an attached block.
Both lookups can return a local read. Use `call_for` when only method
calls qualify. For a block, `body.block_call` identifies its owning call
even when the arguments have no parentheses.

The [alignment model](../src/rules/layout/alignment/alignment_structure.blood)
maps Mainspring spans to token ranges that retain newlines. It follows
branch links for statements and uses matched delimiters for parentheses,
brackets and braces. Layout parents include delimiters around expressions
in headers, so they can differ from lexical parents. Use the parser's
argument, parameter, collection and assignment ranges when aligning lists.
A comma inside a nested call belongs to that call. For heredocs, use
[document_heredocs](../src/mainspring/heredoc_owners.blood) to pair each
opener with its body, including openers inside interpolations. Two heredocs
can share both an opening line and a delimiter. Keep column choices and
whitespace edits in the layout rules.

The [engine](../src/engine/engine.blood) supplies syntax and settings to
enabled checks. The [registry](../src/rules/registry.blood) records rule
metadata. Many rules run through the [group dispatcher](../src/rules/groups.blood).
Regenerate it with `ruby benchmarks/compatibility/register.rb` when adding,
renaming or removing groups. Some checks have [direct calls](first-rule.md).
Check [interpolation](../src/engine/interpolation.blood) too when a finding
inside a string has the wrong location.

## Findings and edits

[Directives](../src/directives/) handle inline suppressions.
[Output](../src/output/) renders findings. Rules propose edits and
[corrections](../src/corrections/) handles selection and rewriting.
The [writer](../src/cli/source_writes.blood) rechecks files before writing.
Preserve the original encoding and any `__END__` data.

The [runtime guide](development.md#runtime) covers the native executable
and the RubyGems launcher. Reference gems and comparison scripts belong
under [benchmarks](../benchmarks/) and stay outside the runtime.

## Manual boundary audit

Run `ruby script/architecture.rb` from the checkout to check production
Blood sources and run the existing dispatcher freshness check. Run
`ruby tests/architecture.rb` for accepted and rejected examples. With the
[reference bundle](../benchmarks/README.md) active, also run
`bundle exec ruby benchmarks/compatibility/catalog.rb --check` for the
core catalog and defaults. These commands leave generated files untouched.

Mainspring owns Ruby syntax. Keep rule types and application dependencies
out of it, and host I/O out of both layers. The audit checks source patterns,
not resolved symbols. Unqualified calls within the shared `fuz` namespace
are checked only for selected application entry points. Test fixtures may parse fresh examples. Each production
exception in [the checker](../script/architecture.rb) names a file, function
and call and is consumed once. Remove the entry when removing the call.

- Minitest compares significant tokens for policy, using `predicate_at`
  for the complete predicate. Selecting a modifier, comparing spellings,
  measuring whitespace and reading literal content still need tokens or
  bytes. Counting delimiters to rediscover a predicate does not.
- Rails paths and Security/Eval use document fragments. Standalone contexts
  without fragments can still require parsing for literal interpolation,
  regexp arrays and string coercion. The string lexer also checks proposed
  percent-array replacements.
- Line length reassembles heredoc input and variable analysis expands
  literal streams. Neither input has the original document's token offsets.
- Redundant interpolation, line continuation and begin removal validate
  proposed text. Begin removal wraps the replacement in a synthetic method.
