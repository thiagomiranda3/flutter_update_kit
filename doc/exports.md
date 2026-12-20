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
on the native runners. The entries below distinguish previous results on
Flutter 3.50.3 from the local macOS arm64 checks on 20 December 2026.
No entry establishes production distribution trust.

| Format | First-install artifact | In-app handoff | Installed version and launch |
|---|---|---|---|
| Linux AppImage | [Three signed releases at 8a1a273](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50564824880/job/156023326676) | HTTPS and offline | 1 → 2 → 3 frames, draft and selection |
| Linux DEB, RPM | New export awaiting Linux. [Packaging fixture at 4de27c4](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50540448533/job/155946869538) | Private handler | Database, files and Flutter frame for two versions in private roots |
| Linux TAR.GZ | New export awaiting Linux | Manual extraction | Pending |
| Windows Inno, NSIS | [Inno](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50561716427/job/156013572488) and [NSIS](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50561716427/job/156013572599) per-user EXEs at 9560775 | Previous fixture succeeded | Two builds launched. New prerequisites and shortcuts await Windows |
| Windows MSI | WiX template awaits Windows | External only | Pending |
| Windows MSIX | Needs SDK and trusted signer | [Unsigned fixture rejected at 74b645d](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50533301961/job/155924467485) | Pending |
| Windows ZIP | Awaits Windows | Separate launcher | Local shell children on macOS only |
| macOS DMG, PKG | Real Flutter build. Mounted read-only DMG, expanded PKG and verified app signature | First install only | Pending |
| macOS Sparkle ZIP | Two local ad hoc archives | Delta rebuilt and bad signatures rejected | No clean-machine installation in this run |
| APK, AAB, IPA | Archive fixtures passed. Local Android SDK and eligible iOS distribution environment unavailable | Official stores | Eligible devices required |
| Web directory, ZIP | Release build, directory equality and ZIP check passed | Browser reload | No installer |
