#include <cctype>
#include <string>

#include "wordsprout/app/core.h"
#include "wordsprout/common/strings.h"

namespace ws {
namespace {

constexpr char kIllustrationProviderSetting[] = "illustration_provider";
constexpr char kIllustrationModelSetting[] = "illustration_model";
constexpr char kIllustrationBaseUrlSetting[] = "illustration_base_url";
constexpr std::size_t kMaxIllustrationModelLength = 100;
constexpr std::size_t kMaxIllustrationBaseUrlLength = 500;

bool has_space_or_control(const std::string& value) {
    for (const unsigned char byte : value) {
        if (byte < 0x20 || byte == 0x7f || std::isspace(byte) != 0) {
            return true;
        }
    }
    return false;
}

/// A custom endpoint is the full URL the client POSTs to. Keep this strict:
/// the API key travels in an Authorization header, so plain HTTP is refused.
bool is_https_endpoint(const std::string& url) {
    if (url.size() < 9 || url.size() > kMaxIllustrationBaseUrlLength) {
        return false;
    }
    if (url.rfind("https://", 0) != 0) {
        return false;
    }
    if (has_space_or_control(url) || url.find('#') != std::string::npos) {
        return false;
    }
    const auto authority_end = url.find_first_of("/?", 8);
    const std::string authority =
        url.substr(8, authority_end == std::string::npos
                          ? std::string::npos
                          : authority_end - 8);
    if (authority.empty() || authority.front() == ':' ||
        authority.find('@') != std::string::npos) {
        return false;
    }
    return true;
}

}  // namespace

bool is_known_illustration_provider(const std::string& provider) {
    return provider == "openai" || provider == "minimax" ||
           provider == "minimax-cn" || provider == "siliconflow" ||
           provider == "custom";
}

const char* default_illustration_model(const std::string& provider) {
    if (provider == "minimax" || provider == "minimax-cn") {
        return kMiniMaxIllustrationModel;
    }
    if (provider == "siliconflow") {
        return kSiliconFlowIllustrationModel;
    }
    return kDefaultIllustrationModel;
}

IllustrationSettings Core::illustration_settings() {
    IllustrationSettings settings;
    if (meta_) {
        if (const auto stored = meta_->get_setting(kIllustrationProviderSetting);
            stored && is_known_illustration_provider(*stored)) {
            settings.provider = *stored;
        }
        if (const auto stored = meta_->get_setting(kIllustrationModelSetting);
            stored && !stored->empty()) {
            settings.model = *stored;
        }
        if (const auto stored = meta_->get_setting(kIllustrationBaseUrlSetting)) {
            settings.base_url = *stored;
        }
    }
    if (settings.model.empty()) {
        settings.model = default_illustration_model(settings.provider);
    }
    if (settings.provider != "custom") {
        settings.base_url.clear();
    }
    return settings;
}

Result<IllustrationSettings> Core::configure_illustration(const std::string& provider,
                                                          const std::string& model,
                                                          const std::string& base_url) {
    if (!meta_) {
        return Result<IllustrationSettings>::fail(ErrorCode::kDatabase,
                                                  "数据库暂时不可用");
    }
    const std::string requested_provider = trim(provider);
    const std::string normalized_provider = requested_provider.empty()
                                                ? illustration_settings().provider
                                                : requested_provider;
    if (!is_known_illustration_provider(normalized_provider)) {
        return Result<IllustrationSettings>::fail(ErrorCode::kInvalidArgument,
                                                  "不支持的生图服务商");
    }
    const std::string normalized_model = trim(model);
    if (normalized_model.empty()) {
        return Result<IllustrationSettings>::fail(ErrorCode::kInvalidArgument,
                                                  "生图模型名称不能为空");
    }
    if (normalized_model.size() > kMaxIllustrationModelLength) {
        return Result<IllustrationSettings>::fail(ErrorCode::kInvalidArgument,
                                                  "生图模型名称太长");
    }
    if (has_space_or_control(normalized_model)) {
        return Result<IllustrationSettings>::fail(ErrorCode::kInvalidArgument,
                                                  "生图模型名称不能包含空白或控制字符");
    }

    std::string normalized_base_url;
    if (normalized_provider == "custom") {
        normalized_base_url = trim(base_url);
        // A caller that only changes the model may omit the endpoint; keep the
        // saved one instead of forcing the UI to resend it.
        if (normalized_base_url.empty()) {
            normalized_base_url = illustration_settings().base_url;
        }
        if (normalized_base_url.empty()) {
            return Result<IllustrationSettings>::fail(
                ErrorCode::kInvalidArgument, "自定义生图服务需要填写接口地址");
        }
        if (!is_https_endpoint(normalized_base_url)) {
            return Result<IllustrationSettings>::fail(
                ErrorCode::kInvalidArgument,
                "生图接口地址必须是完整的 https:// 地址");
        }
    }

    if (auto status = meta_->set_setting(kIllustrationProviderSetting,
                                         normalized_provider);
        !status) {
        return Result<IllustrationSettings>::fail(status.error());
    }
    if (auto status = meta_->set_setting(kIllustrationModelSetting, normalized_model);
        !status) {
        return Result<IllustrationSettings>::fail(status.error());
    }
    if (auto status = meta_->set_setting(kIllustrationBaseUrlSetting,
                                         normalized_base_url);
        !status) {
        return Result<IllustrationSettings>::fail(status.error());
    }
    IllustrationSettings settings;
    settings.provider = normalized_provider;
    settings.model = normalized_model;
    settings.base_url = normalized_base_url;
    return Result<IllustrationSettings>::ok(std::move(settings));
}

}  // namespace ws
