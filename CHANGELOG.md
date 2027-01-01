# Changelog

## [0.6.0](RELEASE_NOTES.md#changes-in-060) (alpha)

- Lint and correct fenced Ruby in Markdown.
- Add Packaging and I18n rules and share Rails schema lookups across workers.
- Support sparse Git indexes and reftable references in changed-file checks.
- Preserve Ruby behavior in Style corrections and protect patch destinations
  reached through symlinks.

- Complete LSP autocorrect commands when the editor applies or rejects the
  edit. Commands with no changes finish immediately.
- Restore partial writes and earlier corrections when a process file-size
  limit interrupts the batch. Check every source before applying fixes,
  even with `--fail-fast`.
- Preserve report permission bits and reject read-only destinations.
  Incomplete scans no longer count uncommitted changes as corrections.
- Preview cache cleanup with `fuz clean --dry-run`.
- Report malformed inline MCP corrections and discard stale versioned LSP
  changes. Clear editor diagnostics when a document closes.
- Verify both platforms' release packages against the same commit and run.
- List corrected files on standard error when a report cannot be written
  after source corrections were committed.
- Activate a generated `.rubocop_todo.yml` when the configuration already
  inherits a similarly named file such as `team.rubocop_todo.yml`.
- Match RuboCop diagnostics for malformed operands and its legacy parser
  behavior for Ruby targets through 3.2.
- Check that corrections preserve declared encodings and `__END__` data,
  and that incompatible encodings abort the entire write batch.
- Share byte offsets, comment lookups, body ownership and postfix condition
  classification across more rules. Empty class, ensure and expression
  checks now use Mainspring directly.
- Check safe fixes through both CLI entry points, including repeat runs.
- Preserve significant whitespace when formatting or applying safe fixes to
  multiline strings, percent literals, regexps and heredocs. The RuboCop
  language server also filters unsafe quick fixes in safe mode.
- Add contributor guides and checks for stale generated rules and mismatched
  package documentation.

## Alpha releases

The packaged [release notes](RELEASE_NOTES.md) include installation
requirements and known compatibility differences.

- [0.5.5](RELEASE_NOTES.md#changes-in-055) restores safe navigation findings
  when the related chain rule is excluded.
- [0.5.4](RELEASE_NOTES.md#changes-in-054) updates the Blood toolchain.
- [0.5.3](RELEASE_NOTES.md#changes-in-053) fixes duplicate method detection.
- [0.5.2](RELEASE_NOTES.md#changes-in-052) improves correction safety, file
  writes, parser recovery and configuration handling.
- [0.5.1](RELEASE_NOTES.md#changes-in-051) fixes gem selection and Ruby
  version handling.
