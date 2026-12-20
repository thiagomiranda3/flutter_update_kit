# Remaining work for Flutter Update Kit

Development checkpoint for 19 December 2026. The [published preview](https://pub.dev/packages/flutter_update_kit/versions/0.3.0-dev.1)
and the [unreleased changes](CHANGELOG.md) have different capabilities.
Use [the migration guide](MIGRATION.md) to reproduce the current flows.
See [the roadmap](BACKLOG.md) for the full release criteria.

## Next end-to-end milestone

**Publish two successive AppImage updates from a real publisher-owned HTTPS host.**
Start from a clean checkout with a separate test app, channel, storage and keys.
The [Linux fixture](.github/probes/appimage.sh) already builds two releases,
stages a static directory, reuses a verified previous installer and launches
a real Flutter window. HTTP is simulated and the offline run removes its
source directory before handoff.

- [ ] Publish 1.0.0, 2.0.0 and 3.0.0 to a disposable staging host. Verify
  every signed asset remotely, Range responses and cache behavior before
  switching the feed. Interrupt the second upload and retry from a clean
  machine. Keep the previous version available throughout.
- [ ] Install 1.0.0 and upgrade twice through the actual feed. Retain an
  unsent draft, selection and saved request. Record setup time separately
  from build time, bytes, request count and restart latency. Repeat with
  networking disabled using the local export.
- [ ] Publish a signed withdrawal, rehearse recovery and key rotation,
  then repeat the comparison with auto_updater and Velopack.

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

- The [AppImage job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50562780703/job/156016881715)
  launched both Flutter versions through a staged directory and again
  after disconnecting the offline export.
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
