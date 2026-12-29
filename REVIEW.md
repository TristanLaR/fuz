# Engineering review and follow-up

**Rollout recommendation.** Run Sweep alongside RuboCop in check mode first.
Compare the actual reports for the project and Ruby version you ship. Start
changes with `sweep check --diff`, review them in version control and run
the project's tests. Keep broad automatic writes out of unattended jobs
until the affected rules have been exercised on that project.

This summarizes the December 29 independent Claude Opus review and the
follow-up work. The reviewer inspected an earlier build during development.
The cases below distinguish observations on that build from changes
verified since. [Compatibility](COMPATIBILITY.md) records the measured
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
definition header. [Behavior tests](tests/safe_fixes.rb) execute small,
authored programs before and after correction and compare their results.
They exercise the successful first lookup, fallback and miss, side effects,
explicit and implicit arguments, and endless definitions. Ruby is used
only by the development tests. Sweep never executes the inspected program.

A second example shows why Sweep sometimes keeps a RuboCop finding but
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
from `[1, 2]` to `[nil, 2]`. Sweep preserved the original program under
`-a`, and its JSON marked the proposed edit unsafe. With `-A`, both tools
applied the edit and changed the output. The [guard](rules/lintvars_edit_safety.blood)
is conservative. It can also withhold an edit when a `break` skips the
only subsequent read. A control-flow analysis could distinguish those cases.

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

[Mainspring](mainspring/) now attaches an implicit hash to the consuming
call. Its [lexer](mainspring/lexer_locals.blood) consults local bindings
at ambiguous tokens, reusing resolved prefixes where possible. The
[regressions](mainspring/lexer_locals_tests.blood) distinguish explicit,
numbered and implicit parameters. Preserve the incomplete-result path.
A syntax rejection on a valid file counts against coverage even if other
files in the run match exactly.

### Embedded expressions need their enclosing context

A string interpolation can read a method argument, call `super` or add
a branch to the enclosing method. Running all file rules inside every
interpolation would also produce spurious offenses about file headers.
Sweep now carries more reads and calls into the enclosing scopes and
uses physical columns for several alignment checks.

For `Lint/UselessAssignment`, Sweep now [analyzes writes in evaluation
order](rules/lintvars_inline.blood). It constructs a temporary source view
only when a fragment can bind a local, runs the same scope analysis as
plain Ruby and maps edits back to the original file. A heredoc executes
where it opens. Losing that ordering can remove the value used by a later
argument on the same line. The [behavior tests](tests/safe_fixes.rb)
execute examples before and after a fix.

The [expression filter](interpolation.blood) still limits coverage.
For instance, a pattern or an `alias` can accept a literal where the
temporary statement list would be invalid. In that case Sweep falls back
to the outer analysis and can miss an interpolated write. Other checks
such as `Lint/ShadowedArgument` still have separate paths. A shared
representation of expression order and enclosing bindings in Mainspring
would reduce rule-specific reparsing. Test equivalent statements in plain
Ruby, regular expressions, strings and heredocs before migrating each rule.

## Design decisions

| Keep | Why it matters |
| --- | --- |
| The split between Mainspring syntax and Sweep policy | Syntax and ranges are reusable. Rule settings, suppression and corrections stay in Sweep. |
| Content-based cache keys and isolated project storage | Same-size edits with restored timestamps must miss. Unrelated projects should have little influence on a warm check. |
| A single owner for output and writes | Parallel workers inspect files. A deterministic merge keeps diagnostic order and corrections reproducible. |
| Validation before writing | Reparse corrections, detect cycles, recheck the file and preserve encodings and data after `__END__`. |
| Foreground editor protocols | The client controls the lifetime of the process. MCP corrections preview changes by default and confine paths to the project. |

The review found that one invalid `Style/FormatString` rewrite on a
continued string prevented unrelated writes. That rewrite was fixed.
[Correction reporting](corrections.blood) now identifies the failing pass
and participating rules and summarizes withheld changes. Preserve the
all-or-nothing decision until a narrower retry can demonstrate independent
edits and deterministic results. A list of participating rules does not
prove which one caused a failure.

## Architecture work in priority order

1. **Share syntax ownership and scope information.**
   [RubySyntax](mainspring/syntax.blood) exposes indexed collections of
   calls, bodies and other facts. Several groups independently reconstruct
   expression ends, precedence and siblings. Start with callers of the
   [selector index](mainspring/sites.blood) and the
   [method visibility walk](rules/styleclasses_methods.blood). Give a
   statement an owning body and an ordered sibling range, and give each
   embedded expression its outer scope and absolute offset. Migrate one
   rule family at a time. Compare old and new findings and corrected bytes
   on the same input before deleting the old traversal.

2. **Keep rule registration and selection together.**
   Extend the [registry](rules/registry.blood) with each rule's input needs
   and interpolation behavior. Generate dispatch and inventory from that
   data. A focused `--only` test should assert that unrelated expensive
   passes do no work, in addition to checking the emitted rule names.

3. **Make edit conflicts explicit.**
   [Correction policy](correction_policy.blood) has exceptions keyed by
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
   on many small files. The [benchmark guide](benchmarks/README.md)
   explains how to repeat these checks.
