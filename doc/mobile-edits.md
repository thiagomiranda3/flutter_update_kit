# Keeping an unsaved edit through an update cancellation

On 20 December 2026 the local plug-in tests preserved the same Flutter
text and selection through a cancelled store handoff or a deferred web
deployment. Work was based on kit `67638a2` plus the OSS-07 tests in
this checkout, using Flutter 3.50.3 and Dart 3.14.3 on macOS arm64.

| Path | Exercised locally | Limit |
|---|---|---|
| Android flexible Play update | The real `StoreDriver` sent `start` for code 42. Going inactive cancelled that request exactly once. A new check rejected the stale approval and a second dispatch succeeded. | Fake platform channel. No Android SDK, emulator or eligible Play installation was used. |
| iOS App Store product | The adapter looked up the installed bundle in the Brazilian storefront and selected product 314. It cancelled the pending `open` request on inactivity and revalidated the listing before retry. The Swift presentation ownership test also passed. | Mock listing and native method results. The unsigned arm64 iOS integration app compiled with Xcode but did not run on a device. |
| Web reload | Chrome 159.0.8154.108 rendered the editor during a stalled check. The host vetoed v2 and the user chose **Later**. After editing again, foregrounding offered v3. The app saved the new value and the adapter rechecked v3 before calling reload exactly once. | Real Chrome runtime, disposable profile, mock same-origin metadata and a counted reload callback. Page persistence after navigation was outside this test. |

The store tests typed into a real `TextField`, selected a range, entered
the pending native flow and simulated the foreground transition. They
confirmed the original draft before typing again. Once the OS has accepted
a store presentation, the store owns its UI and any installation.

## Repeat

```sh
fvm flutter test --no-pub test/store_edits_test.dart
fvm flutter test --no-pub --platform chrome test/browser_test.dart
```

The original two [store edit tests](../test/store_edits_test.dart) and all eight
[Chrome tests](../test/browser_test.dart) passed. The example also produced
both `main.dart.wasm` and its JavaScript fallback in a generated web host
using `flutter build web --no-pub --wasm --no-web-resources-cdn
--dart-define=LIVE_UPDATES=true --dart-define=UPDATE_PROVIDER=true`.

The device
[workflow](../.github/workflows/mobile.yml) copies the
[mobile probe](../.github/probes/mobile.dart.in) into a generated example
with the Flutter `integration_test` SDK dependency. That probe now checks
the draft during simulated Play cancellation through Kotlin and during
a host veto of the iOS product prompt. The local generated host passed
`dart analyze --fatal-infos integration_test` and compiled using
`flutter build ios --debug --no-codesign --no-pub -t integration_test/mobile_test.dart`.
The local host lacked the Android SDK and an iOS simulator runtime.

[Android CI](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580069550/job/156071039786)
at `d17534f` passed five emulator tests, including Kotlin cancellation,
retry and flexible Play delivery through the simulated service. The
[iPhone simulator](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580069550/job/156071040077)
passed two tests covering the installed host channel, the product prompt
veto and data recovery. Both used the revised draft checks. Actual store
upgrades and relaunch still require eligible accounts on physical devices.

## Session restart and fresh approval

The [device run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50635913946)
at `b20dd3f` passed on Android and iOS. An additional local widget
test at `93d650e` closes the original Play session while paused and creates a new session
on resume. It checks a 42% transfer, refuses the previous approval, resumes
the immediate flow with a fresh request ID and keeps an accented draft and
backwards selection. This uses a simulated store channel and a live editor.
A physical device still needs to demonstrate persistence across process
death and the actual store installation.

At `766f0e4` the [Android emulator](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50638138724/job/156251959186)
passed all five tests. The flexible update test closed the Dart session
after the Kotlin adapter reported a ready download. It kept the editor and
FakeAppUpdateManager alive. The new session rejected the earlier offer,
verified installation had not started and completed only after fresh
approval. The editor value and selection survived. The [iPhone simulator](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50638138724/job/156251958797)
passed both the prompt veto and signed data recovery tests.
