# Engineering review and follow-up

**Rollout recommendation.** Run Fuz alongside RuboCop in check mode first.
Compare the actual reports for the project and Ruby version you ship. Start
changes with `fuz check --diff`, review them in version control and run
the project's tests. Keep broad automatic writes out of unattended jobs
until the affected rules have been exercised on that project.

This summarizes the December 29 independent Claude Opus review and the
follow-up work. The reviewer inspected an earlier build during development.
The cases below distinguish observations on that build from changes
verified since. [Compatibility](../compatibility.md) records the measured
scope, including unsuccessful comparisons.

## The highest-risk findings

### A valid edit can still break a program

The earlier `Lint/UselessAssignment` correction removed a live write in a
short-circuit expression.

```ruby
def pick(json, tag)
  if (value = json[tag.to_s]) ||
     (value = json[tag.to_sym])
    return "found #{value}"
  end
  'missing'
end
```

For `pick({ 'x' => 1 }, :x)`, the first lookup succeeds. Ruby skips the
second assignment. Removing the first assignment left valid code that
printed `found ` instead of `found 1`. Another correction treated `name`
in `def dev? = T.must(name).start_with?('X')` as a parameter and renamed
a method call.

The fixes track conditional writes and limit parameter detection to the
definition header. [Behavior tests](../../tests/safe_fixes.rb) execute small,
authored programs before and after correction and compare their results.
They exercise the successful first lookup, fallback and miss, side effects,
explicit and implicit arguments, and endless definitions. Ruby is used
only by the development tests. Fuz never executes the inspected program.

A second example shows why Fuz sometimes keeps a RuboCop finding but
withholds its fix under `-a`.

```ruby
def sample(stop)
  while true
    value = 1
    break if stop
    value = 2
    break
  end
  value
end

p [sample(true), sample(false)]
```

RuboCop 1.93.0 removed the first assignment under `-a`. The output changed
from `[1, 2]` to `[nil, 2]`. Fuz preserved the original program under
`-a`, and its JSON marked the proposed edit unsafe. With `-A`, both tools
applied the edit and changed the output. The [safety check](../../src/rules/lint/variables/lintvars_edit_safety.blood)
now follows `break`, `next` and `redo` through conditional arms in
`while` and `until` loops. If the final `break` becomes
`break value` and the read after the loop is removed, the early exit skips
both the overwrite and the only read. Fuz can safely remove the first
assignment in that version. Captured variables and ambiguous exit targets
still require conservative treatment.

Case tests have a similar hazard. This program prints `2`. The failed
match still evaluates the interpolation before the `else` branch runs.

```ruby
value = 1
case "miss"
in "#{value = 2}"
  p :matched
else
  p value
end
```

Removing the assignment in the pattern changes the output to `1`. The
opposite can also happen. In `in "a" | "#{value = 2}"`, matching `"a"`
skips the write, so removing the earlier assignment can lose a live
value. Mainspring records later alternatives in a pattern or `when` list.
Fuz uses those ranges to distinguish a skipped write from two ordered
writes within one test. The [match safety comparison](../../benchmarks/compatibility/match_safety.rb)
checks the diagnostics, runs the resulting programs and verifies that
a second safe correction changes nothing.

**Next safety test.** Each time a fix moves or removes an expression, test
each branch with a side effect and a local that shadows a method. Assert
both the observable result and the final source. Reparse, convergence
and byte comparisons alone cannot show that a rewrite preserves behavior.

### A parse failure can hide a whole file

The review found valid nested calls such as `expect(x).to eq "a" => "b"`
and division such as `def f(n) = n /2` reported as syntax errors. A later
sample exposed the converse ambiguity, `it %Q(description) do` inside a
block. Here `it` starts a command. With a parameter named `it`, the percent
sign can be an operator.

[Mainspring](../../src/mainspring/) now attaches an implicit hash to the consuming
call. Its [lexer](../../src/mainspring/lexer_locals.blood) consults local bindings
at ambiguous tokens, reusing resolved prefixes where possible. The
[regressions](../../src/mainspring/lexer_locals_tests.blood) distinguish explicit,
numbered and implicit parameters. Preserve the incomplete-result path.
A syntax rejection on a valid file counts against coverage even if other
files in the run match exactly.

