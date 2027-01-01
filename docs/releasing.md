# Preparing a Fuz alpha

Release checks build packages on GitHub Actions. You can also build locally.
By default, neither process publishes anything. Only an approved release run can publish.
Keep one directory per version under the ignored `dist/`
directory. Older directories may contain packages with different terms.

## Stage the files

1. Set the same numeric version in [fuz.gemspec](../fuz.gemspec),
   [package.blood](../package.blood) and `FUZ_VERSION` in
   [arguments.blood](../src/cli/arguments.blood). Update the gem date, version tests,
   this checklist, [README](../README.md), [install guide](install.md) and
   [release notes](../RELEASE_NOTES.md). The numeric version lets
   `gem install fuz` resolve the gem without a prerelease flag. Label the
   alpha in the docs. Include the MIT license and [third-party notices](../licenses/README.md)
   in both distributions.
2. Commit the changes, then [build the release bundle](#build-the-release-bundle)
   from that commit. Do not collect files from separate runs or replace one
   platform later. The bundle must come from one commit and one workflow run.

## Build the release bundle

In **Actions → Release checks → Run workflow**, choose the release branch
and start the run. Confirm the run uses the intended commit. After
both platforms pass, the **Release bundle** job rejects the packages unless:

- there is one macOS and one Linux build, each with a gem, an archive and
  their `.sha256` files, and nothing is missing, extra or duplicated
- both build records name the job's commit, workflow run and Fuz version
- recomputed checksums match the sidecars and build records
- the gem and archive hold the same executable for the named platform, and
  every other file matches the commit

Download `fuz-release-<commit>` within seven days and unpack it into
`dist/fuz-0.6.1`. It holds the four packages, their sidecars and
`SHA256SUMS`. The `fuz-linux-x86_64-<commit>` and `fuz-macos-arm64-<commit>`
artifacts are inputs to this job, not a release. If a check fails, fix the
cause and start a new run instead of assembling the files by hand.

Check the download from the repository root:

```sh
(cd dist/fuz-0.6.1 && shasum -a 256 -c SHA256SUMS)
```

On Linux, `sha256sum -c SHA256SUMS` also works. Keep the tested files
unchanged. Signing an executable changes its bytes and invalidates the
bundle. Any signing has to happen before CI packages that platform.

Use the exact `.gem` filename for `gem install --local`. With both platforms
in one directory, RubyGems 3.6.8 can select the first file for a version
before checking the platform. A registry indexes the platforms separately.

## Package locally

Use local packages to test packaging changes. They have no build record,
so they cannot join a release bundle. Run the packager with the tested
release binary.
It reads `./fuz` or `FUZ_BIN` and stages the exact files listed in
[fuz.gemspec](../fuz.gemspec). Use the packaging script so the binary is
placed at `libexec/fuz` and the gem platform comes from the executable.
Ruby is needed for packaging and the installation tests. The standalone
executable runs without it.

```sh
release=fuz-0.6.1
out="dist/$release"
ruby script/package_alpha.rb "$out"
case "$(uname -sm)" in
  "Darwin arm64") ruby tests/alpha_install.rb "$out/$release-arm64-darwin.gem" ;;
  "Linux x86_64") ruby tests/alpha_install.rb "$out/$release-x86_64-linux-gnu.gem" ;;
esac
```

The script writes a `.tar.gz`, a `.gem` and a SHA-256 sidecar for each.
It compares the extracted files with the inputs and runs the standalone
smoke test once on the shared executable. It refuses to overwrite a
different build with the same name. The installation test uses temporary
RubyGems and Bundler directories and runs entirely offline.

When the engine version changes, build a fresh executable on each target.
The optional `--from-gem PREVIOUS.gem` flag accepts a trusted, checksummed
alpha gem only when its engine already has the requested version.
Run `ruby tests/gem_launcher.rb` to exercise upgrades and version selection
with tiny offline fixtures. Run `ruby tests/release_bundle.rb` to check that
incomplete, stale and mismatched bundles are rejected. It needs no build.

Before publishing, complete the [Linux floor check](#required-linux-floor-check)
and [Ruby compatibility checks](#packaged-ruby-compatibility) on the verified
packages. For signed candidates also follow the [macOS checks](#optional-macos-notarization-rehearsal).

## Publish after approval

One-time setup for the gem owner — in [Fuz on RubyGems](https://rubygems.org/gems/fuz),
open **Trusted publishers** and register GitHub owner `TristanLaR`, repository
`fuz`, workflow `ci.yml` and environment `release`. Keep the environment
restricted to the main branch with maintainer approval required.

The default run only builds and verifies. To release, select `main` and
enable **Publish** when starting Release checks. Review the commit, release
notes and bundle, then complete the checks above before approving the
`release` deployment. Approval authorizes both gem pushes and the GitHub
prerelease. No saved API key is needed.

If a push fails, rerun the failed job within seven days using the same
bundle. The job skips matching published gems and rejects different bytes
for an existing version. If the GitHub tag already exists, inspect it and
finish the release manually rather than moving the tag.

## Required Linux floor check

Before publication, verify SHA256SUMS above and run the final archive in
a trusted, locally available linux/amd64 Python 3 slim Bookworm image.
Set IMAGE to its immutable digest reference (python@sha256 followed by
a colon and the digest). Record the digest and runtime output with the
release. Stop on failure. Keep the workflow's objdump report for diagnosis.

```sh
(
  set -eu
  printf '%s\n' "$IMAGE" | grep -Eq '^python@sha256:[0-9a-f]{64}$'
  docker run --rm -i --pull=never --network none --platform linux/amd64 \
    -v "$PWD/dist/fuz-0.6.1:/release:ro" "$IMAGE" python3 - \
    /release/fuz-0.6.1-x86_64-linux-gnu.tar.gz 0.6.1 < script/linux_floor.py
)
```

## Packaged Ruby compatibility

Run this before release on Ruby 2.6 with RubyGems 3.4.22 and Bundler
2.4.22, then on current supported Ruby with RubyGems >= 3.5.19 and a
compatible Bundler. Use clean environments with network disabled and
ruby, gem and bundle from the same installation. Record all three versions.
Use the matching extracted archive executable and an earlier stable
same-platform gem with its checksum, both from verified packages.

```sh
bundle --version
FUZ_BIN="$pkg/fuz" ruby tests/alpha_install.rb "$pkg.gem" "$previous"
```

Set pkg to the absolute package stem without extension or
a path relative to the checkout.
Set previous to the older gem path including its extension. The second
argument enables the upgrade and uninstall checks.

## Optional macOS notarization rehearsal

On a trusted maintainer Mac only, use a tested executable, a Developer ID
Application certificate and an existing notarytool keychain profile.
Never pass passwords or keys, or configure these in PR jobs. This command
signs a temporary copy and **uploads it to Apple** inside a disposable ZIP.

```sh
ruby script/package_alpha.rb --notarize "$identity" "$profile" dist/signed-candidate
```

Save the submission ID. Only Accepted proceeds to packaging, byte comparison,
smoke testing and final checksums. On failure inspect
`xcrun notarytool log "$id" --keychain-profile "$profile"`, fix the cause
and repeat in a fresh output directory. Never modify a finished bundle.
This local candidate cannot enter the current single-run release bundle.
A trusted release signing stage before packaging is still required to ship it.

Before claiming support, download the exact candidate archive via Safari
on a clean Apple Silicon Mac running macOS 15 with Gatekeeper enabled
and network access for ticket lookup. Verify the checksum, extract with
Archive Utility and confirm quarantine with `xattr -p com.apple.quarantine "$pkg/fuz"`.
Confirm `spctl --status` reports assessments enabled. Verify the bare
executable with `codesign --verify --strict --test-requirement='=notarized' -vv "$pkg/fuz"`.
Then launch the quarantined copy normally with `"$pkg/fuz" --version`
to test Gatekeeper. Record OS, digest, verification and launch output.
Stop if blocked or quarantine is missing. Check the signing identity,
submission and downloaded bytes, then retry on a fresh Mac without bypasses.
