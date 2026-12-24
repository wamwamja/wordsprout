#!/usr/bin/env bash
# Downloads the Flutter stable SDK into .tooling/flutter-sdk.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLING="$ROOT/.tooling"
SDK="$TOOLING/flutter-sdk"
mkdir -p "$TOOLING"

export XDG_CONFIG_HOME="$TOOLING/config"
export PUB_CACHE="$TOOLING/pub-cache"
export FLUTTER_SUPPRESS_ANALYTICS=true
mkdir -p "$XDG_CONFIG_HOME" "$PUB_CACHE"

if [[ -x "$SDK/bin/flutter" ]]; then
  echo "Flutter SDK already present: $SDK"
  "$SDK/bin/flutter" --version
  exit 0
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to parse the Flutter release manifest" >&2
  exit 1
fi

MANIFEST="$TOOLING/releases_macos.json"
if [[ ! -s "$MANIFEST" ]]; then
  echo "Fetching Flutter release manifest..."
  curl -fsSL --retry 3 \
    https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json \
    -o "$MANIFEST"
fi

read -r VERSION ARCHIVE SHA256 <<EOF
$(python3 - "$MANIFEST" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
release = next(r for r in data["releases"] if r["hash"] == data["current_release"]["stable"])
print(release["version"], release["archive"], release["sha256"])
PY
)
EOF

ZIP="$TOOLING/flutter.zip"
echo "Downloading Flutter $VERSION ($ARCHIVE)..."
curl -fL --retry 3 --progress-bar \
  "https://storage.googleapis.com/flutter_infra_release/releases/$ARCHIVE" \
  -o "$ZIP"

echo "Verifying SHA-256..."
echo "$SHA256  $ZIP" | shasum -a 256 -c -

echo "Extracting..."
rm -rf "$TOOLING/flutter" "$SDK"
unzip -q "$ZIP" -d "$TOOLING"
mv "$TOOLING/flutter" "$SDK"
rm -f "$ZIP"

echo "Flutter SDK ready: $SDK"
"$SDK/bin/flutter" --version
