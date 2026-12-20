# AOT transfer bounds and layout costs

A host can set `maxAotPatchBytes` on `UpdateKit` to bound the entire signed
patch before any payload GET or native staging callback. This includes
the bytes retained from an earlier transfer. With a 512-byte saved prefix
and a signed 1,024-byte patch, a 1,023-byte ceiling rejects the patch
without requesting the remaining 512 bytes or deleting the prefix. The
same client can resume under a 1,024-byte ceiling on its next launch.

- Omit the ceiling to retain the format limits. Zero disables code-only
  delivery and negative values are invalid.
- `canStageAot` and `stageAot` return false for an otherwise eligible
  patch over the ceiling. `stageAotOrFallback` can ask for separate native
  consent after rechecking policy. Declining keeps the running app.
- Use `maxTransferBytes` separately to bound remaining body bytes and
  retries. Sparkle controls its own download budget.
- The ceiling applies to the signed file. Reserve additional memory for
  copies across the channel and additional disk space for the output.
  The format and native runner still enforce independent limits. The
  [macOS adapter](../lib/macos.dart) checks the patch length before
  dispatch. The native verifier must authenticate it before activation.

## Local release experiment

On 20 December 2026, a disposable macOS app was rebuilt three times with
Flutter 3.50.3 and Dart 3.14.3 on an Apple M3 Max. The experiment used this
checkout based on `67638a2` plus the AOT bounds and pressure probe. One
change altered an integer multiplier. The other also replaced eight
constants with a deterministic 32,768-element lookup table used at
runtime. Each outer bundle was resealed ad hoc with its existing
entitlements after Xcode updated the nested framework. All passed
`codesign --verify --strict --deep` before launch.

| Release | AOT image bytes | First launch ms | Median / p95 to first frame ms | Peak app RSS bytes |
|---|---:|---:|---:|---:|
| Base | 3,854,384 | 323.51 | 258.41 / 323.51 | 141,672,448 |
| Constant | 3,854,384 | 275.53 | 258.85 / 275.53 | 141,836,288 |
| Layout | 4,379,184 | 263.40 | 257.93 / 268.92 | 142,426,112 |

Each row covers seven new processes. The parent started the clock before
launching `/usr/bin/time -l` and stopped on the child's flushed
`waitUntilFirstFrameRasterized` marker. Peak RSS is the largest reported for
the seven launches. The nearest-rank p95 is the maximum for this sample
size. These are process cold starts on a shared host. The OS filesystem
cache stayed intact. There is no feed or network dependency before the frame.

## Separate runner staging experiment

The [runner probe](../tool/measure_runner.dart) treated the same release
images as opaque bytes in its Linux-layout fixture on macOS. Each patch
was signed against the base by a temporary runner key. Every successful
staging verified the original and reconstructed tree signatures. The
runner process never executed those trees. The frame measurements above
used the separately compiled macOS applications.

| Base to | Signed patch bytes | Tree bytes | Median / p95 staging ms | Peak runner RSS bytes |
|---|---:|---:|---:|---:|
| Constant | 4,470 | 3,854,391 | 52.442 / 52.812 | 23,969,792 |
| Layout | 668,587 | 4,379,191 | 61.195 / 62.048 | 28,704,768 |

For each of seven fresh staging processes per patch, the free-space
probe first reported one byte less than the exact tree size plus a 1 MiB
reserve. The runner rejected it without creating a candidate. Reporting
the exact boundary allowed the timed reconstruction. The tree includes
the seven-byte fixture entry point. Filesystem overhead, scratch files
and the separately downloaded patch are outside that logical estimate.

A separate process for each patch set its own file-size limit to 4,096
bytes. The OS rejected the write with `EFBIG` and the scratch directory
was removed. Later retries succeeded. This exercises a real write error
without filling the host disk. Physical disk exhaustion, power loss,
cold filesystem caches, notarization and distribution trust remain
separate tests.

## Reproduce

On macOS with Xcode, the pinned FVM SDK, cached Flutter dependencies and
a graphical session, run from the package root. The Python probe creates
and removes its own project. It briefly opens 21 test app processes.

```sh
python3 -B tool/measure_aot_limits.py
fvm flutter test --no-pub test/aot_delta_test.dart test/aot_patch_test.dart \
  test/aot_plan_test.dart test/aot_feed_test.dart test/aot_fallback_test.dart \
  test/runner_patch_test.dart test/macos_test.dart
```

All 59 tests passed. They include a method-channel counter, direct and
resumed transfers, fallback consent, damaged bytes, a changed validator
and Swift verification of the signed patch and offline receipt.
