# Remaining work for Flutter Update Kit

Development checkpoint for 20 December 2026. The
[0.3.0-dev.3 preview](https://pub.dev/packages/flutter_update_kit/versions/0.3.0-dev.3)
adds remote verification and static key rotation. See the [migration guide](MIGRATION.md)
and the [roadmap](BACKLOG.md) for release criteria.

## Reproducible publisher checks

- [x] Rehearse a 1.0.0 → 2.0.0 → 3.0.0 static release on private loopback
  HTTPS. Simulate an interrupted upload with a hidden half-file, reject
  promotion, verify the old feed and retry from a fresh copy of the signed
  export. Check HTTP ranges, ETags and immutable caching. The [integration
  test](test/https_publication_test.dart) reuses a 2 MiB block and fetches
  exactly 1 KiB of changed data on each upgrade, plus the manifests.
- [x] Exercise [verification before promotion](test/https_publisher_cli_test.dart)
  with real Zstandard frames. Reject a damaged final frame. The test uses
  `KIT_TEST_ZSTD`, a private CA and a temporary document root.
- [x] [Withdraw a pending installer](test/https_withdrawal_test.dart),
  reject stale offers, stage recovery with a new signer and retire the
  old key. The test ends at the verified pending installer.
- [x] Run [compatibility checks](tool/verify_preview.py) with separate
  profiles for the dev.1, dev.2 and dev.3 previews.

## Next end-to-end milestone

**Publish two successive AppImage updates from a publisher-owned HTTPS host.**
Start from a clean checkout with a separate test app, channel, storage and keys.
The [Linux fixture](.github/probes/appimage.sh) builds three releases,
times setup separately from builds and repeats upgrades over loopback TLS
and offline media. The offline updater forbids HTTP clients and disconnects
its export before launch. The [editor probe](.github/probes/frame.dart)
checks the saved request and restores two different selections.

- [ ] Repeat on an external staging origin. Interrupt a real transfer, retry
  on another machine, and check multiple cache locations before and after
  promotion. Retain old assets for clients using earlier policies.
- [ ] Repeat on a network-isolated machine with physical removable media.
  Compare real request counts, body bytes, restart latency and editor state
  with the runner measurements.
- [ ] Rehearse withdrawal and recovery on that host. Repeat the comparison
  with auto_updater and Velopack on matching builds.

## Release gates

- [ ] **Desktop trust and recovery.** Exercise Developer ID, notarization,
  Gatekeeper and Sparkle in the actual install location on a clean Mac.
  Test Authenticode, trusted MSIX and interactive DEB/RPM prompts on clean
  systems. Force power loss and disk exhaustion during installation and
  restoration. Verify installed identity and health after handoff. Full
  EXE installs do not inherit the AOT supervisor's rollback guarantees.
- [ ] **Getman dev.** Integrate signed Windows and Linux feeds and the
  external launcher into the distributed app. Repeat the macOS production
  upgrade. Existing [Getman trials](AOT.md#run-the-getman-desktop-pilot)
  use isolated builds and profiles.
- [ ] **Mobile.** Validate flexible and immediate Play updates and the
  StoreKit flow with eligible accounts on physical devices. Include
  interruption, backgrounding, cancellation and relaunch. Device CI uses
  a simulated Play service and an iPhone simulator. Keep mobile code delivery
  with the stores and offline content limited to allowlisted data.
- [ ] **Publication.** Verify domain ownership and publisher access before
  any package transfer. Confirm the next release version, review compatibility,
  rerun platform CI, Pana and a dry run, and obtain release approval before
  publishing another permanent version.

## What changed since the preview

Implementation `6f5574c` and the retained-inventory rehearsal at `cc02cde`
are local source revisions. The working backlog records evidence per criterion.
The [recovery drill](doc/providers.md#restore-the-retained-test-inventory-with-another-operator)
passed on a clean, network-restricted copy with a second automated operator. Early results use disposable keys and profiles.
Do not infer a new platform CI pass from the historical runs below.

| Priority | Local evidence | Next external check |
|---|---|---|
| P0 · DX-01–04 | Both Flutter setup styles, persisted intervals, [project settings](doc/project.md), doctor, OS locks and shared cache cleanup | Single Windows approval, installed bytes, frame and no repeated prompt |
| P0 · DX-05–06 | [Exports](doc/exports.md), Sparkle reconstruction, read-only live comparison, interrupted stage and retry | Run the updated [Linux rehearsal](doc/rehearsal.md) from the retained backup, record destinations and operator time, then repeat on staging |
| P1 · DX-07–09 | Simulated disconnection, verified repository baselines, [transfer study](doc/transfer-study.md) with Getman and Rust inputs | Physical removal, private providers and an installable Getman release pair |
| P1 · DX-10–13 | Windows template checks, [Getman lifecycle](doc/lifecycle.md), [portable recovery](doc/portable.md), [provider contracts](doc/providers.md) | Clean Windows provisioning, removal and shortcuts. Live conditional writes and range requests |
| P2 · DX-14–16 | [Optional WinSparkle](doc/winsparkle.md), [runtime graph](doc/runtime-study.md), [Rust indexing](doc/rust-study.md) | Use an existing signed Windows appcast. Keep the Dart implementation because indexing missed the adoption threshold |
| OSS | [Feed compatibility](doc/feed-v1.md), [cancelled edits](doc/mobile-edits.md), [startup](doc/getman-startup.md) and [contributor guide](CONTRIBUTING.md) | Independent tagged build, eligible devices and clean installations |

## Evidence to reuse

The [three-version AppImage run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50564824880/job/156023326676)
at `8a1a273` took 8 seconds for publisher setup and 23, 12 and 12 seconds
for the Flutter builds. Each full installer was 8,911,352 bytes.

| Source | Upgrade | HTTP body bytes | Requests (ranges) | Check + download | Handoff to frame |
|---|---|---:|---:|---:|---:|
| Loopback HTTPS | 1 → 2 | 4,924,576 | 8 (5) | 542 ms | 726 ms |
| Loopback HTTPS | 2 → 3 | 4,924,588 | 8 (5) | 392 ms | 625 ms |
| Offline export | 1 → 2 | 0 | 0 (0) | 380 ms | 539 ms |
| Offline export | 2 → 3 | 0 | 0 (0) | 324 ms | 554 ms |

Counts include manifest rechecks and exclude publisher traffic, headers
and TLS overhead. The frame marker is polled every 100 ms. These are
single-run measurements on a disposable runner with local storage.

- [Inno Setup](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50561716427/job/156013572488)
  and [NSIS](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50561716427/job/156013572599)
  reopened the updated app and matched its AOT bytes on disposable Windows hosts.
- [Getman on Windows](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50560055463/job/156008324798)
  recovered saved work after a forced failure. [Getman on Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50560055463/job/156008324989)
  retained its vault and draft through DEB and RPM upgrades.
- [Publisher tests](tool/verify_publisher.py) cover interrupted staging,
  tampering, preview, cache reuse and independent signing keys. The
  [Sparkle probe](tool/probe_sparkle.py) uses disposable ad hoc signatures
  and checks that production packaging rejects them.
