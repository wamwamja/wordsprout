#include <catch_amalgamated.hpp>

#include "wordsprout/domain/scheduler.h"

using namespace ws;

namespace {

constexpr Timestamp kNow = 1'763'700'000'000;  // arbitrary fixed instant

StudyState state(LearningState value, int step, std::int64_t interval_seconds, double ease,
                 int lapses = 0) {
    StudyState result;
    result.state = value;
    result.step = step;
    result.interval_seconds = interval_seconds;
    result.ease = ease;
    result.lapses = lapses;
    return result;
}

Transition review(const StudyState& current, Rating rating, double jitter = 1.0,
                  int max_days = 365) {
    auto result = apply_review(current, rating, kNow, max_days, jitter);
    REQUIRE(result.has_value());
    return *result;
}

}  // namespace

TEST_CASE("new card transitions to learning steps", "[scheduler]") {
    const auto fresh = state(LearningState::kNew, 0, 0, kInitialEase);

    const auto again = review(fresh, Rating::kAgain);
    CHECK(again.state == LearningState::kLearning);
    CHECK(again.step == 0);
    CHECK(again.interval_seconds == 60);
    CHECK(again.due_at == kNow + 60 * kSecondMs);
    CHECK(again.ease == kInitialEase);
    CHECK(again.reps == 1);

    const auto good = review(fresh, Rating::kGood);
    CHECK(good.state == LearningState::kLearning);
    CHECK(good.step == 1);
    CHECK(good.interval_seconds == 600);
    CHECK(good.due_at == kNow + 600 * kSecondMs);
}

TEST_CASE("learning steps and graduation", "[scheduler]") {
    const auto first = state(LearningState::kLearning, 0, 60, kInitialEase);

    const auto again = review(first, Rating::kAgain);
    CHECK(again.step == 0);
    CHECK(again.interval_seconds == 60);

    const auto advance = review(first, Rating::kHard);
    CHECK(advance.step == 1);
    CHECK(advance.interval_seconds == 600);
    CHECK(advance.ease == kInitialEase);

    const auto second = state(LearningState::kLearning, 1, 600, kInitialEase);
    const auto drop = review(second, Rating::kAgain);
    CHECK(drop.step == 0);
    CHECK(drop.interval_seconds == 60);

    const auto graduate = review(second, Rating::kEasy);
    CHECK(graduate.state == LearningState::kReview);
    CHECK(graduate.interval_seconds == 86400);
    CHECK(graduate.due_at == kNow + kDayMs);
    CHECK(graduate.ease == kInitialEase);
}


TEST_CASE("every state and rating combination follows the 8.4 table",
          "[scheduler]") {
    struct Row {
        LearningState from;
        int step;
        std::int64_t interval_seconds;
        double ease;
        Rating rating;
        LearningState to;
        int to_step;
        std::int64_t to_interval;
        double to_ease;
    };
    const Row rows[] = {
        // new
        {LearningState::kNew, 0, 0, 2.5, Rating::kAgain, LearningState::kLearning, 0, 60, 2.5},
        {LearningState::kNew, 0, 0, 2.5, Rating::kHard, LearningState::kLearning, 1, 600, 2.5},
        {LearningState::kNew, 0, 0, 2.5, Rating::kGood, LearningState::kLearning, 1, 600, 2.5},
        {LearningState::kNew, 0, 0, 2.5, Rating::kEasy, LearningState::kLearning, 1, 600, 2.5},
        // learning step 0
        {LearningState::kLearning, 0, 60, 2.5, Rating::kAgain, LearningState::kLearning, 0, 60, 2.5},
        {LearningState::kLearning, 0, 60, 2.5, Rating::kHard, LearningState::kLearning, 1, 600, 2.5},
        {LearningState::kLearning, 0, 60, 2.5, Rating::kGood, LearningState::kLearning, 1, 600, 2.5},
        {LearningState::kLearning, 0, 60, 2.5, Rating::kEasy, LearningState::kLearning, 1, 600, 2.5},
        // learning step 1
        {LearningState::kLearning, 1, 600, 2.5, Rating::kAgain, LearningState::kLearning, 0, 60, 2.5},
        {LearningState::kLearning, 1, 600, 2.5, Rating::kHard, LearningState::kReview, 0, 86400, 2.5},
        {LearningState::kLearning, 1, 600, 2.5, Rating::kGood, LearningState::kReview, 0, 86400, 2.5},
        {LearningState::kLearning, 1, 600, 2.5, Rating::kEasy, LearningState::kReview, 0, 86400, 2.5},
        // review, three-day interval
        {LearningState::kReview, 0, 3 * 86400, 2.5, Rating::kAgain, LearningState::kRelearning, 0,
         600, 2.3},
        {LearningState::kReview, 0, 3 * 86400, 2.5, Rating::kHard, LearningState::kReview, 0,
         4 * 86400, 2.35},
        {LearningState::kReview, 0, 3 * 86400, 2.5, Rating::kGood, LearningState::kReview, 0,
         8 * 86400, 2.55},
        {LearningState::kReview, 0, 3 * 86400, 2.5, Rating::kEasy, LearningState::kReview, 0,
         10 * 86400, 2.65},
        // relearning
        {LearningState::kRelearning, 0, 600, 2.4, Rating::kAgain,
         LearningState::kRelearning, 0, 600, 2.4},
        {LearningState::kRelearning, 0, 600, 2.4, Rating::kHard, LearningState::kReview, 0,
         86400, 2.4},
        {LearningState::kRelearning, 0, 600, 2.4, Rating::kGood, LearningState::kReview, 0,
         86400, 2.4},
        {LearningState::kRelearning, 0, 600, 2.4, Rating::kEasy, LearningState::kReview, 0,
         86400, 2.4},
    };
    for (const auto& row : rows) {
        INFO("state " << static_cast<int>(row.from) << " rating "
                      << static_cast<int>(row.rating));
        const auto result =
            review(state(row.from, row.step, row.interval_seconds, row.ease), row.rating);
        CHECK(result.state == row.to);
        CHECK(result.step == row.to_step);
        CHECK(result.interval_seconds == row.to_interval);
        CHECK(result.ease == Catch::Approx(row.to_ease));
    }
}

