#pragma once

#include <string>
#include <string_view>

#include "wordsprout/common/result.h"
#include "wordsprout/domain/model.h"

namespace ws {

inline constexpr std::size_t kMaxTermLength = 100;
inline constexpr std::size_t kMaxMeaningLength = 500;
inline constexpr std::size_t kMaxExampleLength = 500;
inline constexpr std::size_t kMaxReadingLength = 100;
inline constexpr std::size_t kMaxSourceLength = 200;
inline constexpr std::size_t kMaxNoteLength = 1000;
inline constexpr std::size_t kMaxProfileNameLength = 40;
inline constexpr std::size_t kMaxGroupNameLength = 40;
inline constexpr std::size_t kMaxEmojiBytes = 32;

/// Trimmed display form of a term. Whitespace inside a term is rejected for
/// v1 (the learning type is a single English word).
std::string normalize_term(std::string_view term);

Status validate_term(std::string_view term);
Status validate_card_draft(const CardDraft& draft, bool has_existing_image,
                           bool has_existing_audio);
/// Inbox drafts may be saved with only a word; meaning and picture are filled
/// in later. Length and picture rules otherwise match a card.
Status validate_inbox_draft(const InboxDraftInput& draft, bool has_existing_image,
                            bool has_existing_audio);
Status validate_settings(const ProfileSettings& settings);
Status validate_profile_name(std::string_view name);
Status validate_group_name(std::string_view name);

}  // namespace ws
