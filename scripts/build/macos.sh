#!/usr/bin/env bash
# Builds a release .app bundle for the current Mac.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLUTTER="${FLUTTER:-$ROOT/.tooling/flutter-sdk/bin/flutter}"
DICT="$ROOT/resources/ecdict/ecdict.sqlite"

# The release bundle promises offline lookup (product design 10.5 / 12.3).
# Fail before building instead of silently shipping a package without ECDICT.
if [[ ! -f "$DICT" && "${WORDSPROUT_ALLOW_MISSING_ECDICT:-0}" != "1" ]]; then
  echo "Error: $DICT is missing. Run scripts/setup/fetch_ecdict.sh first." >&2
  echo "For a throwaway build without offline lookup, set WORDSPROUT_ALLOW_MISSING_ECDICT=1." >&2
  exit 1
fi

BUILD_TYPE=Release "$ROOT/scripts/build/embed_core.sh"

export XDG_CONFIG_HOME="$ROOT/.tooling/config"
export PUB_CACHE="$ROOT/.tooling/pub-cache"
export CP_HOME_DIR="$ROOT/.tooling/cocoapods"
export COCOAPODS_DISABLE_STATS=1
export FLUTTER_SUPPRESS_ANALYTICS=true

"$FLUTTER" config --no-enable-swift-package-manager >/dev/null 2>&1 || true

cd "$ROOT/app"
"$FLUTTER" build macos --release

APP="$ROOT/app/build/macos/Build/Products/Release/wordsprout.app"

if [[ -f "$DICT" ]]; then
  mkdir -p "$APP/Contents/Resources/ecdict"
  cp "$DICT" "$APP/Contents/Resources/ecdict/ecdict.sqlite"
  cp "$ROOT/resources/ecdict/README.md" "$APP/Contents/Resources/ecdict/README.md"
  cp "$ROOT/resources/ecdict/LICENSE" "$APP/Contents/Resources/ecdict/LICENSE"
  echo "Bundled ECDICT: $(du -h "$APP/Contents/Resources/ecdict/ecdict.sqlite" | cut -f1)"
  # Adding resources invalidates the signature produced by the Flutter build.
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
else
  echo "Warning: building without ECDICT (WORDSPROUT_ALLOW_MISSING_ECDICT=1)" >&2
fi

echo "App bundle: $APP"
