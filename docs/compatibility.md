# RuboCop compatibility

The development branch targets **RuboCop 1.93.0** and covers 613 core cops and 434 cops from [eleven pinned extensions](../benchmarks/README.md#bundled-extensions). Fuz runs without Ruby. Projects that rely on executing custom Ruby cops, formatter classes or configuration code still need RuboCop for those features.

## Ruby 4 syntax

Ruby 4.0 and 4.1 support is partial. Fuz warns when either version is selected, including through a project's `.ruby-version`. Ruby 4.0 allows a new line before `&&`, `||`, `and` or `or`. Ruby 4.1 also accepts `&nil` and trailing commas in method parameter lists, except after a block parameter or `...`.

We compared syntax acceptance for all ten [Prism 2.3.0 fixtures for Ruby 4.0 and 4.1](https://github.com/ruby/prism/tree/v2.3.0/test/prism/fixtures) at each supported Prism target. These files still differ.

| Ruby target | Fixture | Difference |
| --- | --- | --- |
| 3.3, 3.4 | `4.0/block_call_chaining.txt`, `4.0/endless_methods_command_call.txt` | Fuz accepts newer call syntax on older targets. |
| 3.3, 3.4, 4.0 | `4.1/void_value.txt` | Fuz accepts a `begin` expression with non-value branches that Prism rejects. |
| 4.0, 4.1 | `4.0/endless_method_command_argument.txt` | Fuz rejects `outer(def f = not return v rescue 2)` and `outer defined? (x) {}`. |

This comparison checks whether each whole file parses. It does not compare syntax trees or cover every Ruby construct.

## Rule behavior

**Binary strings.** For `String.new`, `Style/EmptyLiteral` keeps RuboCop’s diagnostic wording and adds `.b` to the suggested literal when applying the fix. Both `''.b` and `"".b` produce mutable ASCII-8BIT strings. In a UTF-8 source file, appending `255` to a plain literal would write two bytes instead of one.

## Project checks

The [five-project benchmark](../README.md#benchmarks) compares diagnostics
and autofix availability. Matching these fields does not guarantee identical
edits. Compare the resulting files and run the project’s tests before
enabling automatic writes.

For example, a `break` can skip a later assignment and leave the first
value in use. A safe fix may therefore retain an apparently unused assignment.

## Boundaries

- Passing the catalog and project checks does not establish universal compatibility. Syntax ownership in embedded expressions, dynamic configuration and automatic edits all need project-specific testing.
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

The [runner](../benchmarks/compatibility/verify_examples.rb) checks the binary digest after each comparison. The JSON includes separate diagnostic and correction totals plus the fixture name and rule for each exception. Exit 0 requires every result to match. Exit 1 includes differences, reference failures and rejected inputs. Exit 2 indicates a harness error. Add `--results-dir NEW_DIRECTORY` to keep the per-fixture reports. Use `--no-build` when the reference data is already prepared.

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
