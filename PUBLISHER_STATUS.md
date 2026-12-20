# Remaining work for Flutter Update Kit

Development checkpoint for 19 December 2026. The
[0.3.0-dev.2 preview](https://pub.dev/packages/flutter_update_kit/versions/0.3.0-dev.2)
is published from `8cf29b6`. Remote verification and static key rotation
are on main after that preview. See the [migration guide](MIGRATION.md)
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
  profiles for both hosted 0.3.0 previews.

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
  with auto_updater and Velopack.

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

## Remaining engineering backlog

| Priority | Area | Acceptance still needed |
|---|---|---|
| P0 | DX-01 to DX-04 | Verify host lifecycle and opt-in scheduling across restarts, expand project settings and diagnostics to platform prerequisites, and test ownership across several installations sharing a cache. |
| P0 | DX-05 and DX-06 | Complete the HTTPS milestone above. Track first-install and in-app support separately for MSI, MSIX, PKG, DMG, DEB, RPM, portable archives and mobile/web exports. Automate signing where credentials are available. |
| P1 | DX-07 and DX-08 | Test physical removal and unavailable mounted shares mid-transfer. Add direct GitHub retrieval of verified previous installers. Today the CLI accepts a local manifest or direct public HTTPS feed. |
| P1 | DX-09 | Benchmark adjacent and skipped releases with cold and warm caches, slow networks and interruptions. Compare estimates with actual transfers. The [per-file experiment](AOT.md#estimate-per-file-changes-in-an-unpacked-build) measures reconstructed bytes only. Keep native changes on the full installer path until platform verification and rollback are proven. |
| P1 | DX-10 to DX-13 | Add opt-in Windows prerequisite and shortcut handling, lifecycle hooks, portable desktop installation and publisher-owned storage providers. Validate private S3 and R2 ranges against real test buckets. |
| P2 | DX-14 to DX-16 | Assess WinSparkle migration, optional package separation and the measured benefit of a shared Rust core. Repeat the product comparison before committing to another runtime. |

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
