# Three macOS releases with Sparkle

On 20 December 2026, the Flutter example from kit revision
`9d2461a9f9764725d7c0ceb3aae28e08fd3e8a1c` rebuilt successfully across
two consecutive signed deltas and one skipped version. A copy of the
second delta with one byte changed failed signature verification. The
rehearsal then extracted the signed 3.0.0 ZIP and verified the recovered
bundle while the reconstructed 2.0.0 installation tree remained intact.

| Release | Signed appcast bytes | ZIP bytes | Delta from 1.0.0 | Delta from 2.0.0 |
|---|---:|---:|---:|---:|
| 1.0.0+1 | 1,239 | 17,291,442 | — | — |
| 2.0.0+2 | 2,215 | 17,291,438 | 18,526 B | — |
| 3.0.0+3 | 3,569 | 17,291,469 | 27,454 B | 24,562 B |

Sizes are from a single local generation. A separate command-line repeat
from the same revision produced ZIPs of 17,291,452, 17,291,455 and
17,291,473 bytes. The fresh key, app signatures, file metadata and compression
can affect the archives. Compare each reconstruction against its own verified
release. The app version string changed
in Dart and in the bundle metadata. The three AOT binaries had distinct
SHA-256 digests. The deltas measure this small change only.

## Reproduce

Use a Mac with Xcode, FVM and the Flutter dependencies cached locally.
The measured host used Apple M3 Max, macOS 27.2.1, Xcode 27.2 (27B52),
Flutter 3.50.3, Dart 3.14.3 and Sparkle 2.11.0 at
`bef2743ccad93e1c04e70c44cd80252d90d2637f`.

Run the [rehearsal script](../tool/rehearse_sparkle.py) from the repository
root. The revision selects the source to archive, including its example,
CLI and signature verifier. The script itself was added after that revision.

```sh
python3 -B tool/rehearse_sparkle.py 9d2461a9f9764725d7c0ceb3aae28e08fd3e8a1c
```

The original run prepared the builds with the commands below in a private
`git archive` checkout and invoked the script's `rehearse` function on
those builds. The command above combines both steps. All credentials are
disposable. The generated feed points to `https://example.invalid/`.
Sparkle's archive cache and signing key stay in the temporary workspace.

```sh
fvm flutter pub get --offline
cd example
fvm flutter create --platforms=macos --no-pub --project-name=update_kit_example .
fvm flutter pub get --offline
for n in 1 2 3; do
  fvm flutter build macos --release --no-pub --build-name="$n.0.0" \
    --build-number="$n" --dart-define="APP_VERSION=$n.0.0+$n"
  mkdir "../../$n"
  ditto build/macos/Build/Products/Release/update_kit_example.app \
    "../../$n/update_kit_example.app"
done
```

The publisher used `keygen` once and embedded its public key in each
disposable universal x86_64 and arm64 app. It preserved the sandbox and
checked that all entitlements matched the original after ad hoc signing.
Each round appended a ZIP to the same local directory, ran
`generate_appcast`, verified the signed XML and every full enclosure with
`sign_update`, and checked the preceding ZIPs remained byte-identical.
The kit's `verify-sparkle` command passed for both 2.0.0 and 3.0.0.

The harness verified every incoming delta independently before using
`BinaryDelta apply`. The 2 → 3 reconstruction started from the output of
1 → 2. All 171 entries in each result matched its corresponding signed
bundle by type, mode, link target and regular-file digest. Each source,
reconstructed app and full fallback passed `codesign --verify --deep --strict`.

## Optional editor launches

On 20 December 2026, all six sandboxed release processes at kit
`1b735dfeeea0406c6bd0bbd15e6f05d4bf1cc5f6` rasterized a Flutter frame
with Impeller on Metal. Both sequences preserved the saved request, draft
and selection. Each process returned zero and emitted its versioned
`EDITOR_FRAME` marker. All six bundles still matched the signed originals
after exit.

| Sequence | 1.0.0 | 2.0.0 | 3.0.0 |
|---|---|---|---|
| Sequential | Extracted ZIP | Rebuilt from 1 → 2 | Rebuilt from 2 → 3 |
| Full recovery | Extracted ZIP | Rebuilt from 1 → 2 | Signed ZIP extracted after the damaged 2 → 3 delta failed verification |

The editor build produced a 299,518-byte first delta and a 221,078-byte
second delta. Its 3.0.0 ZIP measured 16,573,841 bytes. The direct 1 → 3
delta also reconstructed successfully and was checked offline.

Run with `--frames` in a logged-in Mac session. Only use a trusted source
revision. Each process opens a Flutter window briefly and exits without
input. The default command above never launches a bundle.

```sh
python3 -B tool/rehearse_sparkle.py --frames 1b735dfeeea0406c6bd0bbd15e6f05d4bf1cc5f6
```

This variant builds the [desktop editor fixture](../.github/probes/frame.dart)
in a disposable copy of the example. All three releases share a fresh
random bundle identifier. Each launch checks the identifier, App Sandbox
entitlement and signed tree, then invokes the executable directly from
that tree. The fixture creates its own temporary directory inside the
sandbox. Version 3 deletes that test profile on success. macOS may retain
the isolated app container.

The fixture waits for `waitUntilFirstFrameRasterized` and checks the
`EditableText` controller and saved request before reporting success. The
saved request stays `GET /requests` throughout. Version 1 saves a separate
draft with `?q=café` and a selection from 16 to 20. Version 2 restores
both, changes the query to `?q=chá` and reverses the selection from 19
to 16. Version 3 must restore that second edit and selection.

## Native installation and automatic relaunch

Run `python3 -B tool/rehearse_sparkle.py --native` in a logged-in macOS
desktop session. This mode uses the actual `MacUpdates` channel and
a loopback server. The harness starts v1 in a temporary sandboxed editor
with a unique identifier. The signed appcast advances after v2 restores
the editor and matches the expected signed application tree.

On 20 December 2026 the fixture introduced in `383b357` ran on macOS
27.2.1 with Flutter 3.50.3 and Sparkle 2.11.0. The initial run archived
kit `b20dd3f`. It served a 239,270-byte delta for v2 and deliberately
returned HTTP 404 for the second delta. Sparkle requested the 16,833,487-byte
v3 ZIP, installed it and relaunched the editor. The signed inventory matched
on all three frames. Both draft values and selections survived. The server
observed exactly two save callbacks and the final completion marker.

The [Getman dev pilot](https://github.com/thiagomiranda3/Getman/tree/80ee5e82bace95ab30497516ace9704b29e4ce4a/tool/update_pilot)
also ran with kit `b20dd3f`. Getman 203 flushed its tab, Sparkle installed
the 1,400,222-byte delta and 204 reopened the saved tab. The alternative
ZIP was 46,283,584 bytes. The separate launcher recovered from crash,
timeout, late exit, repeat failure and a corrupt signature.

## Release limits

Sparkle warned about mismatched signing identities on the ad hoc builds.
The native exercise uses a private application directory and disposable
keys. Developer ID, notarization, Gatekeeper and production hosting remain
unverified. The older `--frames` mode selects and launches each result
itself for offline reconstruction tests.
