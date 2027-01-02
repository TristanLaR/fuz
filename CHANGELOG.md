# Changelog

## [0.6.3](RELEASE_NOTES.md) (alpha)

- Withhold safe fixes around early returns that cross a nested `ensure`
  inside a `rescue` clause’s `else` branch. Ruby 3.4 can fail to compile
  the rewritten code even when the original runs successfully.
  [#163](https://github.com/TristanLaR/fuz/issues/163)

## [0.6.2](https://github.com/TristanLaR/fuz/releases/tag/v0.6.2) (alpha)

- Keep blocks attached to the intended Ruby call and protect rescue
  variables from named regexp captures during safe correction.
- Withhold overlapping fixes and preserve comments and evaluation order
  in Rails, RSpec and Performance corrections.
- Report unreadable files and warn when no files match.
- Restore interrupted writes on SIGQUIT.
- Prevent crashes on multibyte Ruby text and long decimal numbers.
- Preserve splatted returns, literal regexp text, RSpec matcher calls and
  setup order during safe correction.
- Use `--ignore-unrecognized-cops` to skip unsupported plugins and custom
  cops. Fuz reports what it skipped on stderr and in JSON.
- Warn about obsolete settings accepted by RuboCop in `fuz rubocop`.
- Keep assignments that a later branch, loop pass or error handler still
  reads. Safe fixes could delete them in 0.6.0.
- Stop several safe fixes from moving code to the wrong branch, including
  around pattern guards such as `in x if y`.
- Keep renamed arguments from changing hash keys or capturing other variables.
- Skip only the file whose correction fails instead of stopping the run.
- Match RuboCop's findings more closely on 19 public Ruby projects.

## 0.6.0 (alpha)

- Encode JSON reports in parallel while preserving file order.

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

## 0.5.5

- Restore `Style/SafeNavigation` diagnostics when you exclude
  `Lint/SafeNavigationChain` with `--except`.

## 0.5.4

- Build with Blood 0.0.28. Parser error handling, editor quick fixes and
  `Rails/WhereExists` were adapted for its ownership checks. This release
  adds no new features.

## 0.5.3

- Fix `Lint/DuplicateMethods` for dynamically scoped constants and implicit
  block parameters.

## 0.5.2

- Withhold fixes that can change evaluation order, variable bindings,
  block arguments, or return values. Review opt-in changes with `-A --diff`.
- Recheck files before writing, preserve hard links and permissions, and
  roll back earlier writes if another file fails. Stage generated TODOs
  together with the config that loads them.
- Handle incomplete edits inside interpolations and nested expressions.
  Reject excessive nesting with a diagnostic.
- Match configuration warnings in `fuz rubocop` and keep `fuz check` strict.
  Cache entries follow the running executable, even through a launcher.

## 0.5.1

- Keep RubyGems version selection working across updates and uninstalls.
- Respect the Ruby target for frozen regular expressions and recognize
  guarded environment variable reads in conditional expressions.
