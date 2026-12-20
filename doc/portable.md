# Move a supervised installation

These instructions use `0.3.0-dev.4`. A portable update
has its own detached bundle signature. The host must obtain approval and
verify the distribution policy for the intended app, channel, version and
target before staging. The portable launcher does not poll a server, verify
a feed or extract untrusted archives.

## Prepare a Windows distribution

1. In the Flutter host, keep writable data in the directory named by
   `Platform.environment['UPDATE_PROFILE']`. Call `reportHealthy()` from
   `package:flutter_update_kit/supervisor.dart` once the frame and persistent
   services are ready. Use a runner with a working stdout handshake.
2. Produce the Flutter release with its [public settings](project.md).
   Sign the native runner with the distribution certificate before export.
   On Windows, run these commands from the kit checkout in cmd.exe
   with a provisioned Flutter SDK, Python 3 and a separate protected key.

```bat
fvm dart build cli --target=tool/portable.dart --output=build/portable
fvm dart run bin/update_kit.dart export windows-zip C:\demo\build\windows\x64\runner\Release C:\exports\v1 C:\demo\update_kit.yaml demo.exe
powershell -NoProfile -Command "Expand-Archive C:\exports\v1\app.zip C:\exports\tree1"
fvm dart run bin/update_kit.dart seal C:\exports\tree1 example.desktop 1.0.0 demo.exe < protected-seed
```

3. Copy the **entire** launcher bundle from `build/portable/bundle`. Place
   the extracted tree in `bin/versions/1.0.0` beside the external launcher.
   Create `bin/data/original` for this installation, even when empty.
   Keep the seal output outside the signed tree. Provide `bin/portable.json`
   with the trusted launcher through an authenticated installation channel.

```json
{
  "app": "example.desktop",
  "entry": "demo.exe",
  "version": "1.0.0",
  "signature": "<base64 output from seal>",
  "publicKey": "<base64 Ed25519 public key>",
  "certificate": "<40 hex digits of the Authenticode signing certificate>",
  "reserveBytes": 67108864
}
```

4. Start `bin\portable.exe` as a regular user. Protect the launcher,
   configuration, version directories, lock files, profiles and journal
   against modification by others. Choose a writable local volume that
   supports exclusive file locks and atomic renames. Never launch from
   untrusted media or allow another process to bypass the launcher.

## Apply an approved update

Export, extract and seal the next release independently on the same target
OS. Use a higher numeric three-part version even after a rejected update.
Close the running app and wait for the launcher to exit. Extract the
approved archive to an isolated directory **outside** the installation,
using an extractor that rejects links and path traversal. Supply its
detached signature and version after checking the distribution policy.

```bat
bin\portable.exe --stage C:\incoming\tree2 2.0.0 "%SIGNATURE%"
bin\portable.exe
```

The launcher locks the installation, checks space for the payload and
profile snapshot, copies regular files to private staging and checks the
complete inventory and native trust. It commits a relative version pair
last. The next launch checks the signatures again and runs a trial with
a separate profile. A failed trial returns to the previous installation
and profile. The rejected copy remains available for manual recovery.
Review retained copies before removing any user data.

Move the entire launcher bundle while stopped. Preserve every file, mode,
empty profile directory and permission. After a disconnect, remount the
original installation and retry. Avoid a second staging operation until
the previous trial has been resolved. Startup failures can signal damaged
media. Restore the complete backup if journal or slot data is missing.

The launcher writes the initial journal atomically before copying a first
trial profile. If `journal.json` is missing and a later base or a
`data/trial-*` directory survives, startup and staging stop. Preserve the
whole directory before recovery. Avoid deleting trial profiles to force
startup. Without the journal, slots or any surviving profiles the launcher
cannot distinguish total state loss from a fresh installation.

On Linux the same launcher can supervise an extracted, signed executable
tree. Preserve POSIX modes and use a matching Linux seal. For a single
self-replacing AppImage, use the [existing installer flow](../MIGRATION.md#package-a-linux-appimage).

## Evidence and limitations

Run `fvm flutter test --no-pub test/portable_test.dart test/supervisor_test.dart`.
The POSIX test launches actual shell children, moves the installation,
rolls back a failed trial and compares original, edited and failed profiles.
Other cases simulate missing storage, read-only permissions, an unmounted
staging tree and low space. This does not validate physical removal, a
production Windows certificate, or Windows desktop stdout plumbing.

## Exercise an actual volume on macOS

On a development Mac, run this optional probe as a normal user. It creates
a fresh 32 MiB HFS+ disk image under a private temporary directory, mounts
it without opening Finder and detaches only that image. It requires
`hdiutil` and uses disposable signed shell fixtures. The test callback
returns true for the disposable fixtures. Do not use it to assess
distribution trust.

```sh
fvm dart run tool/portable_volume.dart --isolated-disk-image
```

Two runs on 20 December 2026 with the `94d48a3` library measured
32,722,944 free bytes. Staging a signed 40 MiB payload failed before
activation. After remounting the volume read-only the OS returned EROFS.
Both attempts preserved the only selected version and the original draft.

For a separate installation the probe detached the source volume after
resolving the source and before the first copy. Version 1 still opened the
draft. A new attempt with the source remounted succeeded. Version 2 opened
the draft after the volume was detached again. The test covers filesystem
disappearance. Physical device failure or loss of power while the controller
is writing requires a separate hardware test.

A follow-up rehearsal also forced actual ENOSPC on the 32 MiB HFS+
image. A stale capacity estimate let staging begin. The failed write left
no partial tree and v1 opened the original draft. A second installation
held a 12 MiB document and 12 MiB of filler. An independent copy failed
with OS error 28. With the same stale estimate, the launcher discarded
the incomplete migration, ran v1 and kept v2 eligible. Removing the
filler and reopening activated v2. Both document copies matched every
byte. This is a filesystem test on a disk image. It cannot simulate a
controller losing power mid-write.

## Standard user on Windows

On 20 December 2026 [the hosted Windows job at `e979255`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707474)
built the Dart launcher, exported three ZIP files with the Flutter engine
and AOT code, and sealed each version with a disposable publisher key.
The entry point was an Authenticode-signed Node executable running
[the child fixture](../.github/probes/windows_fixture.cjs). Flutter editor
frames were tested separately with the [EXE and MSI builds](exports.md).

The [restricted process](../.github/probes/windows_portable.ps1) checked
that it lacked administrator rights. It copied the launcher, extracted
the first release, staged v2, moved the installation to a path containing
a space and staged a failing v3. The observed launch order was 1, 2, 2,
3, 2, 2. The original, edited and failed profiles retained their respective
drafts. No global registration was required.
