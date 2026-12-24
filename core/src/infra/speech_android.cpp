#include "wordsprout/infra/speech.h"

#include <filesystem>

#include "android_tts.h"
#include "wordsprout/common/result.h"
#include "wordsprout/common/strings.h"

namespace fs = std::filesystem;

namespace ws {

/// Offline speech on Android is produced by the system TextToSpeech engine
/// through JNI. Android writes a WAV container, so the provider advertises
/// `.wav` / `audio/wav` and TVs decode it with MediaPlayer by content.
SpeechProvider default_speech_provider() {
    SpeechProvider provider;
    provider.available = [] { return android::tts_available(); };
    provider.synthesize = [](const std::string& text,
                             const std::string& output_path)
        -> Result<std::string> {
        if (trim(text).empty()) {
            return Result<std::string>::fail(ErrorCode::kInvalidArgument,
                                             "卡片没有可朗读的单词");
        }
        std::error_code ignored;
        fs::remove(output_path, ignored);
        if (!android::tts_synthesize(text, output_path)) {
            return Result<std::string>::fail(ErrorCode::kIo, "本机语音合成失败");
        }
        const auto size = fs::file_size(output_path, ignored);
        if (ignored || size == 0) {
            return Result<std::string>::fail(ErrorCode::kIo, "本机语音没有生成音频");
        }
        return Result<std::string>::ok(output_path);
    };
    provider.extension = ".wav";
    provider.mime = "audio/wav";
    provider.cache_tag = "android-libritts-r-sid4-v1";
    return provider;
}

}  // namespace ws
