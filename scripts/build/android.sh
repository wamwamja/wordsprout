#!/usr/bin/env bash
# Builds the sideloadable Android phone APK (v1.6).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLUTTER="${FLUTTER:-$ROOT/.tooling/flutter-sdk/bin/flutter}"
JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
ANDROID_HOME="${ANDROID_HOME:-$ROOT/.tooling/android-sdk}"
if [[ ! -x "$ANDROID_HOME/platform-tools/adb" && -x "$HOME/Library/Android/sdk/platform-tools/adb" ]]; then
  ANDROID_HOME="$HOME/Library/Android/sdk"
fi
export JAVA_HOME ANDROID_HOME
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export XDG_CONFIG_HOME="$ROOT/.tooling/config"
export PUB_CACHE="$ROOT/.tooling/pub-cache"
export FLUTTER_SUPPRESS_ANALYTICS=true
export GRADLE_USER_HOME="$ROOT/.tooling/gradle"

mkdir -p "$XDG_CONFIG_HOME" "$PUB_CACHE"

[[ -d "$ANDROID_HOME/platforms/android-36" ]] || {
  echo "error: Android SDK platform 36 is missing under $ANDROID_HOME" >&2
  exit 1
}

# The local AAR and the bundled voice are large; fetch them on first build.
if [[ ! -f "$ROOT/.tooling/sherpa/sherpa-onnx.aar" ||
      ! -f "$ROOT/app/android/app/src/main/assets/tts/en_US-libritts_r-medium.onnx" ]]; then
  "$ROOT/scripts/setup/fetch_tts.sh"
fi

"$ROOT/scripts/build/android_core.sh"

"$FLUTTER" config --no-enable-swift-package-manager >/dev/null 2>&1 || true
cd "$ROOT/app"
"$FLUTTER" pub get >/dev/null
# Flutter defaults to a universal APK with arm/arm64/x64 engines. The phone
# release is arm64-only unless WORDSPROUT_ABIS/TARGET_PLATFORMS is overridden.
TARGET_PLATFORMS="${TARGET_PLATFORMS:-android-arm64}"
"$FLUTTER" build apk --release --target-platform "$TARGET_PLATFORMS"

APK="$ROOT/app/build/app/outputs/flutter-apk/app-release.apk"
[[ -f "$APK" ]] || { echo "error: Flutter did not produce $APK" >&2; exit 1; }

ZIPALIGN="$ANDROID_HOME/build-tools/36.0.0/zipalign"
if [[ -x "$ZIPALIGN" ]]; then
  "$ZIPALIGN" -c -P 16 -v 4 "$APK" >/dev/null \
    || { echo "error: APK is not 16 KB aligned" >&2; exit 1; }
fi

echo "APK: $APK"
