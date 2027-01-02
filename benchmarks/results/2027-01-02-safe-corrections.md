# Safe correction review for [issue 136](https://github.com/TristanLaR/fuz/issues/136)

The historical comparison reported 58 core and 50 RSpec differences. The
original fixture IDs and settings were unavailable. This review rebuilt
the inputs from upstream specs. The counts below describe the new run.
They cannot establish a one-to-one match with those 108 inputs.

## Core

The repository's spec walker extracted 23,710 fixtures from the
[RuboCop development snapshot](https://github.com/rubocop/rubocop/tree/9aad396f503cc94ce88edb68698563ebb56a93e8/spec/rubocop/cop).
We used Ruby 3.4.3, selected the individual cop and compared safe
corrections by RuboCop 1.93.0 and that snapshot. We replayed every
different output and every reference error through Fuz with `rubocop -a`.

| Reference result | Inputs | Fuz left unchanged | Fuz matched newer edit | Fuz matched older edit | Other edits |
| --- | ---: | ---: | ---: | ---: | ---: |
| Different bytes | 315 | 191 | 89 | 13 | 22 |
| Only 1.93.0 errored | 36 | 32 | 4 | 0 | 0 |
| Both errored | 3 | 2 | 0 | 0 | 1 |

Before the changes, Fuz made the older edit on 65 of the 315 differences.
The remaining 13 were four spacing edits, four directive normalizations,
one regexp quote escape, two call-parenthesis edits, one ternary comment
placement and one explicit `it()` call. Directive normalization can change
lint suppression even when it has no Ruby runtime effect.

The 22 other edits covered seven layout cases, two grouping or comment
placements, two operator calls, two keyword splats, seven regexp
simplifications, one single-line method and one nested conditional.
The additional edit where both references failed was a guard clause.
We found no further runtime change in those examples. Prism accepted every
corrected file in the replay whose original it accepted. That checks syntax
only. Upstream snippets were never executed.

## Behavior checks

The local suite in [safe_fixes.rb](../../tests/safe_fixes.rb) runs authored
Ruby before and after correction. It includes the following checks.

- Keep calls, assignments and heredoc text surrounding a correction intact.
- Preserve the receiver of a block, matcher arguments, hook order,
  method-definition order and the return value of an alias.
- Preserve local bindings, interpolation boundaries and regexp matches.
- Keep control flow and precedence when reducing conditionals.

The RSpec tests use small executable Ruby stand-ins to observe dispatch and
evaluation order. They do not boot an application. Run the suite with
`FUZ_BIN=/path/to/fuz ruby tests/safe_fixes.rb`.

## RSpec

Compared the final bytes after safe correction with RuboCop 1.93.0 using
rubocop-rspec 3.11.0 and 3.12.0 on 1,883 distinct examples extracted from
the [3.12.0 specs](https://github.com/rubocop/rubocop-rspec/tree/v3.12.0/spec/rubocop/cop/rspec)
with the repository's literal spec walker. Each run selected the example's
own rule and Ruby 3.4. SpecFilePathFormat used default options because the
fixture app's inflector was unavailable. The historical 2,004-example
manifest was unavailable, so the counts describe this replay.

The two plugin releases differed on 35 inputs. Each count below refers to
a file, which can contain several corrections.

| RSpec rule | Inputs | Review |
| --- | ---: | --- |
| ChangeByZero | 2 | Compound matcher operators and neighboring expressions survive. |
| DuplicatedMetadata, EmptyMetadata, MetadataStyle | 1, 1, 3 | The resulting argument lists preserve comments and line breaks. |
| Eq | 3 | Parentheses keep adjacent values, commented line continuations and braced hashes inside the call. |
| ExcessiveDocstringSpacing | 12 | Escapes and split strings remain intact. Percent strings remain unchanged. |
| RedundantPredicateMatcher | 1 | Keep the predicate dispatch for be_match. |
| ReturnFromStub | 2 | Fuz leaves the new message-chain rewrites unapplied. |
| ScatteredSetup | 6 | Preserve hook order and heredoc boundaries. Fuz leaves one merge unapplied. |
| SingleArgumentMessageChain | 4 | Skip arrays and dynamic or dotted keys. Quoted symbols retain their original delimiter. The older reference errored on the unparenthesized hash. |

Across all 1,883 inputs, seven outputs differed from 3.12.0. Six left
the source unchanged (two ReturnFromStub and four ScatteredSetup examples).
One used equivalent single quotes around a symbol instead of double quotes.
The 3.11.0 probe for the three changed rules covers 89 diagnostic cases
and 59 correction cases. Its 13 reviewed differences are two skipped
message-chain findings and the corresponding fixes, plus nine withheld
docstring rewrites.
