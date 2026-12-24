#pragma once

#include "wordsprout/domain/sync.h"

namespace ws {

/// Platform offline speech provider. The shared library used by the macOS app
/// wires this to the system English voices; unit tests and the static core
/// library get an unavailable provider and inject their own fake instead.
SpeechProvider default_speech_provider();

}  // namespace ws
