# Flutter Update Kit

[![pub package](https://img.shields.io/pub/v/flutter_update_kit?include_prereleases)](https://pub.dev/packages/flutter_update_kit)
[![pub points](https://img.shields.io/pub/points/flutter_update_kit)](https://pub.dev/packages/flutter_update_kit/score)
[![Platform builds](https://github.com/thiagomiranda3/flutter_update_kit/actions/workflows/platforms.yml/badge.svg)](https://github.com/thiagomiranda3/flutter_update_kit/actions/workflows/platforms.yml)
[![License MIT](https://img.shields.io/badge/license-MIT-176b56)](LICENSE)

Open-source updates for Flutter on **Android, iOS, web, macOS, Windows and Linux**.
Use one API to check for a release, let users save their work and apply the update.

On desktop, host your own signed releases, keep your keys and deliver changes
through differential downloads or offline media. Supervised desktop bundles
can recover automatically after a failed launch. The kit requires no hosted
account. You pay for your chosen storage and bandwidth.

**[0.3.0-dev.4](https://pub.dev/packages/flutter_update_kit/versions/0.3.0-dev.4) is a preview.**
Mobile code updates go through the stores. Web updates reload the page.
Desktop AOT patches are experimental. Full EXE installers have their own
recovery behavior. See [release notes](CHANGELOG.md), [migration](MIGRATION.md),
[platform setup](PLATFORMS.md), the [example](example/lib/main.dart),
[release readiness](BACKLOG.md) and [remaining publisher work](PUBLISHER_STATUS.md).

**Publishing desktop updates.** Start with [one project file](doc/project.md),
[build and recover three releases](doc/rehearsal.md) or compare
[package formats](doc/exports.md) and [hosting options](doc/providers.md).
The [macOS comparison](doc/comparison.md) measures startup with a stalled feed
and patch sizes on the same editor using auto_updater and Velopack.
See [contributing](CONTRIBUTING.md) for local tests without service accounts.

<img src="doc/available.png" width="310" alt="Example offering version 1.1.0 with release notes"> <img src="doc/current.png" width="310" alt="Example showing the installed version after a simulated update">

| Platform | Release check | User-approved action |
|---|---|---|
| Android | Google Play eligibility, priority and version code | Flexible download, immediate flow, resume or complete |
| iOS | App Store lookup by installed bundle ID and country | StoreKit product sheet with App Store fallback |
| Web | Same-origin Flutter version.json, including numeric builds | Reload the current page after saving |
| macOS | Sparkle appcast and its signature policy | Native update dialog and installation |
| Windows | Signed HTTPS installer manifest | EXE or MSIX handoff |
| Linux | Signed HTTPS installer manifest | AppImage replacement or DEB/RPM handoff |

## Two setup examples

The [Flutter example](example/lib/main.dart) starts with a custom interface
using `FlutterUpdateKit.setup`. Run it with `--dart-define=UPDATE_PROVIDER=true`
to try `UpdateKitProvider` and the built-in prompt. Both use a simulated
release by default. See [setup after the first frame](MIGRATION.md#start-after-the-first-flutter-frame)
for explicit host configuration.

Read `updates.status` and listen to `updates.statuses` to show progress,
release versions, readiness and the next check. The [scheduling guide](MIGRATION.md#schedule-checks-and-show-status)
covers interval changes and optional timestamp history.

## Start with one session

```yaml
dependencies:
  flutter_update_kit: 0.3.0-dev.4
```

```dart
import 'package:flutter_update_kit/platform_updates.dart';
import 'package:flutter_update_kit/update_prompt.dart';

// Construct after Flutter binding initialization. Retain for the app lifetime.
final updates = PlatformUpdates(version: '1.0.0+1', country: 'BR');

// In a MaterialApp page, check on mount and when the app resumes.
UpdatePrompt(
  updates: updates,
  beforeApply: saveDraftAndApprove,
  require: (offer) => offer.priority >= 5,
  child: const HomePage(),
);
```

Set the installed version at build time. Choose the correct App Store
country for your audience. Windows and Linux require a **DesktopFeed**,
and macOS needs a Sparkle configuration. Call `updates.dispose()` at
shutdown. To build a custom UI, use `await updates.check()`, display the
returned offer and call `await updates.apply()` on approval. A successful
handoff means that the platform accepted the request. Recheck on resume.

Both `DesktopFeed` and `GitHubDesktopFeed` accept `retries` (0–5),
`parallelism` (1–8) and a positive `timeout`. The defaults are two retries,
three parallel chunk requests and 30 seconds for each header wait, idle
read or credential lookup. `UpdatePrompt` extends the polling interval if
all desktop feed origins are cooling down. For a custom polling timer, call
`updates.nextCheckDelay(interval)`. Custom adapters can implement
`CheckCooldown` to supply their own delay.

The [example](example/lib/main.dart) defaults to a local simulation. The
[offline desktop example](example/lib/offline.dart) signs and applies
a theme overlay while retaining a draft. Use the [runtime export](PLATFORMS.md#runtime-only-dependency)
to omit the compiler and evaluators. The full package includes the publisher CLI.

## Desktop distribution

Use [one desktop project](MIGRATION.md#use-one-desktop-project)
to generate public settings, check a Flutter bundle and build releases
from `update_kit.yaml` on Windows and Linux.

| Publisher task | Guide |
|---|---|
| Package a Windows x64 EXE | [Inno Setup or NSIS](MIGRATION.md#package-a-windows-x64-installer) |
| Package a Linux bundle | [AppImage](MIGRATION.md#package-a-linux-appimage) |
| Prepare two notarized Mac builds | [Signed Sparkle appcast and delta](MIGRATION.md#package-a-macos-sparkle-release) |
| Reuse a previous installer in CI | [Verified installer cache](MIGRATION.md#fetch-an-earlier-installer-on-a-clean-build-machine) |
| Check staged HTTPS assets and rotate keys | [Verification before promotion](MIGRATION.md#verify-staged-https-files-before-promotion) |
| Export files or stage a release | [Local export, static promotion and GitHub drafts](MIGRATION.md#export-and-promote-a-verified-desktop-feed) |
| Update disconnected installations | [Offline release directories](MIGRATION.md#install-from-a-local-directory-or-removable-drive) |

Choose delivery based on what changed and which capabilities the host already includes.

* Ship a complete desktop build when changing native dependencies, the engine or the runner. On macOS, Sparkle manages the appcast, prompts, differential download, validation, installation and relaunch. Windows launches a verified EXE with interactive, Inno Setup and NSIS profiles. Linux replaces a writable AppImage and can start the new process.
* Ship a smaller signed Dart bytecode module for a feature the host exposes. The host can remount it immediately or activate it on next launch. An unconfirmed trial rolls back on the next boot. If both saved copies fail verification, the host uses its embedded UI.
* Opt into [signed AOT patches](AOT.md) to replace compatible compiled Dart code at the next launch. The experiment requires a macOS loader or a Windows or Linux launcher and a complete native fallback. See [recovery after an unavailable patch](AOT.md#recover-a-missing-code-patch-on-desktop).

This is a developer preview. The delivery paths share release selection, while Sparkle has its own signed feed and trust configuration. There is no arbitrary Flutter AOT hot reload. Native plugins and unsupported Dart or Flutter APIs require a full build. Only run modules from publishers you trust. Signatures authenticate the publisher, they do not isolate malicious code or prevent a hang in the interpreter.

See [Getman as a reference application](doc/getman-reference.md) for an existing
Flutter editor with signed GitHub installers, a save barrier, an offline
launcher and a separate Sparkle distribution.

## Low-level desktop client

Use Flutter 3.50.3 via FVM. Add this repository as a Git dependency named `flutter_update_kit` and pin a reviewed commit. Use Swift Package Manager for macOS. Import `package:flutter_update_kit/flutter_update_kit.dart` on desktop, `package:flutter_update_kit/eval.dart` for interpreted widgets and `package:flutter_update_kit/macos.dart` for Sparkle.

Create one updater for each app process. Use an app-private support directory and one writer. Enable [exclusiveStorage](MIGRATION.md#coordinate-multiple-desktop-processes) in cooperating processes. Keep the same instance until shutdown. Use separate feeds per platform, architecture and channel. The kit persists a random bucket from 0 through 99 per installation. Concurrent first checks in one Dart isolate share this assignment. Pass an explicit cohort only to override it.

```dart
final kit = UpdateKit(
  app: 'demo',
  target: 'macos-arm64',
  channel: 'stable',
  current: '1.0.0',
  abi: 'demo-view-1/evc-1.0.2/flutter_eval-1.0.1',
  storage: supportDirectory,
  publicKey: embeddedPublicKey,
  feed: Uri.parse('https://github.com/OWNER/REPO/releases/latest/download/macos-arm64.json'),
);

final update = await kit.check(manual: true);
if (update != null && await userAccepts(update.release)) {
  if (update.kind == UpdateKind.sparkle) {
    await MacUpdates.check();
  } else {
    await kit.download(update);
  }
}
```

Call `kit.bootDart<Widget>()` on startup before checking the network, and again after a module download to reload in place. Mount `result?.value ?? embeddedWidget` using a keyed subtree or a value notifier. After the first healthy frame and application checks, call `await kit.confirm()` only if `result.trial` is true. On failure call `await kit.reject()` and mount the result of boot again. Handle I/O and decoding errors with the embedded UI. `kit.boot<T>(decode)` also supports a host-defined decoder. A confirmed version sets a floor within the same app, channel, native version, target, ABI and key.

A malformed or contradictory activation journal raises `FormatException` before module decoding or cleanup. Keep the embedded interface available and preserve the app-private directory for recovery. An interrupted journal write leaves the existing record authoritative. Avoid deleting update state as a retry strategy because it also holds the version floor and signed withdrawal policy.

Use `kit.events` for progress and status. The available and ready events include the signed offer in `event.update`. Use `kit.schedule(autoDownload: true)` for an immediate check and six-hour polling, `stop()` to stop polling, `cancel()` to abort a transfer, `skip(version)` to suppress one automatic offer and `dispose()` on shutdown. A manual check still respects compatibility, rollout and version rules. Network failures leave confirmed modules usable. Keep an embedded fallback for the first boot and any unusable cache.

Use `await kit.close()` or `await session.close()` before deleting the
storage directory or opening another updater over it. These stop new
operations immediately and wait for the current one to release its files,
including rollback after a failed presentation. Finish any callbacks first.
From inside an active kit callback, request disposal synchronously and
await shutdown from the owner after that callback returns.

For a resumable full transfer, call `updater.pauseDownload()` while
`updater.canPauseDownload` is true. A false result leaves the transfer
running. An accepted pause keeps the partial bytes and validator. The
current download future reports `DownloadPaused` and the cancellation
event carries that error and the saved byte count. Once it settles, call
`updater.downloadUpdate()` again, or check the feed after a restart.
A fresh check discovers saved partial transfers after restart.
`updater.resumableBytes` reports the candidate byte count and
`updater.canResumeDownload` controls the resume action. The available
event reports these bytes in `received` with zero `transferred`.
Clearing the download cache clears the hint.

A later scheduled download can resume too. With `FlutterUpdateKit.initialize`
from `desktop.dart`, use `session.pauseChecks()` to suspend polling until
`session.resumeChecks()`. Active operations finish normally. Each interval
starts after the previous automatic check and download settle. User pauses
and cancellations remain visible in diagnostics and skip `onError`. The server may require a full
download. An ordinary cancel discards the partial file.

When a `freeBytes` probe is configured, a resume only needs room for
the missing bytes plus `reserveBytes`. Insufficient room preserves the
partial file for a later retry. If the server invalidates the range, the
kit drops the obsolete prefix and checks capacity again for the full file.

For Windows and Linux, check `await kit.pendingInstaller()` on launch or after download. Save the returned release as `approved`, obtain consent for that release, persist app state and call `await kit.launchInstaller(expected: approved)`. Exit the old app only after successful handoff. Windows relies on the EXE's own signing, user interaction, process coordination and relaunch policy. For AppImage updates, Linux requires an APPIMAGE environment path to a writable regular .AppImage file. The Linux adapter restores the old file if spawning fails. It cannot detect a crash after successful spawning. DEB and RPM updates open the desktop package handler, which manages approval and installation. The library does not elevate privileges.

### Desktop app lifecycle

For a public GitHub repository replace the `feed` argument with `github: GitHubReleases(owner: 'OWNER', repository: 'REPO', manifest: 'stable-windows-x64.json')`. The [GitHub provider](https://docs.github.com/en/rest/releases/releases#list-releases) scans the latest 30 entries by default, ignores drafts and incomplete assets, and selects the highest eligible SemVer tag. For repositories with frequent previews, set `maxPages` from 1 to 10. Each full page can trigger another API request up to that limit. A failed page fails the check. Use v-prefixed or plain SemVer tags, separate asset names per channel and version-matched signed manifests. Stable excludes prereleases. The download stays pinned to that tag even if another release is published during the check. There is no built-in private repository token management.

The high-level API follows the [Electron update lifecycle](https://www.electronjs.org/docs/latest/api/auto-updater). Configure the app's own consent and persistence policy before enabling installation on exit.

```dart
final updater = AutoUpdater(
  kit,
  autoDownload: true,
  autoInstallOnAppQuit: userEnabledInstallOnQuit,
  prepareToQuit: () async {
    if (!await canCloseEditors()) return false;
    await saveSession();
    return true;
  },
  quit: closeApplication,
  onSparkle: (_) => MacUpdates.check(background: true),
);

final offer = await updater.checkForUpdates();
if (offer != null && offer.kind == UpdateKind.installer &&
    await userApprovesRestart(offer.release)) {
  await updater.quitAndInstall(expected: offer.release);
}
```

- Concurrent calls to `checkForUpdates`, `downloadUpdate` and compatible `quitAndInstall` requests share the in-flight operation. Pass the displayed release as `expected` to reject a replacement before saving. The kit checks again after saving. This comparison includes rollout, sequence, notes and artifact names even when the version and bytes match. If the selection changes, show the updated offer and obtain fresh approval. If automatic downloads are disabled, call `downloadUpdate()` after the user accepts. `kit.schedule` is a separate low-level timer. Use only one scheduler. Pass `maxAutoDownloadBytes` to either scheduler to defer transfers over the limit. A local `reuseFrom` file can bring the transfer under that limit, even when it is zero. Both schedulers measure the interval from completion and require at least one millisecond. Calling `kit.stop()` during a check prevents that check from starting an automatic transfer. Use `kit.cancel()` to interrupt an active download.
- Use `quitAndInstall(expected: offer.release, restart: false)` for an explicit install and exit without requesting relaunch. The kit still calls the host's quit hook after handoff. AppImage replacement skips launch and the Inno Setup and NSIS profiles omit their relaunch flags. Interactive installers and system package handlers control their own behavior. A conflicting exit request returns false while the app is saving or installing. Calling `updater.cancel()` during `prepareToQuit` vetoes this attempt, even if the save finishes successfully. The installer remains staged. Once a native handoff starts, the kit cannot recall it.
- Windows and Linux apps can call `onExitRequested()` from their final exit guard after all other vetoes. Return its boolean as the exit decision. It never requests a second quit. A veto leaves the artifact staged. All handlers should be idempotent. macOS installation runs through Sparkle below. A module uses `boot`, `confirm` or `reject` instead of an installer.
- Windows defaults to interactive installation. Select `WindowsInstaller.inno` for an Inno Setup package that explicitly supports the custom `/RELAUNCH` flag (see `tool/probe.iss`), or `WindowsInstaller.nsis` for a compatible NSIS package (`tool/probe.nsi`). Only choose an unattended mode with prior user consent. The test installers run per-user. The host chooses this profile, never a field from the feed. Use the host trust callback for Windows publisher checks. MSIX is handed to the system installer.
- The client retries transient failures twice by default. Configure `retries` from 0 to 5. Transient responses including 429 and 503 honor numeric and HTTP-date `Retry-After` values. Waits up to 30 seconds are cancellable. A longer wait fails the operation and suppresses new requests to that origin on this instance for up to 24 hours. Other configured mirrors remain available. For [GitHub API limits](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api), the client also honors the reset timestamp when the quota is exhausted and uses the server date to account for clock skew. A GitHub API 429 without timing information imposes a one-minute pause. Read `kit.feedRetryAt` for the primary origin's active UTC deadline. Automatic checks wait until at least one origin is usable. Use `kit.nextCheckDelay(interval)` for a custom timer that also respects the configured minimum interval. Interrupted transfers with strong ETags or Last-Modified dates resume with Range and If-Range, including across process restarts. Invalid range responses or unreadable validators trigger a fresh download. Cancellation discards partial data. Integrity failures never activate a payload. Progress exposes assembled `received`, expected `total`, network `transferred` and average `bytesPerSecond`. Block indexing and hashing of large files run on worker isolates.

### Isolated logic updates

Use `package:flutter_update_kit/logic.dart` for small pure-Dart changes behind a JSON interface. Compile with `compileLogic` in the publisher. Give this contract its own ABI, distinct from Flutter widget bytecode. A worker receives only its transferred module and JSON arguments. It is killed on timeout, and boot automatically tries the previous verified module. There is no Flutter binding or permission grant inside the worker.

```dart
final result = await kit.bootLogic<bool>(
  arguments: {'current': '1.9.0', 'latest': '1.14.0'},
  timeout: const Duration(seconds: 2),
  validate: (value) => value! as bool,
);
if (result?.trial == true) await kit.confirm();
```

Use a deterministic health input. A validation failure marks the release unusable. The worker timeout protects UI responsiveness for this path. It does not cap process memory or cover interpreted Flutter widgets. A widget still runs on the UI isolate. Treat all publishers as trusted.

## Publisher

When using the Flutter interpreter, build release apps with `--no-tree-shake-icons`. Its dynamic IconData calls prevent static icon analysis. The full icon set adds size to the base app.

Compile an EVC module with `compileModule({'patch': {'main.dart': source}})` inside Flutter tooling. The default entrypoint is `package:patch/main.dart`, function `main`. Match the host runtime versions and bump the ABI whenever the exposed API changes. An incompatible module selects the native fallback if provided.

From this checkout, run `fvm flutter pub get`. Generate a dedicated Ed25519 seed once. Keep it outside source control and release assets, in a protected location. Embed only the public key printed on stderr. The CLI reads signing material from stdin.

```sh
(umask 077 && fvm dart run bin/update_kit.dart keygen > ../publisher.key)
fvm dart run bin/update_kit.dart sign release.json < ../publisher.key > macos-arm64.json
```

Example release.json

```json
{
  "app": "demo", "channel": "stable", "target": "macos-arm64",
  "version": "1.1.0", "notes": "Updated view", "rollout": 100,
  "abi": "demo-view-1/evc-1.0.2/flutter_eval-1.0.1",
  "module": "dist/view.evc", "sparkle": true
}
```

For Windows or Linux use `"installer": "dist/setup.exe"` or `"installer": "dist/demo.AppImage"` instead of `sparkle`. Omit the module for a native-only update. Use SemVer without build metadata and a non-stable channel for prereleases. Upload the signed JSON and referenced files by basename to the same HTTPS directory or GitHub release. Use a draft until all assets are present. GitHub's latest download path tracks ordinary releases. Use a dedicated channel URL for prereleases. A channel or target mismatch fails closed. No publisher credential belongs in the client.

A publisher can stage a new release using GitHub CLI. Run these commands in the **application** repository, after producing the artifacts. For a module-only release, omit the native files and the Sparkle flag. Include every delta and older ZIP still referenced by the appcast at its matching URL. Review the draft before publication.

```sh
gh release create v1.1.0 --draft --target "$REVIEWED_COMMIT" --title "1.1.0" --notes-file notes.md
gh release upload v1.1.0 macos-arm64.json dist/view.evc appcast.xml dist/demo-1.1.0.zip
```

### Differential installers

Set `"differential": true` when signing an installer to include hashes for aligned 2 MiB blocks. Call `await kit.download(offer, reuseFrom: previousFile)` with a previously downloaded installer or the installed AppImage. Matching blocks may be reused at different offsets or repeated. They are copied locally and contiguous changed blocks are fetched via HTTP ranges. If the server ignores Range, the partial output is reset and the complete file is fetched. The final signed digest is always checked. The Windows seed must be the previous setup executable, not an installed program. Progress measures bytes assembled including reused blocks. Sparkle handles macOS deltas independently.

Set `reusePreviousInstaller: true` on `UpdateKit` to
locate the previous setup file automatically on Windows or Linux. Enable
this before the first download and keep the same private storage directory
in later releases. After an upgrade the kit looks up the exact running
version and checks the previous manifest with the current trust keys.
A missing reference falls back to ordinary delivery. An explicit
`reuseFrom` file takes priority. To preview body bytes, call
`await kit.estimateDownload(offer)` before downloading.

## Experimental macOS code push

The [stock-engine AOT experiment](AOT.md) uses a separate opt-in runner
and signed code-only patches. It runs on the next launch. Keep the regular
update path for distribution until the native release checks are complete.

## macOS

Configure HTTPS `SUFeedURL`, `SUPublicEDKey` from Sparkle and monotonically increasing CFBundleVersion in the host. Use a separate Sparkle signing key. For a sandboxed app enable `SUEnableInstallerLauncherService`, outgoing networking and the two installer Mach exceptions described in [Sparkle sandboxing](https://sparkle-project.org/documentation/sandboxing/). Preserve App Sandbox. Configure `SUEnableAutomaticChecks` explicitly. Disable independent checks when the kit owns scheduling. Call `MacUpdates.start()` on boot, subscribe to `MacUpdates.events` and use `MacUpdates.check(background: true)` for a native background check. The check future signals dispatch only. Sparkle's own channel, rollout and version choices must match what you publish.

Start with `await MacUpdates.start(channel: 'beta', manageRelaunch: true)` to receive beta releases in addition to the default channel and control immediate relaunch. The stable choice requests only untagged items. `MacUpdates.probe()` requests metadata only. `MacUpdates.status()` exposes check availability, automatic preferences and the ready build. `MacUpdates.configure(checks: ..., downloads: ...)` persists changes and belongs in user preference handlers.

For automatic downloads with host-owned scheduling set `SUAllowsAutomaticUpdates` explicitly and respect the user's automatic installation preference. In managed mode Sparkle holds the current cycle when it schedules installation on quit. Listen for `readyOnQuit`, then call `MacUpdates.quitAndInstall(build: event['build']!, readyId: event['readyId'], flush: saveSession)` on user confirmation. The ID is local to this process and distinguishes two installations of the same build. The plugin rechecks the build, channel and installation ID after saving. Older plugins omit the ID and can only verify the build natively. A normal exit still lets Sparkle install. Keep monitoring `aborted`, `cancelled`, `installing` and `relaunching`.

Use [signed feeds](https://sparkle-project.org/documentation/customization/) with `SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction` and `SURequireFeedBundleIdentifier`. The disposable pilot alone enables `FlutterUpdateKitLocalTesting` with these three flags and `SUSignedFeedFailureExpirationInterval` equal to zero for its loopback server. Never ship the local testing flag.

Use Developer ID and notarization for distribution. Follow [Sparkle publishing](https://sparkle-project.org/documentation/publishing/) and [delta updates](https://sparkle-project.org/documentation/delta-updates/). Keep the preceding ZIP in the generation directory. With two signed test archives and an appcast, verify locally on the publisher machine with `python3 -B tool/verify_sparkle.py SDK/bin /secure/path/sparkle.key archives --require-signed-feed`.

This checks the catalog signature, both ZIPs and the delta. The verifier expects one app per ZIP, relative framework links without parent traversal and the same app identity and Sparkle key across builds. It compares the rebuilt files, permissions and links, then runs strict code signature checks on all three bundles. Gatekeeper, installation permissions and relaunch need separate distribution tests. The packaging command always uses this strict mode. The standalone verifier also supports older archive-only test fixtures without the flag when the app permits an unsigned catalog.

## Verification

Run `fvm flutter analyze`, `fvm dart format --output=none --set-exit-if-changed lib bin test` and `fvm flutter test`. Tests use ephemeral keys, isolated storage and a mock HTTPS client. They never replace the running installation. Windows CI builds and runs small per-user Inno Setup and NSIS fixtures. Linux CI replaces a disposable executable at the AppImage path. These tests do not install the real host application. Verify platform signing and installer permissions on distribution builds before rollout.

## Baseline packaging

Export two clean immutable source trees. The first must be the sources bundled
with the installed native version. Include every build input, including native
sources and the dependency lockfile. Use a separate feed per ABI. The planner
compares content hashes and executable bits. It rejects symlinks. New or
modified allowlisted assets become a cumulative overlay. An explicitly
declared Dart entry and its supported local imports can become logic bytecode. Deletions, mixed
changes, other Dart files, engine and plugin changes require a native build.
Changing the release version in these inputs also selects native delivery.

```sh
fvm dart run bin/update_kit.dart plan example/pack.json
fvm dart run bin/update_kit.dart pack example/pack.json < ../private.key
fvm dart run bin/update_kit.dart publish build/delivery/update.json "$PUBLIC_KEY" OWNER/REPO --dry-run
```

Use a fresh output directory per run. The CLI stages files in a temporary
sibling and renames the directory after signing. On ordinary failures the
requested path remains available for retries. Run
`python3 tool/verify_publisher.py` to rehearse packaging with temporary keys
and no GitHub upload. The last command verifies the signed manifest,
artifacts and compressed sidecars. It prints a JSON draft preview with
the repository, tag, target, file sizes and total upload size. It does
not contact GitHub or check whether the tag exists. Remove `--dry-run`
to create a **draft** using gh and an existing vVERSION tag. The example workflow is manually dispatched on main. Configure a protected
update-publisher environment with UPDATE_SIGNING_SEED and UPDATE_PUBLIC_KEY.
Adapt the example paths, repository and tag in the host project. Never give a
pull request signing credentials. For installers supply an installer path.
Pack copies the file and signs its differential block map. For Sparkle set
sparkle to true and distribute the appcast separately. On a distribution Mac
run the following against two notarized bundles. The command requires a
generated delta and checks the reconstructed files and signatures.
Choose a new output directory under an existing parent. The publisher
stages files next to that destination and moves them into place only
after verification succeeds. A failed check can be retried with the same path.

```sh
python3 tool/pack_macos.py SDK_BIN KEY OLD.app NEW.app NEW_DIRECTORY https://host/releases/
```

## Data and screens

* Set `assets` to an explicit list such as `["assets/theme.json"]` in the pack
  configuration. Enable `overlays: true` on a **separate** UpdateKit instance.
  Call `bootAssets(allowed: keys, validate: ...)` from overlay.dart, validate
  theme data before confirmation and wrap the feature in DefaultAssetBundle.
  Use its bundle for images and loadString. Use registerFont to obtain a new
  family for a signed font. Fonts registered in the engine live until exit.
  Rebuild the host theme from the validated fields. Root bundle lookups and
  existing font families remain unchanged.
* Use `bootScreen(actions: ...)` from screens.dart with a logic module that
  returns JSON like example/next/view.dart. The interpreter runs in a worker
  with a timeout. The host constructs up to 64 text and button controls, with
  callbacks supplied by the host. Swap the returned widget below the existing
  state providers and confirm only after the new screen passes health checks.
  Flutter State inside a replaced subtree can be lost. An isolate shares
  process memory limits. Arbitrary Flutter widgets in bootDart still run on
  the UI isolate. Keep ABI strings tied to actual locked compiler versions.
* To run the demo in a fresh copy of example, use
  `fvm flutter create --platforms=macos,linux,windows .` and
  `fvm flutter run -d macos` with the path dependency pointing to the kit.

## Offline recovery controls

Use a signed snapshot when displaying a recovery choice. For a staged
module or installer, call `discardStaged` before installer handoff. To
reject a running trial use `reject()`. For a confirmed module or data
overlay, first save user work and ask for explicit approval.

```dart
final snapshot = await kit.recoveryStatus();
final active = snapshot.active;
if (active != null && await approveRollback(active.version)) {
  await kit.rollbackModule(active);
  await offerRestart();
}
```

Discard pending updates first. A changed selection fails the operation.
The next boot rechecks the previous module against the stored policy,
or falls back to the bundled application. The highest confirmed version
remains the floor for new downloads. The kit does not revert user data or
mutate an already mounted widget tree. For the separate native AOT journal
see [macOS code recovery](AOT.md#recovering-a-macos-code-revision).

For a desktop settings page, import `package:flutter_update_kit/widgets.dart`
and place this widget inside a scrollable Material surface.

```dart
RecoveryPanel(
  kit: kit,
  labels: RecoveryLabels.ptBR, // Omit for English.
  confirm: (action, release) async {
    if (!await askForConfirmation(action, release.version)) return false;
    return action == RecoveryAction.discard || await saveWork();
  },
)
```

Implement the confirmation and save functions in the host. Omit `confirm`
for a read-only panel. Refresh uses `kit.recoverySnapshot()` to read signed
selections and the latest local withdrawal list together. The panel marks
withdrawn versions and still allows discard or rollback with approval.
Check the feed separately to learn about new withdrawals. The panel never
confirms a running trial or closes the app. After a successful rollback,
offer a normal restart through the host. If another update replaces the
displayed release during confirmation, refresh and request approval again.
Separate code-only staging reports `event.update?.stagedAot == true` at
`Phase.ready`. The ordinary update panel leaves that restart to the host.

## Whole application recovery

Use supervisor.dart in a separate per-user launcher. Provision two immutable
directories and put the journal outside them. Sign each tree on its target OS
after native signing with
`update_kit seal ROOT APP VERSION RELATIVE_EXECUTABLE < ../private.key`.
Distribute the resulting signatures separately. Pin the public key, app,
entry point and baseline inside the trusted launcher. Call
`BundleSupervisor.run(base, candidate)` on every launch and call
`reportHealthy()` from the app after state restoration and the first healthy
frame. The parent must own the direct child and its stdout. A missing health
signal, invalid candidate, premature exit or interrupted trial selects the
verified previous install. The journal records rejected signatures. Retain
the active slot as the base for the next upgrade. See tool/rollback_probe.dart
for a disposable harness. This is a separate deployment topology from in-place
Sparkle, EXE and package-manager installs. It restores binaries and assets.
Use MigrationProfiles for compatible host-managed data, or design backward-compatible migrations.

### When neither installation starts

A separate Flutter launcher can still open a Material repair view if both
application folders are missing or damaged. Import `widgets.dart` and
`supervisor.dart` from this package and keep the supervisor and slots
stable across rebuilds. Show the panel in a scrollable surface after
handling `RecoveryRequired`.

```dart
LauncherRecoveryPanel(
  supervisor: supervisor,
  base: base,
  candidate: candidate,
  labels: LauncherRecoveryLabels.ptBR, // Omit for English.
  onRepair: (report) => showRepairOptions(report),
)
```

Omit `onRepair` for a read-only view. Implement `showRepairOptions` in the
launcher to offer trusted installation media or support, with confirmation
before changes. The panel checks both slots before opening that UI and
refreshes the report when it closes. If the report changes before the
action, the user must review the new state. A successful inventory check
says nothing about runtime health. Keep profiles and the launcher journal
when repairing the application. The [standalone CLI](MIGRATION.md#launch-and-recovery)
also provides `--check-installations` and `--list-profiles`.

**Unreleased in this checkout.** To offer a local restore, replace `onRepair`
with `replacement: preparedSibling`. With the app closed, prepare a private
directory beside the selected slot containing its exact trusted release.
Keep other writers out. The panel requests confirmation and the supervisor
rechecks the report, signed inventory and configured native trust. An
interrupted trial, rejected candidate or ambiguous selection blocks repair.

`BundleSupervisor.restoreSelectedInstallation` moves the verified directory
into place, checks it again and returns the retained damaged directory
(or null for a missing slot). It leaves the journal and profiles alone.
The panel never downloads a replacement or starts the app. Inspect any
`.retained-*/damaged` folder before manual cleanup. The two renames can
be interrupted. Keep an independent backup and recheck both slots after
a crash. See [full-volume recovery](doc/portable.md) and
[private publication](doc/providers.md#publish-with-private-read-access).

### Manually restoring a confirmed installation

Use the external two-slot launcher with the app closed and the trusted
local configuration used for the confirmed upgrade. First inspect the
recorded pair and verify the previous installation and profile.

```sh
fvm dart run bin/launch.dart --check-rollback trusted-local-config.json
```

The equivalent API is `await supervisor.previewRollback(base, candidate)`.
The CLI returns JSON with `currentVersion`, `rollbackVersion` and
`restoresProfile`. Versions come from the supplied configuration.
A successful preview leaves the journal unchanged and starts no child.
A busy launcher or an unavailable rollback returns exit code 78.
Get explicit approval for the change before running the following command.
The launcher repeats its checks before saving the selection.

```sh
fvm dart run bin/launch.dart --rollback-confirmed trusted-local-config.json
```

The equivalent API is `await supervisor.rollbackConfirmed(base, candidate)`.
It checks the exact confirmed and preceding signatures, validates the
earlier installation and checks that its saved profile exists. It records
the selection without starting a process. The next normal invocation
starts the base and skips the rejected candidate. When using
`MigrationProfiles`, edits made after upgrading remain in the newer profile.
They are not merged into the older schema. Retain both directories until
the user has recovered any needed edits.

The operation refuses a pending trial, an unrelated signed fallback or a
missing previous profile. Older journals lack the predecessor signature
needed for this command. They remain usable for normal launches. A new
confirmed upgrade records the required pair.

## Deployment policy

* Use increasing positive sequence numbers for signed rollout policies.
  The kit keeps two local copies, repairs a missing or unreadable copy and
  reconciles an interrupted write using the highest valid sequence with
  cumulative revocations. Conflicts at one sequence fail the check.
  A sequenced module or installer needs a valid policy before activation.
  Clearing all app storage also clears local replay history.

* A signed mandatory release requires 100% rollout and overrides version skips.
  The host decides how to restrict its UI until installation. OS consent and
  exit vetoes still apply. MSIX, DEB and RPM open the system handler. Their
  installation, privileges and restart behavior are controlled by the OS.
* Supply a short-lived read-only credential callback via accessToken for a
  private GitHub release or same-origin HTTPS feed. Private custom feeds must
  serve files directly. GitHub CDN redirects are followed without credentials.
  Use a nonempty token with visible ASCII characters. The kit strips
  provider and transport error details for authenticated requests.
  Never ship a permanent repository token in a client.
* For [private bucket downloads](MIGRATION.md#private-bucket-downloads),
  use `presign` with a trusted gateway. This works with `UpdateKit` and
  `DesktopFeed`. Keep bucket credentials on your server.
* For rotation ship an additionalPublicKeys list in a trusted host, then switch
  the offline signer, then retire the old key in a subsequent host build.
  Changing the primary key starts a fresh cache. Never accept keys from a feed.
* Attach UpdateDiagnostics from diagnostics.dart to collect a bounded local
  history of phases, byte counters, transfer rates, versions and error types
  via snapshot(). HTTP failures include their status, any UTC retry deadline
  and whether a cooldown prevented a fresh request.
  Call close() at shutdown. No raw error strings, URLs or tokens are retained.
