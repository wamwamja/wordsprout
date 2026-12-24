#include "wordsprout/domain/validation.h"

#include <algorithm>
#include <cctype>

#include "wordsprout/common/strings.h"

namespace ws {
namespace {

bool has_inner_space(std::string_view text) {
    return std::any_of(text.begin(), text.end(), [](char c) {
        return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
    });
}

bool has_control_char(std::string_view text) {
    return std::any_of(text.begin(), text.end(), [](unsigned char c) {
        return c < 0x20 && c != '\n' && c != '\t';
    });
}

/// Counts Unicode code points, not UTF-8 bytes, so a 500-character Chinese
/// meaning is accepted instead of being rejected at ~166 characters (6.2).
std::size_t char_count(std::string_view text) {
    return static_cast<std::size_t>(
        std::count_if(text.begin(), text.end(), [](unsigned char c) {
            return (c & 0xC0) != 0x80;
        }));
}

}  // namespace

std::string normalize_term(std::string_view term) {
    const std::string trimmed = trim(term);
    return ascii_lower(trimmed);
}

Status validate_term(std::string_view term) {
    const auto trimmed = trim_view(term);
    if (trimmed.empty()) {
        return Status::fail(ErrorCode::kInvalidArgument, "请填写英语单词");
    }
    if (char_count(trimmed) > kMaxTermLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "英语单词不能超过 100 个字符");
    }
    if (has_inner_space(trimmed)) {
        return Status::fail(ErrorCode::kInvalidArgument, "v1 一次只记一个英语单词，请不要包含空格");
    }
    if (has_control_char(trimmed)) {
        return Status::fail(ErrorCode::kInvalidArgument, "英语单词包含无法识别的字符");
    }
    return Status::ok();
}

Status validate_card_draft(const CardDraft& draft, bool has_existing_image,
                           bool has_existing_audio) {
    if (auto status = validate_term(draft.term); !status) {
        return status;
    }
    const std::string meaning = trim(draft.meaning_zh);
    if (char_count(meaning) > kMaxMeaningLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "中文释义不能超过 500 个字符");
    }
    if (char_count(trim_view(draft.example)) > kMaxExampleLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "例句不能超过 500 个字符");
    }
    if (char_count(trim_view(draft.reading)) > kMaxReadingLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "音标不能超过 100 个字符");
    }
    if (char_count(trim_view(draft.source)) > kMaxSourceLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "来源不能超过 200 个字符");
    }
    if (char_count(trim_view(draft.note)) > kMaxNoteLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "备注不能超过 1000 个字符");
    }

    const std::string emoji = trim(draft.image_emoji);
    if (emoji.size() > kMaxEmojiBytes) {
        return Status::fail(ErrorCode::kInvalidArgument, "表情过长");
    }
    if (!emoji.empty() && draft.image_source_path.has_value()) {
        return Status::fail(ErrorCode::kInvalidArgument, "图片和表情只能选一项");
    }

    const bool has_image = draft.image_source_path.has_value() ||
                           (draft.keep_existing_image && has_existing_image);
    const bool has_emoji = !emoji.empty();
    if (!has_emoji && !has_image && meaning.empty()) {
        return Status::fail(ErrorCode::kInvalidArgument,
                            "请填写中文释义，或选择一张图片/表情");
    }
    (void)has_existing_audio;
    return Status::ok();
}

Status validate_inbox_draft(const InboxDraftInput& draft, bool has_existing_image,
                            bool has_existing_audio) {
    if (auto status = validate_term(draft.term); !status) {
        return status;
    }
    if (char_count(trim_view(draft.meaning_zh)) > kMaxMeaningLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "中文释义不能超过 500 个字符");
    }
    if (char_count(trim_view(draft.example)) > kMaxExampleLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "例句不能超过 500 个字符");
    }
    if (char_count(trim_view(draft.reading)) > kMaxReadingLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "音标不能超过 100 个字符");
    }
    if (char_count(trim_view(draft.source)) > kMaxSourceLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "来源不能超过 200 个字符");
    }
    if (char_count(trim_view(draft.note)) > kMaxNoteLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "备注不能超过 1000 个字符");
    }
    const std::string emoji = trim(draft.image_emoji);
    if (emoji.size() > kMaxEmojiBytes) {
        return Status::fail(ErrorCode::kInvalidArgument, "表情过长");
    }
    if (!emoji.empty() && draft.image_source_path.has_value()) {
        return Status::fail(ErrorCode::kInvalidArgument, "图片和表情只能选一项");
    }
    (void)has_existing_image;
    (void)has_existing_audio;
    return Status::ok();
}

Status validate_settings(const ProfileSettings& settings) {
    if (settings.new_per_day < 0 || settings.new_per_day > 10) {
        return Status::fail(ErrorCode::kInvalidArgument, "每日新条目需在 0–10 之间");
    }
    if (settings.session_chunk < 4 || settings.session_chunk > 20) {
        return Status::fail(ErrorCode::kInvalidArgument, "每批条目需在 4–20 之间");
    }
    if (settings.max_interval_days < 7 || settings.max_interval_days > 3650) {
        return Status::fail(ErrorCode::kInvalidArgument, "最长复习间隔需在 7–3650 天之间");
    }
    return Status::ok();
}

Status validate_profile_name(std::string_view name) {
    const auto trimmed = trim_view(name);
    if (trimmed.empty()) {
        return Status::fail(ErrorCode::kInvalidArgument, "请填写昵称");
    }
    if (char_count(trimmed) > kMaxProfileNameLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "昵称不能超过 40 个字符");
    }
    if (has_control_char(trimmed)) {
        return Status::fail(ErrorCode::kInvalidArgument, "昵称包含无法识别的字符");
    }
    return Status::ok();
}

Status validate_group_name(std::string_view name) {
    const auto trimmed = trim_view(name);
    if (trimmed.empty()) {
        return Status::fail(ErrorCode::kInvalidArgument, "请填写分组名称");
    }
    if (char_count(trimmed) > kMaxGroupNameLength) {
        return Status::fail(ErrorCode::kInvalidArgument, "分组名称不能超过 40 个字符");
    }
    if (has_control_char(trimmed)) {
        return Status::fail(ErrorCode::kInvalidArgument, "分组名称包含无法识别的字符");
    }
    return Status::ok();
}

}  // namespace ws
