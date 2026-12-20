#!/usr/bin/env bash
# Run in CI or in a temporary copy of the tracked checkout.
set -euo pipefail
[[ "$(uname -sm)" == "Linux x86_64" ]]
umask 077
setup_start=$SECONDS
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/appimage.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
git archive HEAD > "$work/source.tar"
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  sdk=(dart pub global run fvm:main)
else
  sdk=(fvm)
  mkdir "$work/checkout"
  tar xf "$work/source.tar" -C "$work/checkout"
  cd "$work/checkout"
  fvm flutter pub get --offline
fi
tool="$work/appimagetool"
runtime="$work/runtime"
curl -fsSL --retry 3 --max-time 120 --proto '=https' -o "$tool" https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage
curl -fsSL --retry 3 --max-time 120 --proto '=https' -o "$runtime" https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64
printf '%s  %s\n' ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0 "$tool" 2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d "$runtime" | sha256sum --check
chmod 755 "$tool"
"${sdk[@]}" dart compile kernel bin/update_kit.dart -o "$work/publisher.dill"
publisher=("${sdk[@]}" dart --packages=.dart_tool/package_config.json "$work/publisher.dill")
"${publisher[@]}" keygen > "$work/seed" 2> "$work/public"
public=$(sed -n 's/^Public key: //p' "$work/public")
[[ "${#public}" == 44 ]]
prepare_example() {
  (cd example && "${sdk[@]}" flutter create --platforms=linux,web --project-name update_kit_example .)
  cp .github/probes/frame.dart example/lib/frame.dart
  mkdir -p example/assets
  sed -i '/^  uses-material-design: true/a\  assets:\n    - assets/update_kit.json' example/pubspec.yaml
}
prepare_example
printf '{"publisherSetupSeconds":%d}\n' "$((SECONDS - setup_start))"
for revision in 1 2 3; do
  previous="$work/site"
  signer="$work/seed"
  cache="$work/verified cache"
  if (( revision == 3 )); then
    # Rebuild the publisher and app from the backup without v2's build or cache.
    mkdir "$work/restored"
    tar xf "$work/source.tar" -C "$work/restored"
    cd "$work/restored"
    previous="$work/export-2"
    signer="$work/restored-seed"
    cp "$work/seed" "$signer"
    cache="$work/restored cache"
    "${sdk[@]}" flutter pub get --offline
    "${sdk[@]}" dart compile kernel bin/update_kit.dart -o "$work/restored.dill"
    publisher=("${sdk[@]}" dart --packages=.dart_tool/package_config.json "$work/restored.dill")
    prepare_example
  fi
  version="$revision.0.0"
  sed -i "s/^version:.*/version: $version+$revision/" example/pubspec.yaml
  cat > example/update_kit.yaml <<YAML
schema: 1
app: example.desktop
target: linux-x64
feed: https://fixture.invalid/update.json
publicKey: "$public"
build:
  format: appimage
  versionedAssets: true
  out: "$work/release-$revision"
  sequence: $revision
YAML
  if (( revision > 1 )); then
    lookup=("${publisher[@]}" fetch-previous example/update_kit.yaml "$previous/update.json" "$cache")
    "${lookup[@]}" > "$work/first.json"
    "${lookup[@]}" > "$work/hit.json"
    python3 - "$work" <<'PY'
import json
from pathlib import Path
import sys
work = Path(sys.argv[1])
first, hit = (json.loads((work / name).read_text()) for name in ['first.json', 'hit.json'])
if first['cached'] or not hit['cached'] or hit['sha256'] != first['sha256']:
    raise RuntimeError('Unexpected previous installer cache result')
with open('example/update_kit.yaml','a') as config:
    config.write('  autoMapFrom: ' + json.dumps(hit['autoMapFrom']) + '\n')
