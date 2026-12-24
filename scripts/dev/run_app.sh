#!/usr/bin/env bash
# Builds the core, embeds it, then runs the Flutter macOS app.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLUTTER="${FLUTTER:-$ROOT/.tooling/flutter-sdk/bin/flutter}"

"$ROOT/scripts/build/embed_core.sh"

export XDG_CONFIG_HOME="$ROOT/.tooling/config"
export PUB_CACHE="$ROOT/.tooling/pub-cache"
export CP_HOME_DIR="$ROOT/.tooling/cocoapods"
export COCOAPODS_DISABLE_STATS=1
export FLUTTER_SUPPRESS_ANALYTICS=true

"$FLUTTER" config --no-enable-swift-package-manager >/dev/null 2>&1 || true

cd "$ROOT/app"
exec "$FLUTTER" run -d macos "$@"
