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

## Focused replay

We replayed the union of files with different findings or corrections at baseline against 6d7dced. After 4905f57 we replaced the results for the 50 GitLab files with differences in NamedSubject or LeadingSubject. The other files were not rerun after that last change. This replay cannot detect new differences in files that matched at baseline.

| Project | Replayed | Different findings | Different corrections | Of those, blank lines only |
| --- | ---: | ---: | ---: | ---: |
| GitLab | 707 | 103 | 169 | 118 |
| Discourse | 145 | 14 | 24 | 1 |
| Rails | 50 | 1 | 0 | 0 |
| Homebrew | 120 | 10 | 3 | 0 |
| Mastodon | 15 | 0 | 0 | 0 |
| Total | 1,037 | 128 | 196 | 119 |

The [remaining differences](2027-01-01-extension-differences.json) list each affected file and the rules with different findings. The marker `blank lines` means the sequences of nonblank lines were identical. The marker `bytes` covers other correction differences. Neither classification establishes runtime equivalence. A rule listed for a file may be unrelated to the correction difference in that file.

The Rails diagnostic is a deliberate GetText difference recorded in [rule cases](../../tests/rule_cases.json). The pinned rule reports a variable named `string` as a message literal. Other recorded exceptions include RSpec hook order around eager setup and matcher rewrites that can change behavior. Remaining differences include RSpec mock handling, Capybara selectors and hook placement. They need individual review before claiming compatibility across these applications.
