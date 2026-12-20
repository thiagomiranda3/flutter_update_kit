# Rehearse a signed release and recovery

Use a disposable checkout including `f400e90` for the clean-checkout
command and second-host transfer. Start with the
[Linux template](../example/update_kit.linux.yaml). The rehearsal creates a
temporary copy with the fixture's own key, feed and sequence. The private
CA is scoped to the test HTTP client. No system certificate is installed.
All local test servers stop at teardown.

## Reproduce from a clean checkout

On Linux x86_64, install the [build prerequisites](#build-three-appimages)
and prime the SDK and package caches in the checkout.

```sh
fvm install
fvm flutter pub get
fvm flutter precache --linux
python3 -B tool/reproduce.py
```

The last command runs without a provider token. It clones the committed
revision, strips provider variables from the subprocess environment, runs
three builds and checks both upgrade pairs over HTTPS and offline.
Keep the final JSON line.

For a tagged build, verify the full commit against the approved release
record before executing the script. Pass both values from that record.
The command checks the tag in both copies and runs the publisher suite
with disposable keys. No tag is created.

```sh
python3 -B tool/reproduce.py --tag "$RELEASE_TAG" --commit "$APPROVED_COMMIT"
```

Record active setup and troubleshooting time after prerequisites separately
from unattended commands. Keep this value with the report or pass a prior
measurement with `--hands-on-seconds` outside CI. Automated runs leave
this field null. The target is at most 900 seconds of hands-on work.
Report the SDK, host, changes needed and differences in artifact metadata.
Signing keys, signatures and build paths can change sizes.

The [publisher job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636393051/job/156246510057)
at `f400e90` ran the fresh checkout in 123.04 seconds. Scripted setup took
11 seconds and builds took 17, 16 and 17 seconds. Each update transferred
4,033,552 HTTP body bytes in six requests including three ranges. Both
offline runs made zero requests. CI keeps only the three public example
exports in a one-day artifact. The second runner checks its SHA-256 and
receives the verification key separately through the first job's output.
Both runners host their own isolated HTTPS origin.

The [second runner](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636393051/job/156248706097)
restored the editor through 1 → 2 → 3 from the transferred releases. It
received 4,924,576 and 4,924,588 HTTP body bytes respectively, with 601 and
599 ms from handoff to frame. Offline, it recorded 521 and 506 ms and no
requests. This measures automated transfer between machines. External
hosting and an independent contributor's setup time remain unmeasured.

### Independent contributor report

Start timing after the SDK, package cache and system tools are ready.
Count time spent reading instructions, configuring and troubleshooting.
Pause the hands-on timer while waiting for commands to finish. A maintainer
can reproduce a failure after the trial. Record any assistance during the
trial so the result can be interpreted correctly.

| Record | What to keep |
|---|---|
| Starting point | Date, OS and architecture, Flutter and Dart versions, commit and approved tag if applicable |
| Active time | First-time contributor, hands-on seconds, manual fixes and help received |
| Automation | Last JSON line with setup, build and elapsed seconds, plus any failed step |
| Result | Versions, editor recovery, HTTPS bytes and offline request counts for both upgrades |
| Reproduction | Differences between artifacts and any change to a prerequisite or instruction |

Keep the report free of keys, local paths and signed URLs. A failed trial
is useful evidence. Report the step that blocked progress and time spent
there even when there is no final JSON line.

## Build three AppImages

Use Linux x86_64 with FVM, Python 3, Git, curl, OpenSSL, zstd, compiler,
CMake, pkg-config, Ninja, GTK 3 and LZMA development libraries, desktop-file-utils,
Mesa, Xvfb, xauth and D-Bus. Use a writable executable temporary filesystem.
The [workflow](../.github/workflows/appimage.yml) shows the runner setup.
After provisioning, run from the repository root on the revision to test.

```sh
set -eu
git rev-parse HEAD
fvm install
fvm flutter pub get
fvm flutter precache --linux
export LIBGL_ALWAYS_SOFTWARE=1
dbus-run-session -- xvfb-run -a bash .github/probes/appimage.sh
```

The local script reads **committed HEAD** via git archive. It downloads the
two pinned AppImage tools from GitHub and verifies both checksums. Flutter
scaffolding and builds may fetch dependencies. These steps require no token.
The publisher prints setup seconds separately from Flutter build seconds.
Record hands-on minutes separately, including any manual repairs.

The [script](../.github/probes/appimage.sh) generates a disposable signer,
embeds only the public runtime asset, builds each version, verifies the signed
export and stages immutable assets. Preview cannot write. The live feed must
stay unchanged until promotion. For v3 it extracts a fresh source tree,
rebuilds the publisher and uses a copy of the seed, retained SDK and pinned
tools, public key and verified v2 export. No prior Flutter build or installer
cache is needed. The live site remains the promotion destination.

```text
private/
  seed                         protected signing secret, backed up separately
  source.tar                   app, kit, SDK pin and fixture settings
  public                       independently recorded public fingerprint/key
  appimagetool, runtime        pinned tools, verify again before reuse
  export-1/... export-2/...    complete signed inventories, including payloads
  verified cache/              optional, disposable
  site/                        only public release files belong here
    update.json                switch last, revalidate on every check
    v1.0.0-1-…AppImage         immutable, retain while referenced
    v2.0.0-2-…AppImage
    v3.0.0-3-…AppImage
```

The [independent operator drill](providers.md#restore-the-retained-test-inventory-with-another-operator)
uses a separate retained inventory with inert payloads.

The temporary AppImage tree is removed on exit. For a real backup also retain release
history, all sidecars, source and dependency locks, build instructions,
channel and sequence floors, cumulative revocations, hosting settings,
recovery access and separate platform signing credentials. Keep independent
copies. Follow the [provider transfer drill](providers.md) before retiring a host.

The [handoff fixture](../tool/appimage_handoff.dart) starts v1 and replays
the exports through a private HTTPS origin, interrupts v2 publication and
retries it. The test authorizes each handoff programmatically, checks the
installed digest, and waits for the expected version's Flutter frame after
restoring the editor. A second pass disables updater HTTP and renames the
export away before launch. A directory rename simulates disconnection.
[Historical timings and bytes](../PUBLISHER_STATUS.md#evidence-to-reuse)
belong to the revision linked there. Re-run after changing the fixture.

## Measured setup and builds

On 20 December 2026 [the Linux job at `9d78f40`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580448446/job/156072213718)
ran the hosted entry point and a second copy from a fresh clone on the
same x86_64 machine. With SDK and dependencies already provisioned, the
second pass used the local command above in a stripped environment without
provider credentials. The clone and rehearsal took 93 seconds together.

| Entry point | Script setup | Flutter v1 / v2 / v3 | HTTP body bytes 1 → 2 / 2 → 3 | GETs (ranges) |
|---|---:|---:|---:|---:|
| Hosted | 8 s | 18 / 11 / 13 s | 4,924,576 / 4,924,588 | 8 (5) / 8 (5) |
| Local command in clean clone | 9 s | 12 / 11 / 13 s | 4,033,552 / 4,033,852 | 6 (3) / 7 (4) |

The hosted job repeated both upgrade paths inside a loopback-only network
namespace. The HTTPS counts matched the first pass. All offline runs recorded
zero requests. Each pass restored the saved request, two drafts and their
selections. Script setup excludes compiler time, packaging and handoff.
Neither pass needed manual repairs. A new contributor's hands-on setup time
and an independent workstation run remain unmeasured.

## Verify service boundaries

On macOS or Linux with the same cached dependencies run these checks.

```sh
KIT_TEST_ZSTD="$(command -v zstd)" fvm flutter test --no-pub \
  test/https_fixture_test.dart test/https_publication_test.dart \
  test/https_publisher_cli_test.dart test/https_withdrawal_test.dart \
  test/host_migration_test.dart test/remote_publication_test.dart \
  test/updates_test.dart test/supervisor_test.dart test/widgets_test.dart
```

| Scope | Expected or observed updater destinations |
|---|---|
| Direct HTTPS fixture on macOS | One `https://127.0.0.1:<ephemeral-port>` origin for the feed and assets. A deliberate foreign request is blocked before connection. |
| Failover fixture on macOS | Two configured loopback HTTPS ports. The old listener stops and the mirror serves recovery. No third origin. |
| Linux AppImage | Check and download use the fixture origin. Handoff may recheck the feed. Offline mode rejects HTTP. The [d17534f run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580065222/job/156071024876) recorded eight GETs at the fixture origin per upgrade and zero offline attempts. |
| Optional integrations | Publisher mirrors, private gateway and asset origins, GitHub API and release CDN, Sparkle appcast and enclosures, Play or Apple services, or the web app origin. Test each enabled path independently. |

The counters cover the updater transport. They cannot observe arbitrary
native app traffic, OS trust checks, build downloads or store processes.
Treat an unexpected request as a failed run. An unavailable feed leaves the
last observed policy in effect. Display its age, allow editing, respect the
retry deadline and offer a manual retry. A disconnected client cannot learn
a newer withdrawal until it authenticates another policy.

## Recover and review a support attachment

1. Follow [promotion and withdrawal](../MIGRATION.md#build-inspect-and-promote).
   Start at 5%, pause at sequence 2, revoke the bad version at 3 and sign
   the correction at 4 retaining all revocations. Without analytics use an
   explicit manual promotion after local checks. With aggregate health input,
   pause on insufficient samples or excessive failure rates. Recheck a
   client that last saw sequence 1 against the repaired origin.
2. On supervised installs keep the original slot and data profile until
   the trial is healthy. Exercise a crash after editing the trial copy.
   Reopen the old request and draft and inspect the retained migrated copy.
   See [the Getman results](lifecycle.md). After an ordinary installer has
   run, withdrawal cannot uninstall it. Stop the app, back up current data,
   verify the publisher's replacement installer independently and reinstall.
   Restore a compatible pre-migration backup if necessary. Export newer edits
   first where possible. A binary downgrade cannot undo database changes.
3. In the host UI, implement `showLocalPreview` to display the whole string
   and return true only on explicit approval. Save that exact string in a
   user-selected private location. Request separate consent to share it.

```dart
final attachment = await session.diagnostics.reviewAttachment(showLocalPreview);
if (attachment != null) await saveLocally(attachment);
```

The [review test](../test/host_migration_test.dart) checks cancellation,
redaction and snapshot stability while another check runs. Timestamps,
versions and counters may still be sensitive. No attachment is sent by the kit.
