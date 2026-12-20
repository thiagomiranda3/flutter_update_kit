# Platform setup and testing

Use the pinned SDK with FVM. From a scratch checkout, run the following
in the example directory. Generate only the platforms needed on your host.

```sh
fvm flutter create --platforms=android,ios,web,macos,linux,windows --project-name update_kit_example .
fvm flutter run -d chrome
```

The default demo simulates consent without contacting a store. Add
`--dart-define=LIVE_UPDATES=true` to select the installed platform's backend.
Always pass the version being built in `--dart-define=APP_VERSION=1.0.0+1`.
The platform-specific checks below need a real, configured host. Use
`PlatformUpdates.check()` for manual checks. Call `apply()` from a user
action, and dispose the session at shutdown. Pass the exact object seen by
the user as `expected` when saving or asking for confirmation asynchronously.
If a newer check supersedes that object, present the current offer again.
The built-in prompt handles this automatically. Concurrent checks share
one request. Concurrent actions must match, including the `immediate`
choice. A conflicting request fails without changing the running action.

Use `await updates.close()` before reusing local storage. It disposes the
adapter and waits for the active check, download or handoff to settle.
Continue handling errors on the original request. A native installer or
store can keep running after handoff. Inside a driver or host callback use
`updates.dispose()` so the callback can return and shutdown can finish.

Browser and App Store metadata requests have a 15-second total deadline and a 1 MiB size limit.
Disposing the session aborts an outstanding lookup. For HTTP 429 and 503,
the web and iOS adapters honor valid `Retry-After` headers for up to a day.
They use the server's `Date` when available to handle clock differences.
The delay applies to the origin, including new cache-busting queries. Check
`updates.nextCheckDelay()` before scheduling your own request. A second
check during the delay returns an error without contacting the server.
A late reply from a cancelled lookup cannot impose a delay.

## Foreground checks

A store handoff starts only while the app is active. Leaving the foreground
during an approved iOS metadata refresh aborts that lookup. During a
pending native Play lookup or StoreKit product load, the client withdraws
that specific request. A quick resume does not revive it. Check again and
ask for a fresh action. Once Play or StoreKit has taken over, the store
controls completion. Android also checks whether the approved Play flow
is a fresh installation or the continuation of an interrupted one. If
that changes during the native lookup, refresh the offer before asking
again, even when the version code stays the same.

`UpdatePrompt` checks on mount, resume and relevant store events. Pass
`checkInterval: const Duration(hours: 6)` for recurring foreground checks.
The interval starts after the previous operation finishes. Pausing the app,
saving work and applying an update suspend the timer. Removing the prompt
cancels it. Dismissing an optional version continues to hide that version
when the next check runs. With an idle optional prompt, Android Back and
the Escape key defer the displayed build just like **Later**. The host
route stays open. Required updates and a pending save cannot be dismissed
this way. After deferral, navigation belongs to the host again.

For signed desktop installers, `PlatformOffer.mandatoryAfter` carries
the deadline. Even after **Later**, the foreground prompt checks again
at that point, subject to server cooldowns. This one-time refresh also
works with periodic checks disabled. Only a fresh required offer blocks
dismissal. A withdrawn release stays hidden. A failed refresh keeps
the previous decision until another successful check. Nothing installs
automatically when the deadline passes.

## Prompt localization and download state

Pass `labels: UpdatePromptLabels.ptBR` to `UpdatePrompt` for Brazilian
Portuguese or supply your own `UpdatePromptLabels` from the host locale.
Release notes stay in the language returned by the store or feed. A
visible Play download shows a progress bar when the store provides byte
counts and an indeterminate indicator otherwise. A failed refresh offers
a new check, including when updating is required. If the service has
requested a delay, the disabled action reads **Try again later** or
**Tente novamente mais tarde**. The retry action returns when the delay
expires. The prompt rechecks any extension on resume. Expiration alone
never grants consent or begins installation. The user still chooses
whether to restart after the download completes.

## Sparkle builds and release notes

`MacUpdates.probeMetadata()` returns the answer from its own information
cycle without starting an interactive download. The response phase is
`available`, `current` or a failure such as `aborted`. The native adapter
rejects overlapping probes and background checks while Sparkle is busy.
`PlatformUpdates` uses this direct answer and falls back to the event
stream on older native plugins. The original `MacUpdates.probe()` still
acknowledges dispatch immediately. The current plugin reports a single
`current` event for a no-update cycle, even if Sparkle calls both its
no-update and abort delegates. Other abort errors still reach subscribers.

