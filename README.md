# Flutter Update Kit

Experimental desktop updater for direct distribution. One Flutter package supports two paths.

* Ship a complete desktop build when changing native dependencies, the engine or compiled application code. On macOS, Sparkle manages the appcast, prompts, differential download, validation, installation and relaunch. Windows launches a verified EXE with interactive, Inno Setup and NSIS profiles. Linux replaces a writable AppImage and can start the new process.
* Ship a smaller signed Dart bytecode module for a feature the host exposes. The host can remount it immediately or activate it on next launch. An unconfirmed trial rolls back on the next boot. If both saved copies fail verification, the host uses its embedded UI.

This is a developer preview. The two paths share release selection, while Sparkle has its own signed feed and trust configuration. There is no arbitrary Flutter AOT hot reload. Native plugins and unsupported Dart or Flutter APIs require a full build. Only run modules from publishers you trust. Signatures authenticate the publisher, they do not isolate malicious code or prevent a hang in the interpreter.

## Client

Use Flutter 3.50.3 via FVM. Add this repository as a Git dependency named `flutter_update_kit` and pin a reviewed commit. Use Swift Package Manager for macOS. Import `package:flutter_update_kit/flutter_update_kit.dart` on desktop, `package:flutter_update_kit/eval.dart` for interpreted widgets and `package:flutter_update_kit/macos.dart` for Sparkle.

Create one updater for each app process. Use an app-private support directory and one writer. Keep the same instance until shutdown. Use separate feeds per platform, architecture and channel. The kit persists a random bucket from 0 through 99 per installation. Pass an explicit cohort only to override that assignment.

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

Use `kit.events` for progress and status. The available and ready events include the signed offer in `event.update`. Use `kit.schedule(autoDownload: true)` for an immediate check and six-hour polling, `stop()` to stop polling, `cancel()` to abort a transfer, `skip(version)` to suppress one automatic offer and `dispose()` on shutdown. A manual check still respects compatibility, rollout and version rules. Network failures leave confirmed modules usable. Keep an embedded fallback for the first boot and any unusable cache.

For Windows and Linux, check `await kit.pendingInstaller()` on launch or after download. Obtain consent, persist app state and call `await kit.launchInstaller()`. Exit the old app only after successful handoff. Windows relies on the EXE's own signing, user interaction, process coordination and relaunch policy. Linux requires an APPIMAGE environment path to a writable regular .AppImage file. The Linux adapter restores the old file if spawning fails. It cannot detect a crash after successful spawning. No package-manager integration or privilege escalation is included.

### Desktop app lifecycle

For a public GitHub repository replace the `feed` argument with `github: GitHubReleases(owner: 'OWNER', repository: 'REPO', manifest: 'stable-windows-x64.json')`. The [GitHub provider](https://docs.github.com/en/rest/releases/releases#list-releases) scans the latest 30 entries, ignores drafts and incomplete assets, and selects the highest eligible SemVer tag. Use v-prefixed or plain SemVer tags, separate asset names per channel and version-matched signed manifests. Stable excludes prereleases. The download stays pinned to that tag even if another release is published during the check. There is no built-in private repository token management.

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

await updater.checkForUpdates();
// After a signed desktop installer is ready and the user requests restart
await updater.quitAndInstall();
```

- Concurrent calls to `checkForUpdates`, `downloadUpdate` and `quitAndInstall` share the in-flight operation. If automatic downloads are disabled, call `downloadUpdate()` after the user accepts. `kit.schedule` is a separate low-level timer. Use only one scheduler.
- Windows and Linux apps can call `onExitRequested()` from their final exit guard after all other vetoes. Return its boolean as the exit decision. It never requests a second quit. A veto leaves the artifact staged. All handlers should be idempotent. macOS installation runs through Sparkle below. A module uses `boot`, `confirm` or `reject` instead of an installer.
- Windows defaults to interactive installation. Select `WindowsInstaller.inno` for an Inno Setup package that explicitly supports the custom `/RELAUNCH` flag (see `tool/probe.iss`), or `WindowsInstaller.nsis` for a compatible NSIS package (`tool/probe.nsi`). Only choose an unattended mode with prior user consent. The test installers run per-user. The host chooses this profile, never a field from the feed. Administrative installs, Windows publisher identity checks and MSIX are outside this adapter.
- The client retries transient failures twice by default. Configure `retries` from 0 to 5. Interrupted transfers with strong ETags or Last-Modified dates resume with Range and If-Range, including across process restarts. Invalid range responses trigger a fresh download. Cancellation discards partial data. Integrity failures never activate a payload. Progress exposes assembled `received`, expected `total`, network `transferred` and average `bytesPerSecond`. Block indexing and hashing of large files run on worker isolates.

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

## macOS

Configure HTTPS `SUFeedURL`, `SUPublicEDKey` from Sparkle and monotonically increasing CFBundleVersion in the host. Use a separate Sparkle signing key. For a sandboxed app enable `SUEnableInstallerLauncherService`, outgoing networking and the two installer Mach exceptions described in [Sparkle sandboxing](https://sparkle-project.org/documentation/sandboxing/). Preserve App Sandbox. Configure `SUEnableAutomaticChecks` explicitly. Disable independent checks when the kit owns scheduling. Call `MacUpdates.start()` on boot, subscribe to `MacUpdates.events` and use `MacUpdates.check(background: true)` for a native background check. The check future signals dispatch only. Sparkle's own channel, rollout and version choices must match what you publish.

Start with `await MacUpdates.start(channel: 'beta', manageRelaunch: true)` to receive beta releases in addition to the default channel and control immediate relaunch. The stable choice requests only untagged items. `MacUpdates.probe()` requests metadata only. `MacUpdates.status()` exposes check availability, automatic preferences and the ready build. `MacUpdates.configure(checks: ..., downloads: ...)` persists changes and belongs in user preference handlers.

For automatic downloads with host-owned scheduling set `SUAllowsAutomaticUpdates` explicitly and respect the user's automatic installation preference. In managed mode Sparkle holds the current cycle when it schedules installation on quit. Listen for `readyOnQuit`, then call `MacUpdates.quitAndInstall(build: event['build']!, flush: saveSession)` on user confirmation. The plugin verifies the native build again after saving. A normal exit still lets Sparkle install. Keep monitoring `aborted`, `cancelled`, `installing` and `relaunching`.

Use [signed feeds](https://sparkle-project.org/documentation/customization/) with `SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction` and `SURequireFeedBundleIdentifier`. The disposable pilot alone enables `FlutterUpdateKitLocalTesting` with these three flags and `SUSignedFeedFailureExpirationInterval` equal to zero for its loopback server. Never ship the local testing flag.

Use Developer ID and notarization for distribution. Follow [Sparkle publishing](https://sparkle-project.org/documentation/publishing/) and [delta updates](https://sparkle-project.org/documentation/delta-updates/). Keep the preceding ZIP in the generation directory. With two signed test archives and an appcast, verify locally on the publisher machine with `python3 tool/verify_sparkle.py SDK/bin /secure/path/sparkle.key archives`. This compares reconstructed files and symbolic links. It does not exercise Gatekeeper, installation permissions or relaunch.

## Verification

Run `fvm flutter analyze`, `fvm dart format --output=none --set-exit-if-changed lib bin test` and `fvm flutter test`. Tests use ephemeral keys, isolated storage and a mock HTTPS client. They never replace the running installation. Windows CI builds and runs small per-user Inno Setup and NSIS fixtures. Linux CI replaces a disposable executable at the AppImage path. These tests do not install the real host application. Verify platform signing and installer permissions on distribution builds before rollout.
