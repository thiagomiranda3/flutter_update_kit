# Getman as a reference application

The [Getman integration](https://github.com/thiagomiranda3/Getman/tree/96e4857595df85c494d213bdbb45260adca15db0)
on `codex/getman-update-kit` is based on the 1.14.0 release and pins
`flutter_update_kit: 0.3.0-dev.4` from pub.dev. Production activation requires a release from this integration.

## Release trust

The [release workflow](https://github.com/thiagomiranda3/Getman/blob/96e4857595df85c494d213bdbb45260adca15db0/.github/workflows/release.yml)
requires a reviewed Ed25519 public key for stable Windows and Linux builds.
The [release policy](https://github.com/thiagomiranda3/Getman/blob/96e4857595df85c494d213bdbb45260adca15db0/tool/update_pilot/release_policy.py)
rejects a missing or substituted key and verifies stable tag ancestry.
The protected signing environment restricts the seed to approved tag jobs.
The publisher reads the seed on stdin, checks signer identity and refuses
to replace existing manifests. A separate job verifies the artifact handoff
before publishing. Manual rehearsals use a disposable signer. The GitHub
release job is skipped and the rehearsal manifests stay on the runner.

When adapting this example, create an independent key for your own app.
Keep the private seed out of Flutter defines, repository secrets shared by
all workflows, logs and uploaded artifacts. Existing clients need a trusted
initial installation with the matching public key. Changing the configured
key alone does not migrate the client trust anchor. Publisher signatures
and Windows Authenticode checks remain independent.

## Verify a change to the kit

With Flutter 3.50.3 via FVM, use a trusted local Getman checkout containing
the integration. Run from the kit repository.

```sh
python3 -B tool/check_getman.py ../getman-update-kit
```

The [contract runner](../tool/check_getman.py) extracts Getman's HEAD to a
temporary directory, verifies the lockfile and runs the same tests twice.
The runner checks the release policy when present. Each pass signs in a
fresh temporary directory. Only the second pass uses this working kit. No
profile, version tag, signing credential or GitHub release is required.
The tests use disposable keys, simulated GitHub responses and inert files.
On POSIX hosts a subprocess test checks profile isolation and failure recovery.
Run only against source you trust because both projects execute build hooks.

## Integration map

Paths below are relative to the Getman checkout.

| Concern | Entry point | What to check |
| --- | --- | --- |
| Release configuration | `.github/workflows/release.yml`, `tool/update_pilot/desktop_config.dart` | Stable builds embed public trust inputs and a minimum release sequence. |
| Publisher | `tool/update_pilot/sign_desktop.dart` | Both final installer names, notes and block maps are bound to their own target. Only the signing step reads the seed. |
| Signed GitHub feed | `lib/features/updates/data/datasources/desktop_update_io.dart` | The client chooses app, target, channel and trust key. It rechecks the approved release before handoff. |
| Consent and session state | `lib/features/updates/presentation/signed_update_gate_io.dart` | One owner handles automatic and manual checks, download progress, retries and errors. |
| Save barrier | `lib/features/home/presentation/widgets/exit_flush_guard.dart` | Flush tabs, collections, workspace and storage before handoff. Keep the editor usable on error. |
| Offline installation | `tool/update_pilot/portable.py`, `tool/update_pilot/seal_portable.dart` | Package the [external launcher](../tool/portable.dart) outside the signed tree. Keep its original trust settings during updates. |
| Private data and health | `lib/main.dart`, `portable_profile_io.dart`, `update_gate_io.dart` | Use the supervisor's selected profile before opening Hive. Report readiness after loading the editor. |
| macOS | `tool/update_pilot/distribution.py`, `tool/update_pilot/run.py --native` | Use a dedicated Sparkle build. The local rehearsal uses disposable signing and a loopback feed. |
| Web | `lib/features/updates/presentation/update_gate_stub.dart` | No desktop installer, private profile or native restart. |

Use the Getman guide `docs/architecture/settings-history-updates.md` for
packaging commands, signing inputs and the launch sequence. Workspaces outside
the portable data directory need independent backups. Inno Setup and AppImage
updates use the installer path. Only the separate portable distribution
uses offline whole-application rollback.

## Evidence boundaries

The [older feed fixtures](../test/getman_desktop_test.dart) remain useful for
compatibility with a previous publisher. The integration tests also generate
fresh manifests and exercise withdrawal after staging. Neither test installs
software into a real Windows or Linux user's profile. The existing
[desktop recovery workflow](../.github/workflows/getman.yml) pins its own
earlier Getman revision and exercises a separate probe. Rehearse the actual
companion build on each target before distribution.

## Rehearsal with the published installer bytes

For an offline transfer measurement, download the four unmodified assets
from [Getman 1.13.1](https://github.com/thiagomiranda3/Getman/releases/tag/v1.13.1)
and [1.14.0](https://github.com/thiagomiranda3/Getman/releases/tag/v1.14.0).
The optional probe checks their SHA-256 digests, signs new manifests under a
disposable key and serves the files through an in-memory HTTP client with
range support. It never runs an installer or publishes a manifest.

```sh
mkdir -p build/getman-installers
for version in 1.13.1 1.14.0; do
  gh release download "v$version" --repo thiagomiranda3/Getman \
    -p '*.AppImage' -p '*-setup.exe' --dir build/getman-installers --skip-existing
done
python3 -B tool/check_getman.py ../getman-update-kit --installers build/getman-installers
```

The [transfer probe](../.github/probes/getman_transfer.dart.in) measured
the following installer bodies with kit 0.3.0-dev.4 on 20 December 2026.
Metadata, HTTP headers and the initial Windows cache fill are excluded.

| Target | 1.14.0 size | Bytes served | Installer GETs | Bytes saved |
| --- | ---: | ---: | ---: | ---: |
| Windows x64 with verified 1.13.1 cache | 31,081,985 | 29,837,242 | 23 | 4.00% |
| Linux x64 with 1.13.1 AppImage | 16,005,624 | 12,013,874 | 9 | 24.94% |

Both reopened sessions reused the verified staged installer without an
additional installer GET. A Windows machine without a previous installer
must budget for a full download. The extra round trips can outweigh small
savings. The measurements cover one version pair using simulated HTTP. Download
time and block reuse can vary across releases.

The macOS rehearsal on the same Getman commit installed the Sparkle delta
from test build 203 to 204, relaunched the app and restored the edited tab.
The external supervisor exercised startup crashes, hangs, late failure,
healthy activation, repeat launch and damaged input. This used local signing
and a disposable profile. It does not establish Developer ID or notarization
readiness.
