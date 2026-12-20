# FastCDC boundaries on a Rust worker

**Keep the Dart implementation.** On 20 December 2026 the Rust function
reduced median boundary time by 71%, but the complete index improved by
17%. Before measuring, the adoption target was a reduction of at least
20% in both median and p95 indexing time, at most 10% more peak RSS and
no main-isolate timer gap over 16.67 ms. A fast inner loop alone does
not pay for another native library in this workload.

## Method

Use this checkout (base `67638a2` plus DX-16). Both variants use a new
worker isolate per index, asynchronous reads into a reusable 4 MiB window,
the production gear table formula, Dart SHA-256 and the same cancellation
checkpoints. Only the boundary search enters Rust. The Rust-owned window
is borrowed by Dart, so the foreign call returns one length per chunk and
performs no extra copy. The library rejects null buffers and out-of-bounds
lengths. The worker validates every returned length before using it.

Each process ran a cancellation after its first chunk, one untimed pass
and 25 measured passes. Both compared **every chunk length and digest**
with the production `ContentChunk.scan` result. The canonical maps had
the same SHA-256, starting with `7c3e5551bb314e60`. The Rust unit test
also exercised null, empty, oversized, short and maximum-length inputs.
The same immutable 30,684,304-byte Getman release image as the
[transfer study](transfer-study.md) was read locally in both processes.
The OS file cache was warm. The host was a shared Apple M3 Max running
macOS arm64, Flutter 3.50.3, Dart 3.14.3 and Rust 1.99.0.

| CLI AOT measurement | Dart median / p95 | Rust FFI median / p95 |
|---|---:|---:|
| Spawn to ready signal, ms | 0.206 / 0.249 | 0.421 / 0.490 |
| Boundary function only, ms | 48.884 / 49.348 | 14.047 / 14.225 |
| File I/O, boundaries and hashing, ms | 201.984 / 203.380 | 167.622 / 168.725 |
| Complete worker, ms | 202.285 / 203.733 | 168.190 / 169.177 |
| Largest 2 ms timer gap per pass, ms | 3.775 / 3.816 | 3.776 / 3.808 |

The p95 value is the 24th ordered observation of 25. Neither process had
a timer gap above 16.67 ms. Whole-process measurements from
`/usr/bin/time -l` include validation, cancellation and warm-up. Dart
took 5.47 seconds wall, 5.38 user, 0.15 system and 69,058,560 bytes
peak RSS. Rust took 4.59 seconds wall, 4.51 user, 0.13 system and
72,499,200 bytes peak RSS. The shared benchmark executable was 6,076,816
bytes. Compiling the stripped Rust library added 302,048 bytes and took
0.15 seconds on this host. This excludes architecture builds, packaging,
distribution signing and release maintenance.

I repeated the CLI run during another build after tightening input
validation and startup notification handling. Median / p95 processing
times were 207.425 / 260.162 ms in Dart and 166.506 / 168.913 ms with
FFI. Three Dart timer gaps exceeded 16.67 ms during that run. The median
improvement still fell short of 20%. The p95 varied considerably with
other work on the machine. These results apply to this one workload.

## Flutter release frames

A separate macOS release app drew an updating frame counter during the
same 25-pass workload per mode. Flutter's timing callback reported the
following batches on the Metal renderer. The app ran Dart first, then
FFI in the same process, with a one-second settling period before each.

| Metric | Dart | Rust FFI |
|---|---:|---:|
| Frames observed | 605 | 484 |
| p95 frame span | 0.667 ms | 0.638 ms |
| Maximum frame span | 0.919 ms | 0.984 ms |
| p95 vsync spacing | 8.334 ms | 8.334 ms |
| Frame spans above 16.67 ms | 0 | 0 |
| Median / p95 processing | 202.823 / 206.721 ms | 167.062 / 170.025 ms |

The table uses a canonical temporary directory. An earlier run from the
macOS temporary path alias logged a sandbox extension warning. That run
also finished with no spans above 16.67 ms over 604 and 484 observed
frames respectively. The repeated run avoided that warning without
changing entitlements. A frame counter is a light workload. Timing
callbacks are batched, so edge batches may include adjacent frames.

## Reproduction

Run the commands below from the repository root on macOS after setting
`FIXTURE` to a local regular file of 1 byte to 128 MiB and placing
`rustc` on PATH. Use only the library built from this checkout. Loading
a dynamic library executes native code. The last command builds and opens
a disposable Flutter application that draws a frame counter during both
measurements and exits automatically. It requires Xcode, cached Flutter
dependencies and a graphical session.

```sh
mkdir -p build/rust-probe
rustc --edition=2021 --test tool/fastcdc_study.rs -o build/rust-probe/tests
build/rust-probe/tests
rustc --edition=2021 --crate-type cdylib -C panic=abort -C strip=symbols \
  -O tool/fastcdc_study.rs -o build/rust-probe/cut.dylib
fvm dart build cli --target=tool/rust_study.dart --output=build/rust-study
probe=build/rust-study/bundle/bin/rust_study
/usr/bin/time -l "$probe" "$FIXTURE"
/usr/bin/time -l "$probe" "$FIXTURE" build/rust-probe/cut.dylib
python3 tool/rust_frame_study.py "$FIXTURE"
```

The production kit remains on its existing worker and needs no Rust
toolchain, dynamic loader or new package. The experiment deliberately
fails on an invalid library or a different map. No automatic fallback
can hide a benchmark failure. Compression, signing, hashing backends,
tree reconstruction, packaging, supervision and locks need independent
measurements before considering any native migration.