### Embedded expressions need their enclosing context

A string interpolation can read a method argument, call `super` or add
a branch to the enclosing method. Running all file rules inside every
interpolation would also produce spurious offenses about file headers.
Fuz now carries more reads and calls into the enclosing scopes and
uses physical columns for several alignment checks.

For `Lint/UselessAssignment` and `Lint/ShadowedArgument`, Fuz now
[analyzes writes in evaluation order](../../src/rules/lint/variables/lintvars_inline.blood).
It constructs a temporary source view
only when a fragment can bind a local, runs the same scope analysis as
plain Ruby and maps edits back to the original file. A heredoc executes
where it opens. Losing that ordering can remove the value used by a later
argument on the same line. The [behavior tests](../../tests/safe_fixes.rb)
execute examples before and after a fix.

Replacing a symbol in `alias` or `undef` with a statement list used to
invalidate the whole view. The parser now knows the original kind and
exact bounds of each expanded literal. It accepts those groups in the
analysis view while rejecting an ordinary assignment group in the same
slot in user code. The same technique covers pattern range endpoints.

The [expression filter](../../src/engine/interpolation.blood) still limits other rules.
If a view cannot be parsed, variable analysis falls back to the original
document and can miss embedded writes. A shared representation of
evaluation order and enclosing bindings in Mainspring would let other rules
reuse those facts without another parse.

## Design decisions

| Keep | Why it matters |
| --- | --- |
| The split between Mainspring syntax and Fuz policy | Syntax and ranges are reusable. Rule settings, suppression and corrections stay in Fuz. |
| Content-based cache keys and isolated project storage | Same-size edits with restored timestamps must miss. Unrelated projects should have little influence on a warm check. |
| A single owner for output and writes | Parallel workers inspect files. A deterministic merge keeps diagnostic order and corrections reproducible. |
| Validation before writing | Reparse corrections, detect cycles, recheck the file and preserve encodings and data after `__END__`. |
| Foreground editor protocols | The client controls the lifetime of the process. MCP corrections preview changes by default and confine paths to the project. |

The review found that one invalid `Style/FormatString` rewrite on a
continued string prevented unrelated writes. That rewrite was fixed.
[Correction reporting](../../src/corrections/corrections.blood) now identifies the failing pass
and participating rules and summarizes withheld changes. Preserve the
all-or-nothing decision until a narrower retry can demonstrate independent
edits and deterministic results. A list of participating rules does not
prove which one caused a failure.

## Architecture work in priority order

1. **Share syntax ownership and scope information.**
   [RubySyntax](../../src/mainspring/syntax.blood) exposes indexed collections of
   calls, bodies and other facts. Several groups independently reconstruct
   expression ends, precedence and siblings. Start with callers of the
   [selector index](../../src/mainspring/sites.blood) and the
   [method visibility walk](../../src/rules/style/classes/styleclasses_methods.blood). Give a
   statement an owning body and an ordered sibling range, and give each
   embedded expression its outer scope and absolute offset. Migrate one
   rule family at a time. Compare old and new findings and corrected bytes
   on the same input before deleting the old traversal.

2. **Keep rule registration and selection together.**
   Extend the [registry](../../src/rules/registry.blood) with each rule's input needs
   and interpolation behavior. Generate dispatch and inventory from that
   data. A focused `--only` test should assert that unrelated expensive
   passes do no work, in addition to checking the emitted rule names.

3. **Make edit conflicts explicit.**
   [Correction policy](../../src/corrections/correction_policy.blood) has exceptions keyed by
   combinations of rules. Record the source ranges an edit reads as well
   as those it changes. Start with overlapping indentation and delimiter
   edits. Use stable precedence, rerun affected checks and reject repeated
   states. Test that a second run is idempotent and that removing one
   conflicting edit never applies half a compound edit.

4. **Track quality on new code.**
   Keep the first score on a new corpus, then promote that sample to a
   regression set. Record missing and extra diagnostics separately because
   equal totals can conceal different results. Include rejected files and
   malformed edits. Measure scaling on one large class as well as throughput
   on many small files. The [benchmark guide](../../benchmarks/README.md)
   explains how to repeat these checks.