On macOS the prompt shows the marketing version and the Sparkle build when
they differ. Deferring a release applies to that pair. A later build can
therefore reappear under the same marketing version. `PlatformOffer.critical`
reports Sparkle's classification. To make critical offers persistent, pass
`require: (offer) => offer.critical` to `UpdatePrompt`. Sparkle retains
the native installation and consent flow.

A local sandboxed Getman dev pilot (`96a01116`, kit `05f7e20`) verified
that a direct probe on build 203 reported version 1.13.1, build 204,
without fetching an installer. The app's background check then fetched
only the 1,244,982-byte delta. The full ZIP measured 44,785,726 bytes.
A normal exit installed 204. A later explicit launch read the edited tab
and the direct probe returned `current` despite Sparkle also reporting a
no-update error event. The pilot used ad hoc signing and a loopback feed.

A second sandbox run on the same Getman revision with kit `0e5d460`
used managed relaunch. The native bridge rejected two install attempts
for build 204, one with a stale installation ID and one with the wrong
channel. The matching ID and channel allowed the host to save its edit
and immediately relaunch into 204. The new process restored the edit.
Only the delta was requested.

With kit `3a11069`, the normal-quit pilot then performed two consecutive
information checks after reopening build 204. Each direct reply and each
stream event reported `current`. No extra abort event reached Getman.

Only embedded `plain-text` release notes up to 16 KiB are included in the
Flutter prompt. Sparkle handles external notes and HTML in its own UI.
Disposing a session stops Dart from waiting on its probe. It leaves the
shared native updater and automatic update preferences intact.

## Download now and restart later

Enable `UpdatePrompt(separateDownload: true, ...)` for Windows and Linux
desktop feeds. The first action downloads and verifies the installer while
the app stays open. The prompt then checks the feed again and offers a
separate **Restart** action. The save hook runs only for that action.
Optional updates also offer **Later**. Other platforms retain their usual
store or browser controls.

For a custom interface, inspect `updates.supportsStaging` and pass the
exact offer the user approved to `updates.stage(expected: offer)`.
This action never launches the installer. A successful transfer clears
the previous offer. Call `updates.check()` before displaying a restart
button, either immediately or after reopening the app. Only an offer
whose phase is `ready` is already staged. Call `apply(expected: ready)`
on the next user action. Staging and installation cannot share approval
or run concurrently.

## Desktop progress and cancellation

For Windows and Linux, the prompt shows assembled installer bytes and lets
the user cancel while the transfer is active. This also works when the
offer is mandatory. Cancelling leaves that offer visible and prevents
handoff. Once shutdown preparation starts, cancellation is unavailable.
A host with custom UI can check `updates.canCancelDownload`, call
`updates.cancelDownload()` and observe a false result from the pending
`apply`. Listen to `updates.progress` for `downloading` and `staged`.
Staging confirms the download. The application can still veto shutdown.

When a normal installer transfer has a strong ETag or HTTP date and
partial data on disk, the prompt offers **Pause download** and **Resume
download**. Custom hosts can call `updates.pauseDownload()` while
`updates.canPauseDownload` is true. Wait for `apply` to return false,
request fresh approval, then call `apply(expected: offer)` again. The
default desktop driver checks the signed feed again and refuses a changed
offer. The server may require a full transfer. Resuming after an app restart
requires a new check. A matching partial file and validator restore the
resume action. Stored bytes remain untrusted until verification finishes.
For a complete staged installer, the same check compares the signed
release and verifies the file. A match produces `offer.phase == 'ready'`
and a restart action. The low-level check keeps the `available` event
and marks `update.installerReady`. A changed descriptor or damaged file
returns to download approval. Restart still requires saving, verifying
the staged installer and passing the configured handoff checks.

Play, StoreKit, Sparkle and browser reloads retain
their own controls.

For a public HTTPS feed, pass these options directly to `DesktopFeed`.
Use the host's own previous installer or AppImage path. Never take local
paths from release metadata.

