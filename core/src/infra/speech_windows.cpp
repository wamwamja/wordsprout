#ifdef _WIN32
#include "wordsprout/infra/speech_windows.h"

#include <cwchar>
#include <filesystem>
#include <string>

#include "wordsprout/common/strings.h"
#include "wordsprout/infra/speech.h"

namespace ws {
using Microsoft::WRL::ComPtr;

ComPtr<ISpVoice> windows_english_voice() {
    ComPtr<ISpVoice> voice;
    ComPtr<ISpObjectTokenCategory> category;
    ComPtr<IEnumSpObjectTokens> tokens;
    if (FAILED(CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&voice))) ||
        FAILED(CoCreateInstance(CLSID_SpObjectTokenCategory, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&category))) ||
        FAILED(category->SetId(SPCAT_VOICES, FALSE)) ||
        FAILED(category->EnumTokens(nullptr, L"Language=409", &tokens))) return {};

    ComPtr<ISpObjectToken> token;
    while (tokens->Next(1, &token, nullptr) == S_OK) {
        ComPtr<ISpDataKey> key;
        wchar_t* languages = nullptr;
        if (SUCCEEDED(token->OpenKey(L"Attributes", &key)) &&
            SUCCEEDED(key->GetStringValue(L"Language", &languages))) {
            bool english = false;
            for (const wchar_t* item = languages; *item; ) {
                wchar_t* end = nullptr;
                const auto locale = std::wcstoul(item, &end, 16);
                if (end != item && PRIMARYLANGID(locale) == LANG_ENGLISH) {
                    english = true;
                    break;
                }
                const auto* separator = std::wcschr(item, L';');
                if (!separator) break;
                item = separator + 1;
            }
            CoTaskMemFree(languages);
            if (english && SUCCEEDED(voice->SetVoice(token.Get()))) return voice;
        }
        token.Reset();
    }
    return {};
}

namespace {

// SPDFID_WaveFormatEx identifies WAVEFORMATEX streams in SAPI.
constexpr GUID kWaveFormatEx{
    0xc31adbae, 0x527f, 0x4ff5, {0xa2, 0x30, 0xf6, 0x2b, 0xb6, 0x1f, 0xf7, 0x0c}};

class SpeechApartment {
public:
    ~SpeechApartment() {
        if (SUCCEEDED(result_)) CoUninitialize();
    }
    bool available() const { return SUCCEEDED(result_) || result_ == RPC_E_CHANGED_MODE; }

private:
    HRESULT result_ = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
};

bool available() {
    SpeechApartment apartment;
    return apartment.available() && windows_english_voice().Get() != nullptr;
}

Result<std::string> synthesize(const std::string& text, const std::string& output_path) {
    if (trim(text).empty()) {
        return Result<std::string>::fail(ErrorCode::kInvalidArgument, "卡片没有可朗读的单词");
    }
    SpeechApartment apartment;
    auto voice = apartment.available() ? windows_english_voice() : ComPtr<ISpVoice>{};
    if (!voice) {
        return Result<std::string>::fail(ErrorCode::kNotFound, "本机没有可用的英文语音");
    }

    const auto output = std::filesystem::path(output_path);
    const auto phrase = std::filesystem::path(std::u8string(text.begin(), text.end())).wstring();
    WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, 22050, 44100, 2, 16, 0};
    ComPtr<ISpStream> stream;
    if (FAILED(CoCreateInstance(CLSID_SpStream, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&stream))) ||
        FAILED(stream->BindToFile(output.c_str(), SPFM_CREATE_ALWAYS,
                                  &kWaveFormatEx, &format, 0))) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法创建本机语音文件");
    }
    const bool spoken = SUCCEEDED(voice->SetOutput(stream.Get(), TRUE)) &&
        SUCCEEDED(voice->Speak(phrase.c_str(), SPF_IS_NOT_XML, nullptr));
    voice.Reset();
    const bool closed = SUCCEEDED(stream->Close());
    if (!spoken || !closed) {
        return Result<std::string>::fail(ErrorCode::kIo, "本机语音合成失败");
    }
    return Result<std::string>::ok(output_path);
}

}  // namespace

SpeechProvider default_speech_provider() {
    SpeechProvider provider;
    provider.available = available;
    provider.synthesize = synthesize;
    provider.extension = ".wav";
    provider.mime = "audio/wav";
    provider.cache_tag = "windows-sapi-v1";
    return provider;
}

}  // namespace ws
#endif