PY
  fi
  "${publisher[@]}" runtime-config example/update_kit.yaml > example/assets/update_kit.json
  build_start=$SECONDS
  (cd example && "${sdk[@]}" flutter build linux --release --target lib/frame.dart --dart-define="KIT_PACKAGE_VERSION=$version")
  if [[ ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]]; then
    cp -R example/build/linux/x64/release/bundle "$work/editor-$revision"
  fi
  printf '{"revision":%d,"flutterBuildSeconds":%d}\n' "$revision" "$((SECONDS - build_start))"
  "${publisher[@]}" release linux-x64 example/update_kit.yaml example/build/linux/x64/release/bundle update_kit_example example/web/icons/Icon-192.png "$tool" "$runtime" < "$signer"
  "${publisher[@]}" verify "$work/release-$revision/update.json" "$public"
  publish=("${publisher[@]}" publish --provider static "$work/release-$revision/update.json" "$public" "$work/site")
  "${publish[@]}" --dry-run
  "${publish[@]}"
  if (( revision > 1 )); then
    cmp "$work/site/update.json" "$work/release-$((revision - 1))/update.json"
  else
    [[ ! -e "$work/site/update.json" ]]
  fi
  "${publish[@]}" --promote
  "${publisher[@]}" verify "$work/site/update.json" "$public"
  "${publisher[@]}" publish --provider local "$work/site/update.json" "$public" "$work/export-$revision"
done
"${sdk[@]}" dart run tool/appimage_handoff.dart "$work" "$public"
KIT_OFFLINE=1 "${sdk[@]}" dart run tool/appimage_handoff.dart "$work" "$public"

if [[ ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]]; then
  python3 -B tool/compare_desktop.py "$work"
fi

# Transfer only the signed public example releases. Never archive the work directory.
if [[ ${KIT_TRANSFER_FIXTURE:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted ]]; then
  tar -C "$work" -cf "$RUNNER_TEMP/releases.tar" export-1 export-2 export-3
  printf 'public=%s\n' "$public" >> "$GITHUB_OUTPUT"
  printf 'digest=%s\n' "$(sha256sum "$RUNNER_TEMP/releases.tar" | cut -d' ' -f1)" >> "$GITHUB_OUTPUT"
fi

# On hosted runners also repeat both handoffs with a private, loopback-only
# network stack. Only network namespace setup needs privilege. The launcher,
# X server and application run with the unprivileged runner UID.
if [[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted ]]; then
  dart_bin=$(python3 - <<'PY'
import json
from pathlib import Path
from urllib.parse import urlsplit, unquote
packages = json.loads(Path('.dart_tool/package_config.json').read_text())['packages']
uri = urlsplit(next(pkg['rootUri'] for pkg in packages if pkg['name'] == 'flutter'))
assert uri.scheme == 'file' and not uri.netloc
print(Path(unquote(uri.path)).parents[1] / 'bin/cache/dart-sdk/bin/dart')
PY
  )
  [[ -x "$dart_bin" ]]
  cat > "$work/isolated.sh" <<'PROBE'
set -euo pipefail
[[ $(id -u) != 0 && $(ip -o link show | wc -l) == 1 ]]
echo "Loopback-only installer rehearsal"
"$1" tool/appimage_handoff.dart "$2" "$3"
KIT_OFFLINE=1 "$1" tool/appimage_handoff.dart "$2" "$3"
PROBE
  sudo -n unshare --net -- /bin/bash -euc '
    /usr/sbin/ip link set lo up
    exec /usr/bin/setpriv --reuid="$1" --regid="$2" --clear-groups \
      --no-new-privs /usr/bin/env -i HOME="$3" PATH=/usr/bin:/bin:/usr/sbin LANG=C.UTF-8 \
      LIBGL_ALWAYS_SOFTWARE=1 dbus-run-session -- xvfb-run -a \
      /bin/bash "$5/isolated.sh" "$4" "$5" "$6"
  ' _ "$(id -u)" "$(id -g)" "$HOME" "$dart_bin" "$work" "$public"
fi
