# Desktop measurements on the same Flutter editor

On 20 December 2026 the macOS editor restored the saved request and both
selections through two Sparkle installations. The second delta was deliberately
unavailable. Sparkle downloaded the full ZIP and automatically reopened v3.
The two experiments below compare different aspects of that editor.

Both ran on an Apple M3 Max with macOS 27.2.1, Flutter 3.50.3 and Dart 3.14.3.
They used release builds with disposable identifiers and local signatures.
Concurrent work and warm caches affect these results. The measurements
cannot predict production reliability or establish an overall winner.

## Startup with a stalled feed

The [startup harness](../tool/compare_startup.py) builds two fresh hosts.
Each uses the same Flutter editor, starts its adapter in the background,
renders the first frame, checks the request and selection, and saves the
draft. A loopback server observes an appcast request and withholds its
response through the end of the measurement. Both hosts must succeed on
all six alternating launches. Time runs from process creation to the
editor marker and includes saving the draft.

| macOS adapter | Individual launches in ms | Median ms | Single build in seconds |
|---|---|---:|---:|
| Kit `687aa65` | 643.2, 263.8, 243.9, 385.3, 272.2, 311.1 | 291.65 | 25.85 |
| [auto_updater 2.0.0](https://pub.dev/packages/auto_updater/versions/2.0.0) with auto_updater_sparkle 1.0.0 | 594.5, 318.0, 260.9, 353.0, 297.5, 280.7 | 307.75 | 38.31 |

Both integrations displayed the editor without waiting for the feed.
The observed median difference was smaller than the variation between
launches. Dependency resolution and hands-on setup are excluded. The kit
built first. This benchmark does not measure auto_updater installation.

### Windows appcast checks

The [Windows job at `91f20ad`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50644020241/job/156270448751)
ran both paths in the same release executable, alternating which path
went first. Each process got an empty profile. Both paths displayed the
editor, saved the draft and issued a GET to a loopback server that never
responded. The harness polls for the editor marker every 2 ms. The DLL
and Flutter plugin are present in both cases.

| Windows adapter | Launches in ms | Median ms | Highest peak RSS, bytes |
|---|---|---:|---:|
| Kit WinSparkle preview | 521.1, 520.6, 505.5, 495.7, 526.4, 498.2 | 513.05 | 95,961,088 |
| auto_updater 2.0.0 with auto_updater_winsparkle 1.0.0 | 623.8, 627.3, 585.8, 153.9, 584.9, 158.8 | 585.35 | 104,214,528 |

The kit's preview made a Dart HTTP request using a fixture transport
that mapped just the expected HTTPS appcast to loopback HTTP. The plugin
started a native background check against that same endpoint. The kit
defers native review until approval. Launch times varied by more than the
difference between medians. This experiment excludes TLS, delivery and
interactive installation. The separate native check rejected a damaged
signature and intercepted the valid payload once, before execution.

Manually dispatch `winsparkle.yml` to rerun. The pinned auto_updater
package has macOS and Windows adapters. Linux is covered by the installer
experiment below.

## Differential package sizes

The [package harness](../tool/compare_macos.py) used kit `383b357` with
Sparkle 2.11.0 and [Velopack CLI 1.2.161](https://github.com/velopack/velopack/releases/tag/1.2.161)
on .NET 8.0.34. It supplied the same three signed input bundles to the two
packagers. Each build changes the compiled Dart revision and metadata.
The third also changes the Swift window title. These are full desktop
releases, including the native runner. The table reports file lengths,
excluding manifests, HTTP headers, retries and transport overhead.

| Route | Kit with Sparkle, bytes | Velopack, bytes |
|---|---:|---:|
| Full v2 | 16,834,056 | 19,779,180 |
| Full v3 | 16,833,570 | 19,778,696 |
| 1 → 2 | 239,498 | 997,947 |
| 2 → 3 | 253,350 | 994,937 |
| 1 → 3 direct | 202,574 | 563,016 |
| Sum of both sequential deltas | 492,848 | 1,992,884 |

Sparkle produced smaller deltas on these bundles. Both direct deltas
were smaller than their respective two-hop sums. Velopack's direct
delta was generated explicitly with `vpk delta generate`. Its package
includes different packaging metadata and updater files. Each Velopack
reconstruction matched all 96 application payload entries in its full
package. The CLI rejected a truncated delta and left the base intact.
This exercises packaging and reconstruction only. A Velopack host
installation, restart and draft recovery were outside this comparison.

Sparkle verified the direct and sequential reconstructions. The runtime
test served the first delta and returned HTTP 404 for the second one,
so actual v3 delivery used 16,833,570 ZIP bytes. The direct delta sizes
describe an available route, separate from actual traffic on that run.

## Windows and Linux installer bytes

The manual [Inno Setup](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50642455165/job/156265493627)
and [AppImage](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50642452378/job/156265484701)
runs at `d1908a2` used [the same three releases](../tool/compare_desktop.py)
for each algorithm within an OS. The kit reports simulated response body
bytes for signed range maps, excluding manifests. Velopack CLI 1.2.161
received each finished installer as one file inside a minimal NuGet
package. Its column reports the entire generated delta package. Each
method reconstructed the target installer and checked its bytes.

| Target | Route | Full bytes | Fixed blocks | FastCDC | FastCDC requests | Velopack |
|---|---|---:|---:|---:|---:|---:|
| Windows EXE | 1 → 2 | 9,740,959 | 5,546,655 | 4,893,418 | 3 | 906,029 |
| Windows EXE | 2 → 3 | 9,740,282 | 5,545,978 | 4,892,741 | 3 | 918,587 |
| Windows EXE | 1 → 3 | 9,740,282 | 5,545,978 | 4,892,741 | 3 | 918,902 |
| Linux AppImage | 1 → 2 | 8,911,352 | 8,911,352 | 4,919,602 | 5 | 1,047,505 |
| Linux AppImage | 2 → 3 | 8,911,352 | 8,911,352 | 4,919,602 | 5 | 1,055,452 |
| Linux AppImage | 1 → 3 | 8,911,352 | 8,911,352 | 4,061,646 | 4 | 1,055,422 |

Velopack produced the smallest artifact on all six routes. FastCDC
improved on fixed blocks each time. These numbers describe existing
compressed installers. They exclude Velopack host integration, installation,
client CPU, fallback and storage costs for maintaining pairwise patches.
The macOS test above starts from application trees, so the two experiments
answer different questions.

Each runner also launched the unpackaged release editor five times per
version in 1 → 2 → 3 order, preserving edits within a sequence. Median
process creation to exit was 578, 562 and 547 ms on Windows and about
315 ms per version on Linux. The largest reported peak RSS was 97,280,000
and 284,516,352 bytes respectively. Process waiting includes scheduler and
polling delays, especially on Linux. These are coarse process timings
including shutdown, separate from the stalled appcast test.

To reproduce, manually dispatch `windows_install.yml` and `appimage.yml`
on a trusted checkout with GitHub-hosted runners. Check the Inno and
AppImage producer jobs for `processMs`, `vpkBytes` and `bodyBytes`.

## Reproduce

Use a logged-in Mac with Xcode, FVM, cached kit dependencies and the
specified version of `vpk` installed. The startup test fetches the optional
adapter from pub.dev. Both commands launch disposable Flutter windows.

```sh
python3 -B tool/compare_startup.py
python3 -B tool/compare_macos.py --vpk "$(command -v vpk)" 383b357
```

[Shorebird](https://docs.shorebird.dev/code-push/) remains a reference
for hosted code patches. These stock-SDK desktop measurements offer no
comparison of mobile patches or store approval time.