```dart
previousInstaller: previousInstaller.absolute.path,
cacheBytes: 64 * 1024 * 1024,
mirrors: [Uri.https('cdn.example.org', '/desktop/stable/')],
```

Publish signed block maps or FastCDC chunks for reuse. The optional disk
cache holds FastCDC chunks across installed versions. Its default budget
is zero. Mirror directories must serve the same signed files by basename.
Only temporary transport failures use mirrors. An invalid signature stops
the check. The live example accepts `PREVIOUS_INSTALLER` and
`UPDATE_CACHE_BYTES` as additional Dart defines.

For automatic setup file reuse set `reusePreviousInstaller: true` on
`DesktopFeed` or `GitHubDesktopFeed`. The example uses
`--dart-define=REUSE_PREVIOUS_INSTALLER=true`. Enable it in both versions
and keep the same private storage directory. Each staged release adds a
128-byte reference to the existing installer. This makes no second copy.
The kit checks the previous signature, app, channel, target and running
version before considering any blocks. Discarding that installer or
retiring its signing key prevents reuse. An explicit `previousInstaller`
overrides lookup. The final download still requires verification and
the complete amount of staging space.

Enable `previewDownload: true` to include `estimatedDownloadBytes` on
a desktop offer before approval. The estimate may be zero for a fully
reusable file. Null means no preview. `totalBytes` reports the full size
and `downloadedBytes` reports the resumable prefix or verified complete
file. `UpdatePrompt` shows the expected download and full size next to the
release notes. After a pause, cancellation or veto, it checks again before
showing another estimate. Customize the message with
`UpdatePromptLabels.downloadSize`, whose arguments are byte counts.
The check can take longer because it reads any previous installer
on a worker. The live example accepts `--dart-define=PREVIEW_DOWNLOAD=true`.

To require fresh consent when the amount changes, set
`confirmLargerDownload: true` on either desktop feed. This includes the
preview. Each approval limits planned payload bytes to the displayed
estimate, including concurrent requests and retries. This excludes feed
requests, headers and unsolicited bytes from a server ignoring ranges.

If an attempted differential transfer would exceed its estimate,
`apply` returns false and clears `available`. Call `check` again and
display the current offer before another `apply(expected: offer)`.
For the same version and installer digest, the session offers a plain
transfer with `requiresFullDownload` when there is no saved prefix.
`UpdatePrompt` refreshes automatically and shows **Download full installer**.
The user can decline. An attempt already approved for the entire file
reports a transfer limit error if retrying would exceed that allowance.
The live example accepts `--dart-define=CONFIRM_LARGER_DOWNLOAD=true`.

### GitHub Releases and authenticated feeds

Use `GitHubDesktopFeed` with `PlatformUpdates` to select a release by tag on
Windows or Linux. Provide a platform-specific signed JSON asset and a
different application support directory for each app. Omit `accessToken`
for public repositories.

```dart
final desktop = GitHubDesktopFeed(
  source: GitHubReleases(
    owner: 'OWNER',
    repository: 'REPOSITORY',
    manifest: 'stable-windows-x64.json',
    maxPages: 3,
  ),
  app: 'my-app',
  target: 'windows-x64',
  directory: supportDirectory.path,
  publicKey: embeddedPublicKey,
  accessToken: obtainShortLivedReadToken,
  prepareToQuit: saveWork,
  quit: quitApp,
);
final updates = PlatformUpdates(version: installedVersion, desktop: desktop);
```

