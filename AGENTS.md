This is a Blood package (`package.blood` + `.blood` files).
Run `blood guide` for syntax/laws, `blood guide std` for typed stdlib signatures, and `blood guide list` for all topics.
Run `blood check` and `blood test` after edits (both auto-sync disk).

Keep all linting and formatting logic in Blood, including Ruby parsing.
The standalone executable must work with no VM, subprocesses, daemon,
foreign parser or launcher. Only the gem may include a RubyGems install
hook and a fallback that replaces itself with the native executable.
Keep reference tools under `benchmarks/` separate from the executable. See
[Runtime](README.md#runtime) for the compatibility and packaging constraints.
For performance changes, verify matching diagnostics before comparing
end-to-end release timings.
