# Flutter Update Kit

Experimental desktop updater for direct distribution. One Flutter package supports two paths.

* Ship a complete desktop build when changing native dependencies, the engine or compiled application code. On macOS, Sparkle manages the appcast, prompts, differential download, validation, installation and relaunch. Windows launches a verified interactive EXE. Linux replaces a writable AppImage and can start the new process.
* Ship a smaller signed Dart bytecode module for a feature the host exposes. The host can remount it immediately or activate it on next launch. An unconfirmed trial rolls back on the next boot. If both saved copies fail verification, the host uses its embedded UI.

This is a developer preview. The two paths share release selection, while Sparkle has its own signed feed and trust configuration. There is no arbitrary Flutter AOT hot reload. Native plugins and unsupported Dart or Flutter APIs require a full build. Only run modules from publishers you trust. Signatures authenticate the publisher, they do not isolate malicious code or prevent a hang in the interpreter.

## Client

Use Flutter 3.50.3 via FVM. Add this repository as a Git dependency named `flutter_update_kit` and pin a reviewed commit. Use Swift Package Manager for macOS. Import `package:flutter_update_kit/flutter_update_kit.dart` on desktop, `package:flutter_update_kit/eval.dart` for interpreted widgets and `package:flutter_update_kit/macos.dart` for Sparkle.

Create one updater for each app process. Use an app-private support directory and one writer. Keep the same instance until shutdown. Use separate feeds per platform, architecture and channel. Pass a stable, locally generated rollout bucket from 0 through 99 per installation.

```dart
final kit = UpdateKit(
  app: 'demo',
  target: 'macos-arm64',
  channel: 'stable',
  current: '1.0.0',
  abi: 'demo-view-1/evc-1.0.2/flutter_eval-1.0.1',
  storage: supportDirectory,
  publicKey: embeddedPublicKey,
  cohort: installationBucket,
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

Set `"differential": true` when signing an installer to include hashes for aligned 2 MiB blocks. Call `await kit.download(offer, reuseFrom: previousFile)` with a previously downloaded installer or the installed AppImage. Matching blocks are copied locally and contiguous changed blocks are fetched via HTTP ranges. If the server ignores Range, the partial output is reset and the complete file is fetched. The final signed digest is always checked. The Windows seed must be the previous setup executable, not an installed program. Progress measures bytes assembled including reused blocks. Sparkle handles macOS deltas independently.

## macOS

Configure HTTPS `SUFeedURL`, `SUPublicEDKey` from Sparkle and monotonically increasing CFBundleVersion in the host. Use a separate Sparkle signing key. For a sandboxed app enable `SUEnableInstallerLauncherService`, outgoing networking and the two installer Mach exceptions described in [Sparkle sandboxing](https://sparkle-project.org/documentation/sandboxing/). Preserve App Sandbox. Configure `SUEnableAutomaticChecks` explicitly. Disable independent checks when the kit owns scheduling. Call `MacUpdates.start()` on boot, subscribe to `MacUpdates.events` and use `MacUpdates.check(background: true)` for a native background check. The check future signals dispatch only. Sparkle's own channel, rollout and version choices must match what you publish.

Use Developer ID and notarization for distribution. Follow [Sparkle publishing](https://sparkle-project.org/documentation/publishing/) and [delta updates](https://sparkle-project.org/documentation/delta-updates/). Keep the preceding ZIP in the generation directory. With two signed test archives and an appcast, verify locally on the publisher machine with `python3 tool/verify_sparkle.py SDK/bin /secure/path/sparkle.key archives`. This compares reconstructed files and symbolic links. It does not exercise Gatekeeper, installation permissions or relaunch.

## Verification

Run `fvm flutter analyze`, `fvm dart format --output=none --set-exit-if-changed lib bin test` and `fvm flutter test`. Tests use ephemeral keys, isolated storage and a mock HTTPS client. They never replace the running installation. Native end-to-end signing, installation and recovery must be validated on each target before production use.
