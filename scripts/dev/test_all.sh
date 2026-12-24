#!/usr/bin/env bash
# Runs every local test suite: C++ first, then Flutter if the SDK is available.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
"$ROOT/scripts/build/core.sh"

FLUTTER="${FLUTTER:-$ROOT/.tooling/flutter-sdk/bin/flutter}"
export XDG_CONFIG_HOME="$ROOT/.tooling/config"
export PUB_CACHE="$ROOT/.tooling/pub-cache"
export FLUTTER_SUPPRESS_ANALYTICS=true
mkdir -p "$XDG_CONFIG_HOME" "$PUB_CACHE"
if [[ -x "$FLUTTER" ]]; then
  if [[ -d "$ROOT/app" && -f "$ROOT/app/pubspec.yaml" ]]; then
    (cd "$ROOT/app" && "$FLUTTER" test)
  fi
  if [[ -d "$ROOT/tv" && -f "$ROOT/tv/pubspec.yaml" ]]; then
    (cd "$ROOT/tv" && "$FLUTTER" test)
  fi
else
  echo "Flutter SDK not found; skipping Flutter tests."
fi
