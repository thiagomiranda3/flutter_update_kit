# Experimental macOS code push

This opt-in experiment selects Dart code before the first Flutter engine
starts. It uses the stock Flutter macOS runner, Swift Package Manager and
a conventional release build with an App.framework. It does not change
code in a running VM. Test only with disposable profiles and ad hoc builds.
Developer ID, notarization, library validation on distribution hosts and
store distribution have not been validated. Keep the platform protections
enabled. Use an ordinary signed app update when the experiment cannot run.

## Configure a disposable host

1. Generate a dedicated key with `fvm dart run bin/update_kit.dart keygen`.
   Redirect stdout to a protected file outside the repository. Copy only
   the base64 public key from stderr to the string
   `FlutterUpdateKitAOTPublicKey` in the runner Info.plist. Keep the
   Sparkle and module keys separate.
2. In the macOS runner import `flutter_update_kit` and replace the initial
   view controller construction with the following call, once on the main
   thread before any engine starts.

```swift
let flutterViewController = FlutterViewController(project: MacAOT.start())
```

3. In Dart, import `package:flutter_update_kit/macos.dart`. Await
   `MacAotUpdates.confirm()` after opening storage and rendering a healthy
   frame. A normal launch without a trial accepts this call. On a trial,
   wait for confirmation before staging another update.
4. Save the exact host release. Build a second release using the same SDK,
   host configuration, architectures, assets, plugins and build number.
   The command below compares both bundles and rejects host changes.
   Supply trusted builds from CI. Patches always target the installed base.

```sh
fvm dart run bin/update_kit.dart aot-patch Base.app Next.app 1 patch-1.bin < /secure/aot.key
```

Add `--adaptive` after the output filename for hosts built with the
version 2 decoder. Older hosts require the default version 1 format.
The publisher compares actual compressed wire sizes, including metadata,
before choosing same-offset XOR (v1), shifted XOR, relocated blocks or a compressed full
code image (v2). None of these choices can replace native host changes.

