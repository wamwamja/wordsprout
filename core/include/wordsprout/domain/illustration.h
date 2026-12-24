#pragma once

#include <string>

namespace ws {

/// v1.4 illustration providers. The API key never reaches the core: it lives
/// in the macOS Keychain, so only the provider id, model name and (for a custom
/// OpenAI-compatible endpoint) the full HTTPS URL are stored in app_settings.
inline constexpr char kDefaultIllustrationProvider[] = "openai";
inline constexpr char kDefaultIllustrationModel[] = "gpt-image-1";
inline constexpr char kMiniMaxIllustrationModel[] = "MiniMax-H3-Image";
inline constexpr char kSiliconFlowIllustrationModel[] = "Kwai-Kolors/Kolors";

struct IllustrationSettings {
    std::string provider = kDefaultIllustrationProvider;
    std::string model = kDefaultIllustrationModel;
    /// Only meaningful when provider is "custom".
    std::string base_url;
};

bool is_known_illustration_provider(const std::string& provider);

/// Default model for a known provider; OpenAI's model for unknown values.
const char* default_illustration_model(const std::string& provider);

}  // namespace ws
