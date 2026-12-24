#pragma once

#include "wordsprout/common/result.h"
#include "wordsprout/domain/model.h"

namespace ws {

inline constexpr std::int64_t kShortAgainSeconds = 60;
inline constexpr std::int64_t kShortGoodSeconds = 600;
inline constexpr std::int64_t kRelearningSeconds = 600;
inline constexpr int kGraduationDays = 1;
inline constexpr double kInitialEase = 2.5;
inline constexpr double kMinEase = 1.3;
inline constexpr double kMaxEase = 3.0;
inline constexpr double kMinJitter = 0.9;
inline constexpr double kMaxJitter = 1.1;

struct Transition {
    LearningState state = LearningState::kNew;
    int step = 0;
    std::int64_t interval_seconds = 0;
    double ease = kInitialEase;
    int lapses = 0;
    int reps = 0;
    Timestamp due_at = 0;
    Timestamp last_reviewed_at = 0;
};

/// Applies the Sprout-SRS 1 transition table (product design 8.4).
///
/// `jitter` is the multiplier used when the computed long-term interval reaches
/// seven days. Production supplies a random value in [0.9, 1.1]; tests inject a
/// fixed one so schedules are reproducible.
Result<Transition> apply_review(const StudyState& current,
                                Rating rating,
                                Timestamp now,
                                int max_interval_days,
                                double jitter = 1.0);

/// Rounds the estimated review duration for the home card.
int estimate_minutes(int card_count);

}  // namespace ws
