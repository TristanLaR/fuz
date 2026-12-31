# Changelog

## Unreleased

- Match RuboCop diagnostics for malformed operands and its legacy parser
  behavior for Ruby targets through 3.2.
- Add `fuz rubocop --rubocop-encoding` for comparisons on disposable copies.
  This option can rewrite encoded text and line endings after `__END__`.
  Default corrections continue to preserve both.

- Share byte offsets, comment lookups, body ownership and postfix condition
  classification across more rules. Empty class, ensure and expression
  checks now use Mainspring directly.
- Check safe fixes through both CLI entry points, including repeat runs.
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
