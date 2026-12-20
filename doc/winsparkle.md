# Keep an existing Windows appcast

The optional [WinSparkle driver](../lib/winsparkle.dart) in the working
tree based on `67638a2` leaves normal signed desktop feeds unchanged.
Import it only in the Windows host. The kit adds no dependency on a DLL,
XML package or native updater. Continue serving the original public HTTPS
appcast and signed installers.

## Migrate a single stable release feed

The [sample integration](examples/winsparkle.dart.in) targets Flutter 3.50.3,
[auto_updater 2.0.0](https://pub.dev/packages/auto_updater/versions/2.0.0)
and [auto_updater_winsparkle 1.0.0](https://pub.dev/packages/auto_updater_winsparkle/versions/1.0.0).
Its Windows plugin bundles a patched WinSparkle 0.9.4. Keep the plugin's
licence files with the application and review the bundled native notices.
Install these dependencies in the host app alongside the local kit.

```yaml
dependencies:
  auto_updater: 2.0.0
  auto_updater_platform_interface: 2.0.0
  auto_updater_winsparkle: 1.0.0
  ffi: ^2.2.0
  pub_semver: ^2.2.0
  xml: ^7.2.0
```

1. Stop the previous app scheduler. Use the existing native preferences or
   the [WinSparkle configuration API](https://github.com/vslavik/winsparkle/blob/master/include/winsparkle.h)
   to disable native automatic checks with the user's agreement. Changing
   the check interval alone does not establish manual mode. Do this before
   initializing the feed. The sample refuses automatic mode.
2. Copy the sample into your Windows host. Keep its existing EdDSA public
   key pinned in the installed build. The example expects one stable
   Windows item with a semantic version and a same-origin signed enclosure.
   Extend the host preview parser to match your existing selection rules
   for multi-item feeds. A legacy DSA-only feed needs its own compatible
   native trust policy.
3. Create one owned session on the main isolate. Close it at shutdown.
   Only the explicit approval action below can open the native UI.

```dart
final session = useAppcast(originalAppcast, installedVersion, publicKey);
final offer = await session.check();
if (offer != null && await approveNativeReview(offer.version)) {
  if (await flushDrafts() && await session.apply(expected: offer)) {
    await requestNormalExit();
  }
}
```

The sample uses manual checks. To opt into kit scheduling, configure
`checkInterval` and `onChecked` in its setup call. Keep the main isolate
as the only updater owner. Never start an independent native scheduler.

## What each approval covers

The preview fetch accepts up to 256 KiB and refuses redirects, embedded
credentials, query parameters and DTDs. The XML and the displayed label
are advisory. A signature field in XML alone proves nothing. The adapter
rechecks the exact preview before opening WinSparkle. The native updater
refetches the feed and can see a newer item. Review the actual version in
its dialog. The sample never selects unattended installation. The native
updater verifies the downloaded bytes against the installed EdDSA key.
Keep platform code signing and OS consent enabled.

Use a separate pinned feed URL per channel. The sample clears native
headers and supports public feeds only. Native requests have independent
redirect and authentication rules. Keep signed kit feeds for scoped
credentials, signed policy, revocation, staged restart and supervised
rollback. Native dialogs handle download progress and cancellation.
A native error, including signature rejection, fails the operation.
A before-quit event means handoff. Verify installation separately after
relaunch. Some dismissals have no terminal event in the plugin. The
sample times out after ten minutes and blocks further attempts in that
process until restart. Disposing a session cannot recall a native dialog.

The host sample resolved its dependencies and passed Dart analysis on
macOS. [Three local tests](../test/winsparkle_test.dart) exercised a mock
appcast, real Ed25519 verification in the simulated native boundary,
corruption, cancellation, changed metadata and a single scheduler.

[Windows CI at 9d78f40](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580447425/job/156072207100)
built the sample and exercised the WinSparkle DLL in a release host on
20 December 2026. The [probe](../.github/probes/winsparkle.py) kept the
existing appcast bytes across previews and the native check. The first
offer lost approval on refresh. Only the fresh offer started a native
check, with one feed read and one payload request per process. Corrupted
bytes caused a signature error and no handoff. Valid bytes produced one
download event, a before-quit event and one captured handoff.

The temporary copy simulated HTTPS previews and served identical XML on
HTTP loopback to the DLL. A host callback intercepted inert test bytes
instead of starting an installer. Production requires HTTPS. Test the
interactive native dialog, saved draft and installed version separately
before shipping.
