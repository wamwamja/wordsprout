#!/usr/bin/env bash
# Builds the sideloadable Android TV release APK.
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

if [[ ! -d "$ANDROID_HOME/platforms/android-36" ]]; then
  echo "error: Android SDK platform 36 is missing under $ANDROID_HOME" >&2
  echo "run: sdkmanager --sdk_root=\"$ANDROID_HOME\" 'platforms;android-36' 'build-tools;36.0.0'" >&2
  exit 1
fi

"$FLUTTER" config --no-enable-swift-package-manager >/dev/null 2>&1 || true
cd "$ROOT/tv"
"$FLUTTER" build apk --release

echo "APK: $ROOT/tv/build/app/outputs/flutter-apk/app-release.apk"
