# Flutter Update Kit roadmap

These milestones describe targets, not published versions. Check an item only
when its acceptance test passes. Track distribution credentials separately.
The Getman reference app lives on its dev branch.

## 0.3 — Recovery and installation

- [ ] Integrate verified A/B bundles into a launcher that keeps a working base.
- [x] Snapshot app-owned migration data before trial and restore on failure.
- [x] Recover interrupted trials and interrupted data restoration.
- [x] Watch for crashes after readiness during a probation period.
- [x] Detect repeated failures and enter recovery when neither slot boots.
- [ ] Verify platform signatures and available space before installing.
- [ ] Test power loss, invalid archives, timeouts, early exits and failed migrations.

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

- [ ] Generate typed extension points for registered methods, classes and services.
- [x] Compile bounded Dart modules alongside the host AOT application.
- [ ] Switch screens, themes, translations, fonts and images independently.
- [ ] Preserve BLoCs, navigation, forms and pending edits across compatible swaps.
- [x] Bound interpreter execution and reject invalid results before mounting UI.
- [ ] Research runtime limits for AOT changes. Keep native code behind signed restart.

## 0.7 — Distribution and reliability

- [ ] Stable, beta, alpha and nightly channels with promotion without recompilation.
- [ ] Staged rollout, pause, revocation, mandatory deadlines and automatic health gates.
- [ ] Public/private GitHub, HTTPS, S3, Cloudflare R2 and trusted mirrors.
- [ ] Signing key rotation and revocation, replay protection across restarts.
- [ ] Redacted diagnostics export and tests for offline, cancellation and damage.
- [ ] Verify MSIX, DEB and RPM handoff with the OS on real desktop systems.

## 0.8 — Developer experience

- [ ] Single initialization API for feed, scheduling, download and install on quit.
- [ ] Optional accessible progress, release notes and restart widgets.
- [ ] Runnable example and migration guide with platform-specific limitations.

## 0.9 — Getman dev

- [ ] Run the local kit against Getman without changing its production feed.
- [ ] Test upgrades over multiple releases, preserving tabs and saved work.
- [ ] Integrate the Windows and Linux signed feeds and ship an external launcher.
- [ ] Exercise signed and notarized macOS upgrades in the actual install location.

## 1.0 — Stable release

- [ ] Pass desktop CI, recovery drills, compatibility and performance tests.
- [ ] Review trust boundaries, document maintenance, sign and publish a stable release.
