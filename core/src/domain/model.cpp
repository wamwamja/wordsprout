#include "wordsprout/domain/model.h"

#include "wordsprout/common/strings.h"

namespace ws {

const char* to_string(LearningType value) {
    switch (value) {
        case LearningType::kEnWord:
            return "en_word";
        case LearningType::kZhCharacter:
            return "zh_character";
        case LearningType::kZhPhrase:
            return "zh_phrase";
    }
    return "en_word";
}

const char* to_string(ProfileMode value) {
    switch (value) {
        case ProfileMode::kChild:
            return "child";
        case ProfileMode::kAdult:
            return "adult";
    }
    return "child";
}

const char* to_string(LearningState value) {
    switch (value) {
        case LearningState::kNew:
            return "new";
        case LearningState::kLearning:
            return "learning";
        case LearningState::kReview:
            return "review";
        case LearningState::kRelearning:
            return "relearning";
    }
    return "new";
}

const char* to_string(Rating value) {
    switch (value) {
        case Rating::kAgain:
            return "again";
        case Rating::kHard:
            return "hard";
        case Rating::kGood:
            return "good";
        case Rating::kEasy:
            return "easy";
    }
    return "good";
}

const char* to_string(PromptKind value) {
    switch (value) {
        case PromptKind::kImageToWord:
            return "image_to_word";
        case PromptKind::kMeaningToWord:
            return "meaning_to_word";
        case PromptKind::kWordToMeaning:
            return "word_to_meaning";
    }
    return "word_to_meaning";
}

const char* to_string(PromptDirection value) {
    switch (value) {
        case PromptDirection::kImageToWord:
            return "image_to_word";
        case PromptDirection::kWordToMeaning:
            return "word_to_meaning";
    }
    return "image_to_word";
}

const char* to_string(Stage value) {
    switch (value) {
        case Stage::kSeed:
            return "seed";
        case Stage::kSprout:
            return "sprout";
        case Stage::kLeaf:
            return "leaf";
        case Stage::kBloom:
            return "bloom";
    }
    return "seed";
}

std::optional<LearningType> learning_type_from_string(const std::string& value) {
    if (value == "en_word") {
        return LearningType::kEnWord;
    }
    if (value == "zh_character") {
        return LearningType::kZhCharacter;
    }
    if (value == "zh_phrase") {
        return LearningType::kZhPhrase;
    }
    return std::nullopt;
}

std::optional<ProfileMode> profile_mode_from_string(const std::string& value) {
    if (value == "child") {
        return ProfileMode::kChild;
    }
    if (value == "adult") {
        return ProfileMode::kAdult;
    }
    return std::nullopt;
}

std::optional<LearningState> learning_state_from_string(const std::string& value) {
    if (value == "new") {
        return LearningState::kNew;
    }
    if (value == "learning") {
        return LearningState::kLearning;
    }
    if (value == "review") {
        return LearningState::kReview;
    }
    if (value == "relearning") {
        return LearningState::kRelearning;
    }
    return std::nullopt;
}

std::optional<Rating> rating_from_string(const std::string& value) {
    if (value == "again") {
        return Rating::kAgain;
    }
    if (value == "hard") {
        return Rating::kHard;
    }
    if (value == "good") {
        return Rating::kGood;
    }
    if (value == "easy") {
        return Rating::kEasy;
    }
    return std::nullopt;
}

std::optional<PromptKind> prompt_kind_from_string(const std::string& value) {
    if (value == "image_to_word") {
        return PromptKind::kImageToWord;
    }
    if (value == "meaning_to_word") {
        return PromptKind::kMeaningToWord;
    }
    if (value == "word_to_meaning") {
        return PromptKind::kWordToMeaning;
    }
    return std::nullopt;
}

std::optional<PromptDirection> prompt_direction_from_string(const std::string& value) {
    if (value == "image_to_word") {
        return PromptDirection::kImageToWord;
    }
    if (value == "word_to_meaning") {
        return PromptDirection::kWordToMeaning;
    }
    return std::nullopt;
}

ProfileSettings default_settings(ProfileMode mode) {
    ProfileSettings settings;
    if (mode == ProfileMode::kChild) {
        settings.direction = PromptDirection::kImageToWord;
        settings.new_per_day = 2;
        settings.session_chunk = 8;
        settings.extra_grades = false;
        settings.max_interval_days = 180;
    } else {
        settings.direction = PromptDirection::kWordToMeaning;
        settings.new_per_day = 5;
        settings.session_chunk = 12;
        settings.extra_grades = true;
        settings.max_interval_days = 365;
    }
    return settings;
}

Stage stage_of(const StudyState& state) {
    if (state.state == LearningState::kNew) {
        return Stage::kSeed;
    }
    if (state.state == LearningState::kLearning || state.state == LearningState::kRelearning) {
        return Stage::kSprout;
    }
    return state.interval_seconds >= static_cast<std::int64_t>(kBloomIntervalDays) * kDayMs / 1000
               ? Stage::kBloom
               : Stage::kLeaf;
}

bool is_blooming(const StudyState& state) {
    return state.state == LearningState::kReview && !state.paused_at.has_value() &&
           state.interval_seconds >=
               static_cast<std::int64_t>(kBloomIntervalDays) * kDayMs / 1000;
}

bool is_needs_care(const StudyState& state) { return state.lapses >= kNeedsCareLapses; }

std::optional<PromptKind> prompt_for(const ProfileSettings& settings,
                                     const Card& card,
                                     bool image_available) {
    if (settings.direction == PromptDirection::kWordToMeaning) {
        return PromptKind::kWordToMeaning;
    }
    const bool has_emoji = card.image_emoji.has_value() && !trim_view(*card.image_emoji).empty();
    const bool has_image_file = card.image_path.has_value() && !card.image_path->empty();
    if (has_emoji || (has_image_file && image_available)) {
        return PromptKind::kImageToWord;
    }
    if (!trim_view(card.meaning_zh).empty()) {
        return PromptKind::kMeaningToWord;
    }
    return std::nullopt;
}

}  // namespace ws
