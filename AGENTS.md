This is a Blood package (`package.blood` + `.blood` files).
Run `blood guide` for syntax/laws, `blood guide std` for typed stdlib signatures, and `blood guide list` for all topics.
Run `blood check` and `blood test` after edits (both auto-sync disk).

Keep all production logic in Blood, including Ruby parsing. Ship one native
process with no VM, subprocesses, daemon, foreign parser or Ruby launcher.
Keep reference tools under `benchmarks/` separate from the executable. See
[Runtime](README.md#runtime) for the compatibility and packaging constraints.
For performance changes, verify matching diagnostics before comparing
end-to-end release timings.