5. Fetch the patch as bounded bytes from a trusted location and call
   `await MacAotUpdates.stage(bytes)`. The [signed feed](#opt-in-to-a-signed-release-feed) can handle transport.
   The host controls scheduling. Choose an increasing sequence for each attempt,
   including retries. Close and reopen the app to try it.

For a disposable sandboxed host, resolve the path to the app before
launch. For example, use a resolved `/private/var/folders/…` path on macOS.
In the Getman pilot the equivalent `/var/folders/…` alias triggered a
sandbox extension warning even with the original embedded code. Keep
sandbox and quarantine settings intact.

## Build compatibility

Keep the exact original bundle. Xcode may change the runner's resource
seal when signing a new App.framework and generate a fresh build UUID for
a native asset even when its executable code is identical. For ad hoc
macOS builds the publisher runs `codesign --verify --deep --strict` on
both apps before accepting these specific metadata differences. It compares
the remaining bytes, including entitlement data. The engine must match
exactly. Unknown layouts or unrelated binary changes require a native
release. The patch still identifies the exact original runner on disk.
No build metadata is altered in either app.

## What happens on disk

The publisher signs a fixed-size header with Ed25519. It includes the
format version, sequence, target size and SHA-256 digests of the host
executable, Flutter engine, original App binary, target App binary and
compressed payload. Version 1 uses a raw DEFLATE stream of bytewise XOR
differences with a zero-extended or truncated base. Version 2 authenticates
two additional big-endian 32-bit words before the signature. Mode 1 applies
XOR to the matching prefix and aligns the remainder at the end, preserving
insertions verbatim. Its second word is the common prefix length. Mode 2
carries the full compressed code image with a zero second word. Mode 3 also has a zero second word.
It adds one big-endian uint32 source offset for every 1 KiB output block
before the XOR residuals. An offset of 0xffffffff selects a literal block.
The publisher searches byte-aligned displacements, including single-byte
insertions followed by deletions. An exact continuation of the previous
block needs no further search. The on-device format remains unchanged.
Only the original image supplies source data. The signed target size bounds
the table length and all reads are checked before reconstruction. This works best for
small changes at stable offsets. A layout change can make a patch large.
The format bounds inputs and output at 128 MiB each and currently buffers
them in memory. Measure latency, memory and transfer size for each build.

The loader checks the signature and base before decoding. It writes a
receipt plus the reconstructed executable in Application Support, then
atomically records the pending sequence. Only one process owns the store.
At boot, it revalidates the signed receipt and executable, copies resources
from the installed framework and verifies the reconstructed framework with
macOS. Disk, memory or descriptor pressure during preparation leaves the
pending patch available for a later launch. Invalid receipts consume their
trial. The loader commits the journal before loading any candidate code
and asking Flutter to use that bundle. It never edits the installed app.
Each launch recreates a temporary framework. The next owner removes it.

Use `MacAOT.start(reserveBytes: 128 * 1024 * 1024)` to keep a 128 MiB
margin on the Application Support volume. Zero disables this preflight.
The stage estimate covers the receipt, executable and a 1 KiB journal.
The launch estimate counts all regular files copied from the installed
framework, the atomic replacement executable and the journal. Symbolic
links are not followed. Logical file sizes can overestimate cloned data
and exclude filesystem overhead. Keep the download reserve separate.

If the probe fails or cannot leave the requested margin, staging reports
`capacityUnavailable` or `insufficientSpace` through the existing
`aot_rejected` error. A pending or confirmed launch instead runs bundled
code and preserves the selected sequence. A later launch retries when
space is available.

If the trial exits before confirmation, the next launch chooses the last
confirmed patch or bundled code. A damaged confirmed patch falls back to
the verified predecessor or bundled code. If the loader runs out of disk
space, memory or file descriptors while loading confirmed code, it starts
the bundled app and retains the confirmed selection for the next launch.
A hang still needs process termination. This
mechanism cannot reverse data migrations, detect failures after confirmation
or protect against deletion of the local sequence ledger. Keep changes
backwards compatible. A missing key or unreadable state leaves the base
app available. Use the separate whole-app supervisor for process monitoring
and app-owned data snapshots.

## Reproduce with Getman

From the Getman dev checkout run
`python3 tool/update_pilot/run.py --aot --local-kit ../flutter_update_kit`.
The pilot uses disposable keys, loopback transport and an isolated sandbox.
The test changes only Getman's version parser in a disposable checkout.
It identifies the executing code from the prefixes the parser accepts.
For distribution planning, see [signed feeds](#opt-in-to-a-signed-release-feed)
and [the build configuration](#one-step-publishing-plan). The pilot stages
the patch directly to isolate loader behavior from network transport.

## Experimental Windows and Linux code-only slots

The `runner-patch` command targets unpacked Flutter bundles. Windows uses
`data/app.so`, Linux uses `lib/libapp.so`. Build, sign and stage on the same
OS. Pass `--adaptive` after the output filename only for runners that
support relocated blocks. Without it the original three codecs are used. Keep the runner, engine, mode bits, plugins and assets constant. A
change elsewhere requires the platform installer. Symbolic links are
excluded from this initial format. The publisher compares compressed
same-offset XOR, a prefix-aligned shift for size changes and the compressed
full code image. It chooses the smallest. The macOS format stays separate.

```sh
fvm dart run bin/update_kit.dart runner-patch linux demo demo old new 1.0.0 1.0.1 out.bin < /secure/key
```

Ship the base signature from the existing seal command with the trusted
launcher. The host downloads a bounded patch from the release channel.
Pin the expected target version from verified release policy and provide a
private, writable staging directory outside the base and journal.

```dart
final trial = await stageRunnerPatch(
  supervisor: supervisor, base: installed, staging: stagingDirectory,
  target: 'linux', version: '1.0.1', patch: downloadedBytes,
  freeBytes: availableBytes, // from preflight.dart
);
final outcome = await supervisor.run(installed, trial);
```

The standard runner reads the reconstructed library in a fresh, verified
copy of the application tree. Local disk usage includes that copy.
The optional space check counts the unchanged files and the exact size
of the new code image. The worker reads the original in place and writes
directly to the new slot. A smaller revision no longer needs enough space
to duplicate the larger original. Unix file permissions are restored after
reconstruction, including for read-only code. The launcher checks both complete inventories, including the platform trust
callback configured on the supervisor. Keep both slots available and call
`reportHealthy()` after startup. The launcher owns rollback and probation.
Production validation on signed Windows and Linux distribution builds
and long-term cleanup of application slots remain open.

Pass `reuseStaged: true` on the first call and on retries under the same
private staging parent to avoid repeating reconstruction. Keep one writer
and treat published directories as immutable. The directory name derives
from the signed header, including the base seal and payload digest. Only
a completed tree is renamed into that location. The caller still supplies
the patch and checks current release policy. A retry verifies the payload,
both installations, configured native trust and any disk reserve. A damaged
or linked directory is rejected and left for inspection. The default
continues to produce a separate directory per attempt.

### Recover a confirmed Flutter runner

The [Windows job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50547686561/job/155969478664)
and [Linux job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50547686561/job/155969478655)
built two versions of a small Flutter release fixture on each platform.
The signed code updates were 87,051 and 98,121 bytes respectively. These
sizes reflect the fixture, not a typical production patch.

The reconstructed 2.0.0 rendered a frame, migrated a copy of the draft
and confirmed. On its next launch it wrote another edit to that profile,
reported readiness and exited with code 17 during probation. The launcher
restored 1.0.0 with its original draft. The test read the newer edit from
the preserved profile after rollback. Both jobs used disposable publisher
keys and simulated HTTP, without exercising production OS signing.

### Run the Getman desktop pilot

Run **Getman desktop recovery** in GitHub Actions to build the pinned
[Getman dev revision](https://github.com/thiagomiranda3/Getman/commit/80ee5e82bace95ab30497516ace9704b29e4ce4a)
on Windows and Linux. It also runs when the workflow or its Getman
entry point changes on main. The two jobs use disposable checkout
directories, keys and application profiles. No artifact is published.

1. Build the original version parser and a second Dart image that accepts
   a leading v. Keep all native libraries and assets from the first build.
2. Exercise a missing patch with an inert fallback, then stage the signed
   code image twice. The second attempt allows no additional copy space.
3. Create a Getman vault with a test passphrase. Persist a saved request
   in the protected collection and an independent draft. Migrate a copy,
   change its vault passphrase and confirm the patched program.
4. Edit both records on the next launch and force exit 17 after readiness.
   Recover the old profile with its original passphrase, then inspect
   the preserved copy with the changed passphrase in a separate process.

With kit `c4932b5` the
[Windows run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50554012803/job/155989248561)
rendered a patch of 807,169 bytes and the
[Linux run](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50554012803/job/155989248910)
rendered a patch of 655,038 bytes. Both recovered the original records
and verified the newer edits separately. Each launch checked for the
vault collection store and the absence of a plaintext collection store.
The independent draft is outside the vault. This exercise checks data
continuity across releases. It does not assess encryption.

The workflow also measures transfer between the two Getman builds using
the repository's Inno Setup script on Windows and disposable DEB and RPM
fixtures on Linux. It exercises [installer reuse](MIGRATION.md#measure-two-installer-builds-offline)
and checks the assembled bytes. The Windows step stops before launching
Inno Setup. On Linux the package test also installs 1.0.0 under private
package roots, seeds a disposable vault, passes 2.0.0 through a private
desktop handler and installs the received package. It checks the package
database and installed runner, engine and AOT files at both versions.
After migration the second process opens the same profile again and checks
the new passphrase, saved request and draft. Each package format has a
separate profile. No system package database is modified.

A separate Linux step repackages the same two builds without internal
compression using [dpkg-deb](https://manpages.debian.org/testing/dpkg/dpkg-deb.1.en.html)
`-Znone` and [RPM](https://rpm.org/docs/latest/man/rpm-payloadflags.7)
`w.ufdio`. The comparison then measures signed FastCDC maps with Zstandard
frames, with and without a previous file. Only the ordinary packages are
installed. The uncompressed installer is also the fallback a client may
have to download, and remains the required size for local staging.

From kit `687aa65` the pilot serves its signed test feed and patch over
loopback HTTPS with a private CA scoped to the client. It uses an
instrumented entry point, a copy of Getman and temporary profiles.
The distributed app and its production feed stay unchanged.

On Linux the workflow uses the compiled `bin/launch.dart` executable.
For a manual Windows run at `93d650e` it signs the runner, destroys
the temporary private key, temporarily trusts the public test certificate
on the disposable VM and verifies the Authenticode signer. It pins this
certificate for the external launcher and removes the trust entry after
the test. Windows push runs without a test certificate verify the refusal
and then exercise recovery through the in-process supervisor.

The 20 December 2026 manual run used Getman `80ee5e82` and kit `93d650e`.
The [Windows job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50637545697/job/156250118639)
applied a 932,374-byte patch. The [Linux job](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50637545697/job/156250118389)
applied 753,377 bytes. The external launcher selected the candidate after
migration, then the original after exit 17 on each OS. The probe read
the original and retained requests and drafts from both profiles. These
are instrumented builds. Distribution credentials and the production feed
still need an independent trial.

At `be1258a` the [Windows](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50643166982/job/156267745609)
and [Linux](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50643166982/job/156267745943)
pilots also copied the launcher beside the application in a separate
directory. Windows signed and pinned both executables on the disposable
VM. After rollback the test added an unexpected file to each slot. The
launcher refused to run either tree with exit 78. The supervisor restored
only the selected base from a clean sibling directory. The damaged tree
remained available and the journal was unchanged. An offline launch then
confirmed the saved request, original draft and newer edit. This used a
private fixture and left the distributed Getman build unchanged.

With Getman dev `dacd399e` and kit `0b0d4e2`, the
[Linux pilot](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50556591974/job/155997282920)
measured these response body bytes, excluding manifests. The last two
columns use the uncompressed package as the reconstruction target.

| Format | Ordinary package | Ordinary FastCDC with prior file | Uncompressed package | Zstd frames with prior file | Zstd frames without prior file |
| --- | ---: | ---: | ---: | ---: | ---: |
| DEB | 13,005,322 | 13,005,322 | 40,294,592 | 8,237,127 | 16,057,332 |
| RPM | 13,023,696 | 9,656,723 | 40,255,078 | 8,238,235 | 16,056,519 |

Each frame transfer took three requests with a previous file and five
without one. A client missing the previous file downloaded more than an
ordinary package. Measure both paths before changing the packaging format.
Compare two local packages with
`fvm dart run tool/compare_installers.dart --zstd /usr/bin/zstd old.deb new.deb`.

The [Windows pilot](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50556591974/job/155997282772)
transferred 8,450,648 bytes with FastCDC or 9,992,297 with fixed blocks
for a 30,963,817-byte Inno Setup file. The separate AOT patches were
810,259 bytes on Windows and 739,146 on Linux.

The following earlier measurements used Getman dev `96a01116` with one
parser change and the packaging settings of that pilot. The installer figures are response body bytes
from the simulated server, excluding manifests. The code patch is
a separate signed artifact. Each installer was reassembled and checked
against the signed digest before measuring the next strategy.

| Getman package | Complete | Fixed blocks | FastCDC | AOT patch |
| --- | ---: | ---: | ---: | ---: |
| [Windows Inno Setup](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50550783790/job/155979222254) | 30,872,514 | 9,900,994 | 8,812,128 | 1,000,343 |
| [Linux DEB](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50550783790/job/155979222692) | 12,901,404 | 12,901,404 | 12,901,404 | 749,022 |
| [Linux RPM](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50550783790/job/155979222692) | 12,917,668 | 12,917,668 | 12,917,668 | 749,022 |

The Windows fixed map required two GETs and FastCDC used nine. Both
Linux package formats required one full GET under either strategy.
Measure your final compressed packages before selecting a strategy.
The tables do not establish production distribution trust.

### Measure staged runner memory

The worker writes 256 KiB at a time into a private copy. It retains up to
eight 64 KiB pages from the original code file and a four-byte source
offset per 1 KiB of relocated output. The compressed patch, runtime,
verification and I/O buffers also contribute to process memory. The
launcher still authenticates the complete staged directory.

Use a fresh directory for the first command that writes the fixture.
Keep publishing and staging in separate processes.

```sh
fvm dart compile exe tool/measure_runner.dart -o build/measure-runner
build/measure-runner build/runner-fixture path/to/old-image path/to/new-image
build/measure-runner build/runner-fixture
```

On a local macOS host, six alternating pairs of compiled Dart processes
compared `1584494` and `6912b0d`. The fixture used the Linux directory layout
with two 30,651,504-byte Getman dev macOS AOT images as opaque test data.
Each run verified the same 2,324,350-byte block patch and the resulting
bundle. Median process peak RSS fell from 173.8 MiB to 29.8 MiB. Median
staging time increased from 374.6 ms to 388.6 ms. Filesystem caches were
warm. The probe does not execute the fixture or measure application startup.
The Windows and Linux CI jobs separately exercise native Flutter launches.

To compare a fresh copy to reuse, run the same compiled probe with
`build/measure-runner build/runner-fixture --reuse` once to populate the
fixture, then alternate the command with and without `--reuse`. The
`newTrees` count should be zero for a repeat and one for a fresh copy.
Only use this flag with the disposable fixture directory.

On the same 30,651,504-byte fixture with kit `ccf378c`, eight alternating
pairs of fresh processes gave medians of 406.3 ms to stage from scratch
and 327.7 ms to reuse the verified tree. Peak process RSS medians were
36.3 and 29.6 MiB respectively. Reuse did not create another copy of the
image. These measurements exclude reading the patch from disk and do not
predict network savings.

### Estimate per-file changes in an unpacked build

Run `fvm dart run tool/compare_trees.dart OLD_DIR NEW_DIR` on two
self-contained trees. The probe hashes both trees, records additions,
removals and permission changes, and measures the existing adaptive AOT
codec separately for each new or modified file. It decompresses each
candidate into scratch storage and compares its digest with the target.
It rejects links and files larger than 128 MiB. Windows permission bits are
ignored. No executable is launched and no update package is emitted.

For a local experiment, use the two Getman AOT images above as opaque data
in three separate folders, each with an image and a Rust library. Folder A
contains the old image. B and C contain the new one. Build three copies
of Getman's `native/getman_core` with `cargo build --release --locked --offline`
on macOS, varying the chunk limit in `src/lib.rs` from 4096 to 6144 to
8192. Copy only the resulting dylib into each respective folder.

| Comparison | Full changed files, deflated separately | Delta bodies | Estimated compressed index | Estimated total |
|---|---:|---:|---:|---:|
| A to B | 12,540,887 | 2,328,181 | 245 | 2,328,426 |
| B to C, Rust only | 150,904 | 4,333 | 142 | 4,475 |
| A to C, skipping B | 12,540,872 | 2,324,305 | 248 | 2,324,553 |

For these inputs a direct delta saved 8,348 bytes over the two steps.
The numbers exclude delivery overhead, signatures and installation costs.
These are partial build trees. The index is an estimate and the data
does not establish the size of a distributable installer. Ship native
library changes through the ordinary signed installer path.

## Opt in to a signed release feed

Configure UpdateKit with the original bundle's semantic version as
`current`, a build-specific `abi`, and a feed public key independent of
the runner key. Keep an installer or Sparkle available for every release.
An ordinary `check()` still returns that native offer, including on older
clients. Use the extra path only in a desktop app with a configured loader,
after user consent. Do not schedule simultaneous automatic downloads.

```dart
final offer = await kit.check();
if (offer != null && await confirmWithUser(offer)) {
  final staged = await kit.stageAot(
    offer,
    runningVersion: compiledVersion,
    stage: MacAotUpdates.stage,
  );
  if (staged) {
    await offerRestart();
  } else if (isNewerThanRunning(offer, compiledVersion)) {
    await presentNativeUpdate(offer);
  }
}
```

Use the executing code's semantic version for `compiledVersion`. The
original app bundle version remains unchanged after a successful patch.
For Linux and Windows the callback should call `stageRunnerPatch` with the
pinned supervisor key and `offer.release.version`, then register the
verified candidate with the launcher. Keep the base immutable.

After a transport interruption, a saved prefix with a valid validator can
resume on the next attempt. With `freeBytes` configured, the download
preflight counts the missing bytes and the configured reserve. A server
that rejects the range or a reconstruction that fails verification forces
a new full-size space check. The separate staging volume still needs enough
room for its own copy.

The signed descriptor requires a positive policy sequence, ABI, exact
baseline and a bounded `.aot` file. The client enforces the transfer length
and rechecks the digest and local policy before handing bytes to the
runner. The runner verifies its own signature and baseline. A false return
means the patch was ineligible. Check the executing version before
offering a full build. A patched host can already be up to date. Exceptions include
cancellation, revocation, network errors and rejection by the runner.
Surface the error and recheck policy before requesting a native fallback.
By default the local policy reflects the last verified check. Set
`recheckAot: true` on UpdateKit to require an online check immediately before
the code transfer and again before handing it to the runner. Both checks
require the complete approved release, including its sequence. A changed or
withdrawn offer results in `AotDelivery.changed` from `stageAotOrFallback`
or a `StateError` from `stageAot`. Unreachable feeds and signature errors
propagate. No native fallback is dispatched after a failed recheck.
This cannot detect changes published after the final response.
Staging does not start or confirm code. Keep checking for rollback after
restart and confirm only after the new process is healthy.

### Recover a missing code patch on desktop

While the fallback confirmation is open, `kit.cancel()` releases the
operation with `RequestAbortedException` even if the host never returns
a decision. Dismiss any dialog owned by your app. A late acceptance or
error cannot revive the transfer or replace a newer check. Once a runner
or native installer takes control, its own lifecycle applies.

Use `stageAotOrFallback` for an approved, newer offer
with a patch. Keep the ordinary download scheduler disabled for this kit.
In this macOS example the host supplies the confirmation dialogs and the
Sparkle handler. A Linux or Windows host supplies its runner staging callback
and may pass `reuseFrom` for a differential installer download.

```dart
final offer = await kit.check(manual: true);
if (offer != null &&
    offer.release.aot != null &&
    await approveCodeUpdate(offer, compiledVersion)) {
  final result = await kit.stageAotOrFallback(
    offer,
    runningVersion: compiledVersion,
    stage: MacAotUpdates.stage,
    approveFallback: (native, reason) =>
        askBeforeFullUpdate(native.release, reason),
    onSparkle: (native) => checkMatchingAppcast(native.release),
  );
  if (result == AotDelivery.patchStaged) await offerRestart();
}
```

Windows and Linux hosts may opt into `preferSmallerTransfer: true` on
`stageAotOrFallback`. With a compatible patch the kit compares the remaining
patch bytes to its local installer estimate, including any `reuseFrom`
file, shared chunks and resumable prefixes. If the installer is smaller or
ties, the kit requests separate approval with
`AotFallbackReason.incompatible`, the existing relative size reason.
Declining ends the attempt. The default keeps preferring a compatible
patch smaller than the complete installer. Sparkle is unaffected.

An estimate assumes working range requests and intact local data.
Download rechecks the files after approval and can fall back to the full
installer. Only offer that choice when a full download is acceptable.

Set `maxTransferBytes` on `stageAotOrFallback` to share a payload
allowance across a Windows or Linux patch and any approved installer.
Bytes already received during an interrupted patch reduce the remaining
allowance for the installer. A refusal raises `TransferLimitException`
and cannot initiate a new fallback. Approval never resets the limit.
The progress rate and transferred counter describe the current artifact.

For example, an interrupted 5 MiB patch that already transferred 2 MiB
leaves 8 MiB of a 10 MiB allowance for the installer. This excludes
metadata and protocol overhead. See [download limits](MIGRATION.md#limit-a-download-on-a-metered-network).
On macOS pass a limit to `stageAot` and handle Sparkle independently.
`stageAotOrFallback` rejects a combined limit for a Sparkle release.

The host should compare `compiledVersion` to the offered version before
asking for approval. The helper rejects older or equal versions. It keeps
one operation in flight through the callbacks, so use independent UI and
platform APIs there. For a native fallback, present the full file size
when available. Sparkle selects its own build. Verify it separately.

| Result | Host action |
| --- | --- |
| `patchStaged` | Save work and offer a restart. Check health on the next launch. |
| `installerStaged` | Use the ordinary exit guard with the approved release. |
| `sparkleRequested` | Observe the native updater events for the installation outcome. |
| `declined` | Leave the app running. |
| `changed` | Review a fresh offer if the user wants to continue. |

The fallback can follow an incompatible patch, a missing asset or exhausted
network retries. The kit checks the signed feed immediately before and
after the fallback decision. A different release at the same version also
invalidates approval. Cancellation, insufficient space, a digest mismatch
and errors after entering the runner propagate to the host. A runner that
loses its response may have already staged code. Inspect its status before
trying again.

## One-step publishing plan

In the repository checkout, add an `aotBuild` object to a normal `build`
configuration. Keep source snapshots separate from the compiled bundles.
For example, this Linux configuration expects the unpacked releases and
a separate complete AppImage. Replace the sample paths and identifiers.

```json
{
  "app": "demo",
  "channel": "stable",
  "target": "linux-x64",
  "version": "1.1.0",
  "baseline": "1.0.0",
  "abi": "demo-linux-x64-runner-v2",
  "sequence": 17,
  "base": "src-before",
  "next": "src-after",
  "out": "release",
  "installer": "packages/demo.AppImage",
  "aotBuild": {
    "installed": "bundle-before",
    "updated": "bundle-after",
    "entry": "demo"
  }
}
```

With this option, the CLI reads **two distinct** base64 seeds on separate
lines from stdin, first the feed key, then the runner key. Keep private key
files outside the checkout and never include them in release snapshots.

```sh
{ cat /secure/feed.key; echo; cat /secure/runner.key; } |
  fvm dart run bin/update_kit.dart build release.json
fvm dart run bin/update_kit.dart verify release/update.json "$FEED_PUBLIC_KEY"
```

The source planner first prefers eligible overlays or registered modules.
For native changes the bundle planner attempts a signed code-only file.
It retains the native delivery alone if the host changes or the patch would
cost at least as much as the installer. Set `aotBuild.nativeBytes` to a
smaller measured native download cost when there is a differential installer.
For a [choice of installer maps](MIGRATION.md#choose-a-range-map-automatically),
set `autoMapFrom` at the top level. To keep a specific map and measure
its transfer for the AOT decision, set `aotBuild.previousInstaller` to the path
of the exact previous installer or AppImage used as the seed by your
clients. Keep it separate from the current installer and outside the
release output. A missing seed or self-comparison stops the build.
The publisher emits `installerBytes`, `installerRequests` and
`differential` alongside its decision. It models HTTP ranges with no cache, no
interrupted file and no retries. With `autoMapFrom` and `zstdPath`, the
comparison includes compressed frames when they win automatic selection.
The explicit `aotBuild.previousInstaller` estimate uses plain ranges. A compacted catalog
without the map costs the full installer size. A lower explicit
`nativeBytes` still wins. Zero is valid for a complete local reconstruction.
The estimate represents that baseline only. Clients lacking the seed can
still need the full installer. The previous file is never added to the
release by this option.

On macOS use `"sparkle": true` instead of the installer field, point both
bundle paths to .app directories, omit entry and enable `"adaptive": true`
only inside `aotBuild` for hosts with a version 2 decoder.

Publish all files returned by verify. The optional patch is included in
the draft. Promotion to a different semantic version drops the patch,
since a new code identity requires a new attestation. For separated signing
jobs, the `sign` command accepts an existing `aot` file path with a single
feed seed. The consuming runner still authenticates that file independently.

## Recovering a macOS code revision

Runners built with the new journal retain the last confirmed patch when
a later trial is confirmed. If the active slot is missing, damaged or
incompatible, the loader tries its predecessor before the bundled code.
It rechecks that slot independently. The previous ledger format remains
readable. The highest observed sequence never decreases.

```dart
final state = await MacAotUpdates.status();
final selected = state.pending ?? state.trial ?? state.confirmed;
if (selected != null && await approveRollback(selected)) {
  await MacAotUpdates.rollback(selected);
  await saveWorkAndOfferRestart();
}
```

A pending withdrawal cancels the next trial. Withdrawing a running trial
or confirmed revision takes effect at restart. A stale selection fails
without altering the journal. Inspect `running` to distinguish the loaded
image from the next boot selection. Resume staging after restart.
The loader changes code only. Keep application data compatible with the
retained version or arrange migration snapshots separately.

### Reproduce patch selection

Run `fvm dart run tool/compare_aot.dart BEFORE_IMAGE AFTER_IMAGE`
against the two regular App binaries under `App.framework/Versions/A`.
The JSON report includes each candidate's compressed size with its macOS
header, encoder time, peak process RSS through encoding and a byte
reconstruction check. Peak RSS includes the Dart VM, JIT and both input
buffers. Measure release builds on the same machine for useful comparisons.
This command neither signs nor executes the input images.

### Measure verification on macOS

Compile the probe with the same Swift verifier as the host. Replace
`getman` with the executable basename inside the app's `Contents/MacOS`.
Use a disposable local directory and the public key of the AOT signer.
The first invocation prepares an offline receipt in a **new** file.
Run the second invocation several times in separate processes.

```sh
mkdir -p build
xcrun swiftc -O macos/flutter_update_kit/Sources/flutter_update_kit/AOTPatch.swift \
  tool/measure_receipt.swift -o build/measure_receipt
build/measure_receipt Base.app getman patch.bin "$AOT_PUBLIC_KEY" build/receipt.bin
build/measure_receipt Base.app getman build/receipt.bin "$AOT_PUBLIC_KEY"
```

Each process reports the authenticated sequence, reconstructed image
size and peak RSS in bytes. The first reports `stageMicroseconds` for
reading, validating, reconstructing and writing the receipt. Subsequent
invocations report `verifyMicroseconds` for reading and verifying it. The probe never loads the image. It excludes temporary
framework creation, platform code validation, engine startup and rendering.
Keep the receipt private and outside the application bundle.

For the preparation step, a local macOS comparison of `3aad02e` and
`87540d9` used a 2,059,946-byte patch and a 30,651,504-byte output image.
After one warm-up per implementation, nine alternating pairs of optimized
processes produced byte-identical receipts. Writing the prefix and image
separately reduced median process peak RSS from 97.4 to 68.2 MiB. Median
preparation time went from 80.2 to 76.5 ms. The new writer synchronizes
the file before publishing it by rename. The test excludes the Flutter
engine, method channel, journal commit and application launch.

In one local comparison the previous and streaming verifiers used the same
signed receipt, Getman code image, Flutter engine and a fixture runner.
After one warm-up, nine alternating optimized runs per variant gave the
following medians. These measurements describe this machine and build.

| Verifier | Read and verify | Peak process RSS |
|---|---:|---:|
| Full-file reads | 50.6 ms | 123.3 MiB |
| 256 KiB reads | 44.2 ms | 36.6 MiB |
| 1 MiB reads | 46.3 ms | 39.1 MiB |
| 2 MiB reads | 44.3 ms | 40.0 MiB |

The full Getman dev pilot measured three fresh processes per build with
revision 302 already confirmed. Median peak RSS through the first Flutter
frame fell from 251.3 to 163.5 MiB. Median time from process launch through
`endOfFrame` rose from 327 to 366 ms. The two builds also used different
launch paths. Caches were warm. This run cannot attribute the difference
in frame time to the verifier or predict cold starts.

### Two confirmed revisions and recovery in Getman

A local ad hoc macOS release test used Getman dev at `5fa4000d` and kit
`7159f42`. This expanded the disposable version-parser pilot with signed
feed responses over loopback, a collection request and a separate tab draft.
The test changed both request bodies in each healthy revision. The installed
runner, Flutter engine and original App image stayed byte-identical.

* The first 302 trial exited before confirmation. The original 301 reopened
  the saved and draft values and accepted a higher signed sequence.
* After confirming 302 and then 303, an offline manual rollback selected
  302. Damaging that receipt forced the original 301 on the following launch.
  Both recovered processes read the distinct saved and draft values from 303.
* The run made 18 launches, including one deliberately terminated trial.
  All 16 healthy reopens checked both persisted values. This exercise used
  compatible data formats. For schema changes, use profile snapshots.

The patches measured 2,109,575 and 2,108,837 bytes against a 31,094,288-byte
uncompressed base code image. These figures exclude the signed feed and
do not measure savings against a compressed full installer.

| Running revision | Launch to first rasterized frame | Peak RSS through frame |
|---|---:|---:|
| 301 bundled | 255 ms | 159.8 MiB |
| 302 confirmed | 339 ms | 176.4 MiB |
| 303 confirmed | 349 ms | 175.9 MiB |

Each row is the median of three fresh processes on the same warm machine.
The parent recorded wall time just before starting the process. Dart sampled
the time and process high-water mark after the first frame rasterized.
This includes framework preparation, code validation and app initialization.
The expanded fixture was local. The stock pilot above tests the loader alone.

### Withdraw a patch during a Getman download

A second local pilot used Getman dev `96a01116`, kit `acde996`, a separate
application identifier and ad hoc signing. The adapter checked a new
temporary GET authorization for each request and served the signed data
from loopback. With `recheckAot: true`, an isolated profile fetched the
offer, checked it again before transfer, downloaded the patch, then
received a signed withdrawal on its fourth request. The result was
`AotDelivery.changed` with zero temporary download files. No fallback was
accepted. A separate profile was used for the successful updates so the
test never needed to ignore a recorded withdrawal.

The main profile also exercised a missing patch and a vetoed native
fallback. It recovered from an unconfirmed 302 trial, then confirmed 302
and 303. After offline rollback to 302 and damage to its receipt, 301
reopened the saved request and independent draft last written by 303.
All 16 healthy reopens verified both values across 18 launches, including
one forced exit. The original executable, Flutter engine and bundled code
hashes remained unchanged and the final deep code signature check passed.

| Revision | Patch bytes | First rasterized frame | Peak RSS through frame |
|---|---:|---:|---:|
| 301 bundled | — | 330 ms | 143.4 MiB |
| 302 confirmed | 2,300,895 | 384 ms | 175.5 MiB |
| 303 confirmed | 2,321,600 | 405 ms | 175.4 MiB |

The table uses the median of three warm starts per revision. Both patches
targeted the same uncompressed 31,225,488-byte bundled image. These figures
exclude the feed. Live bucket access, release signing and notarization
remain separate validation steps.

### Defer activation under disk pressure in Getman

Getman dev `96a01116` with kit `cd50cd3` ran 21 times in a disposable
macOS release sandbox. Three processes asked `MacAOT.start` for a
`UInt64.max` reserve and checked the ledger before opening any user data.
The other launches used 1 MiB. This exercises a denied preflight without
filling a real disk or inducing a write failure.

| Denied operation | Observed state while running bundled 301 | After lowering the reserve |
|---|---|---|
| Stage sequence 1 | Rejected with `insufficientSpace`, highest still 0 | The same patch staged successfully |
| Try sequence 1 | Pending 1, no active trial | 302 started and the forced crash triggered recovery to 301 |
| Load confirmed sequence 2 | Confirmed 2, highest 2 | 302 resumed without a new transfer |

The other 18 launches included the forced crash and 17 rasterized frames.
All 16 reopens with a frame preserved the saved request and draft, including
recovery through 302 to 301 after editing both in 303. The final deep
signature check passed. The two code revisions used patches of 2,264,053
and 2,271,846 bytes against a bundled image of 31,225,488 bytes.

### Recover code after changing a Getman vault passphrase

A local macOS pilot used Getman dev `dacd399e` with kit `c4932b5` and
one disposable profile shared by three compatible releases. Revision 302
changed the vault passphrase after unlocking the original collection.
Revision 303 edited both the saved request and the independent draft.
A manual rollback to 302 and recovery to bundled 301 after receipt
damage both opened the vault with the **new** passphrase and recovered
the 303 edits. This depends on older code still understanding newer data.
Use separate profiles for incompatible migrations.

The 21 launches included three simulated space denials, one forced exit
and 17 rendered frames. All 16 reopens with a frame verified the saved
request and draft. The first six vault opens used the original passphrase
and the remaining eleven used the rotated one. The two signed patches
were 2,294,026 and 2,304,421 bytes against a bundled image of 31,865,072
bytes. The bundle fingerprints stayed unchanged and the final deep
signature check passed. The local build used ad hoc signing, a loopback
feed and disposable keys. Notarization remains untested here.
