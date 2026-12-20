# Flutter Update Kit roadmap

These milestones describe targets, not published versions. Check an item only
when its acceptance test passes. Track distribution credentials separately.
See [Getman integration and verification](doc/getman-reference.md) for the reference checkout and release boundaries.

## Start here — Next implementation queue

**Next verification is [DX-06](PUBLISHER_BACKLOG.md#dx-06-publish-verified-artifacts-through-one-command).**
The [desktop installer checks](doc/exports.md#evidence-by-format) passed with
test credentials. Two Linux runners completed the [AppImage rehearsal](doc/rehearsal.md).
Measure active setup time with a contributor new to the project.
See [CI revisions and remaining distribution checks](PUBLISHER_STATUS.md).
Continue with the remaining checks below. This queue takes priority over the earlier
publisher backlog and further Shorebird comparisons. Each link opens the
rationale, implementation notes and acceptance checklist. Record progress
in [one place](PUBLISHER_BACKLOG.md). Existing release gates still apply.

[Repeat the project comparison](PUBLISHER_BACKLOG.md#repeat-the-project-comparison)
after DX-06, DX-13 and DX-16. Start with auto_updater and Velopack, then
include Shorebird in the final review.

| Order | Priority | Outcome |
| --- | --- | --- |
| [DX-01](PUBLISHER_BACKLOG.md#dx-01-simple-flutter-integration) | P0 | Simple Flutter integration |
| [DX-02](PUBLISHER_BACKLOG.md#dx-02-one-release-configuration) | P0 | One release configuration |
| [DX-03](PUBLISHER_BACKLOG.md#dx-03-guided-setup-and-diagnostics) | P0 | Guided setup and diagnostics |
| [DX-04](PUBLISHER_BACKLOG.md#dx-04-exclusive-update-ownership-across-processes) | P0 | Exclusive update ownership across processes |
| [DX-05](PUBLISHER_BACKLOG.md#dx-05-generate-installers-from-flutter-builds) | P0 | Generate installers from Flutter builds |
| [DX-06](PUBLISHER_BACKLOG.md#dx-06-publish-verified-artifacts-through-one-command) | P0 | Publish verified artifacts through one command |
| [DX-07](PUBLISHER_BACKLOG.md#dx-07-signed-offline-sources) | P1 | Signed offline sources |
| [DX-08](PUBLISHER_BACKLOG.md#dx-08-retrieve-the-previous-release-in-ci) | P1 | Retrieve the previous release in CI |
| [DX-09](PUBLISHER_BACKLOG.md#dx-09-choose-the-cheapest-compatible-transfer) | P1 | Choose the cheapest compatible transfer |
| [DX-10](PUBLISHER_BACKLOG.md#dx-10-windows-prerequisites-and-shortcuts) | P1 | Windows prerequisites and shortcuts |
| [DX-11](PUBLISHER_BACKLOG.md#dx-11-lifecycle-hooks-for-the-host-app) | P1 | Lifecycle hooks for the host app |
| [DX-12](PUBLISHER_BACKLOG.md#dx-12-self-updating-portable-applications) | P1 | Self-updating portable applications |
| [DX-13](PUBLISHER_BACKLOG.md#dx-13-more-publisher-owned-providers) | P1 | More publisher-owned providers |
| [DX-14](PUBLISHER_BACKLOG.md#dx-14-optional-winsparkle-migration-path) | P2 | Optional WinSparkle migration path |
| [DX-15](PUBLISHER_BACKLOG.md#dx-15-separate-optional-dependencies) | P2 | Separate optional dependencies |
| [DX-16](PUBLISHER_BACKLOG.md#dx-16-benchmark-a-reusable-rust-core) | P2 | Benchmark a reusable Rust core |

**First end-to-end milestone** — After DX-06 a developer can configure,
package, sign, publish and install two successive Linux AppImage updates
from a publisher-owned static host. Verify a saved draft survives and
an interrupted publication leaves the previous release available.

## 0.3 — Recovery and installation

- [x] Integrate verified A/B bundles into a launcher that keeps a working base.
- [x] Snapshot app-owned migration data before trial and restore on failure.
- [x] Recover interrupted trials and interrupted data restoration.
- [x] Watch for crashes after readiness during a probation period.
- [x] Detect repeated failures and enter recovery when neither slot boots.
- [x] Verify platform signatures and available space before installing.
  The opt-in `InstallerPreflight` combines host trust and the destination
  budget. [Windows at `2f73828`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50644359840/job/156271472262)
  accepted a pinned SDK executable, refused a mismatched certificate and
  an oversized installation, and blocked an unsigned MSIX. The [host
  configuration](PLATFORMS.md) must supply a platform policy. Production
  credentials and interactive distribution checks remain separate.
- [x] Test early exits, readiness timeouts and failed profile migrations.
  The [compiled Linux launcher](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50540448526/job/155946869538)
  also recovered after abrupt termination with a migrated copy and a
  truncated scratch journal. Both original and migrated data survived.
- [x] Check malformed macOS ZIP layouts, changed appcast bytes, damaged
  deltas and full archives. Rebuild a Flutter release with Sparkle using
  disposable signing keys and verify its files, modes and signatures.
- [ ] Test physical power loss and invalid production distribution packages
  with the platform installers.

## 0.4 — Differential transfer

- [x] Content-defined FastCDC boundaries for insertions and moved blocks.
- [x] Choose delta or full download by estimated bytes and request cost.
- [x] Bounded parallel range requests, progress and cancellation.
- [x] Reuse verified content across versions, including skipped releases.
- [x] Bounded persistent chunk cache with eviction and corruption recovery.
- [x] Optional per-chunk Zstandard with bounded decompression.
- [x] Preserve legacy manifests, full-file SHA-256 and full download fallback.

## 0.5 — Build and publish

- [x] One build command to classify changes, package and sign.
- [x] Analyze module imports and generate a deterministic compatibility report.
- [x] Plan assets, translations, themes, logic and screens against the bundled version.
- [x] Fall back to native for unsupported code, engine and plugin changes.
- [x] Restore bundled assets when a publisher reverts an overlay.
- [x] One publish command with verified inputs, dry run and CI automation.

## 0.6 — Hybrid execution

- [x] Generate typed extension points for registered methods, classes and services.
  Bind approved methods through a generated facade and retain the host instance.
- [x] Compile bounded Dart modules alongside the host AOT application.
- [x] Switch screens, themes, translations, fonts and images independently.
- [x] Preserve BLoCs, navigation, forms and pending edits across compatible swaps.
- [x] Bound interpreter execution and reject invalid results before mounting UI.
- [x] Research runtime limits for AOT changes. Keep native code behind signed restart.

## 0.7 — Distribution and reliability

- [x] Stable, beta, alpha and nightly channels with promotion without recompilation.
- [x] Staged rollout, pause, revocation, mandatory deadlines and automatic health gates.
- [x] Exercise public/private GitHub, HTTPS, S3, Cloudflare R2 and trusted
  mirrors with simulated responses, including temporary GETs and resumption.
- [ ] Validate temporary GETs and ranges against live private S3 and R2 buckets.
  [Private publication](doc/providers.md#publish-with-private-read-access)
  passed with temporary grants on a disposable MinIO server. At `9cfce29`
  an interrupted PUT left the previous policy intact. A stale ETag failed
  after promotion. Live AWS and Cloudflare credentials are still required.
- [x] Signing key rotation and revocation, replay protection across restarts.
- [x] Redacted diagnostics export and tests for offline, cancellation and damage.
- [x] Restore the old AppImage and its mode after a launch failure.
  The [Linux probe](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50536615915/job/155934846113)
  also checked that quit was never requested and no backup was stranded.
- [x] Verify the compiled launcher's offline rollback preview leaves the
  profile and journal untouched. The [Linux job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50537873810/job/155938770502)
  also exercised transient read recovery before restoring the previous profile.
- [x] Verify DEB and RPM handoff through the Linux desktop association.
  The [Ubuntu job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50532080867/job/155920638880)
  delivered both packages to an isolated handler and matched their bytes.
- [x] Verify a signed Windows publisher, reject a mismatched certificate
  and stop an unsigned MSIX before installer handoff in the
  [Windows SDK probe](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50533301961/job/155924467485).
- [x] Exercise a trusted MSIX with App Installer and confirm the installed version.
  The [Windows dialog test at `c41d82a`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50646024892/job/156276701391)
  installed a local signed fixture at 1.0.0.0, invoked Update in App Installer,
  and verified 2.0.0.0, publisher and package health. The [full Flutter
  run](doc/exports.md#windows-app-installer) also verified the installed AOT,
  launched the new version and recovered the draft and selection.
- [x] Verify DEB and RPM installation and subsequent launch with real package managers.
  [Ubuntu package test](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50534081350/job/155926904621)
  installed a minimal 1.0.0 fixture, launched it, delivered 2.0.0 via the
  private desktop handler and checked both the package database and launch
  after upgrading. Each manager used disposable storage as a regular user.
- [x] Install two real Flutter release builds in private Linux package roots.
  The [Ubuntu job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50540448533/job/155946869836)
  checked the package database, runner, engine and code bytes, and confirmed
  that both 1.0.0 and 2.0.0 rasterized a frame through DEB and RPM.
- [ ] Validate interactive software centers and platform signature prompts
  with production distribution packages.

## 0.8 — Developer experience

- [x] Single initialization API for feed, scheduling, download and install on quit.
- [x] Offer offline module rollback and staged update discard in a localized
  settings panel. Revalidate signed selections after host approval.
- [x] Optional accessible progress, release notes and restart widgets.
- [x] Runnable example and migration guide with platform-specific limitations.

## 0.9 — Getman dev

- [x] Run the local kit against Getman without changing its production feed.
- [x] Test upgrades over multiple releases, preserving tabs and saved work.
  The [Getman dev pilot](AOT.md#two-confirmed-revisions-and-recovery-in-getman)
  confirmed 302 and 303, then recovered through 302 to 301 with distinct
  collection and draft values from 303 intact. The profile schema stayed compatible.
- [x] Read both Getman desktop manifests produced with kit `1372afe` by
  `sign_desktop.dart` from Getman dev `96a01116`. The offline
  [compatibility test](test/getman_desktop_test.dart) reuses a synthetic
  2 MiB prefix, fetches the tail once, vetoes exit and restores the
  verified installer in a new session. It uses simulated GitHub responses.
- [ ] Integrate the Windows and Linux signed feeds and ship an external launcher.
  The [Getman pilot at `be1258a`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50643166982)
  passed on Windows and Linux using the compiled launcher and a signed
  loopback feed. Both recovered from a crash followed by damage to both
  slots. The [reference implementation](doc/getman-reference.md) connects
  both installers to Getman and packages the separate offline launcher.
  Native distribution and activation with release credentials remain open.
- [ ] Exercise signed and notarized macOS upgrades in the actual install location.
  The [local Sparkle pilot](doc/sparkle-rehearsal.md#native-installation-and-automatic-relaunch)
  restored Getman 204 after updating from 203 with ad hoc signing.

## Desktop AOT code push — stock SDK experiment

- [x] Sign macOS code-only deltas bound to a specific installed release.
- [x] Choose an authenticated App.framework before starting the stock engine.
- [x] Test a failed trial, retry with a higher sequence, health confirmation,
  offline restart and corruption recovery in a sandboxed Getman dev build.
- [x] Compare shifted-block and binary delta algorithms against the version
  parser experiment. Pick a full download if the compressed delta costs more.
- [x] Investigate the macOS sandbox extension warning for temporary app paths
  without changing entitlements or disabling quarantine.
- [x] Benchmark cold start, peak memory, disk pressure and patch size with
  code layout changes. Bound download size before entering the method channel.
  [AOT limits at 6f5574c](doc/aot-limits.md) cover 21 cold process launches,
  14 signed reconstructions, one-byte shortfalls, child-only write failures
  and a resumed payload ceiling. Physical disk exhaustion remains separate.
- [ ] Validate Developer ID, notarization and library validation on clean Macs.
- [x] Implement and test Windows and Linux runner adapters on their native hosts.
  See the [Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50523484422/job/155893792135)
  and [Windows](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50523484422/job/155893792151)
  probes. Both reconstructed the signed candidate and rasterized a frame.
- [x] Verify full signed feed selection and independent runner key verification
  on [Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50535627274/job/155931784942)
  and [Windows](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50535627274/job/155931784748).
  Both retained the native fallback and rendered a frame from the patched AOT.
  These probes use the example app. Getman integration remains separate.
- [ ] Test signed distribution builds with platform trust checks enabled.
- [x] Integrate compatible patches into the release planner and verified feed.
  Use a whole-app update for native changes or incompatible builds.

## Cross-platform release and package quality

- [x] Document the public API and enforce 160/160 with Pana.
- [x] Add Android Play flexible and immediate flows, resume and completion.
- [x] Check iOS releases by storefront and open the matching App Store product.
- [x] Add one client for stores, macOS, Windows, Linux and web deployments.
- [x] Separate browser code from file APIs and verify a Wasm build.
- [x] Add examples, real screenshots, platform matrix and native build CI.
- [x] Isolate publisher/compiler dependencies for runtime-only installs.
- [x] Keep mobile content restricted to allowlisted resources.
- [ ] Test store-managed updates with eligible accounts on physical devices.
  [Emulator and simulator checks at `766f0e4`](doc/mobile-edits.md#session-restart-and-fresh-approval)
  passed, including a renewed Play approval and an iOS prompt veto.
- [x] Revisit desktop code push and patch layout efficiency after the platform work.

## 1.0 — Stable release

- [x] Pass desktop CI, recovery drills, compatibility and performance tests.
  All seven workflows passed for preview `add35d3`, including
  [desktop tests](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50641630283),
  supervised rollback and [transfer checks](test/transfer_study_test.dart).
  The follow-up checkout also passed [all four hosted previews](MIGRATION.md#verify-upgrades-and-rollback-against-the-published-preview)
  and [desktop measurements](doc/comparison.md). Repeat at the stable candidate.
- [ ] Review trust boundaries, document maintenance, sign and publish a stable release.
  [Review and operational checks](doc/release-review.md) cover this preview
  and the follow-up changes. Production checks, independent reproduction
  and stable publication are still pending.

## Verification notes

- A follow-up Getman dev pilot (host `5fa4000d`, kit `f1bd694`) ran the
  signed feed with a simulated gateway issuing fresh temporary URLs.
  Eight GET authorizations were checked across three signed sequences.
  The 302 and 303 patches measured 2,399,545 and 2,407,392 bytes for a
  31,094,288 byte baseline AOT image. The eight launches preserved the
  edited tab through both crashes and a damaged confirmed image. The
  original executable, engine and bundled AOT bytes remained intact.
  Signing was ad hoc and payloads came from loopback. Live bucket
  transport and notarized distribution remain separate tests.

- A Getman dev release pilot with kit `792f532` used separate disposable
  runner and feed keys. In eight sandboxed macOS launches, the original
  host ran code revisions 301, 302 and 303. The HTTP test adapter simulated
  a missing patch. The host declined the native fallback and retried.
  Three signed feed sequences then delivered 2,298,120, 2,298,120 and
  2,305,460 byte patches from loopback. The baseline AOT image measured
  31,061,488 bytes. The pilot recovered the edited tab, fell back to 302
  after a 303 crash and to 301 after damage to 302. Original executable,
  engine and embedded image hashes stayed unchanged. This used ad hoc
  signing and a test transport.

- A local macOS Getman dev test forced a 404 on the signed Sparkle delta
  from build 203 to 204. Sparkle fetched the full ZIP, saved the edited
  tab, relaunched and restored it. The delta reconstructed the target
  offline in a separate check (1,283,102 bytes vs 45,501,181 bytes for the
  ZIP). The external supervisor also passed crash, hang, late exit,
  successful startup, repeated failure and damaged signature scenarios.
  The app used a temporary bundle identifier, test keys and a loopback feed.

- [Cross-version probe](MIGRATION.md#verify-upgrades-and-rollback-against-the-published-preview)
  alternates the hosted preview and the checkout for eight processes.
  Local tests also simulate malformed journal entries, a torn resume marker,
  a stalled response, a replacement during exit approval and sixteen
  concurrent first checks. The isolated Getman release pilot rendered
  widget revision 1.15, exited without confirmation and restored revision
  1.14 plus isolated logic on the next offline launch.

- The [receipt benchmark](AOT.md#measure-verification-on-macos) separates
  verification from full host startup. Two instrumented Getman dev runs
  used 17 processes each, including path controls, an interrupted trial,
  explicit rollback and a damaged confirmed image. The final run used
  canonical paths for all eleven update and recovery launches. None of
  those eleven emitted the sandbox extension warning. A true cold-cache
  startup study and physical disk exhaustion remain outstanding.

- In a disposable macOS Getman dev host, two launches using the
  `/var/folders` alias emitted the sandbox extension warning. Two launches
  of the very same bundle via its resolved `/private/var/folders` path and
  two launches of a strict-verified copy in `/private/tmp` did not. This
  isolates the local path effect without changing entitlements or quarantine.
  The external supervisor now uses the canonical root on macOS.

- The launcher probe simulates insufficient profile space and a failed
  snapshot. Both start the verified base, retain the original data and
  allow a later retry. Six malformed journals stop before process launch.
  The probe also runs a hung child and errors before and after readiness.
  Its three-version rotation writes a new edit in v2, migrates v3, then
  crashes the confirmed v3 and checks that v2 gets its own saved data back.
  The original profile and v3 snapshot are retained separately.
  Test real power loss and distribution signatures separately.
- A private runtime build resolves independently and drives the example's
  Wasm build. The publisher probe exercises two temporary keys, failed
  builds, invalid input, damaged output and fallback decisions offline.

- In the isolated Getman dev parser experiment, the 30,651,504-byte image
  produced 13,677,649 bytes with same-offset XOR, 12,389,300 bytes as a
  compressed full image and 3,996,139 bytes with word-aligned relocated
  blocks. Allowing arbitrary byte shifts reduced the patch to 2,059,946
  bytes on the same inputs, saving 83.4% against the compressed image.
  The Swift verifier reconstructed the exact target and reopened its
  offline receipt in an isolated fixture. Both
  binaries had the same length, so no single-shift candidate was needed.
  The JIT comparison process took 10,612 ms to encode and reported
  459,194,368 bytes peak RSS through encoding. This is publisher memory.
  The sandboxed eight-launch variant confirmed 303, selected the previous
  confirmed 302 offline, and fell back to 301 after deliberate slot damage.
  This preserves the test tab and does not establish production signing.
  Reproduce size comparisons with `tool/compare_aot.dart` on the two images.

- Getman dev code push on Flutter 3.50.3 used one universal macOS host across
  eight launches. Its version parser identified revisions 301, 302 and 303.
  The pilot rejected altered signatures, payloads and a replay. It recovered
  the original tab after early exits and a damaged confirmed patch. The
  executable, engine and embedded App hashes stayed fixed. The final strict
  codesign check passed. macOS reported a sandbox extension warning for the
  host under the temporary directory. This was an ad hoc local test.
- A constant-only change produced a 543,340-byte patch in an earlier probe.
  Changing the actual Dart parser produced patches of 13,950,857 and
  13,953,240 bytes against a 30,651,504-byte embedded App binary. These
  figures compare transfer bytes to uncompressed AOT only. Compare against
  compressed full downloads before choosing a production strategy.

- Local macOS validation used isolated Getman builds on dev. The launcher
  rejected a crash after readiness and the normal quit path installed a
  1,260,638 byte delta for a 45,404,232 byte archive. A second AOT process
  recovered the confirmed module offline. The sandbox emitted a warning
  during the ad hoc Sparkle test. Production signing remains unverified.
- Interruption tests simulate a partially written state and an interrupted
  trial. The [launcher repair panel](README.md#whole-application-recovery)
  asks before restoring the exact selected version. Tests cover cancellation,
  interrupted renames, changed selection and preservation of the damaged
  directory. [Full-volume rehearsals](doc/portable.md) cover staging and
  copying a migration profile. Physical power loss remains open.
- A later Getman dev pilot with the live Sparkle delegate downloaded only
  the 1,267,962 byte delta for a 45,500,839 byte archive. Build 203 quit
  normally. On explicit launch, 204 restored the test tab. The ad hoc
  builds produced a signing identity mismatch warning during packaging.
- The generated class wraps a primitive Dart function or bound method. Native
  class layout and arbitrary runtime code replacement remain unsupported.
- S3 and R2 URL resolution, GitHub redirects, mirrors and revoked keys were
  tested with local fixtures. Live provider tests need deployment resources.
- Free space checks, macOS policy checks and Windows certificate pinning are
  available. Verify real installer signatures, package-manager handoffs and
  installer privileges on distribution hosts before release.
- Run `fvm dart run tool/compare_chunks.dart` to reproduce the prefix
  insertion test on 24 MiB of deterministic data. Three inserted bytes left
  904,456 bytes unmatched with FastCDC and 25,165,827 with aligned blocks.
  This measures reusable content, not a production compression ratio.