TEST_CASE("long-term intervals follow the Sprout-SRS table", "[scheduler]") {
    const auto one_day = state(LearningState::kReview, 0, 86400, 2.5);

    const auto good = review(one_day, Rating::kGood);
    CHECK(good.state == LearningState::kReview);
    CHECK(good.interval_seconds == 3 * 86400);  // 2.5 rounds half up
    CHECK(good.ease == Catch::Approx(2.55));
    CHECK(good.due_at == kNow + 3 * kDayMs);

    const auto hard = review(one_day, Rating::kHard);
    CHECK(hard.interval_seconds == 2 * 86400);  // 1.2 -> 1, lower bound old+1 = 2
    CHECK(hard.ease == Catch::Approx(2.35));

    const auto easy = review(one_day, Rating::kEasy);
    CHECK(easy.interval_seconds == 3 * 86400);  // 3.25 rounds to 3
    CHECK(easy.ease == Catch::Approx(2.65));

    const auto three_days = state(LearningState::kReview, 0, 3 * 86400, 2.55);
    const auto next = review(three_days, Rating::kGood);
    CHECK(next.interval_seconds == 8 * 86400);  // 7.65 -> 8
}

TEST_CASE("review failure enters relearning", "[scheduler]") {
    const auto current = state(LearningState::kReview, 0, 10 * 86400, 2.5, 2);
    const auto again = review(current, Rating::kAgain);
    CHECK(again.state == LearningState::kRelearning);
    CHECK(again.interval_seconds == 600);
    CHECK(again.due_at == kNow + 600 * kSecondMs);
    CHECK(again.lapses == 3);
    CHECK(again.ease == Catch::Approx(2.3));

    const auto relearning = state(LearningState::kRelearning, 0, 600, 2.3, 3);
    const auto retry = review(relearning, Rating::kAgain);
    CHECK(retry.state == LearningState::kRelearning);
    CHECK(retry.lapses == 3);
    CHECK(retry.ease == Catch::Approx(2.3));

    const auto recovered = review(relearning, Rating::kGood);
    CHECK(recovered.state == LearningState::kReview);
    CHECK(recovered.interval_seconds == 86400);
    CHECK(recovered.lapses == 3);
}

TEST_CASE("interval bounds and ease clamps", "[scheduler]") {
    const auto long_interval = state(LearningState::kReview, 0, 100 * 86400, 2.5);
    const auto clamped = review(long_interval, Rating::kGood, 1.0, 180);
    CHECK(clamped.interval_seconds == 180 * 86400);
    CHECK(clamped.due_at == kNow + 180 * kDayMs);

    const auto at_ceiling = state(LearningState::kReview, 0, 180 * 86400, 2.5);
    const auto stays = review(at_ceiling, Rating::kGood, 1.0, 180);
    CHECK(stays.interval_seconds == 180 * 86400);

    const auto low_ease = state(LearningState::kReview, 0, 2 * 86400, kMinEase);
    const auto floor = review(low_ease, Rating::kHard);
    CHECK(floor.ease == Catch::Approx(kMinEase));

    const auto high_ease = state(LearningState::kReview, 0, 2 * 86400, kMaxEase);
    const auto ceiling = review(high_ease, Rating::kEasy);
    CHECK(ceiling.ease == Catch::Approx(kMaxEase));
}

TEST_CASE("jitter applies to intervals of seven days or more", "[scheduler]") {
    const auto ten_days = state(LearningState::kReview, 0, 10 * 86400, 2.5);
    const auto high = review(ten_days, Rating::kGood, 1.1);
    CHECK(high.interval_seconds == 28 * 86400);  // 27.5 -> 28
    const auto low = review(ten_days, Rating::kGood, 0.9);
    CHECK(low.interval_seconds == 23 * 86400);  // 22.5 -> 23

    const auto six_days = state(LearningState::kReview, 0, 6 * 86400, 2.5);
    const auto jittered = review(six_days, Rating::kGood, 1.1);
    CHECK(jittered.interval_seconds == 17 * 86400);  // 6*2.5 = 15 >= 7, jitter applies
}

TEST_CASE("invalid jitter is rejected", "[scheduler]") {
    const auto current = state(LearningState::kReview, 0, 86400, 2.5);
    const auto result = apply_review(current, Rating::kGood, kNow, 365, 1.5);
    REQUIRE_FALSE(result.has_value());
    CHECK(result.error().code == ErrorCode::kInvalidArgument);
}

TEST_CASE("duration estimate rounds to minutes", "[scheduler]") {
    CHECK(estimate_minutes(0) == 0);
    CHECK(estimate_minutes(1) == 1);
    CHECK(estimate_minutes(4) == 3);
    CHECK(estimate_minutes(8) == 5);
}
