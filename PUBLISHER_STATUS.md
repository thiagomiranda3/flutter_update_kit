# Remaining work for Flutter Update Kit

Development checkpoint for 20 December 2026. The
[0.3.0-dev.4 preview](https://pub.dev/packages/flutter_update_kit/versions/0.3.0-dev.4)
adds desktop packaging, offline recovery and private download verification. See the [migration guide](MIGRATION.md)
and the [roadmap](BACKLOG.md) for release criteria.

## Published preview and follow-up work

[`0.3.0-dev.4`](https://pub.dev/packages/flutter_update_kit/versions/0.3.0-dev.4)
is the [`main` revision `add35d3`](https://github.com/thiagomiranda3/flutter_update_kit/commit/add35d35bab4db302923dd543ffbf938a3c2fd0f).
[Archive verification](CONTRIBUTING.md#verify-the-published-preview)
matched all 269 files. All seven suites passed at that revision.

| Suite | Evidence |
|---|---|
| Desktop | [Windows, Linux and macOS](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630283) |
| Platform builds and Pana | [Six builds and 160/160](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630129) |
| Windows installers | [Inno Setup and NSIS](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630140) |
| WinSparkle | [Native DLL](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630211) |
| Getman | [Windows and Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630086) |
| AppImage | [Publisher and receiver](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630079) |
| Mobile | [Emulator and simulator](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630118) |

**After publication**, the source branch added [confirmed local repair](README.md#whole-application-recovery),
installation-volume preflight, [private object publication](doc/providers.md#publish-with-private-read-access),
[low-space recovery](doc/portable.md) and [Windows and Linux comparisons](doc/comparison.md).
The [Getman pilot](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50643166982)
recovered the selected version after damage to both installations. Local
checks passed 492 package tests with Zstandard, five example tests,
27 Python tests and 15 Node feed cases. The compatibility probe exercises
all four published previews. The [desktop suite](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50644359840)
and [six platform builds](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50644359807)
passed at `2f73828`, including the Windows preflight and full Pana score.
Two additional interrupted repair and selection tests ran locally at
`89bf789`. See the [maintainer review](doc/release-review.md).

## Earlier preview verification

The [desktop tests](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50637970868)
and [six platform builds](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50637970899)
passed at `0254e7d` on 20 December 2026. The [web job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50637970899/job/156251408576)
confirmed 160/160 Pana points, all six platform tags, WebAssembly and
Swift Package Manager. Local checks through `0254e7d` passed with 483 package
tests, five example tests, 24 Python tests and 15 Node feed cases. The
publication dry run reported zero warnings.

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
- [x] Check [private read URLs and ranges](doc/providers.md#check-private-gets-before-rollout)
  over HTTPS using temporary grants on a disposable server. The CLI takes
  the URL map on stdin. The client reused 2 MiB from an earlier installer.
- [x] Verify desktop installs and launches with [temporary credentials](doc/exports.md#evidence-by-format).
  Windows installed two signed MSIX releases. macOS Installer installed one
  PKG and upgraded twice in `/Applications`. In a separate [Sparkle rehearsal](doc/sparkle-rehearsal.md#native-installation-and-automatic-relaunch)
  the editor reopened automatically through 1 → 2 → 3, including a missing
  delta and ZIP recovery. Linux ran both updates on a [second VM](doc/rehearsal.md#reproduce-from-a-clean-checkout).

## Remaining publisher checks

The [publisher checklist](PUBLISHER_BACKLOG.md) records **42 of 45 criteria**
complete. DX-05 and OSS-07 passed in the test environments. The three open
criteria require independent reproduction. These counts measure the
publisher workflow. The [release roadmap](BACKLOG.md) tracks production
readiness separately.

| Criterion | Evidence still required |
|---|---|
| DX-06 | Complete the OSS-01 rehearsal and verify the 15-minute hands-on target independently |
| OSS-01 | A new contributor runs the [Linux walkthrough](doc/rehearsal.md#reproduce-from-a-clean-checkout) and reports active setup and build durations separately |
| OSS-09 | A contributor reproduces an approved release tag with disposable keys. Only commit-based CI evidence is available |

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
- [ ] Rehearse withdrawal and recovery on that host. Extend the
  [desktop comparisons](doc/comparison.md) with independent setup and
  installation timing. The current results cover auto_updater startup
  and Velopack packaging and reconstruction.

## Release gates

- [ ] **Desktop trust and recovery.** Exercise Developer ID, notarization,
  Gatekeeper and Sparkle in the actual install location on a clean Mac.
  [App Installer](doc/exports.md#windows-app-installer) passed on a
  disposable Windows VM with test trust. Verify production Authenticode
  and interactive installer prompts on clean systems, including DEB/RPM.
  [Staging and profile copy](doc/portable.md) exhausted a disk image.
  Test physical power loss and native installer rollback under disk pressure.
  Verify installed identity and health after handoff. Full
  EXE installs do not inherit the AOT supervisor's rollback guarantees.
- [ ] **Getman dev.** Integrate signed Windows and Linux feeds and the
  external launcher into the distributed app. Repeat the macOS production
  upgrade. The [Windows and Linux pilots](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50637545697)
  selected the new version after migration and recovered after exit 17.
  The [macOS pilot](doc/sparkle-rehearsal.md#native-installation-and-automatic-relaunch)
  reopened the saved tab in build 204. All used isolated builds and profiles.
- [ ] **Mobile.** Validate flexible and immediate Play updates and the
  StoreKit flow with eligible accounts on physical devices. Include
  interruption, backgrounding, cancellation and relaunch. [Device CI](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50638138724)
  passed five tests with simulated Play on Android and two on the iPhone
  simulator at `766f0e4`. Keep mobile code delivery
  with the stores and offline content limited to allowlisted data.
- [ ] **Publication.** Verify domain ownership and publisher access before
  any package transfer. Confirm the next release version, review compatibility,
  rerun platform CI, Pana and a dry run, and obtain release approval before
  publishing another permanent version.

## What changed since 0.3.0-dev.3

Implementation `6f5574c` and the retained-inventory rehearsal at `cc02cde`
are included in 0.3.0-dev.4. The working backlog records evidence per criterion.
The [recovery drill](doc/providers.md#restore-the-retained-test-inventory-with-another-operator)
passed on a clean, network-restricted copy with a second automated operator. Early results use disposable keys and profiles.
Each CI link records its own source revision.

| Priority | Local evidence | Next external check |
|---|---|---|
| P0 · DX-01–04 | Both Flutter setup styles, persisted intervals, [project settings](doc/project.md), doctor, OS locks and shared cache cleanup | Windows confirmed one save and exit per upgrade, installed bytes and all three frames. Validate OS dialogs in distribution |
| P0 · DX-05–06 | [Exports](doc/exports.md), native Sparkle relaunch, private GET verification, interrupted stage and retry | [Retained backup and loopback isolation passed](doc/rehearsal.md#measured-setup-and-builds). Time a new contributor and repeat on staging |
| P1 · DX-07–09 | Simulated disconnection, verified repository baselines, [transfer study](doc/transfer-study.md) with Getman and Rust inputs | Physical removal and private providers. The [three complete archives](doc/transfer-study.md#three-complete-getman-archives) used ad hoc signing |
| P1 · DX-10–13 | Windows template checks, [Getman lifecycle](doc/lifecycle.md), [portable recovery](doc/portable.md), [provider contracts](doc/providers.md) | Interactive runtime installation, physical removal and live conditional writes and range requests |
| P2 · DX-14–16 | [Optional WinSparkle](doc/winsparkle.md), [runtime graph](doc/runtime-study.md), [Rust indexing](doc/rust-study.md) | WinSparkle checked native signatures and intercepted handoff. Test the interactive installer on a clean host. Dart indexing remains in use |
| OSS | [Feed compatibility](doc/feed-v1.md), [cancelled edits](doc/mobile-edits.md), [startup](doc/getman-startup.md) and [contributor guide](CONTRIBUTING.md) | Independent tagged build, eligible devices and clean installations |

## Evidence to reuse

The [three-version AppImage run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580065222/job/156071024876)
at `d17534f` took 9 seconds for publisher setup and 22, 14 and 15 seconds
for the Flutter builds. Each full installer was 8,911,352 bytes.

| Source | Upgrade | HTTP body bytes | Requests (ranges) | Check + download | Handoff to frame |
|---|---|---:|---:|---:|---:|
| Loopback HTTPS | 1 → 2 | 4,924,576 | 8 (5) | 522 ms | 814 ms |
| Loopback HTTPS | 2 → 3 | 4,924,588 | 8 (5) | 485 ms | 818 ms |
| Offline export | 1 → 2 | 0 | 0 (0) | 483 ms | 704 ms |
| Offline export | 2 → 3 | 0 | 0 (0) | 422 ms | 584 ms |

Counts include manifest rechecks and exclude publisher traffic, headers
and TLS overhead. The frame marker is polled every 100 ms. These are
single-run measurements on a disposable runner with local storage.

On Windows at `e979255`, each EXE upgrade performed one save, one exit
and one relaunch. The editor verified both selections and the request,
and the probe compared the installed AOT with the build. The publisher
retried a partially uploaded installer. It rebuilt v3 from a new source
tree with the test key and v2 export. Counts exclude publisher traffic.

| Installer | Upgrade | HTTPS body bytes | Requests (ranges) | Full installer bytes |
|---|---|---:|---:|---:|
| [Inno](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707474) | 1 → 2 | 4,897,148 | 7 (4) | 9,740,291 |
| Inno | 2 → 3 | 4,897,304 | 7 (4) | 9,740,459 |
| [NSIS](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707288) | 1 → 2 | 3,298,744 | 6 (3) | 10,685,079 |
| NSIS | 2 → 3 | 3,298,580 | 6 (3) | 10,684,915 |

The Inno job also installed and upgraded the [WiX packages](doc/exports.md#evidence-by-format).
The [portable step](doc/portable.md#standard-user-on-windows) copied the
distribution into user-owned storage, moved it and recovered the previous
version after a failed trial.

- [Getman on Windows](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580067390/job/156071053460)
  recovered saved work after a forced failure. [Getman on Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580067390/job/156071053104)
  retained its vault and draft through DEB and RPM upgrades.
- [Publisher tests](tool/verify_publisher.py) cover interrupted staging,
  tampering, preview, cache reuse and independent signing keys. The
  [Sparkle probe](tool/probe_sparkle.py) uses disposable ad hoc signatures
  and checks that production packaging rejects them.
  The [three-release editor rehearsal](doc/sparkle-rehearsal.md) opened
  six sandboxed frames and restored both drafts after delta and ZIP recovery.
