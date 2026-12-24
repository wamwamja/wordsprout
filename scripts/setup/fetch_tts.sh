#!/usr/bin/env bash
# Downloads the bundled offline TTS runtime (sherpa-onnx, Apache-2.0) and the
# public-domain LJSpeech Piper voice, then stages them for the Android APK.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SHERPA_DIR="$ROOT/.tooling/sherpa"
MODEL_NAME="vits-piper-en_US-libritts_r-medium-int8"
ASSETS="$ROOT/app/android/app/src/main/assets/tts"
AAR="$SHERPA_DIR/sherpa-onnx.aar"
AAR_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.2/sherpa-onnx-static-link-onnxruntime-1.13.2.aar"
AAR_SHA256="9b2a290b8c7f31bd0aba35abb4628e87fe8d0eb71796a98aa12f3acd089ceaed"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$MODEL_NAME.tar.bz2"
MODEL_FILE="en_US-libritts_r-medium.onnx"
MODEL_SHA256="82cef81e183e10ac52458bed5b2c06a8e67eb1b84b88741e61fc8235b2630960"

mkdir -p "$SHERPA_DIR" "$ASSETS"

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

if [[ ! -f "$AAR" ]]; then
  echo "==> Downloading sherpa-onnx Android runtime"
  curl -fL --retry 3 -o "$AAR.tmp" "$AAR_URL"
  mv "$AAR.tmp" "$AAR"
fi
actual="$(sha256_of "$AAR")"
[[ "$actual" == "$AAR_SHA256" ]] \
  || { echo "error: sherpa-onnx AAR checksum mismatch ($actual)" >&2; exit 1; }

MODEL_ONNX="$SHERPA_DIR/$MODEL_NAME/$MODEL_FILE"
if [[ ! -f "$MODEL_ONNX" ]]; then
  echo "==> Downloading LJSpeech Piper voice (~20 MB)"
  curl -fL --retry 3 -o "$SHERPA_DIR/$MODEL_NAME.tar.bz2" "$MODEL_URL"
  tar -xjf "$SHERPA_DIR/$MODEL_NAME.tar.bz2" -C "$SHERPA_DIR"
  rm -f "$SHERPA_DIR/$MODEL_NAME.tar.bz2"
fi
actual="$(sha256_of "$MODEL_ONNX")"
[[ "$actual" == "$MODEL_SHA256" ]] \
  || { echo "error: Piper voice checksum mismatch ($actual)" >&2; exit 1; }

echo "==> Staging TTS assets"
rm -rf "$ASSETS"
mkdir -p "$ASSETS"
cp "$MODEL_ONNX" "$ASSETS/$MODEL_FILE"
cp "$SHERPA_DIR/$MODEL_NAME/tokens.txt" "$ASSETS/tokens.txt"
# Only English is needed; the full espeak-ng data is ~18 MB and most of it is
# other languages' dictionaries. Keep the core tables plus English.
rm -rf "$ASSETS/espeak-ng-data"
mkdir -p "$ASSETS/espeak-ng-data/lang/gmw"
src="$SHERPA_DIR/$MODEL_NAME/espeak-ng-data"
for f in intonations phondata phonindex phontab en_dict; do
  [[ -f "$src/$f" ]] && cp "$src/$f" "$ASSETS/espeak-ng-data/$f"
done
# The manifest file is spelled phondata-manifest upstream.
[[ -f "$src/phondata-manifest" ]] && cp "$src/phondata-manifest" "$ASSETS/espeak-ng-data/phondata-manifest"
cp -R "$src"/lang/gmw/en* "$ASSETS/espeak-ng-data/lang/gmw/"
cp "$SHERPA_DIR/$MODEL_NAME/MODEL_CARD" "$ASSETS/MODEL_CARD-libritts-r.txt"
cat > "$ASSETS/LICENSE-libritts-r.txt" <<'TXT'
LibriTTS-R voice data
=====================

The bundled voice (en_US-libritts_r-medium) is derived from the LibriTTS-R
dataset: https://www.openslr.org/141/

LibriTTS-R is licensed under the Creative Commons Attribution 4.0
International License (CC BY 4.0):
https://creativecommons.org/licenses/by/4.0/

Attribution: LibriTTS-R, Koizumi et al., "LibriTTS-R: A Restored
Multi-Speaker Text-to-Speech Corpus", Interspeech 2023. The Piper model was
fine-tuned by the rhasspy/piper-voices project.
TXT
curl -fsL --retry 3 -o "$ASSETS/LICENSE-sherpa-onnx.txt" \
  https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/master/LICENSE

cat > "$ASSETS/README.txt" <<'EOF'
Bundled offline English speech
==============================

Runtime: sherpa-onnx 1.13.2 (Apache-2.0), see LICENSE-sherpa-onnx.txt.
Voice: Piper en_US-libritts_r-medium (int8), fine-tuned from Lessac medium on
LibriTTS-R train-clean-360. LibriTTS-R is licensed CC BY 4.0; attribution is
in the About page and MODEL_CARD-libritts-r.txt.

The model is loaded through Android AssetManager by TtsBridge and never leaves
the device. Synthesized audio is cached as WAV under the app's cache/speech
directories.
EOF

echo "TTS ready: $ASSETS ($(du -sh "$ASSETS" | cut -f1))"
