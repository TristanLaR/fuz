# Bundled extensions on five Ruby projects

The [five-project benchmark](2027-01-01-five-projects-m2-autofix.json) identifies the source revisions under each sample's `pin`. For this run we added specs and tests, enabled all 11 gems in the [plugin inventory](../compatibility/plugins/probes/lib/manifest.rb) together, and excluded core departments. This measures the pinned plugin defaults with Ruby 3.4, Rails 8.0 and new cops disabled. It does not measure an application's own configuration, custom cops or runtime test suite.

## Baseline at 3cee1c8

Each difference column counts files. One file can appear in both columns. Findings include the cop, message and both ends of the source range. Corrections compare the complete bytes left by `-a` on independent copies.

| Project | Ruby files | RuboCop findings | Fuz findings | Different findings | Different corrections |
| --- | ---: | ---: | ---: | ---: | ---: |
| GitLab | 21,465 | 249,589 | 250,052 | 681 | 277 |
| Discourse | 4,078 | 68,269 | 68,168 | 121 | 42 |
| Rails | 3,216 | 10,210 | 10,263 | 48 | 17 |
| Homebrew | 2,721 | 16,799 | 16,966 | 120 | 10 |
| Mastodon | 2,589 | 12,537 | 12,548 | 15 | 3 |
| Total | 34,069 | 357,404 | 357,997 | 985 | 349 |

The reference reported an internal error in `RSpec/MatchArray` on GitLab's `spec/lib/gitlab/database/partitioning_migration_helpers/index_helpers_spec.rb` at line 246. Counts include the reports it returned. That file has incomplete reference coverage. Two hidden Homebrew fixture files under `.metadata` were outside the glob.

## Reproduce

Stage regular non-hidden Ruby files in separate directories named after the projects, preserving paths. Use `app/` and `spec/` for GitLab, Mastodon and Discourse. Use `Library/Homebrew/` including tests and excluding vendor for Homebrew. Use `lib/` and `test/` under actioncable, actionmailbox, actionmailer, actionpack, actiontext, actionview, activejob, activemodel, activerecord, activestorage, activesupport and railties for Rails.

Install the [locked bundle](../compatibility/plugins/Gemfile.lock) in the Ruby gem path. From the repository root run

```sh
FUZ_BIN="$PWD/fuz" ruby benchmarks/compatibility/extension_projects.rb "$sources"/{mastodon,rails,discourse,homebrew}
for shard in 0 1 2 3; do
  SHARDS=4 SHARD=$shard FUZ_BIN="$PWD/fuz" ruby benchmarks/compatibility/extension_projects.rb "$sources/gitlab"
done
```

The runner emits one JSON object per project or shard. Inspect `errors` before interpreting `mismatches` and `different_fixes`. Set `FIX_OUTPUT` to an empty scratch directory to retain both corrected versions of differing files. Reference and Fuz runs use fresh copies without application configuration.

## Full replay at 7600e11

On January 2 we compared all 34,069 files again. RuboCop reported 357,404 findings. Fuz matched 357,403 and emitted no additional findings. The comparison includes duplicate counts, messages and source ranges. Each tool applied safe corrections to its own copy. Fuz ran with `--no-parallel`. The reference again reported an internal MatchArray error during correction of the GitLab file identified above, so its output on that file is inconclusive.

| Project | Files | Matching findings | Different findings (files) | Different corrections (files) |
| --- | ---: | ---: | ---: | ---: |
| GitLab | 21,465 | 249,589 | 0 | 11 |
| Discourse | 4,078 | 68,269 | 0 | 17 |
| Rails | 3,216 | 10,209 | 1 | 0 |
| Homebrew | 2,721 | 16,799 | 0 | 0 |
| Mastodon | 2,589 | 12,537 | 0 | 0 |
| Total | 34,069 | 357,403 | 1 | 28 |

The [file inventory](2027-01-01-extension-differences.json) lists the relevant rules. The `bytes` marker indicates different corrected source. Reduced examples are in [rule cases](../../tests/rule_cases.json).

* In Rails, the pinned GetText rule treats a variable named `string` as a message literal. Fuz leaves that expression alone.
* In GitLab, LeadingSubject moves an adjacent `rubocop:enable` comment with a subject. Fuz keeps that comment with the declarations it governs.
* In Discourse, Fuz avoids combining hooks across declarations that can register setup, moving response-specific setup into an outer group, or reversing cleanup order. In `post_alerter_spec.rb`, the pinned HooksBeforeExamples and ScatteredSetup corrections together duplicate a group membership operation. Fuz inserts it once.

These are reviewed differences on the pinned sources. The comparison does not execute the applications or establish compatibility with other plugin versions or configurations.

## Local verification

Run `ruby benchmarks/compatibility/extension_projects_test.rb` to check the inventory totals, reduced rule coverage and file selection guard. The runner now requires every staged file exactly once in both analysis and correction output from each tool. The historical replay above checked selection during analysis only. The lightweight checks do not rerun the applications or revalidate the historical correction output.

With the locked plugin gems on the gem path, run `FUZ_BIN="$PWD/fuz" ruby benchmarks/compatibility/extension_projects_test.rb --replay` to compare the six reduced cases under the full extension configuration. This checks which files differ after correction and which diagnostics differ. Run `FUZ_BIN="$PWD/fuz" ruby tests/rule_cases.rb` for exact expected diagnostics and corrected bytes with the individual rules selected.
