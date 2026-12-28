# Contributing to Flutter Update Kit

Use a clean checkout, [FVM](https://fvm.app/) and the SDK in
[.fvmrc](.fvmrc). This checkout pins Flutter 3.50.3. The package declares
Flutter >=3.50.0 and Dart >=3.14.0 <4.0.0. Check changes to those floors
explicitly when changing dependencies. Keep previous public entry points,
signed feeds and supported installed clients in the compatibility tests.

## First local run

No provider account, signing identity or production key is needed. Provision
the SDK and public packages once. Use a machine with OpenSSL for the Linux
and macOS TLS tests. The optional Zstandard integration needs the zstd CLI.

```sh
fvm install
fvm flutter pub get
fvm flutter analyze --no-pub
fvm flutter test --no-pub
(cd example && fvm flutter test --no-pub)
python3 -B -m unittest discover -s test -p '*_test.py'
node tool/feed_v1.mjs
```

After provisioning, use `fvm flutter pub get --offline` for a clean checkout
with the same dependencies. For quick feedback run
`fvm flutter test --no-pub test/platform_updates_test.dart test/widgets_test.dart`.
On Linux or macOS, run the [publisher rehearsal](doc/rehearsal.md).
Keep provider credentials and production app data outside all fixtures.

## Report a vulnerability privately

Use the public contact email on the [repository owner's profile](https://github.com/thiagomiranda3).
Send the affected version, platform, impact and minimal reproduction with
disposable data. Ask for a private channel before sending sensitive details.
Keep secrets, signed URLs, private paths and vulnerability details out of
public issues. Use the issue tracker for ordinary bugs.

## Propose a provider recipe

Give the recipe a named maintainer and describe the supported operations in
[the provider matrix](doc/providers.md). Include setup, least privileges
for each step, credential lifetime, expected storage, request and transfer
charges, applicable quotas, retention and teardown. Use a disposable prefix.
Remove grants and test objects after the run. Never delete anything still
referenced by a live or retained policy.

Implement the applicable contracts with local doubles. Use
[repository metadata](test/repository_release_test.dart),
[temporary writes](test/object_publication_test.dart) and
[read-back verification](test/remote_publication_test.dart) as fixtures.
Exercise pagination, throttling, expiry, redirects, tampering, interrupted
writes, conditional retries and stale feeds as applicable. Explain any
unsupported operation. Core tests must work without tokens or vendor quotas.
Keep live smoke tests separate. Report their provider, region, date and
outcome without publishing any private endpoint or grant.

## Daily maintenance builds

For a daily candidate, start a `codex/daily-YYYY-MM-DD` branch at the
current `main` commit. Include tests, the next package version and a
changelog entry with the improvement. Wait for Desktop checks, Platforms
and pub score and any other applicable workflows on that commit. Fast-forward
`main` only after they pass. If the base moves, reapply the change and
test the new commit first.

On pushes to these branches and `main`, [Platforms and pub score](.github/workflows/platforms.yml)
checks the package with `dart pub publish --dry-run` and retains six example
release builds for seven days. Look for `example-<kit version>-<platform>-<commit>`
in the run artifacts. The Android APK uses the generated example's development
signing configuration and the iOS app is unsigned. These builds are for
verification only. Package publication requires the release checklist below.

## Release checklist

1. Record the exact commit, SDK, host and tool versions. Review public API,
   [trust boundaries and lock order](doc/release-review.md), dependency
   licenses and the migration guide.
2. Run the checks above and the applicable [desktop](.github/workflows/ci.yml)
   and [platform](.github/workflows/platforms.yml) jobs. Exercise the
   [previous clients](tool/verify_preview.py), recovery, first-frame and
   [distribution gates](BACKLOG.md). Publish measured limitations with results.
3. Have a second contributor check out the candidate tag in a separate clone,
   verify its commit against the approved release record and run
   the [tagged reproduction command](doc/rehearsal.md#reproduce-from-a-clean-checkout)
   with fresh keys. Compare verified inventories, versions, file contents and outcomes.
   Different keys change signatures and embedded trust. Build paths, compiler
   versions, timestamps, archive metadata and platform signing can change
   bytes. Compare exact digests only for identical controlled inputs.
4. Review package contents, version and changelog, run Pana and
   `fvm dart pub publish --dry-run`, verify publisher rights and obtain
   release approval before a permanent publication. Keep distribution keys
   and account access with the publisher. Record the released tag and
   independently verified package once published.

See [format evidence](doc/exports.md) for platforms awaiting live tests.

## Verify the published preview

Use Python 3.10+ and a clone containing the approved commit. This example
checks the 269 files published as `0.3.0-dev.4`. The optional `--ci`
requires an authenticated GitHub CLI and checks all seven suites on `main`
at that same revision. Omit it for a public archive check without GitHub access.

```sh
python3 -B tool/verify_release.py --ci \
  --commit add35d35bab4db302923dd543ffbf938a3c2fd0f \
  --sha256 1099f8a29d64e72a143a14e07e5dd5fdefbf9579ee0e0eae13391f73357adb3d
```

Obtain both values from an independently reviewed release record. The
[verifier](tool/verify_release.py) compares the archive digest and all
file paths and bytes against `git archive`, excluding `.github/`, `.fvmrc`
and `.gitignore` from the Git inventory. Timestamps and ownership may
differ. Add `--tag NAME` to check an existing local release tag against the
same commit. This does not authenticate tag signatures or run the build.
Verify the tag separately and use [the clean checkout procedure](doc/rehearsal.md#reproduce-from-a-clean-checkout)
for independent reproduction. No tag was used for this preview check.
