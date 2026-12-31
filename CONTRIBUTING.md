# Contributing to Fuz

A small Ruby example makes a good first contribution. Include the command,
relevant configuration, Fuz version and expected result. For a compatibility
difference, include the RuboCop and plugin versions you compared. Remove
private code, paths and credentials before posting. Report suspected
[vulnerabilities privately](SECURITY.md).

## Make a change

1. Follow the [build instructions](docs/development.md#build-from-source) to
   select the compiler pinned in [package.blood](package.blood).
2. Find the owner in the [architecture guide](docs/architecture.md). For a
   rule change, [trace a duplicate hash key](docs/first-rule.md) and add a
   failing regression beside the affected check.
3. Run the focused test, then `script/check` locally with Ruby 3.4.
   For CLI, packaging or native changes, use `script/check --full` to rebuild
   and test the executable. See [test commands](docs/development.md#run-the-tests).
   GitHub Actions runs only when preparing a release.

## Blood style

Match the surrounding namespace and four-space indentation. Use
`snake_case` for functions and locals, `PascalCase` for types and
`UPPER_SNAKE_CASE` for constants. Keep local helpers `priv`. Use descriptive
test names and explain Ruby edge cases in comments. Run `blood guide` for
language rules and `blood guide std` for library signatures.

Rule files share the `fuz` namespace. A `priv` helper can be called from
another file in that namespace, so check the whole namespace for collisions.
Use the shortest clear rule or construct prefix, then describe the action
or decision. For example, `literal_interpolation_preserves_regexp` names
the safety check and `literal_interpolation_hash_text` names the result.
Avoid stacking department, directory and abbreviated rule prefixes.

Keep helpers that use private rule types in `fuz`. Consider a narrower
namespace for a self-contained group with a small public interface, as
with `fuz.mainspring`. Within that namespace, omit redundant prefixes.

Prefer a parser fact to a second scan of the same tokens. Give a helper
one responsibility and name it after the Ruby construct or decision it
handles. Use the standard collection operations when they match the
required ordering and ownership. Preserve source order when diagnostics
or edits tie.

Name a regression for the rule and observable behavior. Keep upstream
fixture IDs in comments. Assert counts, ranges, messages and individual
corrections with the [fixture helpers](src/rules/fixture_tests.blood).
Include a nearby example that should be left alone.

Keep reusable Ruby syntax in Mainspring and lint policy in the rule group.
Keep parsing, linting and formatting in Blood. The standalone binary must
work without a VM, subprocess, daemon, foreign parser or launcher.

## Open a pull request

Describe the behavior before and after, list commands and results, and
call out any untested cases. For corrections, explain why the edit preserves
behavior or how it is restricted. For performance work, verify matching
diagnostics before comparing end-to-end release timings with the
[benchmark tools](benchmarks/README.md).
