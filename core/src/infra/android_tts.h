#pragma once

#include <string>

namespace ws::android {

/// True when the Kotlin TtsBridge has an initialized offline English voice.
bool tts_available();

/// Synthesizes `text` into `path` (WAV) through Android TextToSpeech. Returns
/// false on timeout, missing voice or any JNI failure; callers treat that as
/// "no pronunciation" instead of failing the sync batch.
bool tts_synthesize(const std::string& text, const std::string& path);

}  // namespace ws::android
