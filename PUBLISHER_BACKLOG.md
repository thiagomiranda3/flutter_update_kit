# Publisher independence backlog

**Goal** — A Flutter developer can publish a signed desktop update, change
hosting and recover from a bad release even if the kit maintainers disappear.
The project distributes [MIT-licensed software](LICENSE). Its maintainers
do not operate any part of an application's update service.

This is a companion to the [release roadmap](BACKLOG.md). That file tracks
platform readiness and release gates. This one tracks what a publisher can
accomplish independently. Unchecked criteria still need evidence. Examples
and CI evidence must identify the exact kit tag or commit they require.

## Start here — Flutter integration and distribution

**Next verification is DX-06 with a new contributor.** The desktop
[installation matrix](doc/exports.md#evidence-by-format) and native Sparkle
relaunch passed with disposable credentials. Time the [Linux walkthrough](doc/rehearsal.md)
after prerequisites. Continue through the open DX criteria ahead of the
[earlier publisher initiatives](#publisher-independence-tests) and further
Shorebird comparisons. P0, P1 and P2 describe order within this queue.
Use overlapping OSS checks as acceptance tests along the way. Keep the
[release gates](BACKLOG.md#10--stable-release) in force.

The queue started at `f744e07`. Recheck [release notes](CHANGELOG.md)
and existing tests before each task. Command names and APIs below are
proposals. Keep existing consumers, signed feeds and CLI invocations working.
The publisher owns keys, distribution, traffic and support. All core flows
must work without a kit account, maintainer server or mandatory telemetry.

**20 December 2026 checkpoint.** All local results below use implementation
`6f5574c3a7448509c263380038018e50e69e50f6` on macOS arm64 with Flutter
3.50.3 and Dart 3.14.3 unless a different revision or host is given.
These checks cover changes since `67638a2` for the 0.3.0-dev.4 preview.
Clean archives passed static analysis, 477 package tests and five example
tests. At `13b6039`, eight Chrome tests, five example tests, 22 Python tests
and 15 feed cases in Node passed. The `94d48a3` revision added three portable
recovery tests and passed all 480 package tests.
Local doubles, test keys and ad hoc signatures do not establish
production trust. See [current blockers](PUBLISHER_STATUS.md) and the
[format matrix](doc/exports.md) before choosing a release target.

The first-frame checks in [platform tests](test/platform_updates_test.dart)
and [widget tests](test/widgets_test.dart) cover a pending check, editing,
rebuilds and disposal. Both integration styles remain in the example.

Use [auto_updater](https://github.com/leanflutter/auto_updater) and
[Velopack](https://github.com/velopack/velopack) as design references.
Prefer existing platform tools. If reusing code, record the upstream
revision, retain applicable notices and check dependency licenses.

Run focused checks from the repository root after provisioning the pinned SDK.

```sh
fvm flutter pub get
fvm flutter test test/platform_updates_test.dart test/widgets_test.dart
```

For each item, record the revision, platforms, test or probe results and
remaining limitations beside its checkbox. Run the relevant jobs from
[desktop CI](.github/workflows/ci.yml) and [platform CI](.github/workflows/platforms.yml).
A successful handoff proves only that the installer was launched. Check
the installed version and first frame before claiming a successful upgrade.

### P0 — One Flutter app from setup to a signed release

#### DX-01 Simple Flutter integration

**Origin and value.** The [auto_updater quick start](https://leanflutter.dev/documentation/auto_updater/quick-start)
exposes a small set of calls. A Flutter developer should be able to update
an app without choosing between the kit's session, driver and UI layers.

**Approach.** Wrap [PlatformUpdates](lib/platform_updates.dart),
[UpdatePrompt](lib/update_prompt.dart) and the [desktop session](lib/desktop.dart).
Offer an optional `UpdateKitProvider` and a headless `FlutterUpdateKit.setup`
with a shared lifecycle. Defer optional work until after the first frame.
Expose check, download, install and restart where supported. Keep the
desktop save veto, exact offer recheck and explicit approval. Surface store,
Sparkle and web actions according to their actual capabilities.

**20 Dec · `6f5574c`.** Both Flutter examples, scheduling, persistence, redirects,
stale offers, cancellation and save vetoes passed locally. [Windows CI at d17534f](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580063378)
confirmed one approval, one save, one exit and two Flutter frames per
installer. Installed 2.0.0 AOT bytes matched the build for Inno and NSIS.

- [x] Demonstrate both APIs with the same [example](example/lib/main.dart).
  Test offline startup, repeated mounts, cancellation, a stale offer and
  a rejected exit. Show one approved Windows install without a second kit
  prompt while leaving OS dialogs intact.
- [x] Inspired by [auto_updater 2.0](https://pub.dev/packages/auto_updater/changelog),
  expose current and offered versions, last attempt, last success, next
  scheduled check, retry deadline, error, progress, speed and pending restart.
  Support background checks, interval changes, opt-in channels and scoped
  temporary auth headers where supported. Distinguish unknown values from
  zero. Test persistence across restart and credential removal on redirects.

#### DX-02 One release configuration

**Origin and value.** Adapt [Velopack packaging inputs](https://docs.velopack.io/packaging/overview)
to Flutter. A single project file prevents the app, local builds and CI
from disagreeing about identity, target, version or channel.

**Approach.** Define a versioned `update_kit.yaml` schema with app metadata,
provider, feed, public key, channel, delivery strategy, differential and
rollback options, automatic download, install on exit, formats, shortcuts,
prerequisites, Sparkle and notarization. Infer version from `pubspec.yaml`
and confirm platform, architecture and ID against build outputs. Generate
only the public runtime subset for DX-01. Map publishing fields to the
existing [CLI](bin/update_kit.dart) inputs. Keep signing material in the
publisher's secure environment.

**20 Dec · `6f5574c`.** [Project fixtures](doc/project.md) cover static, GitHub,
policy and packaging settings plus a separate Sparkle plist contract. Tests
compare legacy inputs, public assets, rejected fields, signer and version
mismatches. Production macOS approval remains a [release gate](BACKLOG.md).

- [x] Check in a minimal static-host example and an advanced GitHub example.
  Test overrides, invalid combinations, stale metadata and unknown keys.
  Show equivalent plans with legacy JSON. Verify generated app assets,
  logs and previews contain no private credentials.

#### DX-03 Guided setup and diagnostics

**Origin and value.** Combine auto_updater's short setup with Velopack's
CLI workflow. Catch missing platform tools and trust settings before a
developer spends time compiling or publishing.

**Approach.** Add `update_kit init` and `update_kit doctor` after DX-02.
Detect Flutter targets, scaffold a minimal config and explain key generation.
Reuse [preflight](lib/preflight.dart), offline verification and the existing
dry run. Separate offline checks from an explicit staging URL probe.

**20 Dec · `6f5574c`.** [Doctor tests](test/project_doctor_test.dart) and
[publisher checks](tool/verify_publisher.py) exercise repeat initialization, JSON,
exit codes, absent inputs, policy floors, wrong keys and defective ranges. Live
probes require an explicit request.

- [x] Run init twice without overwriting edits or keys. Doctor reports
  actionable fixes, severity, JSON output and stable exit codes. Cover a missing
  tool, wrong target, invalid feed, missing artifact and ignored Range.
  Reuse [OSS-03](#oss-03--diagnose-a-broken-deployment-before-users-see-it).

#### DX-04 Exclusive update ownership across processes

**Origin and value.** [Velopack locks downloads per app](https://docs.velopack.io/integrating/overview).
Today [UpdateKit](lib/src/updates.dart) assumes a single writer. Concurrent
requests within one session already coalesce, and [the supervisor](lib/supervisor.dart)
locks its own operations. Two app processes can still share update storage.

**Approach.** Define lock scope by the actual shared storage and installation.
Coordinate cache cleanup, policy writes, downloads, staging and handoff.
Use OS-backed locks, bounded waits off the UI isolate and a clear busy result.
Document lock ordering with the supervisor and native installer.

**20 Dec · `6f5574c`.** The [compiled probe](tool/storage_probe.dart) resumed
12,288 bytes after process exit, retained a vetoed installer and reused all 16,384
bytes from another installation before cleanup. [CI at
67638a2](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50566980597)
separately logged a blocked competitor, one transfer and native handoff on Windows
and Linux. The [expanded probe](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580064582)
also passed on the three desktop runners at `d17534f`.

- [x] Start two real processes against one installation. Prove one transfer
  and one handoff, then terminate the owner mid-write and verify safe retry.
  Test separate installations, shared cache cleanup and an exit veto.

#### DX-05 Generate installers from Flutter builds

**Origin and value.** [Velopack generates installers](https://docs.velopack.io/packaging/installer).
Today the kit generally signs a supplied installer. Generating it closes the
largest gap between a Flutter build and a distributable desktop release.

**Approach.** Add `update_kit release <target>` over DX-02 and DX-03.
Run the platform build or accept its output, inspect native dependencies,
package, sign and notarize as appropriate, then generate differential data,
sign the feed and verify everything before optional publication. Start with
a Linux AppImage and the existing [handoff probe](tool/handoff.dart).
Add Windows EXE using the Inno and NSIS fixtures. Expose appcast creation
and verification through the CLI using [pack_macos.py](tool/pack_macos.py)
and the [auto_updater signing workflow](https://pub.dev/packages/auto_updater/changelog).

**20 Dec · `6f5574c`.** [Export matrix](doc/exports.md) separates builds, handoff
and launch. Verified local DMG, expanded PKG, web directory and ZIP. Sparkle
reconstructed a 17,287,888-byte ZIP payload with a 1,246-byte delta and rejected
three corruptions. [CI at d17534f](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580064587)
verified DEB, RPM, TAR.GZ, Windows ZIP and MSIX packaging, APK and AAB debug
archives, web outputs, DMG, PKG and Sparkle.
[Linux at `1b735df`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50581683054/job/156076020196)
rendered both versions from TAR.GZ, DEB and RPM. The [local Getman
exercise](doc/exports.md#test-a-local-macos-export) launched three builds
from DMG and expanded PKG payloads. [Windows steps at `e979255`](doc/exports.md#evidence-by-format)
checked both MSI builds and all three Inno and NSIS launches.

**20 Dec · `514d86a` and `383b357`.** A [Windows VM](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636000312/job/156245269810)
installed two signed MSIX versions with temporary trust and checked identity,
AOT and both editor frames. A [macOS VM](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636548650/job/156246984855)
verified the mounted DMG for each build. Installer installed v1, upgraded to
v2 and v3, and the editor passed all three checks in `/Applications`.
[Native Sparkle](doc/sparkle-rehearsal.md#native-installation-and-automatic-relaunch)
also passed in a separate sandbox. Interactive prompts and production
signing remain release gates.

- [x] Produce and upgrade two real desktop builds on each supported host.
  Verify Windows EXE, MSI and MSIX, macOS DMG, PKG and Sparkle ZIP, Linux
  AppImage, DEB, RPM and TAR.GZ. Track portable Windows ZIP in DX-12.
  Separate first-install formats from supported in-app update formats.
- [x] Add Android AAB/APK, iOS IPA and web directory/ZIP export through
  supported build tools. Document host, signing and store requirements.
  Keep mobile code delivery under official store flows. Report each format
  as tested, unavailable or pending with its reason.

#### DX-06 Publish verified artifacts through one command

**Origin and value.** [Velopack deployment commands](https://docs.velopack.io/distributing/deploy-cli)
reduce release scripts. Today `publish` creates a GitHub draft. A common
workflow lets publishers change storage without replacing their build.

**Approach.** Make `update_kit publish --provider <name>` consume DX-05's
verified output inventory. Start with local export, a static directory
ready for HTTPS hosting and GitHub drafts. Split export, upload, remote
verification and feed promotion. Use immutable artifact names and switch
the signed feed last. Preserve preview and explicit publication controls.

**20 Dec · `9d78f40`.** Linux publication interruption, rejection and retry
passed. The [clean clone](doc/rehearsal.md#measured-setup-and-builds) took
93 s including 9 s of scripted setup and 12/11/13 s of compilation.
Measure an independent contributor's hands-on time separately.

**20 Dec · `f400e90` and `93d650e`.** [Two Linux runners](doc/rehearsal.md#reproduce-from-a-clean-checkout)
published and consumed the same releases without sharing signing keys.
The [private GET check](doc/providers.md) verified the expected HTTPS
objects and byte ranges with disposable credentials. Live provider access
and manual timing still need independent verification.

- [ ] Complete [OSS-01](#oss-01--publish-twice-from-a-clean-checkout) and
  [OSS-02](#oss-02--prove-network-independence) with one disposable Linux app.
  Simulate an interrupted upload and a retry. Confirm the old version
  remains usable, previews perform no writes to the provider and promotion
  refuses incomplete releases. Record hands-on setup time separately from
  build time. Aim for 15 minutes or less after prerequisites.

### P1 — More ways to distribute and recover

#### DX-07 Signed offline sources

**Origin and value.** Velopack's [SimpleFileSource](https://docs.velopack.io/integrating/update-sources)
serves isolated networks. The kit already supports offline recovery. A
publisher should also be able to deliver a new release without internet.

**Approach.** Read the DX-06 directory through a source adapter for a local
folder, USB drive or mounted network share. Copy into private staging and
reuse manifest, digest, channel, target, policy floor and revocation checks.
Treat removable media as untrusted. Explain the age of the last known policy.

**20 Dec · `6f5574c`.** [Offline tests](test/offline_source_test.dart) cover
interrupted copies, changed paths, lost media or share, links and stale policy.
Linux at [d17534f](PUBLISHER_STATUS.md#evidence-to-reuse) restored two drafts with
zero updater requests. Loss of a mount is simulated. Physical removal remains a
separate field trial.

- [x] Install an approved update with networking disabled. Test a removed
  drive, inaccessible share, changed file, escaping path, stale policy and
  interrupted copy. Preserve the working app and never launch from the share.

#### DX-08 Retrieve the previous release in CI

**Origin and value.** [Velopack retrieves the previous package](https://docs.velopack.io/packaging/deltas)
to generate deltas on clean runners. Manual selection can mix channels
or generate unusable patches.

**Approach.** Add `update_kit fetch-previous` using DX-06 provider metadata.
Match app, channel, architecture, ABI and target. Verify the signed manifest
and files before reuse. Cache by digest. Distinguish the last published
artifact from the original bundled source tree required by the module planner.

**20 Dec · `6f5574c`.** The [publisher probe](tool/verify_publisher.py) compared
two clean builds byte for byte. [Previous-release
tests](test/previous_release_test.dart) cover cache hit, missing seed, corruption,
target mismatch and scoped GitHub credentials. The [retrieval
guide](doc/providers.md) separates installer reuse from source planning.

- [x] On an empty runner, build twice with identical verified inputs.
  Exercise a cache hit, absent baseline, mismatched target and corrupted
  artifact. Explain a legitimate full build and fail on tampering.

#### DX-09 Choose the cheapest compatible transfer

**Origin and value.** [Velopack per-file patches and chains](https://docs.velopack.io/packaging/deltas)
can avoid large downloads after small native changes. The kit already has
[FastCDC](lib/src/chunks.dart), cached blocks, Zstandard and an
[AOT planner](lib/aot_plan.dart). Measure where another method wins.

**Approach.** After DX-08, prototype per-file binary deltas over immutable
desktop build trees, including additions, deletions and permissions.
Compare full, block, FastCDC, direct file patch and bounded multi-release
chains. Offer automatic, speed, size and disabled modes. Consider bytes,
requests, latency, CPU, memory, disk and reconstruction cost. Include AOT
only for compatible opt-in code changes. Rust, plugin or engine changes
still require a full compatible build even when transferred differentially.

**20 Dec · `3f0870c`.** The [three signed Getman archives](doc/transfer-study.md#three-complete-getman-archives)
used a Dart edit followed by a Rust library change. Direct FastCDC for
1 → 3 cost 29,361,156 bytes versus 47,372,436 over two hops. Both runs
verified each reconstructed app with codesign, including full fallback
after losing the intermediate. Fixed blocks won on the earlier inert fixture.
The archive experiment used ad hoc signatures and a private transport
harness. Production signing and activation remain separate.

- [x] Benchmark adjacent and skipped Getman releases including a Rust
  library change. Compare cold and warm caches, slow links and interrupted
  chains. Verify reconstructed bytes and platform signatures before use.
  Bound chain length and fall back to a verified full artifact when needed.
  Publish predictions versus measurements under [OSS-04](#oss-04--explain-the-download-before-publishing).
  Use [compare_chunks.dart](tool/compare_chunks.dart) and
  [measure_runner.dart](tool/measure_runner.dart) as starting points.

#### DX-10 Windows prerequisites and shortcuts

**Origin and value.** Velopack handles [prerequisites](https://docs.velopack.io/packaging/bootstrapping)
and [shortcuts](https://docs.velopack.io/integrating/shortcuts). Missing
runtimes can make an otherwise successful installation unusable.

**Approach.** Extend DX-05 with opt-in requirements for Visual C++
Redistributable, WebView2 and .NET only when required. Check the shipped
Flutter and Rust DLLs against the target architecture. Use trusted installer
sources, publisher configuration and OS consent. Configure desktop and
Start menu shortcuts with per-user or machine scope where supported.

**20 Dec · `6f5574c`.** [Windows packaging
tests](test/windows_packaging_test.dart) reject missing or wrong-architecture DLLs
and inspect generated consent and shortcut logic.
[Inno on Windows at d17534f](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580063378/job/156071019465)
verified clean per-user install, preinstalled VC runtime, upgrade, one shortcut
per destination and removal preserving an unrelated shortcut.
[The prerequisite step at `e979255`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707474)
verified a local signed payload in both PowerShell hosts. Missing .NET and a
silent default refusal each stopped before file replacement. No vendor runtime
was executed. Native paths fixed the separate MSI failure at `1b735df`.

- [x] Exercise clean, already provisioned, offline and declined installs.
  Detect a missing DLL before shipment. Verify upgrades avoid duplicate
  shortcuts and uninstall removes only entries owned by this app.

#### DX-11 Lifecycle hooks for the host app

**Origin and value.** [Velopack hooks](https://docs.velopack.io/integrating/hooks)
let apps prepare and restore state. Getman needs to save drafts, close
connections and stop native work before an update.

**Approach.** Extend [desktop lifecycle](lib/src/lifecycle.dart) and
[supervised recovery](lib/supervisor.dart) with typed first-run, before
update, after update, failure, rollback, restart and before-uninstall
events. Describe availability per adapter, timeout, veto and retry rules.
Use a durable version marker to distinguish handoff from a healthy launch.
Keep uninstall hooks optional where the OS owns removal.

**20 Dec · `6f5574c`.** [Lifecycle tests and six Getman
launches](doc/lifecycle.md) verified durable completion, failure, saved tabs,
rotated vault and original drafts. Local Getman profile selection was manual.
Separate supervisor tests verified automatic fallback.

- [x] Test ordering, repeated launches, crash during migration, cancelled
  shutdown and successful recovery. Demonstrate preserved tabs and drafts
  in a disposable Getman profile. Never trigger irreversible migrations
  twice or force termination to meet a callback deadline.

#### DX-12 Self-updating portable applications

**Origin and value.** [Velopack portable ZIPs](https://docs.velopack.io/packaging/overview)
support developers without installation privileges. Build on existing
AppImage replacement and the supervised two-slot launcher.

**Approach.** Add a Windows portable ZIP to DX-05. Separate the launcher,
current and previous versions, staging and user data. Make portable data
storage explicit. Check writable space, lock ownership and removable media
before activation. Document the equivalent Linux AppImage path.

**20 Dec · `6f5574c`.** [Portable tests](doc/portable.md) launched real POSIX
children, moved the folder and restored a previous profile. Recovery at
`94d48a3` also rejected the loss of a journal after migration. The [volume
probe](doc/portable.md#exercise-an-actual-volume-on-macos) at `7176443`
refused a 40 MiB payload, detected a read-only mount, stopped after the source
volume disappeared during staging and reopened the draft after retry.
The [Windows restricted-token run](doc/portable.md#standard-user-on-windows)
at `e979255` passed extraction, update, move and rollback with three preserved
drafts. Physical disconnection during a write remains a hardware trial.

- [x] Extract, launch, update, move the folder and recover from a failed
  launch as a standard user. Test read-only media, low space and sudden
  removal. Preserve drafts without requiring global registration.

#### DX-13 More publisher-owned providers

**Origin and value.** [Velopack sources](https://docs.velopack.io/integrating/update-sources)
include GitLab and Gitea. Private repositories and existing object stores
let teams keep their own CI and access rules.

**Approach.** Extend DX-06 and DX-08 with GitLab Releases, Gitea and an
S3-compatible adapter for AWS S3, Cloudflare R2, MinIO and Backblaze B2.
Follow with Azure Blob Storage. Reuse the kit's existing private download
support. Document read, upload, list, previous release and promotion
capabilities separately, including any publisher-operated signing gateway.

**20 Dec · `6f5574c`.** [Provider matrix](doc/providers.md) covers two repository
discovery APIs and five conditional object profiles. Mock tests exercised scoped
grants, throttling, redirects, interrupted stages, stale ETags and retries. Two
loopback HTTPS origins exercised failover. Object profiles need no list API. No
live bucket or authenticated vendor test was run.

- [x] Run one contract suite per provider for temporary credentials,
  pagination, rate limits, redirects, partial uploads and retry. Keep local
  mocks runnable without accounts. Label live verification separately.
  Demonstrate switching providers using [OSS-06](#oss-06--move-hosting-and-signing-authority).

### P2 — Compatibility and measured engineering investments

#### DX-14 Optional WinSparkle migration path

**Origin and value.** [auto_updater](https://pub.dev/packages/auto_updater)
users may already serve Windows appcasts. Keeping the feed reduces the
cost of migrating a Flutter application.

**Approach.** Implement an optional WinSparkle adapter behind
[PlatformDriver](lib/src/platform_contract.dart). Retain the signed kit
feed as the default. Document the two trust models, supported channels,
authentication, native UI and differences in cancellation and rollback.

**20 Dec · `9d78f40`.** The [Windows release probe](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580447425/job/156072207100)
compiled the sample with auto_updater 2.0.0. The native DLL read the existing
test appcast once per case after consent. It rejected the corrupted payload
and delivered the verified one to an inert callback once. See [boundaries](doc/winsparkle.md).
Default desktop checks run without the optional binding.

- [x] Migrate a sample app without republishing its existing signed
  appcast. Test invalid signatures, consent and exactly one scheduler.
  Verify the default path works without WinSparkle installed.

#### DX-15 Separate optional dependencies

**Origin and value.** [auto_updater's selectable implementations](https://pub.dev/packages/auto_updater/changelog)
let apps avoid unused native integrations. Keep the basic Flutter install
light while limiting the maintenance burden of extra packages.

**Approach.** Measure the [runtime export](tool/export_runtime.dart) first.
Separate publisher, CLI and experimental AOT dependencies before considering
core, desktop and mobile packages. Retain `flutter_update_kit` as the public
entry point with compatible exports. Use the same contract for DX-14.

**20 Dec · `6f5574c`.** The [runtime comparison](doc/runtime-study.md) reduced the
app graph from 65 to 23 dependencies. Startup did not measurably improve. Keep one
public package. Standalone runtime analysis, publisher and previous-client probes
passed.

- [x] Compare dependency graphs, clean build time, binary size and startup
  before and after. Test a runtime-only app, a publisher and the previous
  public API. Record which splits justify independent versioning.

#### DX-16 Benchmark a reusable Rust core

**Origin and value.** This is a kit-specific performance proposal inspired
by Getman's native core and the workloads in DX-09. A shared library could
reduce CPU cost across the Dart CLI and desktop clients.

**Approach.** Start with one measured bottleneck such as file indexing or
patch reconstruction. Compare worker isolates with Rust through a narrow
FFI boundary off the UI thread. Evaluate FastCDC, Zstandard, hashing with
established libraries, directory diffing, package creation, verification,
supervision and OS locks separately. Keep Flutter UI and public Dart APIs,
Sparkle in Swift and Play integration in Kotlin. Assess reuse outside
Flutter after the first measured benefit.

**20 Dec · `6f5574c`.** The [Rust experiment](doc/rust-study.md) matched maps,
errors and cancellation. The 17% median indexing gain missed the 20% target.
Retain Dart. The release frame probe and resource results are in the report.

- [x] Use identical fixtures, hardware and release settings. Record median
  and p95 startup and processing time, peak memory, CPU, frame delays and
  binary size. Verify byte compatibility, error handling and cancellation.
  Define a target before each experiment. Migrate only proven wins and
  document rejected migrations, native build cost and fallback behavior.

## Repeat the project comparison

**When to revisit.** After DX-06, compare setup and the first signed release.
After DX-13, revisit distribution and recovery. After DX-16, repeat the full
comparison before choosing the next priorities. Start with auto_updater and
Velopack. Include Shorebird in the full review as a secondary reference for
code delivery. Keep publisher independence and zero maintainer-operated
delivery infrastructure as evaluation criteria throughout.

| Project and primary sources | Questions to revisit | Related work |
| --- | --- | --- |
| **auto_updater** · [Package](https://pub.dev/packages/auto_updater) · [Changelog](https://pub.dev/packages/auto_updater/changelog) · [Source](https://github.com/leanflutter/auto_updater) | How many steps from a fresh Flutter app to a working check? Compare scheduling, status, private feeds, appcast tooling and optional Sparkle or WinSparkle dependencies on macOS and Windows. | DX-01 to DX-03, DX-14, DX-15 |
| **Velopack** · [Docs](https://docs.velopack.io/) · [Releases](https://github.com/velopack/velopack/releases) · [Source](https://github.com/velopack/velopack) | Starting with compiled desktop builds, compare installer generation, signing, two-process safety, offline sources, CI, delta chains, prerequisites, hooks, portable mode and provider support. | DX-02 to DX-13, DX-16 |
| **Shorebird** · [Code Push](https://docs.shorebird.dev/code-push/) · [Hosting FAQ](https://docs.shorebird.dev/code-push/faq/#can-you-self-host-shorebird) · [Plans](https://shorebird.dev/pricing/) | Which Dart, asset and native changes can each platform deliver? Check engine requirements, failure recovery, hosting restrictions and who pays for traffic. Distinguish store upgrades from code patches. | DX-09, DX-16, OSS-02, OSS-04, OSS-07 |

### Comparison history

**2026-12-19 baseline.** The desktop review used kit main at `f744e07`,
auto_updater 2.0.0 and the Velopack documentation available that day.
The earlier Shorebird review used kit `4c18c40`. No Velopack or Shorebird
binary version was pinned. These were source and documentation reviews.
There are no comparative performance measurements from this baseline.

The main gaps were the number of integration choices compared with
auto_updater and the need to supply a ready-made installer for most desktop
workflows compared with Velopack. The kit already had signed feeds,
differential transfer and supervised recovery. Desktop AOT was experimental.
Shorebird illustrated the trade-off between mobile Dart patches and reliance
on a hosted service.

**2026-12-20 review.** Kit `6f5574c`, with the later recovery drill at
`cc02cde`, compared with published 0.3.0-dev.3. Upstream entries describe
the linked documentation on this date. We did not run identical competitor
builds, so comparative time, byte, crash and first-frame results remain
unverified. No change of upstream default is inferred from the baseline.

* **DX-06, setup and release.** [auto_updater 2.0.0](https://pub.dev/packages/auto_updater/changelog)
  documents native feed setup, manual checks, scheduling, custom headers
  and selectable native implementations. [Velopack 1.2.161](https://github.com/velopack/velopack/releases/tag/1.2.161)
  documents [packaging compiled output](https://docs.velopack.io/packaging/overview).
  The kit now has one Flutter session for both UI styles and project-driven
  packaging. Tested locally with a stalled check, local signing and staged
  HTTPS. Test the complete Windows path next. Single-operator hands-on time
  remains unknown.
* **DX-13, distribution and recovery.** Velopack documents
  [GitLab, Gitea and file sources](https://docs.velopack.io/integrating/update-sources)
  and [S3 deployment](https://docs.velopack.io/distributing/deploy-cli).
  The kit tested conditional writes with five mock profiles and moved
  between two loopback origins. Release listing is separate from vendor CI
  uploads. Live bucket behavior and platform installs still need validation.
  [auto_updater](https://pub.dev/packages/auto_updater) remains a reference
  for native appcasts. WinSparkle migration here has mock coverage only.
* **DX-16, delivery and cost.** Velopack documents [per-file Zstandard deltas
  and chains](https://docs.velopack.io/packaging/deltas). In the kit's
  [skipped-release study](doc/transfer-study.md) direct fixed blocks used
  fewer bytes than two FastCDC hops. A changed Rust library required a
  complete build. Keep Dart indexing and experimental desktop AOT within
  [measured limits](doc/aot-limits.md). [Shorebird Code Push](https://docs.shorebird.dev/code-push/)
  documents a modified engine, mobile Dart and eligible Flutter asset patches.
  Native and engine changes need a release. Its [hosted delivery](https://docs.shorebird.dev/code-push/faq/#can-you-self-host-shorebird)
  and [patch install plans](https://shorebird.dev/pricing/) differ from the
  kit's publisher-owned desktop traffic. Here mobile executable delivery
  stays with the stores. No mobile patch benchmark applies.

**20 Dec · `0254e7d`.** [Reproducible comparisons](doc/comparison.md)
extend DX-01, DX-09 and OSS-07. Both the kit and auto_updater 2.0.0
rendered and saved the editor during a stalled check. Six launches each
gave medians of 291.65 and 307.75 ms, with overlapping timings. On the
same three macOS bundles, Sparkle 2.11.0 produced smaller deltas than
Velopack 1.2.161 on all three routes. Both reconstructed the targets.
The comparison excludes Velopack installation and mobile patches. Repeat
with independent setup timing and external hosting before generalizing.

**20 Dec · after `0.3.0-dev.4`.** [Windows and Linux installer measurements](doc/comparison.md#windows-and-linux-installer-bytes)
at `d1908a2` used identical compressed installers for all three algorithms.
Velopack 1.2.161 produced smaller delta files than FastCDC response bodies
on all six routes. FastCDC improved on fixed blocks. The [Getman pilot](AOT.md#run-the-getman-desktop-pilot)
at `be1258a` recovered from damage to both slots. The [private MinIO rehearsal](doc/providers.md#publish-with-private-read-access)
exercised authenticated staging, read-back and promotion. The remaining
three independent criteria still require contributors outside these runs.

**20 Dec · `91f20ad`.** [Windows appcast checks](doc/comparison.md#windows-appcast-checks)
confirmed both adapters kept the editor available across six stalled-feed
launches each. The kit median was 513.05 ms and auto_updater 2.0.0 measured
585.35 ms. The spread warrants more hosts before drawing speed conclusions.

### How to record the next review

1. Read the current kit code, [changelog](CHANGELOG.md) and [published package](https://pub.dev/packages/flutter_update_kit).
   Record the tested commit and published version separately. Reopen the
   upstream links above and record each release, tag or dated documentation
   snapshot. Check changes on both sides since the last entry.
2. Use the same example app, host and update pair on shared targets. Include
   a skipped version, a native library change and a failed update. Measure
   setup effort, first-frame time with a stalled feed, network bytes and
   recovery of a saved draft where applicable. Label each result as tested,
   documented, unverified or outside the platform's scope.
3. Append a dated entry under Comparison history. Preserve prior entries.
   Link the relevant DX or OSS checks and record gaps closed, gaps remaining,
   new upstream advantages and evidence for the next priority. Keep optional
   hosting costs separate from any required dependency on a service.

## Publisher independence tests

The original OSS priorities below apply within this section. Reuse their
evidence when closing DX tasks. Continue with the remaining OSS work after
the queue above.

## Who runs what

| Participant | Responsibilities |
| --- | --- |
| Kit maintainers | Publish source, protocol documentation, examples, compatibility tests and security guidance. Keep ordinary contribution tests runnable with local fixtures. |
| Application publisher | Control domains, hosting, storage, bandwidth, CI, signing keys, certificates, store accounts, distribution rights, incident response and user support. Decide which releases to promote. |
| App user | Review the offer, save work, approve installation when required and choose whether to share diagnostics. The host app explains any mandatory update policy. |

The reference desktop setup needs a static HTTPS origin controlled by the
publisher. No kit account, license check, central registry, metrics endpoint,
signing proxy or per-install payment. A publisher may pay a provider or use
an existing service within its limits. Private buckets may require a
[publisher-operated gateway](MIGRATION.md#private-bucket-downloads).
Project infrastructure costs for distributing other people's releases must
stay zero as their installed base grows.

## Where to compete

Static delivery alone is already available in [Velopack](https://docs.velopack.io/).
[auto_updater](https://pub.dev/packages/auto_updater) already brings Sparkle
and WinSparkle to Flutter. [Shorebird Code Push](https://docs.shorebird.dev/code-push/)
can patch Dart on mobile, and its [hosting policy](https://docs.shorebird.dev/code-push/faq/#can-you-self-host-shorebird)
requires its service. Its [free tier](https://shorebird.dev/pricing/) retains that dependency.

Make the combination easy to demonstrate in one real Flutter app. Show what
changes can ship, what the user will download, how unsaved work survives and
how the publisher can recover independently. Use the stock Flutter SDK.
Keep [desktop AOT](AOT.md) opt-in and experimental. A Rust library, plugin,
runner or engine change needs a complete compatible build, which may still
transfer differentially. On [mobile and web](PLATFORMS.md), demonstrate the
actual store and reload flows. Keep those claims separate from desktop
patching and from Sparkle's own trust and installation rules.

## P0 — First independent release

Start with one Linux AppImage on a writable path. It allows contributors to
exercise the full replacement path without a commercial signing account.
Use the existing [example](example/lib/main.dart), [publisher CLI](bin/update_kit.dart)
and [verification workflow](MIGRATION.md#build-inspect-and-promote).
Keep the current GitHub draft workflow available as an optional second recipe.

### OSS-01 — Publish twice from a clean checkout

**20 Dec · `d17534f`.** The [AppImage run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580065222/job/156071024876)
built v3 from the archived source and retained v2 export, verified the installed
versions and restored the draft and selections. Scripted setup took 9 s,
Flutter builds 22/14/15 s. [A fresh clone at `9d78f40`](doc/rehearsal.md#measured-setup-and-builds)
passed with the local entry point and credentials removed on that job's runner.
Independent hands-on timing remains open.

**20 Dec · `f400e90`.** [Fresh clone and second VM](doc/rehearsal.md#reproduce-from-a-clean-checkout)
passed. The automatic run took 123.04 seconds including 11 seconds of setup
and 17/16/17 seconds of compilation. `handsOnSeconds` stays null in CI.

- [x] Supply a minimal publisher template, a copyable terminal walkthrough
  and a local HTTPS fixture with disposable trust confined to the test.
  Include one directory tree showing what ships, what stays private and
  what to retain to publish the next version.
- [x] Build and launch v1, stage v2, verify it offline, upload immutable
  artifacts first and switch the signed feed last. Approve the update,
  relaunch and assert v2 rendered with a saved draft intact. Repeat for v3
  from a fresh workspace using only the documented publisher backup.
- [ ] Run the same steps locally and in CI without a GitHub token, kit
  account, permanent server process from the kit or production secrets.
  Record the steps and elapsed time for a new contributor. Target 15 minutes
  of hands-on setup after prerequisites, reporting build time separately.

### OSS-02 — Prove network independence

**20 Dec · `d17534f`.** [Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580065222/job/156071024876)
recorded eight requests to one loopback origin per update, five ranges and
zero offline requests. [A repeat at `9d78f40`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580448446/job/156072213718)
matched those counts in a loopback-only namespace. The [network drill](doc/rehearsal.md) covers denied
destinations, unreachable primary, stale policy, editing and local recovery.
Updater counters exclude OS and provisioning traffic.

- [x] Run OSS-01 after provisioning the SDK and dependencies. Restrict the
  desktop test to its configured local origin. Record attempted destinations
  for check, download, restart and recovery, including blocked attempts.
  Fail on undeclared updater traffic. Separate OS and build traffic.
- [x] Repeat with an unreachable feed and a stale cache. The app must render
  and allow work during an optional check. Bound the failure, offer retry
  and prove local recovery can run with networking disabled.
- [x] Publish the observed destination list and a regression test. Document
  additional destinations for opt-in providers, redirects, Sparkle and
  official stores. Keep this guarantee scoped to the tested configuration.

### OSS-03 — Diagnose a broken deployment before users see it

**20 Dec · `6f5574c`.** [Read-back tests](test/remote_publication_test.dart),
[CLI](test/https_publisher_cli_test.dart) and [interrupted
publication](test/https_publication_test.dart) cover stale feeds, missing or
invalid payloads, redirects, ranges and retry. Use [the promotion
procedure](MIGRATION.md#export-and-promote-a-verified-desktop-feed) before and
after the switch. At `94d48a3`, the [CLI probe](tool/verify_publisher.py) also
checked that short verification keys produce exit 1 and a redacted error
in JSON mode before any request.

- [x] Extend offline verification and the existing publication dry run with
  an optional read-only check against a staging URL. Compare the hosted files
  to the verified local set. Report the failing file, remediation and stable
  exit status. Require no upload credentials.
- [x] Test a missing payload, wrong target, stale cached feed, broken digest,
  unexpected redirect and a server ignoring byte ranges. Distinguish a safe
  full-download fallback from a release that must be blocked. Redact secrets,
  query strings and private paths in both terminal and JSON output.
- [x] Interrupt publication between uploads. Verify a clean client still
  receives a complete previous release. Document cache headers, retention of
  referenced files and how to resume without rewriting published artifacts.

**First milestone** — A contributor outside the project can follow OSS-01
without maintainer intervention, reproduce the network check and diagnose a
deliberately broken upload. Attach a sanitized transcript, environment,
timings and test results to the change. Keep production readiness in the
[platform roadmap](BACKLOG.md).

## P1 — Make operational decisions predictable

### OSS-04 — Explain the download before publishing

**20 Dec · `6f5574c`.** The [local report](doc/transfer-study.md) joins source and
signed inventory decisions, body bytes, requests and price assumptions. Cold,
warm, delayed, 503 and 416 cases passed. The inert fixture uses Getman-derived
data. Native handoff is outside this measurement.

- [x] Combine the existing plan reasons, build result, verified upload list
  and transfer estimates in one local report. Show the installed baseline,
  target, selected path, rejected alternatives, user action and fallback.
  Preserve the distinction between the source plan and the final artifact.
- [x] Exercise a compatible module, an opt-in AOT change, a changed Rust
  library and a skipped release in a disposable Getman build or public
  fixture. Show why a native change requires a complete package and how many
  bytes can still be reused. Reject missing required native fallbacks.
- [x] Compare estimates against measured network bytes and requests with a
  cold cache, warm cache and unavailable ranges. Include retries and full
  fallback. Keep uploaded, transferred and locally assembled bytes separate.
  Estimate traffic for a publisher-supplied install count and version mix.
  Accept optional local prices for requests, storage and egress.

### OSS-05 — Recover a release without a control panel

**20 Dec · `6f5574c`.** [Recovery drill](doc/rehearsal.md) covers manual and
aggregate gates, a missed withdrawal at sequence 3, correction at 4, profile
repair and ordinary installer limits. [Review
tests](test/host_migration_test.dart) confirm cancellation, exact frozen bytes and
redaction. [Lifecycle evidence](doc/lifecycle.md) separates manual and supervised
recovery.

- [x] Turn [promotion, health gates and withdrawal](MIGRATION.md#build-inspect-and-promote)
  into a repeatable drill. Start with a small cohort, pause, withdraw and
  publish a corrected release at a higher sequence. Test a client that
  skipped the withdrawal. Retain every previous revocation.
- [x] Provide a manual promotion path for projects without analytics.
  Demonstrate optional aggregate input with insufficient and unhealthy
  samples. Never infer success from missing data. Show what an offline
  client can know before and after its next successful check.
- [x] Rehearse a crash and a failed migration with disposable data on the
  supervised A/B path. Check restored data as well as the executable.
  For ordinary installers document a separate repair procedure and its data
  limits. Withdrawing an offer cannot uninstall an already installed binary.
- [x] Include a user-reviewed support attachment built from local diagnostics.
  Verify it excludes tokens, URLs, usernames, draft contents and device IDs.
  Export stays local until the user explicitly shares it.

### OSS-06 — Move hosting and signing authority

**20 Dec · `6f5574c`.** [Two-origin migration](test/host_migration_test.dart)
recovered a 1.0.0 client through its mirror. [Key
rotation](test/https_withdrawal_test.dart) verified overlap, retirement and policy
floor. Hardcoded clients and clients missing the replacement key need a trusted
host upgrade.

**20 Dec · `cc02cde`.** A second automated operator restored the [nine-file
inventory](doc/providers.md#restore-the-retained-test-inventory-with-another-operator)
from a clean archive without outbound connectivity. Both a one-bit change
to v3 and a wrong inventory fingerprint failed. The oldest exercised client
was 1.0.0. This used disposable signed releases. Real credential custody and
human review remain outside the automated drill.

- [x] From OSS-01, migrate an existing client between two unrelated static
  origins using a publisher-owned stable URL or a preconfigured mirror.
  Switch off the old storage and prove the next signed release still works.
  Cover clients with hardcoded URLs and no reachable mirror in a separate
  manual reinstall or trusted host upgrade procedure.
- [x] Rehearse overlapping trusted keys, rotation and retirement with an
  older client returning after several releases. Document cache identity,
  policy floors and how to restore trust if the only signing key is lost.
  Never bootstrap a replacement key from an untrusted feed.
- [x] Have a second operator repeat the drill using only a backup inventory,
  offline instructions and disposable credentials. Record the oldest
  recoverable client and any version needing human intervention.

### OSS-07 — Publish portable compatibility evidence

**20 Dec · `6f5574c`.** See [platform evidence](doc/exports.md), [cancelled
edits](doc/mobile-edits.md) and [40 Getman launches](doc/getman-startup.md). All
40 restored edits, including ten stalled checks. These were macOS launches with
simulated transport. [Three Sparkle builds](doc/sparkle-rehearsal.md) at
`9d2461a` reconstructed both sequential and skipped upgrades. The `1b735df`
sandboxed editor repeated the 1 → 2 → 3 launch sequence with the rebuilt
delta and with the full recovery ZIP. All six frames and editor checks passed.
[Windows at `e979255`](doc/exports.md#evidence-by-format) rebuilt the v3
publisher in a fresh workspace from source, key and signed v2 export, retried
a failed upload and launched three versions through both installers.
That macOS harness chose the fallback and launched each binary.

**20 Dec · `383b357`.** The [native rehearsal](doc/sparkle-rehearsal.md#native-installation-and-automatic-relaunch)
started v1 only. Sparkle installed and reopened v2 via delta, then v3 via
ZIP after a missing delta. Both selections and drafts survived. The
[mobile run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50635913946)
and [Chrome tests](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636548650/job/156246984773)
cover cancellation with pending edits. Store delivery remains a release gate.

- [x] Turn the [existing probes](BACKLOG.md#verification-notes) into a table
  per OS, package type, SDK and kit revision. Distinguish mock responses,
  real local installs, signed distribution and production validation.
  Report handoff, installed version and successful launch separately.
- [x] Repeat OSS-01 on Windows with an installer and on macOS with Sparkle.
  Keep production signing and notarization checks in the release roadmap.
  For Android, iOS and web, demonstrate the supported store or reload path
  with an unsaved edit and a cancelled action.
- [x] Run the Getman pilot with a compatible change and a native change.
  Report first-frame timing with checks disabled, online, stalled and
  offline. Publish sample count, median, p95, peak memory and bytes by
  platform. No feed response may be required to render an optional update.

## P2 — Let the community maintain and replace the tooling

### OSS-08 — Specify the feed independently of Dart

**20 Dec · `6f5574c`.** [Protocol and fixtures](doc/feed-v1.md) passed 15 cases
with Node, current Dart and the recorded legacy expectations for each of three
pub.dev previews. Each preview also passed eight process steps. Older clients
ignore unknown required features and need a compatible feed.

- [x] Document the versioned signed format, exact bytes covered, allowed
  paths, compatibility rules, sequence handling and failure cases. Separate
  the kit feed, Sparkle appcast and experimental runner formats.
- [x] Publish disposable valid and invalid fixtures with expected outcomes.
  Verify the same corpus with the kit and an independent reader using
  standard libraries. Include a prior published client and an unknown
  required feature. Explain safe migration when compatibility ends.

### OSS-09 — Keep contributions affordable

**20 Dec · `6f5574c`.** [Contributor guide](CONTRIBUTING.md) documents offline
tests, private reporting, recipe ownership and reproducibility. No release tag was
available locally or on origin. A second automated operator ran
`fvm flutter pub get --offline` and `python3 -B tool/verify_publisher.py`
in clean clones with external networking blocked. Publisher checks took
50.96 s at `67638a2` and 52.61 s at `9d2461a`. Both produced the same 60,000-byte
synthetic installer. Signed policy and AOT hashes differed across disposable
keys and revisions. A contributor still needs to reproduce a tagged release.

**20 Dec · `f400e90`.** The [clean-checkout command](tool/reproduce.py)
checks the supplied release tag against an independently approved full
commit before running the tagged code. Tests reject mismatches. CI used a
commit alone. No release tag was available for independent reproduction.

- [x] Provide a contributor guide with a no-account local test command,
  supported SDK policy, security reporting route and release checklist.
  Keep paid credentials and live-provider tests optional for contributors.
  Clearly label platform claims still awaiting those tests.
- [x] Accept provider recipes through a shared fixture contract. Require
  setup, costs, permissions, teardown, failure cases and a named maintainer
  for each optional adapter. Keep core tests independent of vendor quotas.
- [ ] Have a contributor reproduce a release from a tag with disposable
  keys and no access to the original author's accounts. Document artifacts
  that vary because of timestamps, signing or platform tooling.

## Scope and review

Decline work that would make the project operate a customer backend, hosted
dashboard, signing service, telemetry collector, billing system or on-call
release service. Keep optional integrations replaceable. Avoid maintaining
a Flutter engine fork or promising mobile code delivery outside store flows.

Close an item with a reproducible example, observed result and remaining
limitations. Prefer evidence that works offline or in a contributor's own
environment. Measure setup effort, bytes transferred, startup impact and
recovery outcomes through repeatable tests. No installed application needs
to report usage to the project.
