#!/usr/bin/env bash
# Install the NDK selected by the pinned Flutter SDK before the Gradle build.
# A truncated SDK archive should retry this download, never the compiler.
set -euo pipefail
version=28.2.13676358
manager="${ANDROID_HOME:?Missing Android SDK}/cmdline-tools/latest/bin/sdkmanager"
ndk="$ANDROID_HOME/ndk/$version"
for attempt in 1 2 3; do
  if "$manager" --install "ndk;$version" &&
      [[ -s "$ndk/source.properties" && -x "$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" ]]; then
    exit 0
  fi
  echo "Android NDK $version unavailable after attempt $attempt" >&2
  if (( attempt < 3 )); then sleep "$((5 * attempt))"; fi
done
exit 1
