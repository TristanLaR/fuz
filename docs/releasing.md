# Preparing a Fuz alpha

Packaging is local. It creates no Git tag, GitHub release or RubyGems
registration. Keep one directory per version under the ignored `dist/`
directory. Older directories may contain packages with different terms.

## Stage the files

1. Set the same numeric version in [fuz.gemspec](../fuz.gemspec),
   [package.blood](../package.blood) and `FUZ_VERSION` in
   [arguments.blood](../src/cli/arguments.blood). Update the gem date, version tests,
   this checklist, [README](../README.md), [install guide](../ALPHA.md) and
   [release notes](../RELEASE_NOTES.md). The numeric version lets
   `gem install fuz` resolve the gem without a prerelease flag. Label the
   alpha in the docs. Include the MIT license and [third-party notices](../licenses/README.md)
   in both distributions.
2. [Package each platform](#package-an-alpha) into the same
   version directory. A version bump requires a native build for each
   platform. For packaging changes alone, `--from-gem` can reuse an
   earlier alpha gem with the same engine version and a trusted checksum.
3. From the repository root, assemble the four checksums once both
   platforms are present. Stop if any checksum is missing or fails.

```sh
(
  set -eu
  release=fuz-0.5.4
  cd "dist/$release"
  sums=$(cat "$release-arm64-darwin.gem.sha256" \
             "$release-arm64-darwin.tar.gz.sha256" \
             "$release-x86_64-linux-gnu.gem.sha256" \
             "$release-x86_64-linux-gnu.tar.gz.sha256")
  printf '%s\n' "$sums" | shasum -a 256 -c -
  printf '%s\n' "$sums" > SHA256SUMS
)
```

On Linux, `sha256sum -c SHA256SUMS` also works. Keep the tested files
unchanged. Signing an executable changes its bytes and requires new
packages and checksums for that platform.

Use the exact `.gem` filename for `gem install --local`. With both platforms
in one directory, RubyGems 3.6.8 can select the first file for a version
before checking the platform. A registry indexes the platforms separately.

## Package an alpha

Run the packager once on each target with the tested release binary.
It reads `./fuz` or `FUZ_BIN` and stages the exact files listed in
[fuz.gemspec](../fuz.gemspec). Use the packaging script so the binary is
placed at `libexec/fuz` and the gem platform comes from the executable.
Ruby is needed for packaging and the installation tests. The standalone
executable runs without it.

```sh
release=fuz-0.5.4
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
with tiny offline fixtures.

## Publication is a separate decision

Wait for the maintainer's approval before doing any of the following.

- Confirm the intended account can publish `fuz` on RubyGems.org. The first
  [successful upload](https://guides.rubygems.org/publishing/) claims the
  name. The configured push host restricts the destination only.
- Publish the two platform gems from the selected version directory,
  `fuz-0.5.4-arm64-darwin.gem` and
  `fuz-0.5.4-x86_64-linux-gnu.gem`. Check that both platforms are
  listed before announcing the release.
- Decide who can see the repository. The gem links to the source and
  release notes on GitHub. A private repository limits access to those
  links and its releases. Review the repository and history before any
  visibility change.
- For GitHub, tag the chosen commit as `v0.5.4` and mark its release
  as a prerelease. Use [the notes](../RELEASE_NOTES.md) for the description.
  Attach only the four files named in `SHA256SUMS`, their four `.sha256`
  files and `SHA256SUMS` itself. Never upload the entire `dist/` directory.
