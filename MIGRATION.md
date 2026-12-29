# Upgrading to 0.3.0-dev.6

Upgrading from dev.5 requires no changes to your feed or application.
To keep recent downloads during [cache cleanup](#transfer-settings), pass
the same `modifiedBefore` timestamp when measuring and clearing the cache.
The update prompt now forwards progress stream errors to `onError` and
offers a fresh check before proceeding.

When upgrading from dev.4, you can keep your current feed and signing keys.
To opt into [local repair](README.md#whole-application-recovery), prepare
a trusted replacement for the selected installation and require confirmation.
Use [InstallerPreflight](PLATFORMS.md) to check the destination volume.
For [private storage](doc/providers.md#publish-with-private-read-access),
provide separate temporary grants for reading and writing.

See the [release notes](CHANGELOG.md) for the full list. When upgrading
from dev.3, check the new [project settings](doc/project.md) and
[feed compatibility rules](doc/feed-v1.md). Keep `requiredFeatures` empty
for v1 clients. Use matching native
plugins and Dart code from one revision. Build a fresh host before opting
into relocated AOT blocks.

Start with a test channel, two disposable installations and a fresh signing
key. Keep a bundled screen and a recoverable user profile. Run the example's
offline integration test from the root of the kit.

```sh
fvm flutter pub get
(cd example && fvm flutter test)
```

For the interactive demo, copy the repository to a scratch directory and run
`fvm flutter create --platforms=macos,windows,linux --project-name update_kit_example .`
inside the example directory. Keep its existing lib/main.dart and pubspec.yaml.
Run `fvm flutter run -d macos -t lib/offline.dart` or select your desktop. Type into the form, check
for updates, download the signed overlay and apply it. The app changes the
title and the theme without replacing your draft. The demo generates a fixture
key at runtime. Only embed the public key in a real client.

## Start after the first Flutter frame

Import `package:flutter_update_kit/setup.dart`. Choose one owner.
Keep it alive across navigation. Supply your installed version and
storefront, plus a signed `DesktopFeed` on Windows and Linux. A Flutter
version such as `1.2.3+45` stays visible in status. Windows and Linux
compare signed releases using `1.2.3`, so increment the release version
to distribute another installer. Web can compare numeric build suffixes.

```dart
UpdateKitProvider(
  version: installedVersion,
  desktop: desktopFeed,
  country: 'BR',
  labels: UpdatePromptLabels.ptBR,
  beforeApply: saveDraft,
  child: const HomePage(),
)
```

Place the provider inside a Material app. It owns its session and shows
the existing update prompt. Access it below the provider with
`UpdateKitProvider.of(context)`. Keep the desktop configuration stable
across builds. A new configuration replaces the session. An optional
`updates` argument transfers ownership of an existing dedicated session.
Pass it instead of `desktop` for a custom adapter.

For your own UI, call the following from `initState` after initializing the
Flutter binding. Store the returned session and call `updates.dispose()`
at shutdown. Neither API waits for a release server to render the app.

```dart
updates = FlutterUpdateKit.setup(
  version: installedVersion,
  desktop: desktopFeed,
  country: 'BR',
  onChecked: displayOffer,
  onError: showCheckFailure,
);
```

With the default configuration the callbacks apply to the startup check.
A null offer means the app is current. Use `checkOnStart: false` without
an interval for manual checks only.
After explicit approval, pass the displayed object to
`updates.apply(expected: offer)`. For desktop downloads you can use
`updates.stage(expected: offer)` and check again before restart. Never
attach a second automatic prompt or scheduler to the same session.

### Schedule checks and show status

Use `checkInterval: const Duration(hours: 6)` to repeat automatic checks.
The prompt schedules in the foreground and refreshes on resume. Rebuild it
with another interval to change the schedule. Headless setup runs a Dart
timer while the isolate can execute. It cannot wake a suspended process.
Set `updates.setCheckInterval(duration)` on a headless session, or pass
`null` to stop polling. Automatic callbacks also receive periodic results.
Manual requests return their own futures. The headless timer restarts after
a check, stage or apply finishes and respects the driver's retry delay.
Polling never approves a download or restart.

Use `updates.status` as the initial state and subscribe to `updates.statuses`
for changes. A settings page can show the latest attempt and success,
scheduled time and retry deadline in local time. The dates are UTC.
Treat errors as private and use your own localized messages.

```dart
StreamBuilder<PlatformStatus>(
  initialData: updates.status,
  stream: updates.statuses,
  builder: (context, snapshot) {
    final status = snapshot.requireData;
    return Text(status.pendingRestart == true
        ? 'Update ready for review'
        : status.offeredVersion ?? status.currentVersion ?? 'Unknown');
  },
)
```

`fraction` uses assembled bytes. Desktop `bytesPerSecond` measures the
response body rate, excluding bytes reused from disk. A null value is
unknown. Display pending restart only when the session has evidence of
a staged installer or a Play download awaiting completion. Recheck and
get fresh approval before installation. A store handoff alone cannot
establish the installed version.

### Remember check times

Optionally supply the same `history` parameter to either setup path. Use a
separate preference key for each app, installed version, channel and feed. Load the string
with the host's existing preferences API and keep the object stable.

```dart
final history = CheckHistory(
  initial: preferences.getString(historyKey),
  resumeSchedule: true, // Optional, defaults to false.
  save: (value) async {
    await preferences.setString(historyKey, value);
  },
);
```

The bounded record contains a schema number and the last completed
attempt and success timestamps. With `resumeSchedule` enabled on write and
read, it can also remember a no-offer result or a retry deadline up to a day
away. The next automatic check uses the configured interval. Offers require
a fresh check. Display missing timestamps, progress and speed as unknown.
No credentials, error text, offers, timers,
approvals or restart decisions survive through this preference. Missing
or damaged records start empty. Check `history.writeError` after
`await history.flush()` to diagnose persistence failures. Headless
`await updates.close()` also drains writes. Avoid awaiting either operation
from the storage callback itself.

For Windows and Linux use `DesktopFeed.channel` to opt into a signed
channel and `accessToken` for a short-lived bearer credential per request.
Keep the token in the callback. Static feeds reject redirects. GitHub
Releases uses the credential for API requests and drops it for the CDN.
Configure Sparkle channels with `MacUpdates.start` before using the
macOS adapter. Store distribution tracks remain managed by the stores.

## Coordinate multiple desktop processes

Set `exclusiveStorage: true` on `UpdateKit`, `DesktopFeed`, `GitHubDesktopFeed`
or `DesktopConfig.desktop` in every cooperating instance that manages one
installation. Use one canonical, app-private storage directory per
installation. The lock covers the app ID across channels, targets, ABIs and
versions because rollout assignment and caches can be shared. Different
storage directories are independent. Old clients and sessions without this
option still require external coordination.

To share verified chunks across installations of the same app and target,
use the same existing absolute app-private directory for `sharedChunkStorage`
(a Directory on UpdateKit, a path on a desktop feed). Enable exclusive
ownership everywhere. Keep policy, partial downloads and staged installers
per installation. Acquire supervisor, installation and chunk locks in that
order. Release the chunk lock before asking to quit or invoking an installer.
Use `includeSharedChunks: true` only for coordinated cache maintenance.

The first storage operation requests a nonblocking OS file lock. Keep the
owner alive across checks, downloads, cache maintenance, trial confirmation,
save decisions and installer handoff. A competing session gets
`UpdateStorageBusy` before it contacts the feed. Let it remain a normal app
window. Retry with a fresh check once the updater owner has exited. Never
translate contention into permission to install or to discard staged data.

Use a single updater isolate per process. Dart's
[RandomAccessFile.lock](https://api.dart.dev/dart-io/RandomAccessFile/lock.html)
is process scoped on Linux and macOS. A second isolate must forward work to
the owner. Never delete or separately open a live lock file. The empty file
can outlive a crash. The OS releases the lock on process termination. Use
local storage with working file locks and normal private-directory permissions.

If a supervisor launches the host under a launcher lock, the child may take
the storage lock. Release it with `await close()` before waiting on an
independent launcher operation. Do not wait inside an updater callback for
the same session to close. A host veto retains the staged installer. The lock
ends with the updater session and cannot report the state of a detached
installer after the host exits.

The desktop workflow builds `tool/storage_probe.dart` as a standalone CLI.
One process writes a 4,096-byte prefix and exits without cleanup. The
contender must be unable to check, clean shared chunks or read the pending
installer until then. It requests only the remaining 12,288 bytes,
verifies the complete installer and vetoes exit. The independent Windows
and Linux handoff probes check contention immediately before approval.

## Use one desktop project

See [project settings](doc/project.md) for the checkout's optional policy,
short-form release with packaging paths, Windows prerequisites and the
separate macOS Sparkle schema. See [export](doc/exports.md) for first installs.

This schema covers Windows and Linux installers, with
optional AOT planning. Use a trusted local file beside the Flutter
`pubspec.yaml`. Copy the [static Linux example](example/update_kit.linux.yaml)
or the [GitHub Windows example](example/update_kit.windows.yaml) to
`update_kit.yaml` and replace the placeholders, including the public key.
Keep a separate project per target or distribution channel. Use public
source locations only. Never put a credential in a path, repository name
or other configuration field.

The publisher reads the Flutter version including the build suffix from
the adjacent pubspec. Optional `version` must agree exactly. The signed
release drops the build suffix. A prerelease needs a channel other than
`stable`. The target is `windows-x64`, `windows-arm64`, `linux-x64` or
`linux-arm64`. Choose one HTTPS `feed` ending in `/update.json` or a
`github` mapping with `owner`, `repository` and optional `maxPages` (1–10).
The manifest asset is `update.json`. The key is a base64 Ed25519 public key.
Unknown fields and conflicting delivery options fail validation.

From an app with flutter_update_kit 0.3.0-dev.6 as a dependency, create
the assets directory and run the following in a shell with UTF-8 output.

```sh
fvm dart run flutter_update_kit:update_kit runtime-config update_kit.yaml > assets/update_kit.json
```

Declare `assets/update_kit.json` under `flutter.assets` in the app's pubspec
and rebuild. Only bundle the generated JSON. Validate it against independently
known host metadata. The following assumes `rootBundle` from Flutter services
and the imports from `setup.dart`.

```dart
final settings = DesktopConfig.parse(
  await rootBundle.loadString('assets/update_kit.json'),
  app: installedAppId,
  target: installedTarget,
  installedVersion: installedVersion,
);
final updates = FlutterUpdateKit.setup(
  version: settings.version,
  desktop: settings.desktop(
    directory: privateStorage,
    prepareToQuit: saveDraft,
    quit: exitAfterSave,
  ),
);
```

Keep the verification key in the trusted app bundle. Never pass downloaded
settings to this parser. Store authentication and shutdown decisions belong
to host code. Pass a temporary token callback to `settings.desktop` only for
an authenticated source.

### Initialize and diagnose a static project

From the Flutter app root, use `init` for a Windows or Linux project with
a stable version. Supply the public verification key as the last argument.
Generate credentials separately with `keygen` in a protected location and
keep the private output outside the project. The command checks for the
selected Flutter platform folder and creates `update_kit.yaml` once.
Repeated calls leave existing settings untouched. Use `auto` on a matching
Windows or Linux host to infer the target from the running Dart ABI.
For cross builds pass the complete target explicitly.

```sh
fvm dart run flutter_update_kit:update_kit init . example.desktop linux-x64 https://updates.example.invalid/update.json "$PUBLIC_KEY"
fvm dart run flutter_update_kit:update_kit doctor update_kit.yaml --json
```

Doctor checks local inputs by default. It reports configuration and target
problems, missing declared build directories, installers, previous files
or Zstandard tool, output collisions and basic disk space when available.
It does not run the specified tools. Use `check-bundle` separately for compiled
settings and architecture. JSON reports use schema 1 with an `ok` flag
and a `checks` list containing `code`, `severity` and `message`. Exit status
is 0 for a passing report, 1 for a failed check and 64 for incorrect usage.

Only use `--probe` on a trusted static staging configuration. After local
checks pass, it requests the configured HTTPS manifest, verifies the
signature, app, target and channel, and asks for byte zero of the signed
installer and any declared Zstandard sidecar. It rejects redirects and
requires an exact 206 response. It sends no credentials. This tests range
support. Verify the complete artifacts before publication.

### Check the compiled output

After compiling the desktop app, use the output directory and runner basename.
For example, from the Linux project root run

```sh
fvm dart run flutter_update_kit:update_kit check-bundle update_kit.yaml build/linux/x64/release/bundle demo
```

This reads the runner and engine headers using the
[Windows PE format](https://learn.microsoft.com/en-us/windows/win32/debug/pe-format)
or the [ELF header](https://man7.org/linux/man-pages/man5/elf.5.html) and
[ELF machine identifiers](https://gabi.xinuos.com/elf/a-emachine.html).
It also compares all public settings, including the app ID, version, source
and verification key, in `data/flutter_assets/assets/update_kit.json`.
This preflight checks consistency with the embedded asset. It cannot prove
native installer identity or signature trust. Retain the separate package
and signature checks.

### Plan and build

Add a `build` mapping for publishing. File paths are relative to the YAML
file. Use `base` and `next` for the two exported source trees, plus a fresh
`out` path for packaging. `installer` points to the already built installer.
The advanced example shows `autoMapFrom` with a previous installer and
`aotBuild` with two desktop bundles. Remove `aotBuild` for ordinary installer
delivery. Existing JSON inputs remain supported.

```sh
fvm dart run flutter_update_kit:update_kit plan update_kit.yaml
fvm dart run flutter_update_kit:update_kit build update_kit.yaml < protected-seeds
```

The offline builder verifies the first signing seed against the project's
public key. Only AOT builds require a second, independent runner seed on
the next line. Keep both outside the source trees and output. Neither
command uploads the result. Native installer authoring, packaging shortcuts,
store publication and macOS signing use their existing platform tools.

### Keep signed assets immutable on static hosting

Set `build.versionedAssets: true` for `build` or a generated Windows or
Linux `release`. The publisher prefixes staged filenames with the version
and sequence, for example `v2.0.0-20-demo.AppImage`, before hashing and
signing. Increase the sequence for each new release. Update
`autoMapFrom` to point to the previous versioned installer. The feed
retains the name `update.json`. Omit this option to keep existing names.
The signing-only command does not rename input files.

### Fetch an earlier installer on a clean build machine

Use the **new** project's pubspec version, app ID, channel, architecture
and ABI. Pass a previously published manifest with the original installer
beside it. For an explicitly configured public HTTPS feed, replace the
manifest path with `--feed`. This checkout also accepts GitHub projects with
`--feed` and an optional `--github-token-stdin`. See [provider commands](doc/providers.md)
for scoped credentials, GitLab and Gitea discovery and conditional writes.

```sh
fvm dart run flutter_update_kit:update_kit fetch-previous update_kit.yaml \
  site/update.json .installer-cache
```

Read `autoMapFrom` from the JSON output and set it under `build` before
running the release command. The publisher verifies the signed manifest
every time and checks the cached installer against its signed SHA-256
digest. It checks version order and any configured sequence. It refuses
revoked versions, incompatible feeds, changed files and invalid cache hits.
Keep the private cache outside the app bundle and exported files.

On the first publication, omit the lookup and ship a full installer.
A verified module-only release reports `available: false`. A missing or
invalid manifest is an error. This operation retrieves only the previous
installer. AOT comparisons need the original desktop build trees, and the
module planner still needs the source trees.

### Export and promote a verified desktop feed

Use a separate, trusted directory per application, target and channel.
Supply the release manifest and the base64 public key. Publication does
not need the private seed. Add `--dry-run` to preview any operation
without writing to its destination.

```sh
kit() { fvm dart run flutter_update_kit:update_kit "$@"; }
kit publish --provider local release/update.json "$PUBLIC_KEY" export
kit publish --provider static release/update.json "$PUBLIC_KEY" site --dry-run
kit publish --provider static release/update.json "$PUBLIC_KEY" site
kit publish --provider static release/update.json "$PUBLIC_KEY" site --promote
kit publish --provider github release/update.json "$PUBLIC_KEY" owner/repo --dry-run
```

The local export creates a fresh directory with only the verified files.
GitHub retains the existing verified-tag draft workflow. The static
provider writes to a local document root. Stage immutable assets first.
Retry the same command after interruption. Valid existing files are reused
and a collision with different bytes fails. Run `--promote` separately to
check all staged bytes and replace `update.json` last. The new policy
must keep withdrawals, preserve identity, increase the sequence and keep
or increase the version. Repeating the same signed release is safe.

Use a local filesystem supporting file locks and same-volume renames.
Keep the hidden publisher lock and staging directories private. Serve
the resulting files over HTTPS with Range support. Revalidate the feed
on every request and retain old assets for clients still on older feeds.
Remote hosting, cache invalidation and deletion of obsolete files remain
under the publisher's control.

### Verify staged HTTPS files before promotion

**Available in 0.3.0-dev.3.** Run the following from a checkout
of the kit, with absolute paths to the signed manifest and static site.
The server must already serve the site directory at the specified URL.
For a separate document root, sync the immutable assets before verification
and transfer the new manifest last.

```sh
set -e
kit() { fvm dart run bin/update_kit.dart "$@"; }
kit publish --provider static "$MANIFEST" "$PUBLIC_KEY" "$SITE"
kit verify-remote "$MANIFEST" "$PUBLIC_KEY" "$HTTPS_FEED"
kit publish --provider static "$MANIFEST" "$PUBLIC_KEY" "$SITE" --promote
```

Set `HTTPS_FEED` to a direct public URL ending in `/update.json`, such as
`https://updates.example.org/demo/linux-x64/update.json`. Keep path components
to simple release filenames. Credentials, query parameters, fragments and
redirects are rejected. Verification uses the local signed manifest and
leaves the live feed untouched, even on the first release.

For private hosting, 0.3.0-dev.4 also accepts
[`--get-urls-stdin`](doc/providers.md#check-private-gets-before-rollout). Keep
the feed argument free of credentials and provide a separate JSON map of
temporary GET URLs. Verification leaves the remote files untouched.

The command downloads each signed file once, including AOT patches, modules
and compressed sidecars. Budget for the full transfer. It checks HTTP 200,
the exact content length, identity encoding and SHA-256 while streaming.
Each compressed frame is checked against its own signed digest. An extra
one-byte request for each installer and sidecar must return HTTP 206,
the correct Content-Range and the first authenticated byte. Use
`verify-sparkle` for standalone Sparkle archives.

Success prints JSON with `verified`, `version` and `sequence`. A nonzero
exit stops the script before promotion. This is a point-in-time check of
the origin reached by this client. Check CDN propagation, asset cache
headers and revalidation of the new feed independently.

After promotion, repeat `verify-remote` with `--live --json` to compare the
exact signed envelope as well as the assets. The normal staging check leaves
the previous live feed alone. Exit 0 means verified, 1 means a failed check
and 64 indicates usage or an unparseable URL. A stale CDN feed needs
revalidation. Fix a bad digest, missing file or redirect before promotion.
A client may fall back to a verified full installer without range support,
but the publication check still fails until range delivery works.

### Rotate an existing static feed's signing key

**Available in 0.3.0-dev.3.** First distribute a trusted host
that accepts the next public key in `additionalPublicKeys`. A client with
only the old key will reject the replacement feed. Sign the new release
with the new private key, increment the sequence, retain all withdrawals
and use versioned names for changed files. Supply both **public** keys
to the static publisher during the transition.

```sh
set -e
kit() { fvm dart run bin/update_kit.dart "$@"; }
stage() {
  kit publish --provider static "$MANIFEST" "$NEXT_PUBLIC_KEY" "$SITE" \
    --previous-public-key "$OLD_PUBLIC_KEY" "$@"
}
stage --dry-run
stage
kit verify-remote "$MANIFEST" "$NEXT_PUBLIC_KEY" "$HTTPS_FEED"
stage --promote
```

The old key can authenticate only the existing destination manifest, which
must be present. The new manifest always requires the new key. The publisher
rechecks the destination during promotion and accepts an already completed
transition on retry. Omit the flag on subsequent releases. These commands
never modify client trust. Retire the old key in a trusted host update and
[set a minimum sequence](#set-a-minimum-policy-sequence) when changing
cache identity.

### Install from a local directory or removable drive

Copy a verified local export to the destination drive. Pin the expected
identity and public key in the app. With the native engine, choose one
source at a time and retain the same private storage across checks.

```dart
final kit = UpdateKit(
  app: 'example.desktop',
  target: 'linux-x64',
  channel: 'stable',
  current: '1.0.0',
  abi: 'installer-only',
  publicKey: bundledKey,
  offlineDirectory: selectedDirectory,
  storage: privateStorage,
  minimumSequence: 10,
  exclusiveStorage: true,
);
```

Use the normal check, approval, download and handoff sequence. Copy the
installer into private storage with `kit.download(offer)` and save work
before `kit.launchInstaller(expected: offer.release)`. Close the session
after use. Never run the file on removable media directly.

Select the folder containing `update.json`. The offline reader serves
only direct files, including verified differential ranges. It has no
network fallback. A mounted network share still depends on the operating
system's network connection. Use a separate trusted storage directory.
If the drive disappears before staging finishes, reconnect and recheck.
Once staged, the installer can be verified from private storage on restart.
If you enable `recheckInstallers`, leave the media connected through
handoff so the additional policy check can finish.

Offline policy freshness is limited to the latest signed sequence already
observed, the host's minimum sequence and the selected export. Show the
sequence to operators. A disconnected host cannot know of later withdrawals.
An online freshness requirement needs a separate online session.

Read `await kit.policyObservation()` to show the local policy sequence
(`release.sequence`), the UTC time when this installation first saw it
(`firstSeenAt`) and whether it came from an offline directory (`offline`).
Rechecking the same export preserves the timestamp. The local clock and
source flag are advisory and can be unknown on older installations or
after damaged metadata. Never use them as proof of publication time or as
permission to install. The method returns null before a sequenced policy
is available.

### Package a macOS Sparkle release

From a macOS publisher checkout, prepare two Developer ID signed and
notarized .app bundles with the same identifier and Sparkle public key.
Increase `CFBundleVersion`. Configure a signed feed named `appcast.xml`
before building both apps. Use a trusted
[Sparkle SDK](https://sparkle-project.org/documentation/) bin directory,
Apple command line tools and system Python 3.9 or later. The release
directory must be new with an existing parent. Supply one base64
32-byte Ed25519 seed via redirected stdin.

```sh
fvm dart run flutter_update_kit:update_kit release macos /opt/Sparkle/bin \
  before/Demo.app after/Demo.app releases/new https://example.org/downloads/ < sparkle-seed
fvm dart run flutter_update_kit:update_kit verify-sparkle /opt/Sparkle/bin \
  releases/new < sparkle-seed
```

The publisher checks Apple signatures and Gatekeeper acceptance before
archiving, then uses Sparkle to generate a signed feed and delta. It
requires a usable delta for this pair. Both commands verify the signed
feed, archives and delta, match the app's public key to the supplied
seed, reconstruct the updated app and compare it with the full archive.
The standalone verification command does not perform Gatekeeper assessment.
No files are uploaded. Sign and notarize with Apple before packaging.

The SDK receives the key through a temporary file with owner-only access.
The CLI removes its private workspace on return or handled failure.
Use an isolated build machine with ephemeral storage to cover abrupt
termination. Run through Dart with a package configuration so it can
locate the included Python scripts.

### Package a Windows x64 installer

Start with a Windows project as above. Bundle the generated
runtime asset and build a clean Flutter release for Windows x64. Keep
private files, previous releases and output paths outside the bundle.

```yaml
build:
  format: inno
  out: releases/2.0.0
  sequence: 20
  autoMapFrom: releases/1.0.0/demo-setup.exe
```

Omit `autoMapFrom` initially. Use a fresh output directory and a trusted
local [Inno Setup compiler](https://jrsoftware.org/ishelp/topic_compilercmdline.htm)
6.3 or later. From cmd.exe run

```bat
fvm dart run flutter_update_kit:update_kit release windows-x64 update_kit.yaml build\windows\x64\runner\Release demo.exe "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" < protected-seed
```

This writes `demo-setup.exe` and a signed `update.json`. The generated
[per-user installation](https://jrsoftware.org/ishelp/topic_setup_privilegesrequired.htm)
defaults to `%LOCALAPPDATA%\Programs\<app>`. Keep the app ID stable
and distinct per installation. The template copies the bundle recursively.
It leaves obsolete files in place. Use a custom installer for migrations,
prerequisites, shortcuts or managed deployments.

The host defaults to interactive mode. For this template, set
`windowsInstaller: WindowsInstaller.inno` on `DesktopConfig.desktop`
to use [silent installation](https://jrsoftware.org/ishelp/topic_setupcmdline.htm)
after approval. The template relaunches only on the kit's `/RELAUNCH`
switch. Save work and exit promptly. The generated EXE has no Authenticode
signature. If required, produce and sign the installer separately before
supplying it as `build.installer`. Changing the EXE after manifest signing
invalidates its digest.

#### Use NSIS instead

Select `format: nsis` with the same project layout. Supply a trusted
[MakeNSIS 3 compiler](https://nsis.sourceforge.io/Docs/Chapter3.html)
and choose `WindowsInstaller.nsis` in the installed host for approved
updates. Keep the same profile across releases.

```bat
fvm dart run flutter_update_kit:update_kit release windows-x64 update_kit.yaml build\windows\x64\runner\Release demo.exe "C:\Program Files (x86)\NSIS\makensis.exe" < protected-seed
```

This minimal [per-user NSIS template](https://nsis.sourceforge.io/Docs/Chapter4.html)
uses the same default folder and emits `demo-setup.exe`. It uses
per-file compression and starts the new app only on `--force-run`.
It has no uninstaller or registry integration. Keep user documents
outside the program directory. Both EXE templates update files in place.
The AOT supervisor's rollback guarantees do not apply to EXE installation.

### Package a Linux AppImage

The `release` command accepts an existing Flutter Linux release
bundle. Use the static or GitHub project settings above and add this
mapping in place of the source planner inputs.

```yaml
build:
  format: appimage
  out: releases/2.0.0
  sequence: 20
  autoMapFrom: releases/1.0.0/demo.AppImage
```

Omit `autoMapFrom` on the first release. Provide an unused output path, a
square PNG icon and trusted local copies of
[appimagetool](https://github.com/AppImage/appimagetool/tree/1.9.1)
and its [type 2 runtime](https://github.com/AppImage/type2-runtime/tree/20251108).
Verify the tools before use. The publisher passes the runtime explicitly.
The [Linux workflow](.github/probes/appimage.sh) pins both x86-64 downloads
and checks their hashes before use.

Generate the public asset and compile the Flutter application first. Use a
clean, self-contained release bundle with no links or private files. Keep
the output and signing material outside the bundle. For a runner named
`demo`, run

```sh
fvm dart run flutter_update_kit:update_kit release linux-x64 update_kit.yaml \
  build/linux/x64/release/bundle demo icon.png \
  /opt/tools/appimagetool /opt/tools/runtime-x86_64 < protected-seed
```

The publisher checks the project, signer, runner, engine and bundled
settings. It stages an [AppDir](https://docs.appimage.org/reference/appdir.html)
with the original Flutter layout under `usr/bin`, inspects the resulting
[AppImage header](https://github.com/AppImage/AppImageSpec/blob/master/draft.md)
and generates a signed `update.json` with the installer. It commits the
output directory only after success. The signature covers the feed and
installer digest. Embedded GPG signatures and upload are separate steps.
Check native dependencies on the oldest Linux distribution you support.
The tool copies the supplied bundle without discovering additional system libraries.

## Verify upgrades and rollback against the published preview

Run `python3 tool/verify_preview.py` from this checkout. Add `--offline` if
all five previews and their dependencies are already cached. For each hosted
version (`0.3.0-dev.1` through `0.3.0-dev.5`), the probe alternates eight fresh
processes between that version and this checkout. Each run shares its own
disposable store and temporary signing identity. The probe checks
a confirmed module, an unconfirmed trial, offline recovery, a newer signed
feed with a code patch, legacy installer selection and offline withdrawal
after a policy change. It uses fixture payloads and a mock HTTP service.
It never launches the installer or executes downloaded code.

## Platform clients

Use [platform_updates.dart](lib/platform_updates.dart) for Google Play,
the App Store, web or a unified desktop UI. Keep the existing desktop
imports for advanced installer control. Mobile UpdateKit instances require
data overlays. Bytecode and code-only executable updates are desktop
experiments. See [platform configuration](PLATFORMS.md).

## Client

Keep the same UpdateKit identity and ABI to retain the previous cache. The
low-level API remains usable. To schedule through the desktop facade, import
desktop.dart and widgets.dart and use one scheduler per instance.

```dart
final session = await FlutterUpdateKit.initialize(
  kit: kit,
  prepareToQuit: flushAndCheckConsent,
  quit: requestExit,
  autoInstallOnAppQuit: true,
  checkInterval: const Duration(hours: 6),
);
final panel = UpdatePanel(updater: session.updater, activate: applyModule);
```

Pass `allowAutoDownload` to `FlutterUpdateKit.initialize` or `AutoUpdater`
to consult host network or battery policy after verifying the feed.
For example, `allowAutoDownload: (update) async => !await isMetered()`
uses an application-provided network probe. A false decision leaves the
offer available. Calling `updater.downloadUpdate()` explicitly supersedes
a pending decision. Cancelling or disposing the updater prevents a late
approval from initiating transfer. A probe error or timeout stops automatic
download and reports the error to the caller or session error handler.
The host must stop any external work its probe starts.

Pass `maxAutoDownloadBytes` to the same constructors to limit automatic
transfers. The updater estimates larger files after the host allows them.
An over-budget estimate leaves the offer available for manual download.
Zero permits a fully local reconstruction. The limit still applies to
actual range requests and retries if the preview was optimistic.
Sparkle keeps control over network usage, so setting a limit leaves
Sparkle handoff manual. A separate `downloadUpdate()` uses the allowance
you pass as `maxTransferBytes` or no limit if omitted. Concurrent callers
share the first download and its original limit. To review a release on
an otherwise automatic session, use
`await updater.checkForUpdates(manual: true, checkOnly: true)`. The first
caller determines the policy for simultaneous checks. UpdatePanel uses
this option when retrying a check after a transfer limit error so the
next download needs an explicit action.

Call session.onExitRequested() in the application's final cancellable exit
guard. Respect its result. Call session.close() at shutdown. Supply onSparkle
for Sparkle releases. Use session.diagnostics.exportJson() for user-approved
diagnostic reports. It includes no raw exception text, headers or URLs.
A `TransferLimitException` records `transferLimit`, `committedBytes` and
`requestedBytes`. The committed count includes reservations for pending
parallel GETs. When `event.error` is an `UpdateHttpException`, the report includes
`statusCode`, `fromCooldown` and the UTC `retryAt` when available. A local
refusal during a server delay preserves the original status. For example,
two failures with status 503 and `fromCooldown` values false then true
represent one HTTP response. Existing `on HttpException` handlers still
catch these failures. Positive transfer rates appear as `bytesPerSecond`.

UpdatePanel shows the assembled percentage and byte counts while downloading
or paused. The optional speed measures network traffic, so reused data may
advance the bar without any network activity. Supply `progressLabel` to
customize units or use exact counts, e.g. `(e) => '${e.received} / ${e.total} B'`.
The default display truncates to whole binary units and whole percentages.

The panel keeps a failure message visible until the next operation.
The default labels distinguish disk shortages, timeouts, access denial
and a busy update service. Translate them with `translate` or return a
localized message from `failureLabel`. Use typed fields such as
`UpdateSpaceException.availableBytes` and keep exception text, paths and
URLs out of the interface. When every feed origin has a server delay,
the panel disables checking until a retry is allowed. Re-enabling the
button issues no network request.

Put UpdateSurface around the persistent host subtree below the app's state
providers. Pass the original navigator as child, optional screen, theme and
asset bundle. Offstage widgets retain local state and exclude focus while a
replacement is visible. Business logic may continue running in the background.
For each independent asset stream use a distinct ABI and overlays enabled.
Read the validated translation labels with translations(), theme JSON with
theme(), images with the inherited bundle and font families with registerFont().
The ARB helper handles plain labels. The host still owns pluralization.

### Estimate network usage

Call `await installer.estimateTransfer(reuseFrom: previousFile)` on a
verified `Artifact`. The result gives expected body bytes, request count
and whether the downloader would choose differential delivery. Optional
`useZstd: true` models clients with a working decoder and published frames.
No network request is made. The estimate assumes an unchanged seed,
working ranges and no persistent cache or partial file. Fixed maps merge
adjacent misses. FastCDC shares its bounded reuse window and full-transfer
decision with the downloader. Disk checks still use the assembled size.

For a checked module or installer, use
`await kit.estimateDownload(offer, reuseFrom: previousFile)` on the same
client that will download it. This also checks the complete local artifact,
a resumable prefix, cache entries and any usable Zstandard sidecar.
The preview uses the local signed policy and makes no HTTP requests.
It holds the kit until completion and supports `kit.cancel()`. A cache
repair, rejected range or changed local file can increase the actual cost.
Show the full size alongside the estimate on metered connections. Sparkle
manages its own transfer and cannot be estimated with this method.

### Limit a download on a metered network

Pass `maxTransferBytes` to `kit.download` to refuse payload requests that
would exceed the allowance for this call. Zero allows reuse of local data
only. This example refuses a cost increase after a preview.

```dart
final plan = await kit.estimateDownload(offer, reuseFrom: previousFile);
try {
  await kit.download(offer, reuseFrom: previousFile, maxTransferBytes: plan.bytes);
} on TransferLimitException {
  // Offer a fresh check or ask before trying a larger allowance.
}
```

Each parallel GET reserves its entire requested range before dispatch.
A retry still counts bytes already received. A rejected range cannot
trigger a full-file request over budget. Valid paused prefixes are
retained when their remaining GET is refused. A new call gets a new
allowance. This limits planned payload bytes. Network billing may also
include feed metadata, headers, redirects, rejected bodies and transport
overhead. This option applies to module and installer downloads.

### Measure two installer builds offline

Run `fvm dart run tool/compare_installers.dart old.exe new.exe` from the
repository. Supply two files with the same supported desktop extension.
Each run stages the old version in disposable storage and opens the next
client without a reference path. A simulated server reads the actual
ranges requested for the new file. The probe verifies its signed digest
and checks that body bytes and request counts match the prediction.

Compare the two JSON rows, including manifest size. A small source change
can alter every compressed block. Measure finished packages before
choosing fixed blocks or FastCDC. Nothing is installed or uploaded.

For two more measurements, pass the absolute path to your local Zstandard
executable before the filenames.

```sh
fvm dart run tool/compare_installers.dart --zstd /usr/bin/zstd old.deb new.deb
```

The two `fastcdc-zstd` rows measure a client with and without a previous
installer. The probe creates the sidecar in a temporary directory and
checks every frame. Compare `bodyBytes`, `requests` and `manifestBytes`.
`frameBytes` is the part of the response taken from the sidecar.
`sidecarBytes` is the extra publisher storage. `savedBytes` combines local
reuse and compression. The plain installer remains the full fallback.
Publishing the sidecar requires a client with Zstandard support to realize
those savings. The probe reports an error if a frame map cannot fit.

### Choose a range map automatically

Set `"autoMapFrom": "private/previous.exe"` beside `installer` in the
JSON input to `build` or `sign`. Supply a different file from the new
installer. Keep it outside the release directory. This option compares
a complete download, aligned blocks and FastCDC for clients with that
previous file. It leaves existing explicit map settings unchanged when
omitted. Omit `fastCdc` and `aotBuild.previousInstaller` when using
automatic selection.

For `build`, you can combine `autoMapFrom` with an absolute `zstdPath`
to add a fourth candidate, `fastcdc-zstd`. Enable this when the client
also has a trusted Zstandard executable. The publisher compares the same
boundaries with and without compressed frames. The frame descriptors
must fit in the signed manifest, and only the winning strategy's files
are included. The temporary sidecar stays in the private build directory.
The `sign` and `pack` commands reject this combination. The full installer
must remain available to clients without a decoder or the previous file.

The publisher reports `installerMap` and `plans` as JSON on stderr. It
ranks viable choices by estimated body bytes plus signed manifest size
plus 16 KiB per request by default. The request penalty models latency and
is excluded from transferred bytes. The manifest budget applies before
selection and again after adding a code patch. An extra patch can push
the final release over budget, in which case the complete installer is
retained without a map. The optional AOT planner compares the chosen
installer's body bytes against the patch size. Clients with a different
baseline may see different savings.

Set `build.mapRequestCostBytes` alongside `autoMapFrom` to
weight requests differently for this release. The legacy JSON key has
the same name. Zero ranks the client's viable strategies by body and
manifest bytes alone. For a rough latency estimate, multiply expected
throughput in bytes per second by the time in seconds spent waiting on
an additional request. For example, at 2,000,000 bytes/s and 100 ms use
200000. Values from zero to 1073741824 are supported. Use representative
measurements because concurrency, server behavior and device costs vary.

Inspect `requestCostBytes` and each plan's `comparisonCost` on stderr.
This option changes publisher ranking only. Clients still apply their
own range viability rules, budgets and fallback checks. To omit installer
maps entirely, use `build.disableInstallerMap: true` without `autoMapFrom`,
`fastCdc` or `zstdPath`. This leaves independently configured code patches
and installer integrity checks in place.

## Build, inspect and promote

```sh
fvm dart run bin/update_kit.dart plan example/pack.json
fvm dart run bin/update_kit.dart build example/pack.json < ../private.key
fvm dart run bin/update_kit.dart verify build/delivery/update.json "$PUBLIC_KEY"
fvm dart run bin/update_kit.dart bind example/next/view.dart NewsService > news_service.dart
```

Plan follows local Dart imports under the registered module, checks main's
signature and tries bytecode compilation. Keep shared host code outside that
module directory. The planner cannot infer engine compatibility from Dart
files alone. Include all build inputs and pin the toolchain and ABI. Set
restoreAssets to true for an explicit empty overlay when reverting to the
bundled inputs. Use a fresh output directory. Native delivery expects an
already built installer or a separately provisioned Sparkle appcast.

Bind generates an adapter for a top-level main with required positional int,
bool, double or String arguments and a primitive return type. Supply a method
tear-off from your AOT service as fallback. Call bootService with a harmless
sample and an acceptance predicate. After a healthy UI frame confirm the trial.
Subsequent calls run the verified bytecode in disposable isolates. A runtime
fault disables that adapter for the session. There is no mutation of native
class definitions. [Flutter hot reload](https://docs.flutter.dev/tools/hot-reload)
is a debug tool. Changes outside these explicit contracts require a signed
build and restart.

### Multiple methods in one desktop service

Declare public synchronous functions with primitive signatures in one module.
For example, put the following functions in `pricing.dart` in both snapshots.

```dart
int price(int amount) => amount * 2;
bool allowed(int count) => count < 5;
```

Register the two functions in the build configuration with
`"entry": "pricing.dart", "serviceFunctions": ["price", "allowed"]`.
The planner compares names, return types, parameter names and positional
types. Missing functions and incompatible changes require native delivery.
Generate the host adapter once for this contract.

```sh
fvm dart run bin/update_kit.dart bind-service pricing.dart Pricing price allowed > pricing.g.dart
fvm dart format pricing.g.dart
```

Import the generated file and `package:flutter_update_kit/logic.dart` in
the host. Pass existing instance methods as fallbacks.

```dart
final loaded = await kit.bootServices({
  'price': ServiceProbe<int>({'amount': 2}, (n) => n == 4),
  'allowed': ServiceProbe<bool>({'count': 6}, (ok) => !ok),
});
final pricing = Pricing(
  loaded?.value,
  price: localService.price,
  allowed: localService.allowed,
);
final total = await pricing.price(6);
```

Only a successful probe registers a function. Supply one to sixteen
non-sensitive probes. A failing probe rejects the entire candidate and
lets boot retry the previous version. A runtime failure disables the
service's bytecode for the rest of the session. The original service
objects, state and fallback methods stay in the AOT host. Confirm a trial
only after application startup succeeds.

The verify command checks a signed directory offline. Run
`publish update.json "$PUBLIC_KEY" OWNER/REPO --dry-run` for a local JSON
preview of the verified files and upload size. Without `--dry-run`, publish
creates a GitHub draft for an existing tag. Promote signs the
same artifact digests for another channel. Provide channel, version, sequence
and rollout in a JSON file. Keep versions consistent with the native binaries.

```sh
fvm dart run bin/update_kit.dart promote update.json "$PUBLIC_KEY" promotion.json < ../private.key > promoted.json
fvm dart run bin/update_kit.dart gate update.json "$PUBLIC_KEY" health.json < ../private.key > guarded.json
```

Gate reads trusted aggregate data for this exact version. For example, the
following policy pauses distribution when fewer than 100 launches are
reported or failures exceed 1%. The app collects no telemetry.

```json
{"version":"1.2.0","samples":200,"failures":1,"minimumSamples":100,
 "maxFailureBasisPoints":100,"sequence":42,"rollout":50}
```

Use increasing positive sequence numbers for each policy change. Once the
client sees a sequenced feed it rejects older or conflicting policies within
the same installation contract. Keep revoked versions in the signed revoked
array permanently. Rollout zero pauses pending activations. A revoked module
falls back at the next boot. A running process is never remotely killed.
Use mandatoryAfter with an ISO UTC timestamp and full rollout. The host
controls mandatory UI and exit vetoes. Ship a new primary key and local
revokedPublicKeys in a trusted app update when retiring a key. Changing the
primary key changes the cache identity. Plan rotation before retiring signers.

### Set a minimum policy sequence

For a fresh install or primary-key change, embed a known publication
sequence in the trusted host using `minimumSequence` on `UpdateKit`,
`DesktopFeed` or `GitHubDesktopFeed`. For example, a floor of 42 rejects
sequences 0 through 41 even on a manual check with empty local storage.
Keep publishing higher sequences with the cumulative withdrawal list.
The default is zero for compatibility.

The same floor applies to new module trials, installer handoff and
signed AOT delivery through the kit. An older pending module can be
reissued under a newer eligible policy. Confirmed modules remain subject
to the normal signature, recovery and revocation rules. The native AOT
loader maintains its independent sequence journal.

When retiring a primary key, ship the replacement as the new primary.
If all cached policies are signed only by retired keys, that old namespace
cannot authenticate its policy history and refuses further updates.

### Withdraw a release using a signed policy

Start with the latest authenticated manifest for the app, target and
channel. Save a request such as this one in `withdraw.json`.

```json
{
  "app": "demo", "channel": "stable", "target": "linux-x64",
  "version": "1.2.0", "sequence": 43, "versions": ["1.1.0", "1.2.0"]
}
```

```sh
fvm dart run bin/update_kit.dart withdraw update.json "$PUBLIC_KEY" withdraw.json < ../private.key > withdrawn.json
```

The `version` field identifies the source manifest. Use a strictly higher
`sequence` and include at least one new version in `versions`. The command
requires the current feed signer and retains every earlier withdrawal.
Withdrawing the offered version also pauses rollout and removes mandatory
deadlines. The command writes a new signed manifest locally. It works even
if a payload is unavailable. Protect the input file and use a separate
output path. Publish the replacement policy through the normal trusted
feed. The draft publisher still requires intact files.

After a successful `kit.check()`, including one that returns no offer,
`await kit.revokedVersions()` reports the locally authenticated withdrawal
set. Clients must receive the new policy before it takes effect. Boot
revalidates saved modules. For code already staged in a separate AOT or
launcher journal, coordinate recovery through the host's native rollback
controls. The policy cannot uninstall a system package or close a running app.

A transient storage error while verifying a module or reading a policy
copy fails the operation without marking the code unhealthy. Keep the
embedded host available and retry when storage recovers. Once execution
enters the module decoder, exceptions trigger ordinary trial rollback.

## Transfer settings

Enable fastCdc in the installer config for a versioned map inspired by
[FastCDC](https://www.usenix.org/conference/atc16/technical-sessions/presentation/xia).
Chunk sizes range from 256 KiB through 4 MiB. Set cacheBytes to a nonzero
per-app, per-target budget. The cache keeps verified content across releases.
The default parallelism is three and the maximum is eight. The cost model
charges 16 KiB per request. A per-transfer window of up to 4 MiB of
decoded data lets repeated chunks share pending or completed requests.
The estimate accounts for eviction from that window. Progress counts
every assembled occurrence and only counts network bytes once per request.
`received` tracks assembly. `transferred` tracks accepted response body bytes
across attempts for the file, including compressed data discarded before
fallback. It may exceed `total`. Use `received / total` for progress when
`total` is positive. Pause and ready events retain the transfer counters.
A ready file reused entirely from disk reports zero network bytes.
If ranges are unavailable or the estimated cost
is too high, the client uses the complete artifact. Large maps fall back to
the fixed 2 MiB format. Old clients ignore the new map and use the full file.

Cache hits and seed ranges are read and authenticated in workers. The client
checks every hit again on each attempt and validates the complete artifact
before staging. A changed range can be fetched independently. Set a lower
`parallelism` on systems with little free memory.

To measure timer delays during cache reuse, run the following from a checkout.

```sh
fvm dart build cli --target=tool/measure_chunk_latency.dart --output=build/latency
build/latency/bundle/bin/measure_chunk_latency
```

The first pass fills the cache. Each remaining pass stages a fresh signed
release from eight 4 MiB chunks at parallelism four, keeping the simulated
server in memory. A 2 ms timer tracks gaps on the calling isolate. The
reported RSS is a high-water mark for the process, including the fixture.

In one local macOS comparison against `56b135f`, three processes per
implementation produced 12 warm passes each. Median staging time fell
from 484 to 215 ms. The median of each pass's longest timer gap fell
from 79.6 to 3.4 ms. Median process peak RSS was 130.5 and 124.1 MiB
respectively. These figures measure synthetic cache reuse. Measure frame
times and real network traffic separately in the host app.

Use `build/latency/bundle/bin/measure_chunk_latency --small-cache` to
measure cold cache fills instead. Each pass clears the test cache, fetches
a signed 32 MiB artifact with 128 distinct 256 KiB chunks, and verifies
that 16 entries occupy 4 MiB. The client selects the most recent distinct
ranges that fit before writing, avoiding immediate eviction during a fill.

On a local macOS host, four alternating pairs of compiled processes at
`583ab0d` and `abc4d7b` produced 20 cold passes per revision. Median staging
time was 308.1 ms and 240.3 ms respectively, a 22% reduction. In the
original full-cache fixture, 16 warm passes per revision measured 294.2 ms
and 286.1 ms. Each comparison used the same simulated in-memory transport.
Compare the paired results within each run. Absolute times vary by host
load and filesystem.

Before signing, the CLI checks the entire 128 KiB envelope budget,
including base64 overhead and the signature. If necessary it omits the
installer range map and reports the switch to a full download on stderr.
This applies to policy updates such as withdrawals as well. Rollout rules,
revocations, release notes, AOT metadata and the full installer digest
remain intact. A release that still exceeds the limit fails. For equivalent
behavior outside the CLI, inspect `release.signedManifestBytes` and sign
`release.fitForPublication()`. Direct `sign()` keeps its strict limit.

Set `reserveBytes` to leave extra space for user data. The default is zero.
`DesktopFeed` uses the system probe. For low-level `UpdateKit` and
`stageRunnerPatch`, supply `freeBytes` when setting a positive reserve.
Each preflight estimates space on its own volume. Configure both download
and runner staging if the two use separate volumes. Cache writes also
budget for the pending signed descriptor and journal. These are estimates,
so handle filesystem errors if another process consumes space or the
platform installer needs additional working space.

Catch `UpdateSpaceException` before a general `FileSystemException` to
identify a failed estimate. Its `phase` identifies the download, native
handoff, AppImage backup or runner staging. Compare `requiredBytes` with
`availableBytes - reserveBytes`. A resumed download counts only the
missing bytes until the server rejects the resume validator. The diagnostics
report includes the phase and omits the free space reading and paths.

Use the same client for cache maintenance while transfers are idle.

```dart
final cutoff = DateTime.now().subtract(const Duration(days: 7));
final usage = await kit.downloadCacheUsage(modifiedBefore: cutoff);
if (usage.temporaryBytes > 50 * 1024 * 1024) {
  await kit.clearDownloadCache(modifiedBefore: cutoff);
}
```

The optional `modifiedBefore` filter selects files strictly older than the
cutoff. A partial file and its resume validator must both be older. This
keeps recent progress even when the validator was written several days ago.
Omit the filter to include all recognized downloads.

Both calls return file counts and logical byte sizes. They leave installed
modules, fallback versions, staged installers and local policies intact.
Pass `includeSharedChunks: true` to both calls to include the chunk cache
shared by channels and ABIs for this app and target. Coordinate that cleanup
across app processes. The next transfer may need to start over.

To enable optional compression, configure `zstdPath` with an absolute trusted
Zstandard executable on the publisher and on `DesktopFeed` or `UpdateKit`.
Cancellation stops active decoders and skips full-file fallback. Publish the generated .zst
sidecar alongside the original installer. Consecutive missing Zstandard
frames share a range request of at most 4 MiB. A locally available
chunk or a smaller uncompressed range breaks a run. Each frame still
has its signed digest checked before decompression and the decoded
chunk is checked independently. Estimates and transfer limits count
the shared request once. Decoding has a memory limit, size limit and timeout.
A client without the tool can use the original file. Keep the executable
inside a trusted distribution location. The package does not install it.

BucketFeed.s3 builds public AWS regional virtual-hosted URLs. BucketFeed.r2
uses a [Cloudflare R2 custom domain](https://developers.cloudflare.com/r2/buckets/public-buckets/).
Upload versioned assets first and the manifest last. Supply public HTTPS
mirror directories via mirrors. Only retry transient failures before consuming
bytes. Authenticated requests stay on their configured provider. Use a
trusted gateway for private bucket credentials.

### Private bucket downloads

Use `BucketFeed.s3` for the regional S3 URL or `BucketFeed.r2Api` for
the standard R2 S3 API endpoint. Use the unsigned URL as `UpdateKit.feed`
or `DesktopFeed.url`. Configure a callback on the same client.

```dart
final feed = BucketFeed.r2Api(
  accountId: accountId,
  bucket: 'app-releases',
  object: 'stable/linux-x64.json',
);

Future<Uri> presign(Uri object, Map<String, String> headers) =>
    gateway.authorizeGet(object: object, headers: headers);
```

Implement `gateway.authorizeGet` on your own authenticated service. Validate
access to the specific bucket, prefix and object for the caller. Issue a
short-lived GET URL with the provider SDK. Preserve the origin and object
path and add the signature in the query. Forward the exact requested
`Range` and `If-Range` values if the provider signs those headers. The kit
calls the gateway for each request, including the manifest, concurrent
ranges, retries and resumed transfers. It rejects redirects and combining
this option with mirrors, GitHub or bearer authentication.

Treat the temporary URL as a credential. Avoid logging it in your gateway
and HTTP client. Keep the manifest signing key separate. The client still
verifies each signed release and artifact. See the
[AWS S3 guide](https://docs.aws.amazon.com/AmazonS3/latest/userguide/using-presigned-url.html)
and [R2 API domain requirements](https://developers.cloudflare.com/r2/api/s3/presigned-urls/).
The local tests use simulated gateways and responses.

## Launch and recovery

```sh
fvm dart build cli --target=bin/launch.dart
```

Ship the whole CLI bundle. Provide an absolute path to a trusted local JSON
file as its single argument. The launcher owns both immutable installations
and the journal. Protect this file just like the launcher. Do not fetch it
from a feed. The following is a Linux layout.

```json
{
  "app":"demo", "entry":"demo", "publicKey":"BASE64_PUBLIC_KEY",
  "journal":"/opt/demo-state/activation.json", "failureLimit":1,
  "base":{"directory":"/opt/demo/A","version":"1.0.0","signature":"BASE_SIGNATURE"},
  "candidate":{"directory":"/opt/demo/B","version":"1.0.1","signature":"NEW_SIGNATURE"}
}
```

Use the seal command from the README after signing and packaging. On macOS
use a bundle root and Contents/MacOS/NAME. Code signature and Gatekeeper
checks must pass. Windows requires the certificate thumbprint in certificate.
Linux uses the kit's signed inventory. Use freeBytes: availableBytes and an
installerTrust callback on UpdateKit for preflight checks in installer mode.
Keep system package approval with the OS.

If neither version starts, keep the recovery tool outside both
installations. With the app closed, call
`await supervisor.inspectInstallations(base, candidate)` or run
`launch --check-installations trusted-local-config.json`. The command
takes the launcher lock and inspects both installations even if the
journal is corrupt. Exit zero means the report was produced. Check the
JSON fields before deciding how to help the user.

* `base` and `candidate` are independently `verified`, `missing`,
  `invalid` or `unavailable`. Retry temporary read failures. A verified
  inventory does not guarantee the program can start.
* `selected` is `initial`, `base`, `candidate`, `other` or `unreadable`.
  For `other`, locate the configuration for the recorded installation.
* `interruptedTrial` and `candidateRejected` are separate from integrity.
  Both are null if the journal could not be read.

The inspection does not run either app, consume a trial, erase profiles
or rewrite the journal. Keep the journal and application data when
repairing binaries. A subsequent launch repeats its own checks.

To isolate migrations add profiles pointing to a separate private directory.
The CLI checks available disk space for the logical size of the snapshot.
Set `profileReserveBytes` to leave extra space for schema changes. Hosts
using `MigrationProfiles` directly can pass `freeBytes: availableBytes`
and `reserveBytes`. If the filesystem cannot supply a copy, the launcher
reopens the verified base without recording a failed trial and retries
the copy on a later launch. A transient filesystem exception while
checking an installation raises `RecoveryRequired` without marking that
build unhealthy. Close conflicting file handles and retry. A missing file
or an invalid signed inventory still triggers normal recovery. If the
trial journal cannot be committed, the launcher tries to remove only the
new copy that no child has opened.

With the app closed, call `await supervisor.previewProfileCopy()` to
estimate a fresh copy of the selected profile under the launcher lock.
Supply a free-space probe. The compiled launcher provides the same check
via `launch --check-profile trusted-local-config.json` when `profiles` is
configured. Read `requiredBytes`, `availableBytes`, `reserveBytes` and
`fits` from its JSON response. Exit zero means the estimate succeeded,
including when `fits` is false. The preview
reads the entire profile tree even on a full volume. It neither creates a
snapshot nor changes the journal. It does not check the executable or
account for filesystem overhead. The actual trial rechecks available space.

Use `await supervisor.listProfiles()` or
`launch --list-profiles trusted-local-config.json` with the app closed to
review local copies under the same lock. Each JSON row gives the directory
`name`, its `role` and logical file size in `bytes`. The launcher checks
the journal and walks only `original` and its reserved `trial-*` directories.
It reads file sizes without opening profile contents. Missing selected
directories, symbolic links inside profiles or an interrupted trial block
the report. Roles reflect the current journal, without verifying executables.

* `active` holds the selected data.
* `previous` is the recorded predecessor's data.
* `retained` covers all other copies, including incomplete migrations and
  edits made after an upgrade. Preserve them until you reconcile those edits.

The command never switches profiles or deletes files. Use `--check-rollback`
to verify a rollback target separately.

Create its original subdirectory with the quiescent pre-upgrade data. The
child must use UPDATE_PROFILE for every migrated store and call reportHealthy()
after restoring state. The launcher copies files into a fresh profile and
switches the reference in the journal after probation. Retain old copies
until you can safely reconcile or remove them. Only the selected profile
is isolated. Files outside it, OS services and external databases require
their own migration strategy. The launcher cannot merge subsequent user
edits back into an old database format.

A clean exit or survival through the default ten-second probation accepts a
trial. A nonzero exit during probation fails it. A failed or interrupted trial
keeps its previous profile. Exit code 78 requests host recovery. Surface
repair instructions, retain both slots and never start an unverified bundle.
This is a separate launcher deployment. Installing the Flutter dependency
alone does not turn a Sparkle installation into an A/B installation.
