# RuboCop compatibility

The development branch targets **RuboCop 1.93.0** and covers 613 core cops and 434 cops from [eleven pinned extensions](../benchmarks/README.md#bundled-extensions). Fuz runs without Ruby. Projects that rely on executing custom Ruby cops, formatter classes or configuration code still need RuboCop for those features.

## Rule behavior

**Binary strings.** For `String.new`, `Style/EmptyLiteral` keeps RuboCop’s diagnostic wording and adds `.b` to the suggested literal when applying the fix. Both `''.b` and `"".b` produce mutable ASCII-8BIT strings. In a UTF-8 source file, appending `255` to a plain literal would write two bytes instead of one.

The [0.5.2 example report](../benchmarks/results/2026-12-30-fuz-0.5.2-examples.json) records **37,061 of 37,066** comparable diagnostic inputs and **14,281 of 14,365** comparable correction inputs matching RuboCop. It includes the digest of the packaged Mac executable and the fixture name of every exception. The inputs are the same as in the [earlier run](../benchmarks/results/2026-12-30-verified-examples.json). These results apply to the specified inputs. They cannot establish compatibility with every Ruby program or plugin.

The comparison uses the actual pinned gems as the reference. For each input it checks the rule name, message, severity and source range, including cases where the correct result is no finding. For corrections it compares the final bytes and remaining finding count. It uses `--fix` when RuboCop classifies all the edits as safe and `-A` otherwise.

| Inputs | Comparable diagnostic cases matched | Comparable corrections matched |
| --- | ---: | ---: |
| [Core upstream specs](../benchmarks/README.md#upstream-specification-inputs) | 22,906 / 22,911 | 10,012 / 10,093 |
| [Extension upstream specs](../benchmarks/README.md#upstream-extension-tests) | 9,467 / 9,467 | 2,862 / 2,862 |
| Core examples and hand-written fixtures | 3,185 / 3,185 | 1,043 / 1,046 |
| Extension examples | 1,503 / 1,503 | 364 / 364 |

The recorded comparison covered the previous 1,037 rule names. Static extraction from the upstream specs covers 608 core and 418 extension rules. The extractor expands supported literal loops and shared examples without running the upstream test suites. The counts measure those inputs only.

**Fuz 0.5.3 fixed the five scope names that differed in 0.5.2.** A targeted comparison matched all 80 upstream `Lint/DuplicateMethods` cases, including classes assigned to constants such as `self::A` and blocks with implicit parameters. The full comparison above is from 0.5.2.

**84 corrections differ under `--fix`.** Fuz 0.5.2 makes more conservative edits in safe mode. It left 82 of these inputs unchanged and applied part of the correction in the other two. With `-A` all 84 match RuboCop. The report lists the rule and fixture for each one.

A targeted replay with the regexp fix in `5e53177` used the same
corpus digests and regenerated the RuboCop 1.93.0 results for those 89
exceptions. All five diagnostic cases matched. One of the 84 corrections
now matches in safe mode. In `Lint/LiteralInInterpolation` spec 698, Fuz
can remove a string interpolation because the resulting regexp has the
same source. An odd number of backslashes before the slash can change
`Regexp#source`, so the [behavior tests](../tests/safe_fixes.rb) cover both
even and odd runs. Of the remaining 83 cases, safe mode left 81 unchanged
and partially corrected two. All 83 matched with `-A`. This replay did
not rerun the full example suite.

The spec probes still report a failing overall status. RuboCop rejected 10 core and one extension input. The reference could not produce valid results for another three core and six extension cases. Two reference corrections also produced invalid Ruby by changing `self.it` to `it` in blocks with explicit parameters on Ruby 3.4. Fuz preserves the receiver, including under `-A`. The example runs had three core and one extension rejection. These cases are unchanged from the earlier run and outside the comparable totals.

## Project checks

Fuz 0.5.2, 0.5.3 and 0.5.4 each matched all **32,125 default-rule findings** and **486 Lint
findings** in separate runs on 2,788 files from [nine projects](performance.md#all-nine-projects).
The [replay test](../benchmarks/compatibility/repository_report_test.rb)
compared the file list, exit status and full diagnostics against the
recorded RuboCop results. It used one configuration for all projects.
This resolved the 17 missing and 27 extra default-rule findings in the
[0.5.0 run](../benchmarks/results/2026-12-30-repositories.json).

The separate Lint comparison uses `fuz --lint`. The native `fuz check --lint`
command can report additional `Lint/RedundantCopDisableDirective` findings.
For instance, it reported 25 more on the RubyGems.org application files.
Use the same command mode when reproducing a result.

### Using each project's own configuration

In a [separate test of 12 configurations](../benchmarks/results/2026-12-30-project-configs.json),
Fuz and RuboCop agreed on 68 findings across 664 original files in RSpec,
Sinatra, Fizzy, Rake, IRB, redis-rb and Thor. Six of those samples were
clean. Adding a file with deliberate offenses to each project produced
57 more matching findings, with at least one in every project.

The other five configurations stopped with exit 2. Rails required
`rubocop-md`, Rack required `rubocop-packaging`, and Mastodon required
`rubocop-i18n`. Jekyll loaded custom Ruby code and RubyGems.org used Ruby
YAML tags. Keep RuboCop for these configurations. None of these five
projects counted as a clean scan.

### Follow-up plugin comparisons

- **Rack** loads `rubocop-packaging`. Version 0.6.0 checks Bundler setup
  in tests, git commands in gemspecs and two forms of hard-coded library
  paths. Rack disables cops by default and enables none of these four.
  As a control, removing the require from a copy gave identical reports
  on 49 library files with 19 findings. The native registry now includes
  the four rules. The pinned examples in
  `benchmarks/compatibility/plugins/native_examples.rb` check messages,
  ranges and safe edits. The development binary and RuboCop 1.93.0 also matched
  on Rack’s original configuration at `52941a0`. Both selected 49 library
  files, reported 19 findings and exited with status 1. Run
  `benchmarks/compatibility/plugins/native_replay.rb` with the pinned
  plugin bundle, `FUZ_BIN` and `RACK_ROOT` to repeat the comparison.
- **Rails** loads Packaging and `rubocop-md`. The latter transforms fenced
  code and prose before inspection, filters reports and restores Markdown
  during correction. Rails enables invalid-snippet warnings and disables
  autodetection. Version 2.0.4 also adds a line-length ignore pattern.
  Fuz supports both plugins and both Markdown settings. All eight cases
  passed in the [Markdown fixture](../benchmarks/compatibility/markdown.rb)
  covering two Rails guide excerpts, a spacing mutation, mixed languages,
  invalid syntax and a second correction pass. Run it with the benchmark
  bundle and set `FUZ_BIN` to compare an existing executable. Fuz uses
  Mainspring for autodetection, so syntax acceptance may differ from Ripper.
  Fuz also recognizes CRLF fences, which the 2.0.4 preprocessor skips.
  Without these plugins and the Markdown section, a control on 289
  Active Support files still differed on four files, including indentation
  after `module_function` and syntax diagnostics.
- **Mastodon** uses the RailsI18n group of `rubocop-i18n` and disables
  GetText. The six native checks target version 3.3.0. Although its YAML
  declares both groups disabled, the pinned RuboCop 1.93.0 fixture reports
  both groups when omitted. Explicitly disabling GetText leaves just the
  RailsI18n diagnostics. The unmodified project still has a custom Ruby dependency in `.rubocop/custom.yml` for `Style/MiddleDot`.
  Fuz does not load that Ruby code.

### Earlier project checks

Fuz matched **45,078 findings across 6,882 Ruby files** in the [pinned GitLab application tree](../benchmarks/README.md#full-rule-benchmarks). Each comparison included the path, rule, message, severity, exact range, length and correctability. This check used Ruby 3.4, core defaults with pending rules enabled and no project indexing. GitLab’s own configuration, custom cops and plugins were outside the comparison. The application files helped find and fix bugs, so this result measures regression coverage.

The [engineering review](engineering/review.md) used source from Homebrew and seven of its dependencies outside the original project set. A second sample used different, nested Homebrew files after the first round of fixes. The reports retain both the starting result on each sample and the recheck with the release build from `29509b8`. The samples now serve as regression tests.

| Ruby 3.4 default policy | Files | RuboCop findings | First missing / extra | First differing files | Final missing / extra |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Review sample](../benchmarks/results/2026-12-30-review.json) | 662 | 39,700 | 246 / 234 | 96 | 0 / 0 |
| [Additional nested files](../benchmarks/results/2026-12-30-nested.json) | 1,259 | 55,298 | 28 / 28 | 10 | 0 / 0 |

Equal counts on the nested files initially hid 28 wrong results. One valid spec with `it %Q(description) do` accounted for 26 missing findings. Other cases included alignment in heredoc interpolations, forwarding via `super` and a delegated method alias on a continuation line.

On the recheck, all 94,998 findings matched by file, rule, severity, message, exact range, length and correctability, including duplicate reports. No scan was incomplete. A [separate test](../benchmarks/results/2026-12-30-metrics.json) set seven metrics limits to zero and matched 39,097 reports on the 662 review files. This checks scores in messages and does not add unique files. See [reproduction instructions](../benchmarks/README.md#independent-project-checks).

The [supplemental comparison](../benchmarks/compatibility/supplemental_matrix.rb) includes 41 array and 27 hash examples inside string interpolation, heredocs and other literals. It compares reports and corrected bytes under three indentation styles, including cases with an enclosing method call or a multibyte prefix. That gives 408 file comparisons across check and safe correction modes.

The same suite also compares 19 interpolated assignment cases and 23 nested assignment cases in check and safe correction modes. It covers 17 files with signed integer receivers under Ruby 3.2 and 3.4 in check and aggressive correction modes. The [initial 42 groups](../benchmarks/results/2026-12-30-supplemental.json) matched, including individual edits in RuboCop JSON. The [alpha recheck](../benchmarks/results/2026-12-30-alpha-supplemental.json) matched all 46 groups after adding embedded writes in literals and shadowed arguments with both settings for `IgnoreImplicitReferences`.

A [separate comparison](../benchmarks/results/2026-12-30-alpha-match-safety.json) runs 47 small programs chosen to stress conditional writes. Both tools reported the same `Lint/UselessAssignment` offenses when ignoring the correction safety flag. RuboCop's `-a` changed the observed result in 41 programs. Fuz's `-a` preserved the result in all 47 and produced identical source on a second pass. Under `-A` both tools wrote the same bytes, including the behavior-changing edits. These cases target a known hazard and cannot estimate its frequency in projects.

The alignment checks include 75 cases where a block is part of a list or a command and 101 chained calls under three indentation styles. Each runs in check and safe correction modes. These 756 file comparisons cover both unnecessary changes and missed corrections. [Behavior tests](../tests/safe_fixes.rb) separately execute authored Ruby snippets before and after safe fixes, including postfix conditions, nested scopes, side effects and heredocs.

## Earlier correction comparisons

The [corpus driver](../benchmarks/compatibility/corpus.rb) uses a Ruby 3.4 target with pending cops and the project index disabled. The correction runs compare reports, rewritten bytes, file permissions and independent rechecks of separate copies. The table records matched counts from the initial project runs. The standard library has a separate comparison below because the safe corrections differed in two files.

| Project | Ruby files | Findings before edits | Corrected with `-a` | Corrected with `-A` |
| --- | ---: | ---: | ---: | ---: |
| RuboCop and Rack | 1,010 | 4,350 | 4,028 | 4,259 |
| Nine other libraries | 661 | 12,989 | 14,475 | 16,210 |
| ActiveSupport and four dependencies | 507 | 9,904 | 9,664 | 10,968 |
| The same dependencies with Rails enabled | 507 | 10,050 | 9,771 | 11,101 |
| Extension sources | 551 | 410 | 171 | 217 |

A fix can expose more findings on a subsequent pass, so the number corrected can exceed the starting count. On the release from `29509b8`, the RuboCop and Rack safe run again matched all 4,028 corrections, the contents and permissions of 191 changed files, and the 1,103 findings on recheck.

### Ruby 3.4.3 standard library

The [earlier correction comparison](../benchmarks/results/2026-12-30-corrections.json) matched all **82,458 findings on 975 original files**. Each correction mode used fresh writable copies. These results predate the stricter safe fixes in 0.5.2.

| Mode | RuboCop corrections | Fuz corrections | Different files | RuboCop remaining | Fuz remaining |
| --- | ---: | ---: | ---: | ---: | ---: |
| Safe (`-a`) | 84,260 | 84,253 | 2 | 20,608 | 20,612 |
| All (`-A`) | 108,467 | 108,467 | 0 | 15,510 | 15,510 |

Under `-a`, Fuz retained four assignments in `lib/rdoc/markdown.rb` and `lib/rdoc/parser/ruby.rb`. That affected later corrections and shifted line numbers. The remaining difference in counts came entirely from `Lint/UselessAssignment`. One guard is conservative even when an early return also skips the read. File permissions matched throughout. Under `-A` the two tools agreed on all reported corrections, final bytes and recheck diagnostics.

A focused standard-library run with `--only Lint/UselessAssignment,Lint/UselessTimes` reported the same 14 findings in both tools. In safe mode Fuz kept three assignments in `lib/rdoc/markdown.rb` that RuboCop removed. A `break` may skip a later assignment and leave the first value in use. The [behavior test](engineering/review.md#a-valid-edit-can-still-break-a-program) demonstrates why the distinction matters. Under `-A` both tools corrected all 14 findings and produced identical files.

### Additional policies

The 3,153 files in the first three projects and the standard library also matched with `--enable-pending-cops` (115,589 findings) and `--preview` (83,306 findings). The separate [project index matrix](../benchmarks/compatibility/index_matrix.rb) matched 61 of 61 cases using the optional Rubydex reference gem.

## Syntax, configuration and integrations

The [0.5.2 parser results](../benchmarks/results/2026-12-30-fuz-0.5.2-syntax.json) include each comparison's summary, the names of mismatched inputs and the executable and input digests.

- The [mutation matrix](../benchmarks/compatibility/mutation_matrix.rb) removes individual Ruby tokens and compares validity and exact diagnostics. It matched all 796 cases for Ruby 3.4.
- [Syntax checks](../benchmarks/compatibility/syntax_matrix.rb) matched 183 of 183 cases. The [editing comparison](../benchmarks/compatibility/edit_matrix.rb) matched 376 of 376 cases, including partial Ruby input.
- The [operand matrix](../benchmarks/compatibility/operand_matrix.rb) combines commands, jumps, negation and assignments. Since 0.5.2, the parser has closed all 73 diagnostic differences in that report. All five modes agree with RuboCop on 479 valid and 907 invalid Ruby 3.4 inputs. CI checks all 1,183 syntax diagnostics in the four lint modes, including messages, ranges and follow-up errors. Native `check` verifies validity and scan completeness.
- The [assignment matrix](../benchmarks/compatibility/assignment_matrix.rb) matched all 560 comparisons of 80 inputs on seven targets. It includes writes through call results, block receivers, signed literals, nested rest targets, low-precedence operators and interrupted edits. The native check also verifies that malformed inputs are marked incomplete.
- The [version matrix](../benchmarks/compatibility/version_matrix.rb) covers Ruby 2.7, 3.0 through 3.4, and 4.0. All 4,305 comparisons match RuboCop. Targets through 3.2 follow its legacy parser, which accepts nine examples involving `retry`, nested jumps inside `defined?` and alternative pattern captures. A clean syntax report for those targets does not guarantee that Ruby will compile the file.
- The CLI comparison matched 71 scenarios. Separate checks matched 61 commands, 64 file discovery cases, 108 configuration cases, 58 directive cases, 40 preview cases and 31 TODO scenarios.
- The [multibyte comparison](../benchmarks/compatibility/multibyte_matrix.rb) matched 24 valid and 99 malformed files across 20 encodings and aliases. Both correction modes preserved the original encoding on 48 valid files, including 24 with data after `__END__`. Each withheld all writes when the batch also contained invalid files. The [round-trip check](../benchmarks/compatibility/multibyte_roundtrip.rb) compares source-encoded patch additions and corrected bytes for 1,335,511 reversible non-ASCII mappings against Ruby 3.4.3.
- The [editor tests](../benchmarks/compatibility/editor_matrix.rb) cover eight configurations. The [protocol matrix](../benchmarks/compatibility/protocol_matrix.rb) checks diagnostics, UTF-16 edits, quick fixes and formatting. Both compare proposed command edits separately from request IDs. Fuz waits for the editor’s acknowledgement before completing a command and skips empty edits.
- The [MCP request matrix](../benchmarks/compatibility/mcp_matrix.rb) matched all 24 responses with the optional `mcp` 1.15.0 gem. The separate protocol comparison matched inspection, correction and exit. Initialization and tool discovery differ because Fuz identifies itself, has a fixed tool list and documents an additional write safeguard. MCP corrections preview by default and require `apply: true` for a disk write.

## Boundaries

- Passing the catalog and project checks does not establish universal compatibility. Syntax ownership in embedded expressions, dynamic configuration and automatic edits all need project-specific testing. The [review](engineering/review.md) explains when variable analysis falls back to the outer document and why a failed pattern match can make an apparently unused assignment observable.

- Unsupported syntax or configuration prevents an ordinary check from reporting clean. Native JSON uses exclusive end positions. RuboCop JSON identifies Fuz and uses RuboCop's location fields.
- The output comparison matched 37 of 38 cases. When two formatters target one file, Fuz writes the final report atomically. RuboCop left part of the previous report at the end of that file. Use a separate output path for each report.
- The language server and MCP run in the foreground over stdio. Fuz never starts a Ruby VM or a RuboCop server daemon.

### Encoding differences

The [encoding matrix](../benchmarks/compatibility/encoding_matrix.rb) compares 26 files in three modes against RuboCop 1.93.0. Fuz matched 71 of 78 runs exactly. The other seven differences are intentional.

| Input | RuboCop 1.93.0 | Fuz | Runs |
| --- | --- | --- | --- |
| ISO-8859-1 source | Writes UTF-8 bytes while retaining the ISO-8859-1 declaration | Writes corrected text in ISO-8859-1 | 2 |
| CRLF in `__END__` data | Converts CRLF to LF in the data section | Preserves the data section byte for byte | 2 |
| Incompatible UTF-16LE declaration | Exits 2 and omits the file from JSON | Exits 2, reports `EncodingError`, marks the scan incomplete and withholds all writes | 3 |

The first two differences occur with both `-a` and `-A`. The last also occurs during read-only inspection.

## Reproducing the comparisons

[Build the release executable](development.md#build-from-source) and install the pinned [development dependencies](../benchmarks/README.md). The [core](../benchmarks/README.md#upstream-specification-inputs) and [extension](../benchmarks/README.md#upstream-extension-tests) sections describe the pinned upstream archives. With `archive` set to the core tarball and `archives` set to the extension archive directory, run all four comparisons from the project root.

```sh
ruby benchmarks/compatibility/verify_examples.rb --core-specs "$archive" \
  --plugin-specs "$archives" --fuz-bin "$PWD/fuz" > /tmp/fuz-examples.json
```

The [runner](../benchmarks/compatibility/verify_examples.rb) checks the binary digest after each comparison. The JSON includes separate diagnostic and correction totals plus the fixture name and rule for each exception. Exit 0 requires every result to match. Exit 1 includes the known differences, reference failures and rejected inputs above. Exit 2 indicates a harness error. Add `--results-dir NEW_DIRECTORY` to keep the per-fixture reports. Use `--no-build` when the reference data is already prepared.

### Reviewing a release candidate

Keep the strict JSON alongside the candidate version, archive checksums and executable. Review every exception before adopting it as a baseline. Older totals-only reports lack the required inventory. Repeat the command with the same inputs, adding `--baseline reviewed.json` and redirecting output to a **different** file. Compare the new executable digest with the release artifact. The digest may change between releases.

In gate mode, exit 0 allows unchanged outcomes and lists exceptions that became matches under `gate.resolved`. Exit 1 reports added, missing or changed cases under `gate.changes` with the run and both outcomes. A null side means the case was absent. Changes to the reference Ruby, plugin manifest, RuboCop version, target Ruby or corpus and fixture digests appear under `gate.input_changes` and also fail. A resolution requires unchanged reference expectations. Diagnostic cases fingerprint expected offenses or rejection ranges. Correction outcomes include the flag and byte digests. A missing corrected file has a null output digest. Exit 2 means verification failed, including malformed inventories. Review changes before replacing a baseline or updating published counts. Use the strict totals for the published breakdown and name the exact tested version.

### Focused configuration checks

With Ruby 3.4 and the benchmark core and plugin gems installed, run from the repository root.

```sh
export FUZ_BIN="$PWD/fuz"
export GEM_PATH="$PWD/benchmarks/vendor/plugins:$PWD/benchmarks/vendor/gems:$(ruby -rrbconfig -e 'print File.join(RbConfig::CONFIG["libdir"], "ruby/gems", RbConfig::CONFIG["ruby_version"])')"
ruby benchmarks/compatibility/config_parity.rb
```

The fixed projects compare target lists, selected effective `--show-cops` fields, JSON offenses, exit codes, warnings and file contents after `-A` on separate copies. Paired cases vary exclusion inheritance, heredoc whitespace and Ruby shorthand syntax. The plugin case uses rubocop-rspec 3.11.0. These checks cover only the named settings. For portable configs, vendor remote or home-relative imports as relative YAML, replace dynamic ERB with literal values and move custom Ruby cops to a separate RuboCop run. Fuz cannot execute project Ruby.

A focused run with Fuz 0.5.5 (SHA-256 `4c560ba603d09240d8c1c6b4c60fc9dedbc675b4f4df6237dc0dcd88a24a590b`) and RuboCop 1.93.0 matched six of seven projects exactly. All seven produced identical files. With `AllowInHeredoc: false`, RuboCop reported two insertions around the trailing spaces and Fuz reported one replacement of those spaces. This differs in both lint and correction JSON, so the runner exits 1. Harness failures exit 2. Consumers comparing edits should check the resulting bytes as well.

Run the standalone, encoding and project checks from the same directory.

```sh
export FUZ_BIN="$PWD/fuz"
ruby tests/cli.rb
ruby tests/cache.rb
ruby tests/safe_fixes.rb
ruby tests/parser_stress.rb
ruby tests/file_writes.rb
ruby tests/multibyte.rb
ruby benchmarks/compatibility/encoding_tables.rb --check
ruby benchmarks/compatibility/multibyte_tables.rb --check
ruby benchmarks/compatibility/multibyte_roundtrip.rb
./benchmarks/compatibility/corpus --fuz-bin "$FUZ_BIN"
./benchmarks/compatibility/corpus --extra --fuz-bin "$FUZ_BIN"
./benchmarks/compatibility/corpus --stdlib --fuz-bin "$FUZ_BIN"
./benchmarks/compatibility/plugins/corpus --fuz-bin "$FUZ_BIN"
./benchmarks/compatibility/plugins/dependencies --fuz-bin "$FUZ_BIN"
./benchmarks/compatibility/plugins/dependencies --rails --fuz-bin "$FUZ_BIN"
```

Add `--autocorrect` or `--autocorrect-all` to compare writes and recheck the copies. The core and dependency drivers also support `--enable-pending-cops` and `--preview`. The standard library source comes from the Ruby installation running the reference. Its file count varies with that installation.

```sh
(
  export HERE="$PWD/benchmarks/duplicate_hash_key"
  export FUZ_BIN="$PWD/fuz"
  . "$HERE/_env.sh"
  bundle exec ruby benchmarks/compatibility/supplemental_matrix.rb
  bundle exec ruby benchmarks/compatibility/match_safety.rb
  bundle exec ruby benchmarks/compatibility/multibyte_matrix.rb
  bundle exec ruby benchmarks/compatibility/syntax_matrix.rb
  bundle exec ruby benchmarks/compatibility/edit_matrix.rb
  bundle exec ruby benchmarks/compatibility/assignment_matrix.rb
  bundle exec ruby benchmarks/compatibility/operand_matrix.rb
  bundle exec ruby benchmarks/compatibility/mutation_matrix.rb
  bundle exec ruby benchmarks/compatibility/version_matrix.rb --extended
  bundle exec ruby benchmarks/compatibility/encoding_matrix.rb
  bundle exec ruby benchmarks/compatibility/rule_changes.rb
)
```

The version matrix requires exact agreement. The encoding matrix reports
all differences and fails on unexpected results or unsafe writes. The
rule-change test varies the configuration between runs and compares both cached and fresh results.

## Release timings

The [release measurements](performance.md) compare startup through JSON output and exit. The benchmark validates full diagnostic details before timing each workload. The [cache tests](performance.md#what-changed-in-the-cache) compare cache population, reuse and an edit to one file, then check the effect of adding 10,000 files from unrelated projects. [Earlier results](performance.md#earlier-measurements) are retained separately.
