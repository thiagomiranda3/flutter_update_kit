#!/usr/bin/env bash
# Per-user fixture only on a disposable GitHub-hosted Windows runner.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Windows && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
work=$(cygpath -m "$(mktemp -d "$(cygpath -u "$RUNNER_TEMP")/$KIT_FORMAT.XXXXXXXX")")
case "$KIT_FORMAT" in
  inno) tool='C:/Program Files (x86)/Inno Setup 6/ISCC.exe' ;;
  nsis) tool='C:/Program Files (x86)/NSIS/makensis.exe' ;;
  *) exit 64 ;;
esac
[[ -f "$tool" ]]
sdk=(dart pub global run fvm:main)
"${sdk[@]}" dart compile kernel bin/update_kit.dart -o "$work/publisher.dill"
publisher=("${sdk[@]}" dart "$work/publisher.dill")
"${publisher[@]}" keygen > "$work/seed" 2> "$work/public"
public=$(sed -n 's/^Public key: //p' "$work/public" | tr -d '\r')
[[ "${#public}" == 44 ]]
(cd example && "${sdk[@]}" flutter create --platforms=windows --project-name update_kit_example .)
cp .github/probes/frame.dart example/lib/frame.dart
mkdir -p example/assets
sed -i '/^  uses-material-design: true/a\  assets:\n    - assets/update_kit.json' example/pubspec.yaml
if [[ $KIT_FORMAT == inno ]]; then
  dotnet tool install wix --version 5.0.2 --tool-path "$work/wix"
fi
for revision in 1 2; do
  version="$revision.0.0"
  sed -i "s/^version:.*/version: $version+$revision/" example/pubspec.yaml
  cat > example/update_kit.yaml <<YAML
schema: 1
app: example.desktop
target: windows-x64
feed: https://fixture.invalid/update.json
publicKey: "$public"
build:
  format: $KIT_FORMAT
  out: "$work/release-$revision"
  sequence: $revision
  packaging:
    bundle: build/windows/x64/runner/Release
    runner: update_kit_example.exe
    tool: "$tool"
  windows:
    requiredDlls: [flutter_windows.dll]
YAML
  if [[ $KIT_FORMAT == inno ]]; then
    printf '    shortcuts: [desktop, startMenu]\n    prerequisites: {vcRuntime: {}}\n' >> example/update_kit.yaml
  fi
  if [[ $revision == 2 ]]; then
    printf '  autoMapFrom: "%s/release-1/update_kit_example-setup.exe"\n' "$work" >> example/update_kit.yaml
  fi
  "${publisher[@]}" runtime-config example/update_kit.yaml > example/assets/update_kit.json
  (cd example && "${sdk[@]}" flutter build windows --release --target lib/frame.dart --dart-define="KIT_PACKAGE_VERSION=$version")
  if [[ $KIT_FORMAT == inno ]]; then
    bundle=example/build/windows/x64/runner/Release
    "${sdk[@]}" dart run bin/update_kit.dart export msi "$bundle" "$work/msi-$revision" example/update_kit.yaml update_kit_example.exe "$work/wix/wix.exe"
    cp "$bundle/data/app.so" "$work/msi-$revision/original.so"
  fi
  "${publisher[@]}" doctor example/update_kit.yaml --json
  "${publisher[@]}" release windows-x64 example/update_kit.yaml < "$work/seed"
  # A random base64 public key can start with /. Git Bash must not
  # rewrite it as a Windows path. All paths here are already native.
  MSYS2_ARG_CONV_EXCL='*' "${publisher[@]}" verify "$work/release-$revision/update.json" "$public"
done
MSYS2_ARG_CONV_EXCL='*' KIT_FRAME_DIR="$work" "${sdk[@]}" dart run tool/windows_handoff.dart "$work/release-1" "$work/release-2" "$public" "$KIT_FORMAT"
printf 'KIT_INSTALL_FIXTURE=%s\n' "$work" >> "$GITHUB_ENV"
