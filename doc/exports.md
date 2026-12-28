# Export Flutter builds for distribution

Use the checkout with the new `export` command and Python 3.9 or later.
Start with a trusted release build. Each command takes a **new** output
directory, works in a private sibling and commits only after the tool
finishes. The CLI never uploads these outputs. Review bundled assets for
private content before distribution. The file filters are a backstop.

Run from the kit checkout with the Flutter app checked out at `../app`.
Choose the commands appropriate to the host and use its matching Flutter
build outputs. Substitute the actual runner basename and signing profile.

```sh
kit() { fvm dart run bin/update_kit.dart "$@"; }
app=../app
(cd "$app" && fvm flutter build web --release)
kit export web "$app/build/web" out/site
kit export web-zip "$app/build/web" out/archive

(cd "$app" && fvm flutter build apk --release && fvm flutter build appbundle --release)
kit export apk "$app/build/app/outputs/flutter-apk/app-release.apk" out/apk
kit export aab "$app/build/app/outputs/bundle/release/app-release.aab" out/aab

(cd "$app" && fvm flutter build ipa --release)
kit export ipa "$app/build/ios/ipa/demo.ipa" out/ios

(cd "$app" && fvm flutter build macos --release)
bundle="$app/build/macos/Build/Products/Release/demo.app"
kit export dmg "$bundle" out/dmg
kit export pkg "$bundle" out/pkg
```

The web directory lands in `web/`. File exports use `app.EXT`. Mobile
archives retain their original bytes. ZIP structure and CRC checks cannot
establish publisher identity. Android needs an SDK and upload signing
configuration. IPA generation needs Xcode, a provisioning profile and an
eligible distribution identity. Use Play Console and App Store Connect
for mobile distribution. Never use desktop manifests to install mobile code.

The macOS exporter checks the input with strict recursive codesign verification.
Local ad hoc signing is sufficient for fixture generation. The PKG component
targets /Applications. Apply the publisher's Developer ID signing, notarization
and stapling process before distribution and verify on a clean machine.
Use [Sparkle](../MIGRATION.md) for signed in-app ZIPs.

For Windows and Linux first generate `assets/update_kit.json` and build the
Flutter bundle as described in [the project guide](project.md). The exporter
checks the runner and engine architecture, public settings and AOT presence.
Use plain three-component versions, a simple app identifier and an output
location outside the bundle. Use a private build machine with trusted tools.

```sh
bundle="$app/build/linux/x64/release/bundle"
project="$app/update_kit.yaml"
kit export deb "$bundle" out/deb "$project" demo
kit export rpm "$bundle" out/rpm "$project" demo MIT
kit export tar.gz "$bundle" out/tar "$project" demo

bundle="$app/build/windows/x64/runner/Release"
kit export windows-zip "$bundle" out/portable "$project" demo.exe
kit export msi "$bundle" out/msi "$project" demo.exe 'C:\Tools\wix.exe'
kit export msix "$bundle" out/msix "$project" demo.exe 'C:\SDK\makeappx.exe'
```

DEB uses dpkg-deb. RPM uses rpmbuild and requires the application's actual
license identifier as its last argument. Both place the tree at /opt/APP_ID.
Use a lowercase package ID and a simple build path without spaces or macros
for RPM. Check native dependencies and desktop integration on each distro.
The TAR.GZ archive and portable ZIP retain the bundle layout. See the
[portable launcher](portable.md) for a separately supervised update.

