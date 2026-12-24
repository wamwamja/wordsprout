#!/usr/bin/env bash
# Builds the complete release set and collects it under dist/.
#
# Produces:
#   dist/词芽.app
#   dist/WordSprout-<version>-macos.zip
#   dist/WordSprout-<version>-android.apk
#   dist/WordSprout-TV-<version>.apk
#   dist/WordSprout-Sync-<version>-windows-x64.zip
#   dist/WordSprout-<version>-source.zip   (with --source)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIST="$ROOT/dist"
FLUTTER="${FLUTTER:-$ROOT/.tooling/flutter-sdk/bin/flutter}"

BUILD_MACOS=1
BUILD_ANDROID=1
BUILD_TV=1
BUILD_WINDOWS=1
BUILD_SOURCE=0
VERIFY=1

usage() {
  cat <<'EOF'
Usage: scripts/build/dist.sh [options]

Builds the release artifacts and publishes them to dist/.

Options:
  --skip-macos   Do not build the macOS app
  --skip-android Do not build the Android phone APK
  --skip-tv      Do not build the Android TV APK
  --skip-windows Do not build the Windows x64 sync server
  --source       Also create WordSprout-<version>-source.zip from git HEAD
  --no-verify    Skip codesign and zip integrity checks
  -h, --help     Show this help

Environment:
  FLUTTER        Path to the Flutter executable
  GO             Path to the Go executable for the Windows server
  JAVA_HOME      JDK used by the Android build
  WORDSPROUT_ALLOW_MISSING_ECDICT=1
                 Allow a macOS build without the offline dictionary
EOF
}

step() { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while (($#)); do
  case "$1" in
    --skip-macos) BUILD_MACOS=0 ;;
    --skip-android) BUILD_ANDROID=0 ;;
    --skip-tv) BUILD_TV=0 ;;
    --skip-windows) BUILD_WINDOWS=0 ;;
    --source) BUILD_SOURCE=1 ;;
    --no-verify) VERIFY=0 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown argument: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if (( !BUILD_MACOS && !BUILD_ANDROID && !BUILD_TV && !BUILD_WINDOWS && !BUILD_SOURCE )); then
  die "nothing to build; pass --source or enable a build target"
fi

read_version() {
  awk '/^version:[[:space:]]*/ {
    sub(/^version:[[:space:]]*/, "")
    sub(/\+.*$/, "")
    print
    exit
  }' "$1"
}

APP_VERSION="$(read_version "$ROOT/app/pubspec.yaml")"
TV_VERSION="$(read_version "$ROOT/tv/pubspec.yaml")"
[[ -n "$APP_VERSION" ]] || die "cannot read the app version from app/pubspec.yaml"
[[ -n "$TV_VERSION" ]] || die "cannot read the TV version from tv/pubspec.yaml"

if (( BUILD_WINDOWS )); then
  GO="${GO:-go}"
  command -v "$GO" >/dev/null 2>&1 || die "Go is required to build the Windows server; install Go or pass --skip-windows"
fi

if (( BUILD_MACOS || BUILD_ANDROID || BUILD_TV )); then
  if [[ ! -x "$FLUTTER" ]]; then
    if command -v flutter >/dev/null 2>&1; then
      FLUTTER="$(command -v flutter)"
    else
      die "Flutter SDK not found. Run scripts/setup/bootstrap_flutter.sh or set FLUTTER."
    fi
  fi
  export FLUTTER
fi

if (( BUILD_MACOS )); then
  [[ "$(uname -s)" == "Darwin" ]] || die "the macOS app can only be built on macOS"
  DICT="$ROOT/resources/ecdict/ecdict.sqlite"
  if [[ ! -f "$DICT" && "${WORDSPROUT_ALLOW_MISSING_ECDICT:-0}" != "1" ]]; then
    die "missing $DICT. Run scripts/setup/fetch_ecdict.sh first."
  fi
fi