For a signer transition, include the replacement verification key in
`additionalPublicKeys` before changing signers. Once the switch is complete,
ship the new primary and list the old key in `revokedPublicKeys`. A
`minimumSequence` from the trusted host [protects first use after
rotation](MIGRATION.md#set-a-minimum-policy-sequence). These options
apply to both desktop sources. Keep key selection in the trusted host.

The kit calls the credential provider separately for each GitHub API
request. It strips credentials on CDN redirects. A custom `DesktopFeed`
can also take `accessToken` if its HTTPS origin serves files directly.
Keep permanent credentials off devices and use only one authentication
mechanism. Bearer credentials cannot be combined with mirrors or presigning.

For a custom HTTP client, create an `UpdateKit` for installers and dedicate
it to one session. Supply your own free space and trust callbacks for this
custom configuration.

```dart
final updates = PlatformUpdates.withDriver(
  InstallerDriver(
    AutoUpdater(
      kit,
      autoDownload: false,
      prepareToQuit: saveWork,
      quit: quitApp,
    ),
    reuseFrom: previousInstaller,
  ),
);
```

Import `desktop.dart`, `flutter_update_kit.dart` and `platform_updates.dart`
from this package on desktop. Keep automatic installation on quit disabled
for this adapter. The session owns and disposes the kit.

## Android

The plugin uses the Kotlin Android library template for Flutter 3.50,
minimum API 24 and Play In-App Updates 2.1.0. Configure the package ID,
signing key and Play test track for the host app. Use two releases with
increasing version codes and a test account eligible for the higher one.
Follow [Google's internal app sharing procedure](https://developer.android.com/guide/playcore/in-app-updates/test).

```dart
final offer = await updates.check();
if (offer != null && await userAccepts(offer)) {
  await updates.apply(
    expected: offer,
    immediate: offer.resume || offer.priority >= 5 && offer.immediate,
  );
}
```

Use `offer.stalenessDays` for optional policy based on the age reported
by [Google Play](https://developer.android.com/guide/playcore/in-app-updates/kotlin-java#check-staleness).
A missing age is unknown. On resume the adapter includes a download
snapshot for [Play downloads](https://developer.android.com/reference/com/google/android/play/core/appupdate/AppUpdateInfo).
The prompt can show `offer.downloadFraction` before the next progress event.
It keeps the resume action available for interrupted immediate flows.

If Play allows neither start mode, a new update produces no offer until a
later check finds it eligible. Active transfers, interrupted immediate
flows and downloaded updates remain visible. When a dismissed download
becomes ready in the background, the next foreground check offers restart
even if the app missed the ready event. Users can defer restart separately.

The flexible flow allows use during download. Listen to `updates.progress`
and recheck on a ready event or on resume. Apply a ready offer after the
user approves restart. Interrupted immediate flows have `resume == true`.
Starting or completing an update reserves one native request while Play
refreshes its metadata. Each native lookup has a 30-second deadline.
A timeout releases the request for retry. A late result cannot open Play.
The deadline ends before a Play dialog opens or installation begins.
Disposing the session during that lookup withdraws
the request. Rotating before dispatch requires a fresh check. After
dispatch, rotation retains the pending result and Play controls the flow.
The plugin uses the [Play task API](https://developer.android.com/reference/com/google/android/play/core/appupdate/AppUpdateManager#startUpdateFlow(com.google.android.play.core.appupdate.AppUpdateInfo,android.app.Activity,com.google.android.play.core.appupdate.AppUpdateOptions))
to match each reply to its originating request. A result from a detached
activity cannot complete a subsequent request. No activity result code
needs to be reserved by the host.
Observe cancellation, unavailable modes, configuration changes and a
failed transfer. A sideloaded build may have no Play entitlement. Android
versions are Play version codes. Never infer a marketing version from them.

## iPhone and iPad

Use iOS 15 or later with Swift Package Manager or CocoaPods. Use the bundle
ID of an app listed in the desired country. Pass a two-letter country code
to the session. The default is US. The sample selects BR unless overridden
with `--dart-define=COUNTRY=US`. Lookup compares the installed short version
to the App Store listing, not TestFlight build numbers. Missing products
and network failures are reported as errors. The matching numeric product
ID opens StoreKit. When the listing supplies `minimumOsVersion`, the
Swift plugin reports the numeric [system version](https://developer.apple.com/documentation/foundation/operatingsystemversion)
and the adapter skips releases requiring a newer OS. Older native plugins
without that field retain the marketing version check. The adapter looks
up the listing again on approval and rechecks compatibility.
A change in product ID, marketing version or displayed release notes
requires a fresh check and new approval. An ambiguous listing or malformed
product metadata fails the check, even when the version looks current. The native adapter loads the
[StoreKit sheet](https://developer.apple.com/documentation/storekit/skstoreproductviewcontroller)
for up to 30 seconds. An explicit load failure can open the App Store URL
while the original controller, window and scene are still active. Timing out reports an error.
Scene deactivation or disposal during loading cancels the request and
returns false. A late load callback cannot present the sheet or open a link.
After handoff, UIKit has a separate 30 seconds to acknowledge presentation
or opening the URL. A timeout means the outcome is uncertain. Recheck on
the next user action. A visible sheet remains under user control.

Verify with a listed app in the intended storefront on an iPhone. Test
the current release, an older release, dismissing the sheet, offline
startup and store unavailability. The host can require an update in its
own interface. Apple controls installation and approval.

## Check the native mobile bridge

The **Mobile device checks** workflow builds a disposable Flutter host on
an iPhone simulator and Android emulator. The test uses the registered
native channel. On iOS the real bundle and OS identity drive a simulated
storefront lookup. On Android the test accepts a missing Play installation
or an empty result. Neither test requests a real installation or opens a store.

After the Xcode build finishes, the simulator job allows three minutes
for Flutter to connect. A stalled connection or an explicit debug
connection error before the first test triggers one simulator reboot.
A running test suite keeps the workflow timeout and failures propagate.

A second Android exercise swaps the manager in that disposable debug build
for Google's [FakeAppUpdateManager](https://developer.android.com/reference/com/google/android/play/core/appupdate/testing/FakeAppUpdateManager).
The same Kotlin plugin handles the flexible offer, approval, progress,
downloaded state and completion. Separate checks cover immediate mode
after an offer changes, conflicting approvals and a retry after cancellation.
CI injects the control channel only into
the generated test host. Published builds use the Play manager.

Both devices render a signed translation, confirm it, then render another
trial and reopen the client offline without confirming. The original
translation must return. The app then renders a third revision, rejects
it during a health check, and restores the confirmed text on screen while
offline. A fourth signed revision includes an asset outside the host
allowlist and must stay off screen. A fifth valid revision replaces the
labels and survives an offline reopen. The same editor must retain its
unsent draft and text selection across all five revisions. This tests
client restarts inside one app process. Test real installation and
device interruptions separately with
eligible store accounts and physical devices.

## Data overlays on mobile

Use `bootAssets` to read resources. Calling a bytecode, service or screen
entry point on an overlay session fails before consuming its pending trial.
On Android and iOS the kit also skips desktop installer fallbacks.

Use a separate signed UpdateKit feed with `overlays: true`, an explicit ABI,
a baseline and a dedicated application support directory. Use only approved
keys and validate payloads before confirming a trial. Example validation
for host-defined feature configuration follows.

```dart
final loaded = await kit.bootAssets(
  allowed: {'assets/flags.json'},
  validate: (bundle) async {
    final flags = await bundle.flags('assets/flags.json', {'compactToolbar'});
    applyExistingToolbarPreference(flags['compactToolbar'] ?? false);
  },
);
if (loaded?.trial == true) await kit.confirm();
```

For live updates, `activateAssets` can keep the visible resources and
the trial journal in sync. Save the old presentation before switching.
Keep validation free of side effects. Here the host owns a
`ValueNotifier<String>` called `title`.

```dart
final saved = title.value;
late String candidate;
await kit.activateAssets(
  allowed: {'assets/pt.arb'},
  validate: (assets) async {
    final labels = await assets.translations('assets/pt.arb', {'title'});
    candidate = labels['title']!;
  },
  present: (module) async {
    title.value = candidate;
    await WidgetsBinding.instance.endOfFrame;
    if (!hostIsHealthy()) throw StateError('Presentation failed');
  },
  restore: () async {
    title.value = saved;
  },
);
```

The kit locks the operation through presentation and confirmation.
Avoid other calls on this kit in those callbacks. If presentation fails,
confirmation fails or cancellation is observed before confirmation,
the kit attempts to reject the trial and calls `restore` for a presentation
that started. An error from presenting an already confirmed selection
leaves it confirmed. Provide a reliable restore callback that can run
after partial updates. The kit cannot undo unrelated writes, registered
fonts or side effects. A completed frame alone does not prove health.

On native targets, `bootAssets` verifies cached modules of at least 1 MiB
on a worker. Overlay decoding and individual JSON resource parsing use
workers from 50 KiB. The host keeps its fallback bundle and validation
callbacks on the calling isolate. For a previously verified payload,
`OverlayAssets.decodeAsync` offers the same decoding behavior. Malformed
documents raise a format error without including their content.

Use the same pattern with translations, images and theme tokens. Keep
settings within the existing reviewed feature set. Do not deliver new
executable functionality through this channel. See the
[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#software-requirements)
and [Google Play policy](https://support.google.com/googleplay/android-developer/answer/9888379).

## Web

Serve the generated Flutter output over HTTPS. Keep version.json, index.html
and bootstrap scripts fresh and deploy assets atomically. Do not serve stale
metadata through a service worker. The client checks relative to the HTML
base URL with a unique query parameter. A second metadata check after consent
rejects a changed deployment before reloading the current page.
The browser accepts a numeric `build_number` as a string or integer,
or a numeric build suffix in `version`. When both are present the numbers
must match. Use values from 0 through 9007199254740991 to keep comparisons
exact in browsers. Include the current numeric build in the version passed
to `PlatformUpdates` to detect a rebuild at the same semantic version.
For example, deploy 1.0.0+1, leave the tab open, deploy 1.0.0+2 and run
a check. Verify one reload after approval and no offer after the new boot.

## Desktop

Use the Sparkle setup in the README on macOS. For Windows and Linux,
supply the following argument to PlatformUpdates.

```dart
desktop: DesktopFeed(
  url: Uri.https('updates.example.org', '/desktop/stable.json'),
  publicKey: embeddedPublicKey,
  app: 'com.example.demo',
  target: 'linux-x64', // or windows-x64
  directory: applicationSupportPath,
  prepareToQuit: flushAndApprove,
  quit: closeApplication,
),
```

Provide the same settings to the live example with the FEED, PUBLIC_KEY,
APP_ID, TARGET and STORAGE Dart defines. Only use an app-private directory.
The standard flow stages a signed installer before requesting quit. Use
the low-level desktop API for custom trust checks and installer profiles.
Run AppImage upgrades from an actual writable AppImage. Use the [AOT
guide](AOT.md) separately for experimental code-only patches.

## Runtime-only dependency

From the repository root, generate a private local plugin in a new directory.

```sh
fvm dart run tool/export_runtime.dart ../kit_runtime
```

Point the application's flutter_update_kit path dependency to that directory.
Keep the full checkout as the publisher. The export omits CLI executables,
the planner, macOS publisher and interpreted modules. It retains the native
plugins, store sessions, browser support, signed desktop feeds and overlays.
Regenerate at each upgrade. Use a repository checkout for this export.
CI resolves the export separately, checks for compiler dependencies and
uses the private package for the example's Wasm build. To check locally,
resolve dependencies in the exported plugin with the same Flutter SDK,
then run `fvm dart run tool/check_runtime.dart ../kit_runtime` from the checkout.

### Desktop install checks

The Windows and Linux adapter configured with `DesktopFeed` checks free
space before download and handoff. By default it refreshes the signed feed
before downloading and again after saving and checking native trust. If
the release changed, was withdrawn or cannot be reached, the app stays
open. A new decision requires a fresh check. Set `recheckInstallers: false`
to allow offline handoff using the last accepted local policy. Low-level
`UpdateKit` keeps offline handoff by default and accepts
`recheckInstallers: true` to require both online checks. Set `windowsThumbprint` on Windows to
pin the publisher certificate in addition to the feed signature. The native
check also requires a valid Authenticode result. Use `verifyInstaller` for
an additional asynchronous host policy. It receives the absolute path of
the staged file and must return true to proceed. A veto, failed check or
cancellation aborts handoff. Installation rechecks the file against the
signed descriptor after these callbacks. The low-level `UpdateKit` API
accepts `freeBytes` and `installerTrust` directly for custom environments.

Use `verifyPackage(path, version)` on either feed or on `UpdateKit` to
compare local package metadata with the exact signed release. This check
runs after the configured trust checks. It receives the absolute path
of the staged file and the manifest version, including when restored in
a new session. Return false to keep the host open. Choose an explicit
mapping from app versions to the package versions your builds produce.

**Unreleased in this checkout.** To check the destination separately
from the download volume, import `package:flutter_update_kit/preflight.dart`
and pass `policy.verify` as `verifyPackage`. For a Windows EXE, for example,

```dart
final policy = InstallerPreflight(
  destination: installParent, // Existing absolute directory on the target drive.
  requiredBytes: unpackedBytes + setupScratchBytes,
  reserveBytes: 64 * 1024 * 1024,
  trust: (file, version) => windowsDistributionTrust(file, pinnedThumbprint),
);
```

The host supplies the publisher pin and the peak disk budget, including
backups. Combine identity and signature checks inside `trust` when needed.
A refused signature stops the install. An insufficient budget throws
`UpdateSpaceException` with phase `install`. A successful estimate cannot
reserve space or predict a later change of destination in the native UI.
Keep the download, snapshot and AppImage backup checks enabled separately.

On Linux, import `dart:io` and
`package:flutter_update_kit/preflight.dart` in the native adapter. To
reject packages for another application or architecture, add a callback
to the feed. Use the names expected by the target distribution.

```dart
// This DEB pipeline builds revision 1 for every stable app version.
verifyPackage: (path, version) async {
  if (!path.endsWith('.deb')) return false;
  final identity = await linuxPackageIdentity(File(path));
  return identity == (
    name: 'example-app',
    architecture: 'amd64',
    version: '$version-1',
  );
},
```

The helper queries [dpkg-deb](https://manpages.debian.org/bookworm/dpkg/dpkg-deb.1.en.html)
or [rpm](https://rpm.org/docs/6.0.x/man/rpm.8) for a single local package.
It returns null when the tool or package is unavailable, the command
exceeds 15 seconds, or metadata cannot be parsed. `identity.version`
includes the Debian revision or RPM release and any nonzero RPM epoch.
For example, the RPM version can be `2:1.2.3-1` and its architecture
`x86_64`. Metadata checks supplement the signed feed. They do not establish
a distribution signature.

On Windows, `msixPackageIdentity` reads the declared
[package identity](https://learn.microsoft.com/en-us/uwp/schemas/appxpackage/uapmanifestschema/element-f-identity)
from a local application MSIX. Configure a trusted `windowsThumbprint`
separately. An unsigned package can declare the same publisher and name.
For a build pipeline that adds a zero revision to a stable app version,
compare the full expected record.

```dart
verifyPackage: (path, version) async {
  final identity = await msixPackageIdentity(File(path));
  return identity == (
    name: 'Example.Desktop',
    publisher: 'CN=Example',
    version: '$version.0',
    architecture: 'x64',
  );
},
```

The helper reads one root `AppxManifest.xml` (up to 1 MiB) through Windows
PowerShell without extracting files or opening App Installer. It expects
the Windows 10 foundation namespace and an explicit architecture. It
returns null on unsupported input, including bundles, resource packages,
ambiguous manifests, DTDs and an unavailable reader. The same 15-second
deadline and 4 KiB metadata output limit apply on Windows and Linux.

Both `DesktopFeed` and `GitHubDesktopFeed` default to interactive EXE
installation. For a compatible installer and prior user consent, pass
`windowsInstaller: WindowsInstaller.inno` or `WindowsInstaller.nsis`.
The host selects the switches locally. The Inno fixture honors the custom
`/RELAUNCH` flag and the NSIS fixture handles `--force-run`. Check the
installer's own behavior before selecting a profile. MSIX still opens
the Windows system installer.

### Desktop installer verification in CI

The Linux test builds minimal DEB and RPM fixtures, signs a private feed
and stages each file. It checks the package name, architecture and version,
rejects an application mismatch and refuses package list files before
running [xdg-open](https://manpages.debian.org/testing/xdg-utils/xdg-open.1.en.html)
in a disposable desktop profile with a private D-Bus session and virtual
display. A temporary handler checks the staged path, file extension, bytes
and digest. In disposable package roots, the test installs version 1.0.0,
upgrades it with the received file, and verifies both the package database
and the running fixture at 2.0.0. In production the desktop needs a
registered handler. Only the system installer can confirm installation.

The Windows test checks a signed SDK tool under its real certificate and
a mismatched pin. It creates an unsigned MSIX with
[MakeAppx](https://learn.microsoft.com/en-us/windows/msix/package/create-app-package-with-makeappx-tool)
and a signed test feed. It checks the package identity before and after
staging and rejects duplicate, oversized and DTD-bearing manifests in
separate fixtures. The native trust callback must reject the staged
file before Explorer can open it. The probe never imports certificates or
installs the package. A production MSIX still needs separate testing with
a trusted publisher, App Installer and user consent.
