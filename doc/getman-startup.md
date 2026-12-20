# Getman first frame with an optional update check

On 20 December 2026 all 40 macOS release processes rasterized a frame
and recovered the saved request and edited tab. Ten did so while an update
check remained unresolved. These runs test startup independence. There
were no production downloads, installer handoffs or public feed requests.

| Change | Feed | Runs | Median ms | p95 ms | Peak RSS MiB | Calls per run | Body bytes per run |
|---|---|---:|---:|---:|---:|---:|---:|
| Dart parser | Disabled | 5 | 2583 | 2803 | 155.22 | 0 | 0 |
| Dart parser | Online | 5 | 2560 | 2672 | 155.83 | 1 | 442 |
| Dart parser | Stalled | 5 | 2570 | 2600 | 155.48 | 1 | 0 |
| Dart parser | Offline | 5 | 2583 | 2672 | 155.08 | 1 | 0 |
| Swift runner | Disabled | 5 | 2591 | 2828 | 155.53 | 0 | 0 |
| Swift runner | Online | 5 | 2569 | 2623 | 155.53 | 1 | 442 |
| Swift runner | Stalled | 5 | 2564 | 2640 | 155.12 | 1 | 0 |
| Swift runner | Offline | 5 | 2589 | 2593 | 156.12 | 1 | 0 |

The [individual measurements](getman-startup.csv) preserve process order,
milliseconds, peak resident bytes, driver calls and simulated response bytes.
The machine was an Apple M3 Max running macOS 27.2.1. Flutter 3.50.3
built two sandboxed macOS release applications from Getman
`dacd399ea10b38f95d65a242a30219a690e7b43f` against this working tree
based on kit `67638a2`. The first used the [CI parser change](../.github/workflows/getman.yml)
that accepts a leading v. The second also changed the window title in
`MainFlutterWindow.swift`, which requires native delivery. Both variants
were compiled as complete applications. This experiment measures launch
behavior independently of the distribution mechanism.

## Measurement procedure

1. Use the disposable vault and edited profile from the
   [lifecycle rehearsal](lifecycle.md#rehearsal-on-20-december-2026).
   Launch the [Getman fixture](../.github/probes/getman.dart.in) with
   the inspect action. Leave Getman's own scheduled checks disabled.
2. Before `runApp`, configure `FlutterUpdateKit.setup` with an injected
   `PlatformDriver`. Set `checkOnStart` to false only for disabled runs.
   The online driver verifies a local 442-byte Ed25519 envelope with
   `Release.verify` and checks app, channel, platform and version before
   returning a 2.1.0 offer. The stalled driver returns an incomplete
   future. The offline driver raises `SocketException`. This isolates
   scheduling from actual link latency. Transport bytes exclude headers,
   TLS and installer payloads.
3. Start a monotonic timer just before creating each process. Stop when
   its flushed stdout marker arrives after
   `WidgetsBinding.instance.waitUntilFirstFrameRasterized`. Include
   process launch, vault unlocking, service initialization and marker
   delivery. After that marker verify the expected callback outcome or
   pending state, request count and the persisted tab and collection.
4. Alternate build order, rotating the first feed mode per repetition.
   Run five rounds in sequence. Read the peak resident set size for each
   whole process with macOS `wait4`. Report the maximum RSS and nearest-rank
   p95 per cell. At this sample count p95 is the slowest observation.

Local builds and other tests ran concurrently during part of the measurement.
OS caches were left intact. Small differences between modes should not be
interpreted as a performance improvement. Repeat on the target OS and
hardware before setting a launch budget.

## Reproduce the pilot

Use an Apple silicon Mac with Xcode, CocoaPods, FVM and Getman's offline
Flutter dependencies available. Run `fvm flutter pub get` in the kit
checkout, then provide a local Getman repository containing the pinned
commit and a new output path.

```sh
python3 tool/probe_getman_startup.py ../getman /tmp/getman-frames.csv
```

The [runner](../tool/probe_getman_startup.py) archives the pinned revision
to temporary storage, assigns a distinct app identifier and builds four
release bundles. It reads the kit from the working directory. The test
override replaces the project dependency overrides in this temporary copy.
In the measured run, Flutter resolved `media_kit_libs_macos_video` 1.1.4
from the local package cache instead of the pinned Git 1.1.5. Keep this
difference in mind when comparing against distribution builds. The
[probe](../.github/probes/getman_startup.dart.in) uses a new disposable
signing key and app-private temporary profiles. Each run may leave an
isolated macOS sandbox container. Use `--rounds 1` for a short smoke test.
