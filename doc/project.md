# Desktop publishing from one project

These additions require the checkout extending `67638a2`. See the
[desktop setup guide](../MIGRATION.md#use-one-desktop-project) for key
generation, project bootstrap, the public asset and the manual driver.
Start with the [minimal static project](../example/update_kit.linux.yaml)
or [advanced GitHub project](../example/update_kit.windows.yaml). Keep
the public source credential-free and supply private signing keys on stdin.

## Optional public policy

The following top-level map works with either source. Each field is optional.
Only configure a sequence floor already supported by the published channel.
Doctor rejects a stale or revoked signed offer before checking its ranges.

```yaml
policy:
  minimumSequence: 10
  exclusiveStorage: true
  reusePreviousInstaller: true
  previewDownload: true
  confirmLargerDownload: true
  reserveBytes: 67108864
  cacheBytes: 134217728
  parallelism: 3
  retries: 2
  autoDownload: false
  installOnExit: false
```

The generated asset excludes build inputs. `settings.desktop(...)` binds
the transfer policy to both drivers. A host can override local storage
ownership and cache size. Use 1–8 parallel requests and 0–5 retries.
Keep automatic actions disabled until the user approves them. The manual
Flutter driver always waits for consent. A separate scheduled desktop host
can pass `settings.autoDownload && userApprovedDownload` as `autoDownload`
and `settings.installOnExit && userApprovedInstall` as `autoInstallOnAppQuit`
to `FlutterUpdateKit.initialize`. Bind its exit handler after all save vetoes.
Run only one session.

For an externally signed Windows installer set `policy.windowsThumbprint`
to the 40-character hex pin of the Authenticode certificate. Windows checks
native trust at handoff. The generated Inno and NSIS executables lack a
distribution signature, so the publisher rejects this pin with those formats.

## Generated installers

Use this build mapping for a prebuilt x64 Flutter Linux app. The paths
are absolute or relative to the project YAML. Keep tools, source, signing
material and output separate.

```yaml
build:
  format: appimage
  out: releases/2.0.0
  sequence: 11
  packaging:
    bundle: build/linux/x64/release/bundle
    runner: demo
    tool: /opt/tools/appimagetool
    runtime: /opt/tools/runtime-x86_64
    icon: icon.png
```

After generating the public asset and building, run the following on the
target host. The long form of `release` can override all packaging paths.
Doctor checks the configured inputs offline, including host, tool presence,
runner, engine, AOT file, bundled asset and AppImage icon and runtime.
It never executes a configured tool. Check tool provenance separately.

```sh
fvm dart run bin/update_kit.dart doctor update_kit.yaml --json
fvm dart run bin/update_kit.dart release linux-x64 update_kit.yaml < protected-seed
```

On Windows select `windows-x64` and replace the build mapping. Keep only
the requirements the application actually needs.

```yaml
build:
  format: inno
  out: releases/2.0.0
  sequence: 11
  packaging:
    bundle: build/windows/x64/runner/Release
    runner: demo.exe
    tool: 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
  windows:
    requiredDlls: [flutter_windows.dll, native_core.dll]
    shortcuts: [desktop, startMenu]
    prerequisites:
      vcRuntime: {}
      webView2: {}
      dotnetDesktop: {version: 8.0.5}
```

The `windows` section opts into inspection of every native DLL beside the
runner. Explicitly list any required Rust or plugin libraries so absence is
detected. NSIS supports this DLL check only. The per-user Inno template
uses the application ID as a stable shortcut name and skips occupied names.
Inno tracks created links for uninstallation. Reserve those paths for this
app across upgrades. Use a separate installer for machine-wide deployments.

Inno checks the installed x64 Visual C++ v14 runtime, either WebView2
Evergreen registry location, and the exact x64 Windows Desktop runtime
version under the default Program Files path, as configured. A missing
requirement stops setup before application replacement. For apps that need
a specific VC toolset revision or a nonstandard .NET installation location,
supply a custom installer.

To support offline provisioning, include three more fields in any prerequisite
map, for example under `vcRuntime`. Replace each placeholder with a value
verified by the publisher. Use the offline redistributable for the target
architecture and review redistribution terms.

```yaml
vcRuntime:
  installer: vendor/vc_redist.x64.exe
  sha256: "<64 lowercase hex digits>"
  thumbprint: "<40 hex digits of the signing certificate>"
```

Doctor verifies the digest. The compiler also requires Windows Authenticode
trust and the certificate pin on a private copy. The generated setup asks
before installing a missing dependency, verifies the extracted digest and
rechecks presence. Declining consent, suppressing the prompt or a nonzero
exit leaves the application files untouched. The vendor installer may
require UAC, change shared runtimes or require a reboot. Retry after reboot.
Test every supported scenario on a disposable Windows machine.

In the [Windows prerequisite probe at `e979255`](https://github.com/thiagomiranda3/flutter_update_kit/actions/runs/50582880129/job/156079707474),
the clean per-user app install used the preinstalled VC runtime. Requiring an
absent .NET version stopped Inno with exit 7. A second package embedded an
offline Authenticode-signed Node executable as an inert substitute for a
vendor redistributable. Both PowerShell versions checked its certificate.
Suppressing the confirmation selected No, returned 7 and left no app files
or execution marker. This covers the unattended refusal path. Interactive
UAC, successful vendor installation and reboot still require a separate trial.

Consult Microsoft's references on [Visual C++ redistribution](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files),
[WebView2 detection and offline installation](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/distribution)
and [.NET runtime discovery](https://learn.microsoft.com/en-us/dotnet/core/install/how-to-detect-installed-versions).
See Inno Setup's [pre-install event](https://jrsoftware.org/ishelp/topic_scriptevents.htm)
and [conditional entries](https://jrsoftware.org/ishelp/topic_scriptcheck.htm).

## Prepare a Sparkle appcast on macOS

Use the [separate macOS template](../example/update_kit.macos.yaml) beside
the app's pubspec.yaml. Set `app` to the bundle identifier, `publicKey` to
the Sparkle Ed25519 key and `feed` to the final HTTPS appcast.xml URL. Use
`macos-arm64`, `macos-x64` or `macos-universal`. Choose a fresh directory
under an existing parent. Supply the SDK bin directory and two complete,
distribution-signed builds. The second must match pubspec's A.B.C+N.
Configure SUPublicEDKey, SUFeedURL and SURequireSignedFeed in both apps
before signing. The runtime reads its own plist. No JSON asset is generated.

```sh
fvm dart run bin/update_kit.dart doctor example/update_kit.macos.yaml --json
fvm dart run bin/update_kit.dart release macos example/update_kit.macos.yaml < protected-seed
```

Doctor checks tool and bundle presence offline. Release verifies identity,
feed, version, runner slices, signatures and Gatekeeper assessment.
`requireStaple: true` additionally runs stapler validation. Sign and notarize
before packaging. The local ad hoc rehearsal checked reconstruction and
the rejection of untrusted production inputs. A clean distribution install
remains outstanding. See [the platform matrix](exports.md).