if (( BUILD_ANDROID || BUILD_TV )); then
  if [[ -z "${JAVA_HOME:-}" && -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" ]]; then
    JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
  fi
  export JAVA_HOME
  if [[ -n "${JAVA_HOME:-}" ]]; then
    [[ -x "$JAVA_HOME/bin/java" ]] || die "JAVA_HOME does not point to a JDK: $JAVA_HOME"
  elif [[ ! -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" ]]; then
    die "JDK 17+ not found. Install Android Studio or set JAVA_HOME."
  fi
fi

mkdir -p "$DIST"
STAGE="$(mktemp -d "$DIST/.staging.XXXXXX")"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT
SECONDS=0

APP_ARTIFACTS=()

if (( BUILD_MACOS )); then
  step "Building the macOS release app (v$APP_VERSION)"
  "$ROOT/scripts/build/macos.sh"

  APP="$ROOT/app/build/macos/Build/Products/Release/wordsprout.app"
  [[ -d "$APP" ]] || die "scripts/build/macos.sh did not produce $APP"

  if (( VERIFY )); then
    step "Verifying the app code signature"
    codesign --verify --deep --strict "$APP" \
      || die "codesign verification failed for $APP"
  fi

  APP_NAME="词芽.app"
  APP_ZIP="WordSprout-$APP_VERSION-macos.zip"
  step "Staging $APP_NAME and $APP_ZIP"
  ditto "$APP" "$STAGE/$APP_NAME"
  # Preserve macOS metadata and mark the Chinese bundle name as UTF-8 in the ZIP.
  bsdtar -c --format zip --options zip:hdrcharset=UTF-8 --mac-metadata \
    -f "$STAGE/$APP_ZIP" -C "$STAGE" "$APP_NAME"

  if (( VERIFY )); then
    unzip -tq "$STAGE/$APP_ZIP" >/dev/null || die "zip integrity check failed for $APP_ZIP"
  fi

  APP_ARTIFACTS+=("$APP_NAME" "$APP_ZIP")
fi

if (( BUILD_ANDROID )); then
  step "Building the Android phone release APK (v$APP_VERSION)"
  "$ROOT/scripts/build/android.sh"

  APK="$ROOT/app/build/app/outputs/flutter-apk/app-release.apk"
  [[ -f "$APK" ]] || die "scripts/build/android.sh did not produce $APK"

  if (( VERIFY )); then
    unzip -tq "$APK" >/dev/null || die "zip integrity check failed for $APK"
    ANDROID_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$ROOT/.tooling/android-sdk}}"
    APKSIGNER="$ANDROID_SDK/build-tools/36.0.0/apksigner"
    if [[ -x "$APKSIGNER" ]]; then
      "$APKSIGNER" verify --print-certs "$APK" >/dev/null \
        || die "APK signature verification failed"
      if "$APKSIGNER" verify --print-certs "$APK" 2>/dev/null | grep -q "CN=Android Debug"; then
        warn "the Android APK is debug-signed; add app/android/key.properties for release"
      fi
    fi
  fi

  APK_NAME="WordSprout-$APP_VERSION-android.apk"
  step "Staging $APK_NAME"
  cp "$APK" "$STAGE/$APK_NAME"
  APP_ARTIFACTS+=("$APK_NAME")
fi

if (( BUILD_TV )); then
  step "Building the Android TV release APK (v$TV_VERSION)"
  "$ROOT/scripts/build/tv.sh"

  APK="$ROOT/tv/build/app/outputs/flutter-apk/app-release.apk"
  [[ -f "$APK" ]] || die "scripts/build/tv.sh did not produce $APK"

  if (( VERIFY )); then
    unzip -tq "$APK" >/dev/null || die "zip integrity check failed for $APK"
  fi

  APK_NAME="WordSprout-TV-$TV_VERSION.apk"
  step "Staging $APK_NAME"
  cp "$APK" "$STAGE/$APK_NAME"
  APP_ARTIFACTS+=("$APK_NAME")
fi

if (( BUILD_WINDOWS )); then
  step "Building the Windows x64 sync server (v$APP_VERSION)"
  WINDOWS_STAGE="$STAGE/windows"
  WINDOWS_ZIP="WordSprout-Sync-$APP_VERSION-windows-x64.zip"
  mkdir -p "$WINDOWS_STAGE/licenses"
  (
    cd "$ROOT/server"
    export GOOS=windows GOARCH=amd64 CGO_ENABLED=0
    "$GO" build -trimpath -ldflags "-s -w -X main.version=$APP_VERSION" \
      -o "$WINDOWS_STAGE/wordsprout-syncd.exe" .
    cp install-windows.ps1 windows-pairing.ps1 README.md "$WINDOWS_STAGE/"
    cp "$("$GO" env GOROOT)/LICENSE" "$WINDOWS_STAGE/licenses/go.txt"
    "$GO" list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Dir}}{{end}}{{end}}' . \
      | awk 'NF' | sort -u | while IFS=$'\t' read -r module directory; do
        license_dir="$WINDOWS_STAGE/licenses/$module"
        mkdir -p "$license_dir"
        for license in "$directory"/LICENSE* "$directory"/COPYING* "$directory"/NOTICE*; do
          [[ ! -f "$license" ]] || cp "$license" "$license_dir/"
        done
        find "$license_dir" -maxdepth 1 -type f -print -quit | grep -q . \
          || die "no redistribution notices found for $module"
      done
  )
  (cd "$WINDOWS_STAGE" && zip -qr "$STAGE/$WINDOWS_ZIP" .)
  if (( VERIFY )); then
    unzip -tq "$STAGE/$WINDOWS_ZIP" >/dev/null || die "zip integrity check failed for $WINDOWS_ZIP"
  fi
  APP_ARTIFACTS+=("$WINDOWS_ZIP")
fi

if (( BUILD_SOURCE )); then
  SOURCE_NAME="WordSprout-$APP_VERSION-source.zip"
  step "Archiving source from git HEAD"
  if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
    warn "the working tree has uncommitted changes; the source zip contains HEAD only"
  fi
  git -C "$ROOT" archive --format=zip \
    --prefix="WordSprout-$APP_VERSION/" \
    -o "$STAGE/$SOURCE_NAME" HEAD
  APP_ARTIFACTS+=("$SOURCE_NAME")
fi

step "Publishing to $DIST"
for name in "${APP_ARTIFACTS[@]}"; do
  [[ "$name" == '词芽.app' || "$name" =~ ^WordSprout-[A-Za-z0-9._-]+$ ]] || die "unsafe artifact name: $name"
  rm -rf "${DIST:?}/$name"
  mv "$STAGE/$name" "$DIST/$name"
  printf '  %-42s %6s\n' "$name" "$(du -sh "$DIST/$name" | awk '{print $1}')"
done

printf '\nDone in %ds. Artifacts are in %s\n' "$SECONDS" "$DIST"
