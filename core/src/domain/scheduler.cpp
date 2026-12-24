#include "wordsprout/domain/scheduler.h"

#include <algorithm>
#include <cmath>

namespace ws {
namespace {

double clamp_ease(double ease) { return std::clamp(ease, kMinEase, kMaxEase); }

std::int64_t old_interval_days(std::int64_t interval_seconds) {
    return std::max<std::int64_t>(1, interval_seconds / (kDayMs / 1000));
}

std::int64_t round_half_up(double value) {
    return static_cast<std::int64_t>(std::floor(value + 0.5));
}

}  // namespace

Result<Transition> apply_review(const StudyState& current,
                                Rating rating,
                                Timestamp now,
                                int max_interval_days,
                                double jitter) {
    if (now <= 0) {
        return Result<Transition>::fail(ErrorCode::kInvalidArgument,
                                        "评分时间无效", "now must be a positive UTC timestamp");
    }
    if (max_interval_days < 1) {
        return Result<Transition>::fail(ErrorCode::kInvalidArgument,
                                        "最长复习间隔无效", "max_interval_days must be >= 1");
    }
    if (jitter < kMinJitter || jitter > kMaxJitter) {
        return Result<Transition>::fail(ErrorCode::kInvalidArgument,
                                        "间隔浮动系数无效", "jitter must be within [0.9, 1.1]");
    }

    Transition next;
    next.state = current.state;
    next.step = current.step;
    next.interval_seconds = current.interval_seconds;
    next.ease = clamp_ease(current.ease);
    next.lapses = current.lapses;
    next.reps = current.reps + 1;
    next.last_reviewed_at = now;

    switch (current.state) {
        case LearningState::kNew: {
            next.state = LearningState::kLearning;
            if (rating == Rating::kAgain) {
                next.step = 0;
                next.interval_seconds = kShortAgainSeconds;
            } else {
                next.step = 1;
                next.interval_seconds = kShortGoodSeconds;
            }
            next.due_at = now + next.interval_seconds * kSecondMs;
            return Result<Transition>::ok(next);
        }
        case LearningState::kLearning: {
            if (current.step <= 0) {
                next.state = LearningState::kLearning;
                if (rating == Rating::kAgain) {
                    next.step = 0;
                    next.interval_seconds = kShortAgainSeconds;
                } else {
                    next.step = 1;
                    next.interval_seconds = kShortGoodSeconds;
                }
            } else if (rating == Rating::kAgain) {
                next.state = LearningState::kLearning;
                next.step = 0;
                next.interval_seconds = kShortAgainSeconds;
            } else {
                next.state = LearningState::kReview;
                next.step = 0;
                next.interval_seconds = kGraduationDays * kDayMs / kSecondMs;
            }
            next.due_at = now + next.interval_seconds * kSecondMs;
            return Result<Transition>::ok(next);
        }
        case LearningState::kReview: {
            if (rating == Rating::kAgain) {
                next.state = LearningState::kRelearning;
                next.step = 0;
                next.interval_seconds = kRelearningSeconds;
                next.due_at = now + next.interval_seconds * kSecondMs;
                next.lapses = current.lapses + 1;
                next.ease = clamp_ease(current.ease - 0.2);
                return Result<Transition>::ok(next);
            }

            const double old_days = static_cast<double>(old_interval_days(current.interval_seconds));
            const double ease_before = clamp_ease(current.ease);
            double raw_days = old_days;
            double ease_delta = 0.0;
            switch (rating) {
                case Rating::kHard:
                    raw_days = old_days * 1.2;
                    ease_delta = -0.15;
                    break;
                case Rating::kGood:
                    raw_days = old_days * ease_before;
                    ease_delta = 0.05;
                    break;
                case Rating::kEasy:
                    raw_days = old_days * ease_before * 1.3;
                    ease_delta = 0.15;
                    break;
                case Rating::kAgain:
                    break;
            }
            if (raw_days >= 7.0) {
                raw_days *= jitter;
            }

            const std::int64_t max_days = max_interval_days;
            const std::int64_t lower =
                std::min<std::int64_t>(static_cast<std::int64_t>(old_days) + 1, max_days);
            std::int64_t days = round_half_up(raw_days);
            days = std::clamp<std::int64_t>(days, lower, max_days);

            next.state = LearningState::kReview;
            next.step = 0;
            next.interval_seconds = days * (kDayMs / kSecondMs);
            next.due_at = now + days * kDayMs;
            next.ease = clamp_ease(ease_before + ease_delta);
            return Result<Transition>::ok(next);
        }
        case LearningState::kRelearning: {
            if (rating == Rating::kAgain) {
                next.state = LearningState::kRelearning;
                next.interval_seconds = kRelearningSeconds;
                next.due_at = now + kRelearningSeconds * kSecondMs;
                return Result<Transition>::ok(next);
            }
            next.state = LearningState::kReview;
            next.step = 0;
            next.interval_seconds = kGraduationDays * kDayMs / kSecondMs;
            next.due_at = now + kGraduationDays * kDayMs;
            return Result<Transition>::ok(next);
        }
    }

    return Result<Transition>::fail(ErrorCode::kInvalidState, "未知的学习状态");
}

int estimate_minutes(int card_count) {
    if (card_count <= 0) {
        return 0;
    }
    return std::max(1, static_cast<int>(std::lround(card_count * 40.0 / 60.0)));
}

}  // namespace ws
