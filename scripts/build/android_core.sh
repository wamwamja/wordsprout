#!/usr/bin/env bash
# Cross-compiles libwordsprout.so for Android and stages the JNI libraries plus
# the offline dictionary inside app/android.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$ROOT/.tooling/android-sdk}}"
NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [[ -z "$NDK" ]]; then
  if [[ -d "$SDK/ndk/28.2.13676358" ]]; then
    NDK="$SDK/ndk/28.2.13676358"
  else
    NDK="$(find "$SDK/ndk" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | sort | tail -1)"
  fi
fi
[[ -n "$NDK" && -f "$NDK/build/cmake/android.toolchain.cmake" ]] \
  || { echo "error: Android NDK not found (set ANDROID_NDK_HOME)" >&2; exit 1; }
case "$(uname -s)" in
  Darwin) HOST_TAG="darwin-x86_64" ;;
  Linux) HOST_TAG="linux-x86_64" ;;
  *) echo "Unsupported Android build host" >&2; exit 1 ;;
esac
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"
STRIP="$TOOLCHAIN/llvm-strip"
READELF="$TOOLCHAIN/llvm-readelf"
[[ -x "$STRIP" && -x "$READELF" ]] || { echo "error: NDK LLVM tools missing" >&2; exit 1; }

ABIS="${ANDROID_ABIS:-arm64-v8a x86_64}"
OUT="$ROOT/app/android/app/src/main/jniLibs"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"

for abi in $ABIS; do
  build="$ROOT/build/android-$abi"
  echo "==> Building core for $abi"
  cmake -S "$ROOT" -B "$build" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$abi" \
    -DANDROID_PLATFORM=android-26 \
    -DANDROID_STL=c++_static \
    -DCMAKE_BUILD_TYPE=Release \
    -DWORDSROUT_BUILD_TESTS=OFF \
    -DWORDSROUT_BUILD_CLI=OFF >/dev/null
  cmake --build "$build" --target wordsprout -j "$JOBS" >/dev/null

  mkdir -p "$OUT/$abi"
  cp "$build/core/libwordsprout.so" "$OUT/$abi/libwordsprout.so"
  "$STRIP" --strip-unneeded "$OUT/$abi/libwordsprout.so"

  # Android 15 devices may use 16 KB pages; every LOAD segment must be aligned
  # to at least 0x4000 or the APK will not install/start there.
  "$READELF" -l "$OUT/$abi/libwordsprout.so" | python3 -c '
import sys
bad = []
for line in sys.stdin:
    parts = line.split()
    if parts and parts[0] == "LOAD":
        try:
            align = int(parts[-1], 16)
        except ValueError:
            continue
        if align < 0x4000:
            bad.append(parts[-1])
if bad:
    sys.exit("error: LOAD alignment below 16 KB: " + ", ".join(bad))
' || exit 1
  printf '    %-10s %s\n' "$abi" "$(du -h "$OUT/$abi/libwordsprout.so" | cut -f1)"
done

DICT="$ROOT/resources/ecdict/ecdict.sqlite"
ASSET_DIR="$ROOT/app/android/app/src/main/assets/ecdict"
if [[ -f "$DICT" ]]; then
  mkdir -p "$ASSET_DIR"
  cp "$DICT" "$ASSET_DIR/ecdict.sqlite"
  echo "==> Dictionary staged ($(du -h "$ASSET_DIR/ecdict.sqlite" | cut -f1))"
elif [[ "${WORDSPROUT_ALLOW_MISSING_ECDICT:-0}" != "1" ]]; then
  echo "error: missing $DICT. Run scripts/setup/fetch_ecdict.sh first." >&2
  exit 1
else
  echo "warning: building without the offline dictionary (manual entry only)" >&2
fi

echo "Android core ready in $OUT"
