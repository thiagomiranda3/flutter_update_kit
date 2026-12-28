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
git archive HEAD > "$work/source.tar"
prepare_example() {
  (cd example && "${sdk[@]}" flutter create --platforms=windows --project-name update_kit_example .)
  cp .github/probes/frame.dart example/lib/frame.dart
  mkdir -p example/assets
  sed -i '/^  uses-material-design: true/a\  assets:\n    - assets/update_kit.json' example/pubspec.yaml
}
prepare_example
if [[ $KIT_FORMAT == inno ]]; then
  dotnet tool install wix --version 5.0.2 --tool-path "$work/wix"
fi
for revision in 1 2 3; do
  signer="$work/seed"
  if [[ $revision == 3 ]]; then
    # Keep v2 available for the independent MSI, prerequisites and ZIP checks.
    printf 'KIT_INSTALL_FIXTURE=%s\n' "$work" >> "$GITHUB_ENV"

    # Rebuild from committed source, the retained seed and the signed v2 export.
    mkdir "$work/fresh"
    tar xf - -C "$work/fresh" < "$work/source.tar"
    pushd "$work/fresh" > /dev/null
    signer="$work/fresh-seed"
    cp "$work/seed" "$signer"
    "${sdk[@]}" flutter pub get --offline
    "${sdk[@]}" dart compile kernel bin/update_kit.dart -o "$work/fresh.dill"
    publisher=("${sdk[@]}" dart "$work/fresh.dill")
    prepare_example
  fi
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
  versionedAssets: true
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
  if (( revision > 1 )); then
    prev=$((revision - 1))
    printf '  autoMapFrom: "%s/export-%s/v%s.0.0-%s-update_kit_example-setup.exe"\n' "$work" "$prev" "$prev" "$prev" >> example/update_kit.yaml
  fi
  "${publisher[@]}" runtime-config example/update_kit.yaml > example/assets/update_kit.json
  (cd example && "${sdk[@]}" flutter build windows --release --target lib/frame.dart --dart-define="KIT_PACKAGE_VERSION=$version")
  bundle=example/build/windows/x64/runner/Release
  if [[ $GITHUB_EVENT_NAME == workflow_dispatch && $KIT_FORMAT == inno ]]; then
    cp -R "$bundle" "$work/editor-$revision"
  fi
  cp "$bundle/data/app.so" "$work/code-$revision.so"
  if [[ $KIT_FORMAT == inno && $revision != 3 ]]; then
    "${sdk[@]}" dart run bin/update_kit.dart export msi "$bundle" "$work/msi-$revision" example/update_kit.yaml update_kit_example.exe "$work/wix/wix.exe"
    if [[ $GITHUB_EVENT_NAME == workflow_dispatch && $KIT_FORMAT == inno ]]; then
    cp -R "$bundle" "$work/editor-$revision"
  fi
  cp "$bundle/data/app.so" "$work/msi-$revision/original.so"
    powershell.exe -NoProfile -NonInteractive -File tool/verify_windows_trust.ps1 \
      -FlutterBundle "$bundle" -Revision "$revision" -FixtureOutput "$work/fixture-$revision.msix"
  fi
  "${publisher[@]}" doctor example/update_kit.yaml --json
  "${publisher[@]}" release windows-x64 example/update_kit.yaml < "$signer"
  # A random base64 public key can start with /. Git Bash must not
  # rewrite it as a Windows path. All paths here are already native.
  MSYS2_ARG_CONV_EXCL='*' "${publisher[@]}" verify "$work/release-$revision/update.json" "$public"
  MSYS2_ARG_CONV_EXCL='*' "${publisher[@]}" publish --provider local "$work/release-$revision/update.json" "$public" "$work/export-$revision"
done
popd > /dev/null
MSYS2_ARG_CONV_EXCL='*' KIT_FRAME_DIR="$work" "${sdk[@]}" dart run tool/windows_handoff.dart "$work" "$public" "$KIT_FORMAT"

if [[ $GITHUB_EVENT_NAME == workflow_dispatch && $KIT_FORMAT == inno ]]; then
  python -B tool/compare_desktop.py "$work"
fi
