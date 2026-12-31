# Trace your first rule

Start with `Lint/DuplicateHashKey`. In `{ timeout: 5, timeout: 30 }` the
second `timeout` occupies bytes 14 through 20. The diagnostic excludes
the colon. Deleting the first pair could discard a call with side effects,
so this check reports the repeat without proposing an edit.

## Write the regression

Open [duplicate_hash_key_tests.blood](../src/rules/lint/duplicate_hash_key_tests.blood).
The first test checks the exact range `[14, 21)` and message. For a new
case, reduce the failing input and add a nearby test. For example, combine
nesting with two spellings of the same symbol.

```blood
test "an inner label does not hide a repeated outer symbol" {
    assert flagged_keys("{ a: 1, nested: { a: 2 }, :a => 3 }") == [":a"]
    assert flagged_keys("{ a: 1, nested: { a: 2 }, 'a' => 3 }").is_empty()
}
```

This illustrates existing behavior. For a bug, confirm your new case
fails before changing the implementation. Use `check_source` for exact
diagnostics and assert the count before indexing. For group-level tests,
use the [fixture helpers](../src/rules/fixture_tests.blood).

Keep original Fuz regressions beside the rule in `*_tests.blood`. For
upstream comparisons, follow the pinned [core](../benchmarks/README.md#upstream-specification-inputs)
or [extension](../benchmarks/README.md#upstream-extension-tests) extraction
instructions. Record the upstream project, revision and spec path for
derived examples and preserve license notices. Keep extracted inputs
separate from independently written regressions.

## Follow the check

The [registry](../src/rules/registry.blood) registers `DUPLICATE_HASH_KEY`.
The [engine](../src/engine/engine.blood) calls `check_duplicate_keys`
directly when enabled. The [rule](../src/rules/lint/duplicate_hash_key.blood)
walks `ctx.syntax.keys` and tracks each key by hash ID, binary flag, kind
and value. A repeated identity produces a diagnostic at the current span.
If the key or span is missing, inspect [hash parsing](../src/mainspring/hashes.blood).
If the keys are correct, inspect the identity comparison.

## Validate the change

Run from the repository root after [compiler setup](development.md#build-from-source).
The final command uses the [reference dependencies](../benchmarks/README.md).

```sh
blood test src/rules/lint/duplicate_hash_key_tests.blood
blood check
blood test
blood lint --dead
blood build --release -o fuz
ruby tests/cli.rb
./benchmarks/duplicate_hash_key/parity --fuz-bin "$PWD/fuz"
```

## When a rule offers a fix

Only mark an edit safe when it preserves Ruby behavior, including return
values, evaluation order, side effects and scope. If uncertain, withhold
the edit or mark it unsafe and verify that `--fix` skips it. Check the
proposed text and safety separately. `apply_fixture_edits` previews even
unsafe edits in one pass.

For safe fixes, add a deterministic example you wrote to
[safe_fixes.rb](../tests/safe_fixes.rb). Make effects observable in the
output. `assert_correction` runs Ruby before and after the actual CLI fix,
compares output and expected text, then checks a second pass changes
nothing. Use `assert_untouched` for a nearby clean case. Never execute
untrusted reproductions in this harness. Rebuild and run
`ruby tests/safe_fixes.rb`.