The MSI template uses the [WiX Files element](https://docs.firegiant.com/wix/schema/wxs/files/)
and a stable upgrade identifier derived from app ID and architecture.
Use WiX 5 or later. MSIX uses [MakeAppx](https://learn.microsoft.com/en-us/windows/msix/package/create-app-package-with-makeappx-tool)
and requires the publisher's AppxManifest.xml and referenced resources in the
input. Identity name, architecture, version with a fourth zero and executable
must match. Sign and verify the final package with the intended certificate.
Use a separately maintained installer template for custom upgrade identities,
prerequisites or additional OS integration.

## Evidence by format

The [platform workflow](../.github/workflows/platforms.yml) exercises exports
on the native runners. The entries below distinguish [CI at d17534f](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580064587) on
Flutter 3.50.3 from the local macOS arm64 checks on 20 December 2026.
No entry establishes production distribution trust.

| Format | First-install artifact | In-app handoff | Installed version and launch |
|---|---|---|---|
| Linux AppImage | [Three signed releases at d17534f](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580065222/job/156071024876) | HTTPS and offline | 1 → 2 → 3 frames, draft and selection |
| Linux DEB, RPM | [Export, metadata and extracted bytes](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580064587/job/156071019642) | Private handler | Database, files and Flutter frame for two versions in private roots |
| Linux TAR.GZ | Runner, engine, AOT, modes and settings matched | Manual extraction | [Two extracted trees at `1b735df`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50581683054/job/156076020196) rendered 1.0.0 and 2.0.0 |
| Windows Inno, NSIS | [Inno](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707474) and [NSIS](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707288) per-user EXEs | One save and exit per upgrade | All three frames and installed AOT matched over HTTPS at `e979255`. Inno shortcuts and uninstall passed |
| Windows MSI | [WiX 5.0.2 at `e979255`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707474) | External msiexec | Install v1, upgrade to v2, match installed AOT and editor frames, uninstall |
| Windows MSIX | [SDK pack, unpack and comparison](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580064587/job/156071019679) | Unsigned fixture rejected | [Signed MSIX at `514d86a`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636000312/job/156245269810) installed 1.0.0.0 and 2.0.0.0 with Add-AppxPackage, checked publisher, AOT and editor. Disposable leaf trust. [Interactive upgrade](#windows-app-installer) with a test publisher |
| Windows ZIP | Generated and CRC tested on Windows | Separate launcher | [Standard user on Windows](portable.md#standard-user-on-windows) moved v2, recovered after v3 failure and preserved all drafts. Signed Node child |
| macOS DMG, PKG | Three Getman releases, mounted DMG and expanded PKG, verified AOT and app signature | First install only | Launched extracted Getman copies 1 → 2 → 3. [System Installer at `383b357`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50636548650/job/156246984855) installed and upgraded the example in `/Applications`. All three mounted images, installed trees and editor frames matched |
| macOS Sparkle ZIP | [Three ad hoc archives](sparkle-rehearsal.md) | Both sequential deltas and the direct delta rebuilt. Damaged delta rejected and full ZIP restored | Native Sparkle installed and reopened v2 and v3 with drafts and selections intact, including a missing delta and full ZIP retry |
| APK, AAB, IPA | [Real APK and AAB debug builds](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50580064587/job/156071019597) matched exports. IPA fixture only. Provisioning unavailable | Official stores | Eligible devices required |
| Web directory, ZIP | Release build, directory equality and ZIP check passed | Browser reload | No installer |

## Windows App Installer

The [manual test at `c41d82a`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50646024892/job/156276701391)
used two small native MSIX packages on a disposable Windows runner. It
installed v1 with `Add-AppxPackage`, then opened the local v2 MSIX through
Explorer and invoked Update in the system dialog. The test checks the
signing certificate, App Installer process, displayed publisher, exact
local path and version. It handles the hosted VM's metered connection
prompt only for this local fixture. Windows reported 2.0.0.0 with the
expected publisher and status `Ok`. Cleanup removes the app and test trust.

The [Flutter run at `be78c19`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50647108697/job/156280110537)
then used the same dialog with the actual Flutter MSIX. Windows listed
2.0.0.0 with `DeploymentInProgress, Servicing` before the package reached
`Ok`. This explains why reading the version alone is premature. The test required two
consecutive checks of the expected version, trusted publisher, `Ok` status
and installation location. It compared the installed AOT image with the
build, started the registered package's executable and checked the editor
marker for each release. The v2 editor restored the saved draft and selection.

To repeat the short check, manually dispatch `windows_install.yml` with
`dialog=true`. Omit that input for the full Flutter installer matrix.
Push runs use `Add-AppxPackage` for both versions. Automated UI approval
is confined to the disposable hosted test. Deployed apps open the native
review for the user. Verify production certificates and actual distribution
prompts separately.

## Test a local macOS export

On 20 December 2026 the [Getman archives](transfer-study.md#three-complete-getman-archives)
from `3f0870c` were each unpacked with ditto. The CLI exported each
getman.app as both DMG and PKG. For every version, mount the DMG read-only
without opening Finder and expand the PKG with `pkgutil --expand-full`.
Verify both copies using `codesign --verify --strict --deep`, read the
bundle version, and compare the SHA-256 of Contents/Frameworks/App.framework/App
with the build. Detach the volume when done.

The local test copied v1 and v3 from the mounted images and v2 from the
expanded payload to the same private path, preserving each previous copy.
With `KIT_MODE=disabled`, use the test-only Getman entry point. The
`UPDATE_PROFILE` and `KIT_PROFILE_ACTION` pairs were base/seed,
modern/migrate and modern/reopen. All three observed a rasterized frame
and verified the expected vault, saved request and draft. Exit codes
were 42, 0 and 42 as defined in [the pilot](../tool/probe_getman_startup.py).
This used the disposable sandbox and ad hoc signatures. The system
Installer, App Store and production Gatekeeper flow were outside this run.
