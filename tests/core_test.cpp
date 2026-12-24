#include <catch_amalgamated.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "wordsprout/app/core.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/domain/scheduler.h"
#include "wordsprout/infra/database.h"
#include "wordsprout/infra/schema.h"

using namespace ws;
namespace fs = std::filesystem;

namespace {

class TestEnv {
public:
    TestEnv() {
        root_ = fs::current_path() / (".core-test-" + new_uuid_v7());
        fs::create_directories(root_);
        now_ = 1'763'700'000'000;
        options_.data_root = root_.string();
        options_.acquire_lock = false;
        options_.calendar = std::make_shared<FixedOffsetCalendar>(480);
        options_.clock = [this] { return now_; };
        options_.jitter = [] { return 1.0; };
        options_.app_version = "1.0.0-test";
    }
    ~TestEnv() {
        std::error_code ignored;
        fs::remove_all(root_, ignored);
    }

    Result<std::unique_ptr<Core>> open() { return Core::open(options_); }
    CoreOptions& options() { return options_; }
    const fs::path& root() const { return root_; }
    Timestamp& now() { return now_; }

    Profile create_profile(Core& core, const std::string& name = "小满",
                           ProfileMode mode = ProfileMode::kChild) {
        auto profile = core.create_profile(name, "🌱", mode);
        REQUIRE(profile.has_value());
        return *profile;
    }

    Group create_group(Core& core, const ProfileId& profile, const std::string& name = "英语单词") {
        auto group = core.create_group(profile, name);
        REQUIRE(group.has_value());
        return *group;
    }

    CardView add_card(Core& core, const ProfileId& profile, const GroupId& group,
                      const std::string& term, const std::string& meaning = "测试") {
        CardDraft draft;
        draft.group_id = group;
        draft.term = term;
        draft.meaning_zh = meaning;
        auto card = core.add_card(profile, draft);
        REQUIRE(card.has_value());
        return *card;
    }

private:
    fs::path root_;
    Timestamp now_;
    CoreOptions options_;
};

std::string m4a_bytes() {
    // The media store only inspects the M4A container signature.
    std::string bytes(24, '\0');
    bytes.replace(4, 4, "ftyp");
    bytes.replace(8, 4, "M4A ");
    return bytes;
}

std::string png_bytes() {
    // 1x1 transparent PNG.
    static const unsigned char data[] = {
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49,
        0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06,
        0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44,
        0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D,
        0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42,
        0x60, 0x82};
    return std::string(reinterpret_cast<const char*>(data), sizeof(data));
}

void write_bytes(const fs::path& path, const std::string& bytes) {
    std::ofstream stream(path, std::ios::binary | std::ios::trunc);
    REQUIRE(stream.good());
    stream << bytes;
    stream.flush();
    REQUIRE(stream.good());
}

/// Runs a write statement against the live database through a second connection.
/// Tests use this only for states the public facade cannot reach (for example
/// archiving a profile, which has no dedicated API).
void execute_sql(Core& core, const std::string& sql,
                 const std::vector<std::string>& params = {}) {
    auto db = Database::open(core.paths().database_path(core.generation()));
    REQUIRE(db.has_value());
    auto statement = db->prepare(sql);
    REQUIRE(statement.has_value());
    for (std::size_t i = 0; i < params.size(); ++i) {
        REQUIRE(statement->bind(static_cast<int>(i) + 1, params[i]).has_value());
    }
    auto row = statement->step();
    REQUIRE(row.has_value());
    db->close();
}

/// Reads a single integer from the live database.
int query_int(Core& core, const std::string& sql,
              const std::vector<std::string>& params = {}) {
    auto db = Database::open(core.paths().database_path(core.generation()));
    REQUIRE(db.has_value());
    auto statement = db->prepare(sql);
    REQUIRE(statement.has_value());
    for (std::size_t i = 0; i < params.size(); ++i) {
        REQUIRE(statement->bind(static_cast<int>(i) + 1, params[i]).has_value());
    }
    auto row = statement->step();
    REQUIRE(row.has_value());
    REQUIRE(*row);
    const int value = static_cast<int>(statement->int64(0));
    db->close();
    return value;
}

int daily_used(Core& core) {
    return query_int(core, "SELECT COALESCE(SUM(used_count), 0) FROM daily_new_usage");
}

}  // namespace

TEST_CASE("records aggregate effective attempts and count introduced cards once", "[stats]") {
    TestEnv env;
    auto opened = env.open();
    REQUIRE(opened);
    auto& core = **opened;
    const auto profile = env.create_profile(core, "小满", ProfileMode::kAdult);
    const auto group = env.create_group(core, profile.id);
    const auto other = env.create_group(core, profile.id, "其他组");
    const auto second = env.create_profile(core, "小雨");
    auto a = env.add_card(core, profile.id, group.id, "apple");
    auto b = env.add_card(core, profile.id, group.id, "banana");
    auto c = env.add_card(core, profile.id, group.id, "cat");
    const auto date = core.local_date(env.now());
    REQUIRE_FALSE(core.study_stats(second.id, group.id));
    auto empty = core.study_stats(profile.id, group.id);
    REQUIRE(empty);
    CHECK((*empty)["days"].empty());

    auto grade = [&](const CardView& card, Rating rating, bool timed = true) {
        auto plan = core.build_card_session(profile.id, card.card.group_id, card.card.id);
        REQUIRE(plan);
        auto item = plan->current.item_id;
        REQUIRE(core.reveal(plan->session_id, item));
        const auto id = new_uuid_v7();
        auto result = timed ? core.submit_review(plan->session_id, item, id, rating, true, 2200, 8000, 2000)
                            : core.submit_review(plan->session_id, item, id, rating, true, 2200);
        REQUIRE(result);
        auto duplicate = core.submit_review(plan->session_id, item, id, rating);
        REQUIRE(duplicate);
        CHECK(duplicate->duplicate);
        CHECK(duplicate->log.recall_ms == result->log.recall_ms);
        return plan->session_id;
    };
    const auto undo = grade(a, Rating::kGood);
    auto reverted = core.undo_last_review(undo);
    REQUIRE(reverted);
    CHECK(reverted->log.recall_ms == 8000);
    REQUIRE(core.abandon_session(undo));
    grade(a, Rating::kGood);
    execute_sql(core, "UPDATE learning_states SET state='review', interval_seconds=86400, "
                      "due_at=1 WHERE card_id IN (?,?)", {b.card.id, c.card.id});
    grade(b, Rating::kAgain);
    grade(c, Rating::kHard, false);
    env.now() += 11 * kMinuteMs;
    grade(b, Rating::kGood);
    grade(env.add_card(core, profile.id, other.id, "dog"), Rating::kGood);
    const auto quota = daily_used(core);
    auto report = core.study_stats(profile.id, group.id);
    REQUIRE(report);
    const auto& day = (*report)["days"][date];
    CHECK(day["cards"] == 3);
    CHECK(day["total"] == 4);
    CHECK(day["new"] == 1);
    CHECK(day["first"] == 2);
    CHECK(day["remembered"] == 1);
    CHECK(day["timed"] == 3);
    CHECK(day["recall_ms"] == 24000);
    CHECK(day["answer_ms"] == 6000);
    CHECK(day["again"] == 1);
    auto records = core.day_records(profile.id, group.id, date, 0);
    REQUIRE(records);
    CHECK((*records)["total"] == 3);
    for (const auto& card : (*records)["cards"]) {
        if (card["term"] == "banana") {
            REQUIRE(card["events"].size() == 2);
            CHECK(card["events"][0]["rating"] == "again");
            CHECK(card["events"][1]["answer_ms"] == 2000);
        }
    }
    auto all = core.study_stats(profile.id, std::nullopt);
    REQUIRE(all);
    CHECK((*all)["days"][date]["total"] == 5);
    execute_sql(core, "UPDATE review_logs SET applied=0 WHERE group_id=?", {other.id});
    all = core.study_stats(profile.id, std::nullopt);
    REQUIRE(all);
    CHECK((*all)["days"][date]["total"] == 4);
    CHECK(daily_used(core) == quota);

    const auto tomorrow = core.local_date(env.now() + kDayMs);
    execute_sql(core, "UPDATE learning_states SET due_at=? WHERE group_id=?",
                {std::to_string(env.now() + kDayMs), group.id});
    execute_sql(core, "UPDATE learning_states SET paused_at=1 WHERE card_id=?", {a.card.id});
    execute_sql(core, "UPDATE cards SET archived_at=1 WHERE id=?", {b.card.id});
    report = core.study_stats(profile.id, group.id);
    REQUIRE(report);
    CHECK((*report)["due"][tomorrow] == 1);
    CHECK((*report)["days"][date]["total"] == 4);
}

TEST_CASE("first-run flow: profile, group, card, review", "[core]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());

    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    CHECK(group.profile_id == profile.id);
    CHECK(group.learning_type == LearningType::kEnWord);

    auto refreshed = (*core)->profile(profile.id);
    REQUIRE(refreshed.has_value());
    CHECK(refreshed->active_group_id == group.id);

    auto card = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");
    CHECK(card.card.term == "penguin");
    CHECK(card.state.state == LearningState::kNew);
    CHECK(card.prompt == PromptKind::kMeaningToWord);
    CHECK(card.usable);

    CardDraft duplicate_draft;
    duplicate_draft.group_id = group.id;
    duplicate_draft.term = "Penguin";
    duplicate_draft.meaning_zh = "企鹅";
    auto duplicate = (*core)->add_card(profile.id, duplicate_draft);
    REQUIRE_FALSE(duplicate.has_value());
    CHECK(duplicate.error().code == ErrorCode::kDuplicate);
    CHECK(duplicate.error().detail == card.card.id);

    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->due_count == 0);
    CHECK(home->available_new_count == 1);
    CHECK(home->batch_size == 1);

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    CHECK(plan->total_start == 1);
    CHECK(plan->current.card_id == card.card.id);
    CHECK(plan->new_count == 1);

    auto revealed = (*core)->reveal(plan->session_id, plan->current.item_id);
    REQUIRE(revealed.has_value());
    const ReviewEventId event = new_uuid_v7();
    auto outcome = (*core)->submit_review(plan->session_id, plan->current.item_id, event,
                                          Rating::kGood);
    REQUIRE(outcome.has_value());
    CHECK(outcome->completed);
    CHECK(outcome->log.state_before == LearningState::kNew);
    CHECK(outcome->log.state_after == LearningState::kLearning);
    CHECK(outcome->log.interval_after == 600);

    auto used = (*core)->home(profile.id, group.id);
    REQUIRE(used.has_value());
    CHECK(used->available_new_count == 0);

    auto history = (*core)->card_history(profile.id, card.card.id);
    REQUIRE(history.has_value());
    CHECK(history->size() == 1);

    // Retrying the same event is idempotent and does not write another log.
    auto retry = (*core)->submit_review(plan->session_id, plan->current.item_id, event,
                                        Rating::kGood);
    REQUIRE(retry.has_value());
    CHECK(retry->duplicate);
    auto history_after = (*core)->card_history(profile.id, card.card.id);
    REQUIRE(history_after.has_value());
    CHECK(history_after->size() == 1);

    // The learning step becomes due ten minutes later.
    env.now() += 10 * kMinuteMs;
    auto due_home = (*core)->home(profile.id, group.id);
    REQUIRE(due_home.has_value());
    CHECK(due_home->due_count == 1);

    auto second = (*core)->build_session(profile.id, group.id);
    REQUIRE(second.has_value());
    REQUIRE((*core)->reveal(second->session_id, second->current.item_id).has_value());
    auto graduated = (*core)->submit_review(second->session_id, second->current.item_id,
                                            new_uuid_v7(), Rating::kGood);
    REQUIRE(graduated.has_value());
    CHECK(graduated->log.state_after == LearningState::kReview);
    CHECK(graduated->log.interval_after == 86400);
    CHECK(graduated->bloomed_cards == 0);
}

TEST_CASE("daily new allowance and explicit extra learning", "[core]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);

    std::vector<CardId> ids;
    for (const auto& term : {"one", "two", "three"}) {
        ids.push_back(env.add_card(**core, profile.id, group.id, term).card.id);
    }

    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->available_new_count == 2);  // child default

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    CHECK(plan->total_start == 2);

    for (int i = 0; i < 2; ++i) {
        REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
        auto outcome = (*core)->submit_review(plan->session_id, plan->current.item_id,
                                              new_uuid_v7(), Rating::kGood);
        REQUIRE(outcome.has_value());
        if (outcome->next) {
            plan->current = *outcome->next;
        }
    }

    auto exhausted = (*core)->home(profile.id, group.id);
    REQUIRE(exhausted.has_value());
    CHECK(exhausted->allowance_exhausted);
    CHECK(exhausted->available_new_count == 0);

    auto blocked = (*core)->build_session(profile.id, group.id);
    REQUIRE_FALSE(blocked.has_value());

    // "Study this one now" is an explicit extra introduction.
    auto single = (*core)->build_card_session(profile.id, group.id, ids[2]);
    REQUIRE(single.has_value());
    REQUIRE((*core)->reveal(single->session_id, single->current.item_id).has_value());
    auto extra = (*core)->submit_review(single->session_id, single->current.item_id,
                                        new_uuid_v7(), Rating::kGood, true);
    REQUIRE(extra.has_value());
    CHECK(extra->log.state_before == LearningState::kNew);
    CHECK(extra->log.state_after == LearningState::kLearning);
}

TEST_CASE("child mode rejects four-level ratings unless enabled", "[core]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "penguin");

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    auto rejected = (*core)->submit_review(plan->session_id, plan->current.item_id,
                                           new_uuid_v7(), Rating::kHard);
    REQUIRE_FALSE(rejected.has_value());
    CHECK(rejected.error().code == ErrorCode::kInvalidArgument);

    // Adult profiles can always use four grades.
    auto adult = env.create_profile(**core, "爸爸", ProfileMode::kAdult);
    auto adult_group = env.create_group(**core, adult.id, "阅读单词");
    auto card = env.add_card(**core, adult.id, adult_group.id, "penguin");
    auto adult_plan = (*core)->build_session(adult.id, adult_group.id);
    REQUIRE(adult_plan.has_value());
    REQUIRE((*core)->reveal(adult_plan->session_id, adult_plan->current.item_id).has_value());
    auto outcome = (*core)->submit_review(adult_plan->session_id, adult_plan->current.item_id,
                                          new_uuid_v7(), Rating::kHard);
    REQUIRE(outcome.has_value());
    CHECK(outcome->log.rating == Rating::kHard);
    (void)card;
}

TEST_CASE("image-only cards fall back to text and are excluded when the image is missing",
          "[core][media]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);

    const fs::path image = env.root() / "penguin.png";
    {
        std::ofstream stream(image, std::ios::binary);
        stream << png_bytes();
    }
    CardDraft draft;
    draft.group_id = group.id;
    draft.term = "penguin";
    draft.image_source_path = image.string();
    auto card = (*core)->add_card(profile.id, draft);
    REQUIRE(card.has_value());
    CHECK(card->card.image_path.has_value());
    CHECK(card->prompt == PromptKind::kImageToWord);
    CHECK(fs::exists((*core)->media_absolute_path(*card->card.image_path)));

    // Remove the image: the card keeps its progress but cannot be shown.
    fs::remove((*core)->media_absolute_path(*card->card.image_path));
    auto broken = (*core)->card(profile.id, card->card.id);
    REQUIRE(broken.has_value());
    CHECK(broken->image_missing);
    CHECK_FALSE(broken->usable);

    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->available_new_count == 0);

    auto plan = (*core)->build_session(profile.id, group.id);
    CHECK_FALSE(plan.has_value());

    // Adding a meaning repairs the card without resetting its state.
    CardDraft repair;
    repair.group_id = group.id;
    repair.term = "penguin";
    repair.meaning_zh = "企鹅";
    repair.keep_existing_image = true;
    auto repaired = (*core)->update_card(profile.id, card->card.id, repair);
    REQUIRE(repaired.has_value());
    CHECK(repaired->usable);
    CHECK(repaired->prompt == PromptKind::kMeaningToWord);
    CHECK(repaired->state.state == LearningState::kNew);
}


TEST_CASE("unusable new cards do not consume the daily allowance", "[core][media]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    const fs::path image = env.root() / "lost.png";
    {
        std::ofstream stream(image, std::ios::binary);
        stream << png_bytes();
    }
    CardDraft broken;
    broken.group_id = group.id;
    broken.term = "lost";
    broken.image_source_path = image.string();
    auto broken_card = (*core)->add_card(profile.id, broken);
    REQUIRE(broken_card.has_value());
    fs::remove((*core)->media_absolute_path(*broken_card->card.image_path));

    env.add_card(**core, profile.id, group.id, "one");
    env.add_card(**core, profile.id, group.id, "two");

    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->total_cards == 3);
    CHECK(home->available_new_count == 2);

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    CHECK(plan->total_start == 2);
    CHECK(plan->current.card.card.term == "one");
}

TEST_CASE("pausing removes a card from the queue and resuming restores it", "[core]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto card = env.add_card(**core, profile.id, group.id, "penguin");

    REQUIRE((*core)->pause_card(profile.id, card.card.id).has_value());
    auto paused = (*core)->card(profile.id, card.card.id);
    REQUIRE(paused.has_value());
    CHECK(paused->paused);
    CHECK((*core)->home(profile.id, group.id)->available_new_count == 0);

    REQUIRE((*core)->resume_card(profile.id, card.card.id).has_value());
    auto resumed = (*core)->card(profile.id, card.card.id);
    REQUIRE(resumed.has_value());
    CHECK_FALSE(resumed->paused);
    CHECK((*core)->home(profile.id, group.id)->available_new_count == 1);
}


TEST_CASE("archiving a group hides its cards from study summaries", "[core]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto first = env.create_group(**core, profile.id, "英语单词");
    auto second = env.create_group(**core, profile.id, "绘本");
    env.add_card(**core, profile.id, first.id, "penguin");
    env.add_card(**core, profile.id, second.id, "apple");

    auto before = (*core)->garden_summary(profile.id, std::nullopt);
    REQUIRE(before.has_value());
    CHECK(before->total_count == 2);

    REQUIRE((*core)->archive_group(profile.id, first.id).has_value());
    auto after = (*core)->garden_summary(profile.id, std::nullopt);
    REQUIRE(after.has_value());
    CHECK(after->total_count == 1);

    CardQuery query;
    auto all = (*core)->cards(profile.id, std::nullopt, query);
    REQUIRE(all.has_value());
    REQUIRE(all->size() == 1);
    CHECK(all->front().card.term == "apple");

    REQUIRE((*core)->restore_group(profile.id, first.id).has_value());
    auto restored = (*core)->garden_summary(profile.id, std::nullopt);
    REQUIRE(restored.has_value());
    CHECK(restored->total_count == 2);
}

TEST_CASE("group due counts use the same filter as the review queue", "[core][groups]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto first = env.create_group(**core, profile.id, "课本");
    auto second = env.create_group(**core, profile.id, "绘本");

    const fs::path image = env.root() / "lost.png";
    {
        std::ofstream stream(image, std::ios::binary);
        stream << png_bytes();
    }
    CardDraft image_only;
    image_only.group_id = first.id;
    image_only.term = "lost";
    image_only.image_source_path = image.string();
    auto unusable = (*core)->add_card(profile.id, image_only);
    REQUIRE(unusable.has_value());

    auto regular_a = env.add_card(**core, profile.id, first.id, "alpha");
    auto regular_b = env.add_card(**core, profile.id, first.id, "bravo");
    auto paused = env.add_card(**core, profile.id, first.id, "charlie");
    env.add_card(**core, profile.id, second.id, "delta");

    const auto learn = [&](const GroupId& group, const CardId& card) {
        auto plan = (*core)->build_card_session(profile.id, group, card);
        REQUIRE(plan.has_value());
        REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
        auto outcome = (*core)->submit_review(plan->session_id, plan->current.item_id,
                                              new_uuid_v7(), Rating::kGood, true);
        REQUIRE(outcome.has_value());
    };
    learn(first.id, unusable->card.id);
    learn(first.id, regular_a.card.id);
    learn(first.id, regular_b.card.id);
    learn(first.id, paused.card.id);
    fs::remove((*core)->media_absolute_path(*unusable->card.image_path));
    REQUIRE((*core)->pause_card(profile.id, paused.card.id).has_value());

    // A new card in the second group has never been learned and is not due.
    env.now() += 15 * kMinuteMs;

    auto summaries = (*core)->groups(profile.id);
    REQUIRE(summaries.has_value());
    REQUIRE(summaries->size() == 2);
    int first_due = -1;
    int second_due = -1;
    for (const auto& summary : *summaries) {
        if (summary.group.id == first.id) {
            first_due = summary.due_count;
        } else if (summary.group.id == second.id) {
            second_due = summary.due_count;
        }
    }
    // `unusable` lost its only prompt material and `paused` is resting.
    CHECK(first_due == 2);
    CHECK(second_due == 0);

    auto home = (*core)->home(profile.id, first.id);
    REQUIRE(home.has_value());
    CHECK(home->due_count == first_due);

    auto plan = (*core)->build_session(profile.id, first.id);
    REQUIRE(plan.has_value());
    CHECK(plan->due_count == first_due);
    CHECK(plan->total_start == first_due);

    // Archiving hides the group from the default list and from due counts.
    REQUIRE((*core)->archive_group(profile.id, second.id).has_value());
    auto visible = (*core)->groups(profile.id);
    REQUIRE(visible.has_value());
    CHECK(visible->size() == 1);
}

TEST_CASE("dictation draws only playable cards and never changes scheduling", "[core][dictation]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);

    const fs::path audio = env.root() / "alpha.m4a";
    {
        std::ofstream stream(audio, std::ios::binary);
        stream << m4a_bytes();
    }
    CardDraft recorded;
    recorded.group_id = group.id;
    recorded.term = "alpha";
    recorded.meaning_zh = "阿尔法";
    recorded.audio_source_path = audio.string();
    auto with_audio = (*core)->add_card(profile.id, recorded);
    REQUIRE(with_audio.has_value());
    CHECK(with_audio->card.audio_path.has_value());
    CHECK_FALSE(with_audio->audio_missing);

    std::vector<CardView> cards{*with_audio};
    for (const auto& term : {"bravo", "charlie", "delta", "echo"}) {
        cards.push_back(env.add_card(**core, profile.id, group.id, term));
    }
    std::map<CardId, StudyState> before;
    for (const auto& card : cards) {
        before[card.card.id] = card.state;
    }
    auto home_before = (*core)->home(profile.id, group.id);
    REQUIRE(home_before.has_value());

    // Recordings work even when system speech is turned off; cards with only
    // TTS pronunciation become ineligible in that configuration.
    auto settings_profile = (*core)->profile(profile.id);
    REQUIRE(settings_profile.has_value());
    settings_profile->settings.system_tts = false;
    REQUIRE((*core)->update_profile(*settings_profile).has_value());

    auto recording_only = (*core)->build_dictation(profile.id, group.id, 0);
    REQUIRE(recording_only.has_value());
    CHECK(recording_only->available_count == 1);
    CHECK(recording_only->cards.empty());

    auto drawn_recording = (*core)->build_dictation(profile.id, group.id, 5);
    REQUIRE(drawn_recording.has_value());
    REQUIRE(drawn_recording->cards.size() == 1);
    CHECK(drawn_recording->cards.front().card.id == with_audio->card.id);

    settings_profile = (*core)->profile(profile.id);
    REQUIRE(settings_profile.has_value());
    settings_profile->settings.system_tts = true;
    REQUIRE((*core)->update_profile(*settings_profile).has_value());

    auto available = (*core)->build_dictation(profile.id, group.id, 0);
    REQUIRE(available.has_value());
    CHECK(available->available_count == 5);
    CHECK(available->cards.empty());

    // Paused and archived cards are never drawn.
    REQUIRE((*core)->pause_card(profile.id, cards[1].card.id).has_value());
    REQUIRE((*core)->archive_card(profile.id, cards[2].card.id).has_value());
    auto filtered = (*core)->build_dictation(profile.id, group.id, 10);
    REQUIRE(filtered.has_value());
    CHECK(filtered->available_count == 3);
    REQUIRE(filtered->cards.size() == 3);
    std::set<CardId> drawn;
    for (const auto& card : filtered->cards) {
        drawn.insert(card.card.id);
        CHECK(card.card.id != cards[1].card.id);
        CHECK(card.card.id != cards[2].card.id);
    }
    CHECK(drawn.size() == filtered->cards.size());

    auto two = (*core)->build_dictation(profile.id, group.id, 2);
    REQUIRE(two.has_value());
    CHECK(two->available_count == 3);
    CHECK(two->cards.size() == 2);
    CHECK(two->cards[0].card.id != two->cards[1].card.id);

    // A practice round leaves progress, due times and the new-card allowance
    // exactly as they were.
    for (const auto& card : cards) {
        auto after = (*core)->card(profile.id, card.card.id);
        REQUIRE(after.has_value());
        const auto& old = before[card.card.id];
        CHECK(after->state.state == old.state);
        CHECK(after->state.due_at == old.due_at);
        CHECK(after->state.reps == old.reps);
        CHECK(after->state.interval_seconds == old.interval_seconds);
    }
    auto home_after = (*core)->home(profile.id, group.id);
    REQUIRE(home_after.has_value());
    CHECK(home_after->available_new_count == home_before->available_new_count);
    CHECK(home_after->due_count == home_before->due_count);
}

TEST_CASE("backup export, preflight and restore round-trip", "[core][backup]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);

    const fs::path image = env.root() / "apple.png";
    {
        std::ofstream stream(image, std::ios::binary);
        stream << png_bytes();
    }
    CardDraft draft;
    draft.group_id = group.id;
    draft.term = "apple";
    draft.meaning_zh = "苹果";
    draft.image_source_path = image.string();
    auto card = (*core)->add_card(profile.id, draft);
    REQUIRE(card.has_value());

    // The backup carries a device identity and TV pairing; restoring it on
    // another device must not clone that identity (v1.6, 4.6).
    REQUIRE((*core)->set_device_name("书房 Mac").has_value());
    const std::string source_device = (*core)->device_id();
    SyncSettings sharing;
    sharing.enabled = true;
    sharing.profile_id = profile.id;
    sharing.group_id = group.id;
    REQUIRE((*core)->configure_sync(sharing).has_value());
    auto paired =
        (*core)->register_sync_device("客厅电视", "0123456789abcdef0123456789abcdef");
    REQUIRE(paired.has_value());

    const fs::path zip = env.root() / "backup.zip";
    auto exported = (*core)->export_backup(zip.string());
    REQUIRE(exported.has_value());
    CHECK(exported->valid);
    CHECK(exported->profile_count == 1);
    CHECK(exported->card_count == 1);
    CHECK(fs::exists(zip));

    auto preflight = (*core)->preflight_backup(zip.string());
    REQUIRE(preflight.has_value());
    CHECK(preflight->valid);
    CHECK(preflight->profile_names.size() == 1);

    // Restoring into a fresh data directory replaces its data and reloads the core.
    TestEnv target;
    auto restored_core = target.open();
    REQUIRE(restored_core.has_value());
    auto target_profile = target.create_profile(**restored_core, "临时");
    (void)target_profile;
    auto restore = (*restored_core)->restore_backup(zip.string());
    REQUIRE(restore.has_value());
    CHECK(restore->valid);

    // A restore is a new independent copy: new device id, default display name,
    // sharing off and no inherited TV pairings.
    CHECK((*restored_core)->device_id() != source_device);
    CHECK((*restored_core)->device_name() == kDefaultDeviceName);
    CHECK_FALSE((*restored_core)->sync_settings().enabled);
    auto restored_status = (*restored_core)->sync_admin_status();
    REQUIRE(restored_status.has_value());
    CHECK(restored_status->devices.empty());
    CHECK((*restored_core)->last_warning().find("重新配对") != std::string::npos);
    // The UI can dismiss the one-shot warning; it must not come back.
    (*restored_core)->clear_last_warning();
    CHECK((*restored_core)->last_warning().empty());

    auto profiles = (*restored_core)->profiles();
    REQUIRE(profiles.has_value());
    REQUIRE(profiles->size() == 1);
    CHECK(profiles->front().profile.name == "小满");

    auto groups = (*restored_core)->groups(profiles->front().profile.id);
    REQUIRE(groups.has_value());
    REQUIRE(groups->size() == 1);
    auto cards = (*restored_core)->cards(profiles->front().profile.id, groups->front().group.id,
                                         CardQuery{});
    REQUIRE(cards.has_value());
    REQUIRE(cards->size() == 1);
    CHECK(cards->front().card.term == "apple");
    CHECK(cards->front().card.image_path.has_value());
    CHECK(fs::exists((*restored_core)->media_absolute_path(*cards->front().card.image_path)));

    // A corrupt zip is rejected without touching the current data.
    const fs::path corrupt = target.root() / "corrupt.zip";
    {
        std::ofstream stream(corrupt, std::ios::binary);
        stream << "not a zip";
    }
    auto bad = (*restored_core)->restore_backup(corrupt.string());
    CHECK_FALSE(bad.has_value());
    CHECK((*restored_core)->profiles()->size() == 1);
}

TEST_CASE("snapshot creation and database snapshot restore", "[core][backup]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "penguin");

    auto snapshot = (*core)->create_snapshot();
    REQUIRE(snapshot.has_value());
    CHECK(fs::exists(snapshot->path));

    auto second = env.add_card(**core, profile.id, group.id, "apple");
    CHECK((*core)->cards(profile.id, group.id, CardQuery{})->size() == 2);

    auto preflight = (*core)->preflight_snapshot(snapshot->path);
    REQUIRE(preflight.has_value());
    CHECK(preflight->valid);
    CHECK(preflight->card_count == 1);

    auto restored = (*core)->restore_snapshot(snapshot->path);
    REQUIRE(restored.has_value());
    auto cards = (*core)->cards(profile.id, group.id, CardQuery{});
    REQUIRE(cards.has_value());
    CHECK(cards->size() == 1);
    CHECK(cards->front().card.term == "penguin");
    (void)second;
}

TEST_CASE("a damaged database opens in recovery mode and restores a snapshot",
          "[core][backup][recovery]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "penguin");

    auto snapshot = (*core)->create_snapshot();
    REQUIRE(snapshot.has_value());
    const std::string generation = (*core)->generation();
    const fs::path db_path = (*core)->paths().database_path(generation);
    core->reset();

    {
        std::ofstream stream(db_path, std::ios::binary | std::ios::trunc);
        stream << "this is not a sqlite database";
    }
    std::error_code ignored;
    fs::remove(db_path.string() + "-wal", ignored);
    fs::remove(db_path.string() + "-shm", ignored);

    // Opening must not fail: the UI needs a handle to offer recovery (6.8).
    auto broken = env.open();
    REQUIRE(broken.has_value());
    CHECK((*broken)->degraded());
    CHECK_FALSE((*broken)->recovery_reason().empty());

    auto preflight = (*broken)->preflight_snapshot(snapshot->path);
    REQUIRE(preflight.has_value());
    CHECK(preflight->valid);
    CHECK(preflight->card_count == 1);

    auto restored = (*broken)->restore_snapshot(snapshot->path);
    REQUIRE(restored.has_value());
    CHECK_FALSE((*broken)->degraded());
    CHECK((*broken)->recovery_reason().empty());

    auto profiles = (*broken)->profiles();
    REQUIRE(profiles.has_value());
    REQUIRE(profiles->size() == 1);
    auto cards = (*broken)->cards(profiles->front().profile.id, std::nullopt, CardQuery{});
    REQUIRE(cards.has_value());
    REQUIRE(cards->size() == 1);
    CHECK(cards->front().card.term == "penguin");
}

TEST_CASE("migration snapshots are listed and pruned to three", "[core][backup]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    const fs::path dir = (*core)->paths().migration_snapshots_dir();
    fs::create_directories(dir);
    for (int i = 0; i < 5; ++i) {
        const fs::path path = dir / ("pre-migration-v1-2026-11-2" + std::to_string(i) + ".db");
        std::ofstream stream(path, std::ios::binary);
        stream << "pre-migration copy " << i;
        stream.close();
        fs::last_write_time(path, fs::file_time_type::clock::now() -
                                      std::chrono::hours(10 - i));
    }
    core->reset();

    // Opening runs the daily snapshot step, which also prunes migrations (6.8).
    auto reopened = env.open();
    REQUIRE(reopened.has_value());
    auto snapshots = (*reopened)->list_snapshots();
    REQUIRE(snapshots.has_value());
    int migration_count = 0;
    for (const auto& snapshot : *snapshots) {
        if (snapshot.path.find("pre-migration-") != std::string::npos) {
            ++migration_count;
        }
    }
    CHECK(migration_count == 3);
    CHECK_FALSE(fs::exists(dir / "pre-migration-v1-2026-11-20.db"));
    CHECK_FALSE(fs::exists(dir / "pre-migration-v1-2026-11-21.db"));
    CHECK(fs::exists(dir / "pre-migration-v1-2026-11-22.db"));
}

TEST_CASE("snapshot preflight migrates a copy and names missing cards", "[core][backup]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());

    // An old-schema snapshot must be proven migratable during preflight. The
    // snapshot file itself stays untouched because the check works on a copy.
    const fs::path snapshots = (*core)->paths().snapshots_dir();
    fs::create_directories(snapshots);
    const fs::path old_snapshot = snapshots / "old-v1.db";
    {
        auto db = Database::open(old_snapshot.string());
        REQUIRE(db.has_value());
        REQUIRE(db->exec(schema_v1_sql()).has_value());
    }
    auto migrated = (*core)->preflight_snapshot(old_snapshot.string());
    REQUIRE(migrated.has_value());
    CHECK(migrated->valid);
    CHECK(migrated->schema_version == kCurrentSchemaVersion);
    CHECK_FALSE(migrated->warnings.empty());
    {
        auto db = Database::open_read_only(old_snapshot.string());
        REQUIRE(db.has_value());
        auto version = read_user_version(*db);
        REQUIRE(version.has_value());
        CHECK(*version == 1);  // the snapshot file is not rewritten
    }

    // Missing media is reported with the card terms it affects (6.8).
    const fs::path image = env.root() / "penguin.png";
    write_bytes(image, png_bytes());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    CardDraft draft;
    draft.group_id = group.id;
    draft.term = "penguin";
    draft.meaning_zh = "企鹅";
    draft.image_source_path = image.string();
    auto card = (*core)->add_card(profile.id, draft);
    REQUIRE(card.has_value());
    auto snapshot = (*core)->create_snapshot();
    REQUIRE(snapshot.has_value());
    const fs::path stored = (*core)->media_absolute_path(*card->card.image_path);
    REQUIRE(fs::exists(stored));
    fs::remove(stored);

    auto preflight = (*core)->preflight_snapshot(snapshot->path);
    REQUIRE(preflight.has_value());
    CHECK(preflight->valid);
    CHECK(preflight->missing_media.size() == 1);
    REQUIRE(preflight->missing_cards.size() == 1);
    CHECK(preflight->missing_cards.front() == "penguin");
}

TEST_CASE("parent overview reports the pending new-card count", "[core][parent]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "penguin");
    env.add_card(**core, profile.id, group.id, "apple");

    auto overview = (*core)->parent_overview(profile.id, group.id);
    REQUIRE(overview.has_value());
    CHECK(overview->pending_count == 2);
    CHECK(overview->total_count == 2);
    CHECK(overview->due_count == 0);
}


TEST_CASE("an interrupted restore falls back when the new database is corrupt",
          "[core][backup][recovery]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "penguin", "企鹅");

    const std::string good = (*core)->generation();
    const std::string bad = new_uuid_v7();
    std::error_code error;
    fs::create_directories(fs::path((*core)->paths().generation_dir(bad)), error);
    {
        std::ofstream stream(
            fs::path((*core)->paths().database_path(bad)), std::ios::binary);
        stream << "not a database";
    }
    REQUIRE((*core)->paths().write_current_generation(bad).has_value());
    {
        std::ofstream stream((*core)->paths().restore_journal_path());
        stream << R"({"from":")" << good << R"(","to":")" << bad << R"("})";
    }
    core->reset();

    // The pointer already moved to the new generation, but that database is
    // unusable: startup must switch back to the intact original (6.8).
    auto reopened = env.open();
    REQUIRE(reopened.has_value());
    CHECK((*reopened)->generation() == good);
    CHECK_FALSE(fs::exists(fs::path((*reopened)->paths().generation_dir(bad))));
    auto profiles = (*reopened)->profiles();
    REQUIRE(profiles.has_value());
    REQUIRE(profiles->size() == 1);
    auto cards = (*reopened)->cards(profiles->front().profile.id, std::nullopt,
                                    CardQuery{});
    REQUIRE(cards.has_value());
    REQUIRE(cards->size() == 1);
    CHECK(cards->front().card.term == "penguin");
}

TEST_CASE("wiping local data needs the confirmation word and starts fresh",
          "[core][backup][wipe]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    const fs::path image = env.root() / "penguin.png";
    write_bytes(image, png_bytes());
    CardDraft draft;
    draft.group_id = group.id;
    draft.term = "penguin";
    draft.meaning_zh = "企鹅";
    draft.image_source_path = image.string();
    REQUIRE((*core)->add_card(profile.id, draft).has_value());
    auto snapshot = (*core)->create_snapshot();
    REQUIRE(snapshot.has_value());

    auto refused = (*core)->wipe_local_data("清空");
    CHECK_FALSE(refused.has_value());
    CHECK((*core)->profiles()->size() == 1);

    REQUIRE((*core)->wipe_local_data("删除").has_value());
    CHECK((*core)->profiles()->empty());
    CHECK((*core)->list_snapshots()->empty());
    CHECK_FALSE(fs::exists(snapshot->path));

    // The same handle keeps working on a fresh generation.
    auto fresh = env.create_profile(**core, "新档案");
    CHECK(fresh.name == "新档案");
    CHECK((*core)->profiles()->size() == 1);
}

TEST_CASE("text limits count characters instead of utf-8 bytes", "[core][validation]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    const auto cjk = [](int count) {
        std::string text;
        for (int i = 0; i < count; ++i) {
            text += "字";
        }
        return text;
    };

    // 40 Chinese characters are 120 UTF-8 bytes; the 40-character limit must
    // still accept them (6.2 / 10.4 name limits).
    auto group = (*core)->create_group(profile.id, cjk(40));
    REQUIRE(group.has_value());

    CardDraft accepted;
    accepted.group_id = group->id;
    accepted.term = "penguin";
    accepted.meaning_zh = cjk(500);
    CHECK((*core)->add_card(profile.id, accepted).has_value());

    CardDraft rejected;
    rejected.group_id = group->id;
    rejected.term = "apple";
    rejected.meaning_zh = cjk(501);
    auto too_long = (*core)->add_card(profile.id, rejected);
    REQUIRE_FALSE(too_long.has_value());
    CHECK(too_long.error().code == ErrorCode::kInvalidArgument);
}


TEST_CASE("a failed card reappears once when it is due and two start cards remain",
          "[core][session]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto fetched_profile = (*core)->profile(profile.id);
    REQUIRE(fetched_profile.has_value());
    auto value = *fetched_profile;
    value.settings.new_per_day = 4;
    REQUIRE((*core)->update_profile(value).has_value());

    for (const char* term : {"one", "two", "three", "four"}) {
        env.add_card(**core, profile.id, group.id, term, "释义");
    }
    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE(plan->total_start == 4);

    SessionItem current = plan->current;
    const SessionId session_id = plan->session_id;
    int graded = 0;
    std::vector<CardId> graded_ids;
    const auto submit = [&](Rating rating) -> ReviewOutcome {
        auto revealed = (*core)->reveal(session_id, current.item_id);
        REQUIRE(revealed.has_value());
        auto outcome = (*core)->submit_review(session_id, current.item_id,
                                              new_uuid_v7(), rating);
        REQUIRE(outcome.has_value());
        ++graded;
        graded_ids.push_back(current.card_id);
        if (outcome->next) {
            current = *outcome->next;
        }
        return *outcome;
    };

    const CardId first = current.card_id;
    submit(Rating::kAgain);
    // Wait until the 1-minute learning step is due; two start cards remain.
    env.now() += 61 * 1000;
    submit(Rating::kGood);
    submit(Rating::kGood);
    submit(Rating::kGood);
    auto last = submit(Rating::kGood);

    CHECK(graded == 5);
    CHECK(last.completed);
    CHECK(graded_ids.front() == first);
    CHECK(graded_ids.back() == first);
    CHECK(last.distinct_cards == 4);
}

TEST_CASE("batches use the configured size and due cards come before new ones",
          "[core][session]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto updated = (*core)->profile(profile.id);
    REQUIRE(updated.has_value());
    auto settings = updated->settings;
    settings.new_per_day = 6;
    settings.session_chunk = 4;
    updated->settings = settings;
    REQUIRE((*core)->update_profile(*updated).has_value());

    for (const char* term : {"one", "two", "three", "four", "five", "six"}) {
        env.add_card(**core, profile.id, group.id, term, "释义");
    }
    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    CHECK(plan->total_start == 4);
    CHECK(plan->new_count == 4);

    // Learn all four, then let them become due. The next batch must start with
    // the four due cards, not with the two remaining new ones.
    SessionItem current = plan->current;
    std::set<CardId> learned;
    for (int i = 0; i < 4; ++i) {
        learned.insert(current.card_id);
        REQUIRE((*core)->reveal(plan->session_id, current.item_id).has_value());
        auto outcome = (*core)->submit_review(plan->session_id, current.item_id,
                                              new_uuid_v7(), Rating::kGood);
        REQUIRE(outcome.has_value());
        if (outcome->next) {
            current = *outcome->next;
        }
    }
    env.now() += 11 * 60 * 1000;

    auto second = (*core)->build_session(profile.id, group.id);
    REQUIRE(second.has_value());
    CHECK(second->due_count == 4);
    CHECK(second->new_count == 0);
    CHECK(second->total_start == 4);
    CHECK(learned.count(second->current.card_id) == 1);
}

TEST_CASE("the daily new allowance resets on the next local day", "[core][allowance]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto updated = (*core)->profile(profile.id);
    REQUIRE(updated.has_value());
    auto settings = updated->settings;
    settings.new_per_day = 1;
    updated->settings = settings;
    REQUIRE((*core)->update_profile(*updated).has_value());

    env.add_card(**core, profile.id, group.id, "one", "释义");
    env.add_card(**core, profile.id, group.id, "two", "释义");

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    REQUIRE((*core)->submit_review(plan->session_id, plan->current.item_id,
                                   new_uuid_v7(), Rating::kGood).has_value());

    auto same_day = (*core)->home(profile.id, group.id);
    REQUIRE(same_day.has_value());
    CHECK(same_day->available_new_count == 0);

    env.now() += 24 * 60 * 60 * 1000;
    auto next_day = (*core)->home(profile.id, group.id);
    REQUIRE(next_day.has_value());
    CHECK(next_day->available_new_count == 1);
}


TEST_CASE("the new-card day rolls over at 04:00 local time", "[core][allowance]") {
    TestEnv env;
    // 2025-11-22 03:59 and 04:01 in the test calendar (UTC+8).
    env.now() = 1'763'755'140'000;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto fetched = (*core)->profile(profile.id);
    REQUIRE(fetched.has_value());
    auto value = *fetched;
    value.settings.new_per_day = 1;
    REQUIRE((*core)->update_profile(value).has_value());

    env.add_card(**core, profile.id, group.id, "one", "释义");
    env.add_card(**core, profile.id, group.id, "two", "释义");

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    REQUIRE((*core)->submit_review(plan->session_id, plan->current.item_id,
                                   new_uuid_v7(), Rating::kGood).has_value());
    auto before = (*core)->home(profile.id, group.id);
    REQUIRE(before.has_value());
    CHECK(before->available_new_count == 0);

    env.now() = 1'763'755'260'000;  // 04:01, a new learning day
    auto after = (*core)->home(profile.id, group.id);
    REQUIRE(after.has_value());
    CHECK(after->available_new_count == 1);
}





TEST_CASE("revealing a card that became unusable skips to the next item",
          "[core][session]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto fetched = (*core)->profile(profile.id);
    REQUIRE(fetched.has_value());
    auto settings = *fetched;
    settings.settings.new_per_day = 5;
    REQUIRE((*core)->update_profile(settings).has_value());
    auto first = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");
    auto second = env.add_card(**core, profile.id, group.id, "apple", "苹果");

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE(plan->current.card.card.id == first.card.id);
    // Pause the card after the snapshot but before it is shown.
    REQUIRE((*core)->pause_card(profile.id, first.card.id).has_value());

    auto revealed = (*core)->reveal(plan->session_id, plan->current.item_id);
    REQUIRE(revealed.has_value());
    CHECK(revealed->card_id == second.card.id);
    CHECK(revealed->item_id != plan->current.item_id);

    auto outcome = (*core)->submit_review(plan->session_id, revealed->item_id,
                                          new_uuid_v7(), Rating::kGood);
    REQUIRE(outcome.has_value());
    CHECK(outcome->log.card_id == second.card.id);

    // When nothing usable is left the client is told to start a new batch.
    auto other = env.create_group(**core, profile.id, "单卡");
    auto single = env.add_card(**core, profile.id, other.id, "banana", "香蕉");
    auto plan2 = (*core)->build_session(profile.id, other.id);
    REQUIRE(plan2.has_value());
    REQUIRE(plan2->current.card_id == single.card.id);
    REQUIRE((*core)->pause_card(profile.id, single.card.id).has_value());
    auto empty = (*core)->reveal(plan2->session_id, plan2->current.item_id);
    REQUIRE_FALSE(empty.has_value());
    CHECK(empty.error().code == ErrorCode::kNotFound);
}

TEST_CASE("stage filters skip paused cards like the garden summary", "[core][groups]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto first = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");
    env.add_card(**core, profile.id, group.id, "apple", "苹果");
    execute_sql(**core,
                "UPDATE learning_states SET state = 'review', "
                "interval_seconds = 2592000, due_at = ?1, reps = 3, "
                "scheduler_version = 'sprout-srs-1' WHERE group_id = ?2",
                {std::to_string(env.now() + 1000000), group.id});
    REQUIRE((*core)->pause_card(profile.id, first.card.id).has_value());

    CardQuery bloom;
    bloom.stage = Stage::kBloom;
    auto blooming = (*core)->cards(profile.id, group.id, bloom);
    REQUIRE(blooming.has_value());
    REQUIRE(blooming->size() == 1);
    CHECK_FALSE(blooming->front().paused);
    CHECK(blooming->front().card.term == "apple");

    // "全部" (no stage filter) still lists the resting card.
    auto all = (*core)->cards(profile.id, group.id, CardQuery{});
    REQUIRE(all.has_value());
    CHECK(all->size() == 2);

    auto summary = (*core)->garden_summary(profile.id, group.id);
    REQUIRE(summary.has_value());
    CHECK(summary->blooming_count == 1);
}

TEST_CASE("garden browsing searches across groups and counts letters", "[core][garden]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto first = env.create_group(**core, profile.id, "绘本");
    auto second = env.create_group(**core, profile.id, "课本");

    auto map_first = env.add_card(**core, profile.id, first.id, "map", "地图");
    env.add_card(**core, profile.id, first.id, "moon", "月亮");
    env.add_card(**core, profile.id, first.id, "apple", "苹果");
    env.add_card(**core, profile.id, first.id, "Zebra", "斑马");
    env.add_card(**core, profile.id, first.id, "猫咪", "cat");
    auto map_second = env.add_card(**core, profile.id, second.id, "map", "地图");
    env.add_card(**core, profile.id, second.id, "banana", "香蕉");

    // Noise the browser must not see: another profile, an archived group, an
    // archived card and a paused card in a stage filter.
    auto archived_group = env.create_group(**core, profile.id, "旧课本");
    env.add_card(**core, profile.id, archived_group.id, "moon", "月亮");
    REQUIRE((*core)->archive_group(profile.id, archived_group.id).has_value());
    auto archived_card = env.add_card(**core, profile.id, first.id, "maple", "枫树");
    REQUIRE((*core)->archive_card(profile.id, archived_card.card.id).has_value());
    auto other = env.create_profile(**core, "小禾", ProfileMode::kAdult);
    auto other_group = env.create_group(**core, other.id);
    env.add_card(**core, other.id, other_group.id, "map", "地图");

    CardQuery all;
    all.limit = 100;
    auto browse = (*core)->browse_cards(profile.id, std::nullopt, all);
    REQUIRE(browse.has_value());
    CHECK(browse->total == 7);
    CHECK(browse->scope_total == 7);
    CHECK(browse->letters[static_cast<std::size_t>('M' - 'A')] == 3);
    CHECK(browse->letters[static_cast<std::size_t>('A' - 'A')] == 1);
    CHECK(browse->letters[static_cast<std::size_t>('Z' - 'A')] == 1);
    CHECK(browse->letters[26] == 1);

    CardQuery search;
    search.search = "MAP";
    auto by_english = (*core)->browse_cards(profile.id, std::nullopt, search);
    REQUIRE(by_english.has_value());
    CHECK(by_english->total == 2);
    CHECK(by_english->cards.size() == 2);
    CHECK(by_english->cards[0].card.group_id != by_english->cards[1].card.group_id);
    // The same word in two groups appears twice, each with its own group.
    std::set<std::string> groups;
    for (const auto& view : by_english->cards) {
        groups.insert(view.card.group_id);
    }
    CHECK(groups.size() == 2);

    CardQuery chinese;
    chinese.search = "月亮";
    auto by_meaning = (*core)->browse_cards(profile.id, std::nullopt, chinese);
    REQUIRE(by_meaning.has_value());
    CHECK(by_meaning->total == 1);
    CHECK(by_meaning->cards.front().card.term == "moon");

    CardQuery letter;
    letter.letter = "m";
    letter.sort = "term";
    letter.limit = 2;
    auto first_page = (*core)->browse_cards(profile.id, std::nullopt, letter);
    REQUIRE(first_page.has_value());
    CHECK(first_page->total == 3);
    CHECK(first_page->cards.size() == 2);
    CHECK(first_page->cards[0].card.term == "map");
    // Letter availability ignores the selected letter, so A and B still count.
    CHECK(first_page->letters[static_cast<std::size_t>('A' - 'A')] == 1);
    CHECK(first_page->letters[static_cast<std::size_t>('B' - 'A')] == 1);

    letter.offset = 2;
    auto second_page = (*core)->browse_cards(profile.id, std::nullopt, letter);
    REQUIRE(second_page.has_value());
    REQUIRE(second_page->cards.size() == 1);
    CHECK(second_page->cards.front().card.term == "moon");

    CardQuery empty_letter;
    empty_letter.letter = "Q";
    auto none = (*core)->browse_cards(profile.id, std::nullopt, empty_letter);
    REQUIRE(none.has_value());
    CHECK(none->total == 0);
    CHECK(none->scope_total == 7);
    CHECK(none->letters[static_cast<std::size_t>('M' - 'A')] == 3);

    // Selecting one group only reports that group's cards and scope.
    auto single = (*core)->browse_cards(profile.id, second.id, CardQuery{});
    REQUIRE(single.has_value());
    CHECK(single->total == 2);
    CHECK(single->scope_total == 2);
    CHECK(single->cards.front().card.group_id == second.id);

    // The stage filter applies to the totals and to the letter index.
    CardQuery stage;
    stage.stage = Stage::kSeed;
    auto seeds = (*core)->browse_cards(profile.id, std::nullopt, stage);
    REQUIRE(seeds.has_value());
    CHECK(seeds->total == 7);
    REQUIRE((*core)->pause_card(profile.id, map_second.card.id).has_value());
    auto after_pause = (*core)->browse_cards(profile.id, std::nullopt, stage);
    REQUIRE(after_pause.has_value());
    CHECK(after_pause->total == 6);
    CHECK(after_pause->letters[static_cast<std::size_t>('M' - 'A')] == 2);
    auto visible = (*core)->browse_cards(profile.id, std::nullopt, CardQuery{});
    REQUIRE(visible.has_value());
    CHECK(visible->total == 7);
    CHECK(visible->scope_total == 7);
    (void)map_first;
}

TEST_CASE("random picture practice uses images, recordings and offline speech",
          "[core][sync][practice]") {
    TestEnv env;
    int synthesize_calls = 0;
    env.options().speech = SpeechProvider{
        [] { return true; },
        [&](const std::string&, const std::string& output_path) {
            ++synthesize_calls;
            write_bytes(output_path, m4a_bytes());
            return Result<std::string>::ok(output_path);
        },
    };
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto other_group = env.create_group(**core, profile.id, "另一组");

    CardDraft emoji;
    emoji.group_id = group.id;
    emoji.term = "penguin";
    emoji.meaning_zh = "企鹅";
    emoji.image_emoji = "🐧";
    auto emoji_card = (*core)->add_card(profile.id, emoji);
    REQUIRE(emoji_card.has_value());

    const fs::path audio = env.root() / "recording.m4a";
    write_bytes(audio, m4a_bytes());
    CardDraft recorded;
    recorded.group_id = group.id;
    recorded.term = "moon";
    recorded.meaning_zh = "月亮";
    recorded.image_emoji = "🌙";
    recorded.audio_source_path = audio.string();
    REQUIRE((*core)->add_card(profile.id, recorded).has_value());

    const fs::path image = env.root() / "picture.png";
    write_bytes(image, png_bytes());
    CardDraft pictured;
    pictured.group_id = group.id;
    pictured.term = "apple";
    pictured.meaning_zh = "苹果";
    pictured.image_source_path = image.string();
    auto pictured_card = (*core)->add_card(profile.id, pictured);
    REQUIRE(pictured_card.has_value());

    // Ineligible: no picture, paused, archived, and another group.
    env.add_card(**core, profile.id, group.id, "plain", "只有释义");
    auto paused = env.add_card(**core, profile.id, group.id, "paused", "暂停");
    REQUIRE((*core)->pause_card(profile.id, paused.card.id).has_value());
    auto archived = env.add_card(**core, profile.id, group.id, "archived", "归档");
    REQUIRE((*core)->archive_card(profile.id, archived.card.id).has_value());
    CardDraft elsewhere;
    elsewhere.group_id = other_group.id;
    elsewhere.term = "elsewhere";
    elsewhere.image_emoji = "🌍";
    REQUIRE((*core)->add_card(profile.id, elsewhere).has_value());

    SyncSettings settings;
    settings.enabled = true;
    settings.port = 47820;
    settings.profile_id = profile.id;
    settings.group_id = group.id;
    REQUIRE((*core)->configure_sync(settings).has_value());
    auto device = (*core)->register_sync_device("客厅电视", "0123456789abcdef0123456789abcdef");
    REQUIRE(device.has_value());

    auto practice = (*core)->sync_create_practice(10);
    REQUIRE(practice.has_value());
    REQUIRE(practice->cards.size() == 3);
    std::set<std::string> ids;
    bool saw_speech = false;
    bool saw_recording = false;
    for (const auto& card : practice->cards) {
        ids.insert(card.card_id);
        if (card.card_id == emoji_card->card.id) {
            CHECK(card.image_emoji == "🐧");
            CHECK_FALSE(card.speech_sha256.empty());
            CHECK(card.audio_sha256.empty());
            saw_speech = true;
        }
        if (card.card_id == pictured_card->card.id) {
            CHECK_FALSE(card.image_sha256.empty());
            CHECK_FALSE(card.speech_sha256.empty());
        }
        if (!card.audio_sha256.empty()) {
            saw_recording = true;
        }
    }
    CHECK(ids.size() == 3);
    CHECK(saw_speech);
    CHECK(saw_recording);
    CHECK(synthesize_calls == 2);
    CHECK_FALSE(practice->practice_id.empty());

    // The generated clip is served as speech media.
    auto speech = (*core)->sync_media(device->id, emoji_card->card.id, "speech");
    REQUIRE(speech.has_value());
    CHECK(speech->mime == "audio/mp4");
    CHECK(speech->bytes > 0);
    CHECK_FALSE(speech->sha256.empty());
    CHECK(fs::exists(speech->absolute_path));

    // A second draw reuses the cached clip instead of synthesizing again.
    auto again = (*core)->sync_create_practice(10);
    REQUIRE(again.has_value());
    CHECK(again->cards.size() == 3);
    CHECK(synthesize_calls == 2);

    // Turning local speech off leaves only the recorded card eligible.
    auto fetched = (*core)->profile(profile.id);
    REQUIRE(fetched.has_value());
    auto modified = *fetched;
    modified.settings.system_tts = false;
    REQUIRE((*core)->update_profile(modified).has_value());
    auto recorded_only = (*core)->sync_create_practice(5);
    REQUIRE(recorded_only.has_value());
    REQUIRE(recorded_only->cards.size() == 1);
    CHECK_FALSE(recorded_only->cards.front().audio_sha256.empty());
    CHECK(recorded_only->cards.front().speech_sha256.empty());

    // A regular lease attaches the same offline speech to cards without audio.
    execute_sql(**core,
                "UPDATE learning_states SET state = 'review', due_at = 0, "
                "interval_seconds = 86400, reps = 1, "
                "scheduler_version = 'sprout-srs-1' WHERE group_id = ?1",
                {group.id});
    modified.settings.system_tts = true;
    REQUIRE((*core)->update_profile(modified).has_value());
    auto lease = (*core)->sync_create_lease(device->id, false);
    REQUIRE(lease.has_value());
    bool lease_speech = false;
    for (const auto& card : lease->batch.cards) {
        if (card.card_id == emoji_card->card.id) {
            CHECK_FALSE(card.speech_sha256.empty());
            lease_speech = true;
        }
    }
    CHECK(lease_speech);

    for (int i = 0; i < 6; ++i) {
        CardDraft extra = recorded;
        extra.term = "extra" + std::to_string(i);
        REQUIRE((*core)->add_card(profile.id, extra).has_value());
    }
    const auto before = (*core)->sync_session_info();
    REQUIRE(before.has_value());
    auto five = (*core)->sync_create_practice(10);
    REQUIRE(five.has_value());
    REQUIRE(five->cards.size() == 5);
    CHECK(five->practice_id != practice->practice_id);
    std::set<CardId> round_ids;
    for (const auto& card : five->cards) {
        CHECK(round_ids.insert(card.card_id).second);
    }
    const auto after = (*core)->sync_session_info();
    REQUIRE(after.has_value());
    REQUIRE(after->active_lease.has_value());
    CHECK(after->active_lease->id == lease->lease.id);
    CHECK(after->due_count == before->due_count);
}

TEST_CASE("random practice is empty when no card has a picture and sound",
          "[core][sync][practice]") {
    TestEnv env;
    env.options().speech = SpeechProvider{
        [] { return true; },
        [](const std::string&, const std::string& output_path) {
            write_bytes(output_path, m4a_bytes());
            return Result<std::string>::ok(output_path);
        },
    };
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "plain", "只有释义");
    SyncSettings settings;
    settings.enabled = true;
    settings.port = 47820;
    settings.profile_id = profile.id;
    settings.group_id = group.id;
    REQUIRE((*core)->configure_sync(settings).has_value());

    auto practice = (*core)->sync_create_practice(5);
    REQUIRE(practice.has_value());
    CHECK(practice->cards.empty());

    CardDraft pictured;
    pictured.group_id = group.id;
    pictured.term = "map";
    pictured.meaning_zh = "地图";
    pictured.image_emoji = "🗺️";
    REQUIRE((*core)->add_card(profile.id, pictured).has_value());
    auto fetched = (*core)->profile(profile.id);
    REQUIRE(fetched.has_value());
    auto modified = *fetched;
    modified.settings.system_tts = false;
    REQUIRE((*core)->update_profile(modified).has_value());
    auto without_voice = (*core)->sync_create_practice(5);
    REQUIRE(without_voice.has_value());
    CHECK(without_voice->cards.empty());
}

TEST_CASE("backlog ignores due cards without a usable prompt", "[core][groups]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto fetched = (*core)->profile(profile.id);
    REQUIRE(fetched.has_value());
    auto settings = *fetched;
    settings.settings.session_chunk = 4;
    settings.settings.new_per_day = 2;
    REQUIRE((*core)->update_profile(settings).has_value());

    const fs::path image = env.root() / "shared.png";
    write_bytes(image, png_bytes());
    for (int i = 0; i < 13; ++i) {
        CardDraft draft;
        draft.group_id = group.id;
        draft.term = "word" + std::to_string(i);
        draft.image_source_path = image.string();
        REQUIRE((*core)->add_card(profile.id, draft).has_value());
    }
    execute_sql(**core,
                "UPDATE learning_states SET state = 'review', due_at = 0, "
                "interval_seconds = 86400, reps = 1, "
                "scheduler_version = 'sprout-srs-1' WHERE group_id = ?1",
                {group.id});
    // Every due card loses its only prompt material: the queue can show none.
    auto listed = (*core)->cards(profile.id, group.id, CardQuery{});
    REQUIRE(listed.has_value());
    for (const auto& view : *listed) {
        if (view.card.image_path) {
            fs::remove((*core)->media_absolute_path(*view.card.image_path));
        }
    }
    env.add_card(**core, profile.id, group.id, "fresh", "新的");

    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->due_count == 0);
    CHECK_FALSE(home->backlogged);
    CHECK(home->available_new_count == 1);

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    CHECK(plan->due_count == 0);
    CHECK(plan->new_count == 1);
    CHECK(plan->current.card.card.term == "fresh");
}


TEST_CASE("orphan media can be swept without touching referenced files",
          "[core][media]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    const fs::path image = env.root() / "penguin.png";
    write_bytes(image, png_bytes());
    CardDraft draft;
    draft.group_id = group.id;
    draft.term = "penguin";
    draft.meaning_zh = "企鹅";
    draft.image_source_path = image.string();
    draft.image_thumb_source_path = image.string();
    auto card = (*core)->add_card(profile.id, draft);
    REQUIRE(card.has_value());
    const std::string image_relative = *card->card.image_path;
    const std::string thumb_relative = *card->image_thumb_path;

    // Two leftovers from an interrupted delete.
    const fs::path media_root((*core)->paths().media_root((*core)->generation()));
    const fs::path orphan_a = media_root / profile.id / "images" / "orphan-a.png";
    const fs::path orphan_b = media_root / profile.id / "audio" / "orphan-b.m4a";
    std::error_code ignored;
    fs::create_directories(orphan_a.parent_path(), ignored);
    fs::create_directories(orphan_b.parent_path(), ignored);
    write_bytes(orphan_a, png_bytes());
    write_bytes(orphan_b, m4a_bytes());

    auto removed = (*core)->cleanup_orphan_media();
    REQUIRE(removed.has_value());
    CHECK(*removed == 2);
    CHECK_FALSE(fs::exists(orphan_a));
    CHECK_FALSE(fs::exists(orphan_b));
    CHECK(fs::exists((*core)->media_absolute_path(image_relative)));
    CHECK(fs::exists((*core)->media_absolute_path(thumb_relative)));

    // Running it again is a no-op.
    auto again = (*core)->cleanup_orphan_media();
    REQUIRE(again.has_value());
    CHECK(*again == 0);
}

TEST_CASE("images keep a 320px thumbnail next to the full picture", "[core][media]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    const fs::path full = env.root() / "full.png";
    const fs::path thumb = env.root() / "thumb.png";
    write_bytes(full, png_bytes());
    write_bytes(thumb, png_bytes());

    CardDraft draft;
    draft.group_id = group.id;
    draft.term = "penguin";
    draft.meaning_zh = "企鹅";
    draft.image_source_path = full.string();
    draft.image_thumb_source_path = thumb.string();
    auto card = (*core)->add_card(profile.id, draft);
    REQUIRE(card.has_value());
    REQUIRE(card->image_thumb_path.has_value());
    CHECK(card->image_thumb_path->rfind(*card->card.image_path + ".thumb.", 0) == 0);
    const std::string thumb_relative = *card->image_thumb_path;
    CHECK(fs::exists((*core)->media_absolute_path(thumb_relative)));
    // The thumbnail is indexed as media so backups and cleanup include it.
    CHECK(query_int(**core, "SELECT COUNT(*) FROM media WHERE card_id = ?1",
                    {card->card.id}) == 2);

    // Keeping the existing image keeps its thumbnail row too.
    CardDraft keep;
    keep.group_id = group.id;
    keep.term = "penguin";
    keep.meaning_zh = "企鹅";
    keep.keep_existing_image = true;
    auto kept = (*core)->update_card(profile.id, card->card.id, keep);
    REQUIRE(kept.has_value());
    CHECK(kept->image_thumb_path == thumb_relative);
    CHECK(query_int(**core, "SELECT COUNT(*) FROM media WHERE card_id = ?1",
                    {card->card.id}) == 2);

    // Replacing the image removes the old thumbnail file.
    const std::string old_thumb_absolute = (*core)->media_absolute_path(thumb_relative);
    const fs::path replacement = env.root() / "replacement.png";
    write_bytes(replacement, png_bytes());
    CardDraft replace;
    replace.group_id = group.id;
    replace.term = "penguin";
    replace.meaning_zh = "企鹅";
    replace.image_source_path = replacement.string();
    auto replaced = (*core)->update_card(profile.id, card->card.id, replace);
    REQUIRE(replaced.has_value());
    CHECK_FALSE(fs::exists(old_thumb_absolute));
    CHECK(replaced->image_thumb_path == std::nullopt);

    // Copying a card carries the thumbnail to the target profile.
    write_bytes(replacement, png_bytes());
    CardDraft with_thumb;
    with_thumb.group_id = group.id;
    with_thumb.term = "apple";
    with_thumb.meaning_zh = "苹果";
    with_thumb.image_source_path = replacement.string();
    with_thumb.image_thumb_source_path = thumb.string();
    auto source = (*core)->add_card(profile.id, with_thumb);
    REQUIRE(source.has_value());
    REQUIRE(source->image_thumb_path.has_value());
    auto kid = env.create_profile(**core, "小禾");
    auto kid_group = env.create_group(**core, kid.id, "绘本");
    auto copied = (*core)->copy_card(profile.id, source->card.id, kid.id, kid_group.id);
    REQUIRE(copied.has_value());
    REQUIRE(copied->image_thumb_path.has_value());
    CHECK(fs::exists((*core)->media_absolute_path(*copied->image_thumb_path)));
}

TEST_CASE("copy card keeps shared content but not notes or shared media files", "[core][copy]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto mom = env.create_profile(**core, "小满");
    auto mom_group = env.create_group(**core, mom.id, "英语单词");
    auto kid = env.create_profile(**core, "小禾");
    auto kid_group = env.create_group(**core, kid.id, "绘本单词");

    const fs::path image = env.root() / "penguin.png";
    write_bytes(image, png_bytes());
    const fs::path audio = env.root() / "penguin.m4a";
    write_bytes(audio, m4a_bytes());

    CardDraft draft;
    draft.group_id = mom_group.id;
    draft.term = "penguin";
    draft.reading = "/ˈpeŋɡwɪn/";
    draft.meaning_zh = "企鹅";
    draft.example = "A penguin can swim.";
    draft.source = "绘本";
    draft.note = "妈妈的私人备注";
    draft.image_source_path = image.string();
    draft.audio_source_path = audio.string();
    auto source = (*core)->add_card(mom.id, draft);
    REQUIRE(source.has_value());
    REQUIRE(source->card.image_path.has_value());
    REQUIRE(source->card.audio_path.has_value());

    auto copied = (*core)->copy_card(mom.id, source->card.id, kid.id, kid_group.id);
    REQUIRE(copied.has_value());
    CHECK(copied->card.id != source->card.id);
    CHECK(copied->card.profile_id == kid.id);
    CHECK(copied->card.group_id == kid_group.id);
    CHECK(copied->state.state == LearningState::kNew);
    CHECK(copied->state.reps == 0);
    CHECK(copied->state.interval_seconds == 0);
    CHECK(copied->card.note.empty());
    CHECK(copied->card.reading == source->card.reading);
    CHECK(copied->card.meaning_zh == source->card.meaning_zh);
    CHECK(copied->card.example == source->card.example);
    CHECK(copied->card.source == source->card.source);
    REQUIRE(copied->card.image_path.has_value());
    REQUIRE(copied->card.audio_path.has_value());
    CHECK(*copied->card.image_path != *source->card.image_path);
    CHECK(*copied->card.audio_path != *source->card.audio_path);
    const fs::path copied_image = (*core)->media_absolute_path(*copied->card.image_path);
    const fs::path copied_audio = (*core)->media_absolute_path(*copied->card.audio_path);
    CHECK(fs::exists(copied_image));
    CHECK(fs::exists(copied_audio));
    CHECK(copied_image != (*core)->media_absolute_path(*source->card.image_path));

    // Editing the source picture and archiving the source card leave the copy
    // and its own media files untouched.
    const fs::path replacement = env.root() / "penguin-2.png";
    write_bytes(replacement, png_bytes());
    CardDraft edit;
    edit.group_id = mom_group.id;
    edit.term = "penguin";
    edit.meaning_zh = "企鹅";
    edit.example = "A penguin can swim.";
    edit.source = "绘本";
    edit.note = "妈妈的私人备注";
    edit.image_source_path = replacement.string();
    edit.keep_existing_audio = true;
    auto edited = (*core)->update_card(mom.id, source->card.id, edit);
    REQUIRE(edited.has_value());
    REQUIRE(edited->card.image_path.has_value());
    CHECK(*edited->card.image_path != *source->card.image_path);
    CHECK(fs::exists((*core)->media_absolute_path(*edited->card.image_path)));
    REQUIRE((*core)->archive_card(mom.id, source->card.id).has_value());

    auto copy_after = (*core)->card(kid.id, copied->card.id);
    REQUIRE(copy_after.has_value());
    CHECK(copy_after->card.term == "penguin");
    CHECK(copy_after->usable);
    CHECK(fs::exists(copied_image));
    CHECK(fs::exists(copied_audio));
    auto kid_cards = (*core)->cards(kid.id, kid_group.id, CardQuery{});
    REQUIRE(kid_cards.has_value());
    REQUIRE(kid_cards->size() == 1);
    CHECK(kid_cards->front().card.id == copied->card.id);

    // Permanently deleting the source card also leaves the copy intact.
    REQUIRE((*core)->delete_card(mom.id, source->card.id).has_value());
    auto card_after_delete = (*core)->card(kid.id, copied->card.id);
    REQUIRE(card_after_delete.has_value());
    CHECK(card_after_delete->usable);
    CHECK(fs::exists(copied_image));
    CHECK(fs::exists(copied_audio));
}

TEST_CASE("copy card rejects duplicates, same-group, archived targets and missing media",
          "[core][copy]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto source_profile = env.create_profile(**core, "小满");
    auto source_group = env.create_group(**core, source_profile.id, "英语单词");
    auto target_profile = env.create_profile(**core, "小禾");
    auto target_group = env.create_group(**core, target_profile.id, "英语单词");
    auto spare_group = env.create_group(**core, target_profile.id, "绘本单词");

    auto source = env.add_card(**core, source_profile.id, source_group.id, "apple", "苹果");

    // Copying into the source group itself is a caller error, not a duplicate.
    auto same_group =
        (*core)->copy_card(source_profile.id, source.card.id, source_profile.id, source_group.id);
    REQUIRE_FALSE(same_group.has_value());
    CHECK(same_group.error().code == ErrorCode::kInvalidArgument);

    // A different group may already hold the same word.
    auto existing = env.add_card(**core, target_profile.id, target_group.id, "apple", "苹果");
    auto duplicate =
        (*core)->copy_card(source_profile.id, source.card.id, target_profile.id, target_group.id);
    REQUIRE_FALSE(duplicate.has_value());
    CHECK(duplicate.error().code == ErrorCode::kDuplicate);
    CHECK(duplicate.error().detail == existing.card.id);
    auto unchanged = (*core)->cards(target_profile.id, target_group.id, CardQuery{});
    REQUIRE(unchanged.has_value());
    CHECK(unchanged->size() == 1);

    // Archived target groups cannot receive a copy.
    REQUIRE((*core)->archive_group(target_profile.id, spare_group.id).has_value());
    auto archived_group =
        (*core)->copy_card(source_profile.id, source.card.id, target_profile.id, spare_group.id);
    REQUIRE_FALSE(archived_group.has_value());
    CHECK(archived_group.error().code == ErrorCode::kArchived);

    // Archived target profiles cannot receive a copy either.
    auto archived_profile = env.create_profile(**core, "奶奶");
    auto archived_group_id = env.create_group(**core, archived_profile.id, "英语单词");
    execute_sql(**core, "UPDATE profiles SET archived_at = ? WHERE id = ?",
                {"1763700000000", archived_profile.id});
    auto archived_target = (*core)->copy_card(source_profile.id, source.card.id,
                                              archived_profile.id, archived_group_id.id);
    REQUIRE_FALSE(archived_target.has_value());
    CHECK(archived_target.error().code == ErrorCode::kArchived);

    // A source picture that disappeared after import blocks the copy.
    const fs::path image = env.root() / "banana.png";
    write_bytes(image, png_bytes());
    CardDraft draft;
    draft.group_id = source_group.id;
    draft.term = "banana";
    draft.meaning_zh = "香蕉";
    draft.image_source_path = image.string();
    auto with_image = (*core)->add_card(source_profile.id, draft);
    REQUIRE(with_image.has_value());
    REQUIRE(with_image->card.image_path.has_value());
    REQUIRE(fs::remove((*core)->media_absolute_path(*with_image->card.image_path)));
    auto missing_media = (*core)->copy_card(source_profile.id, with_image->card.id,
                                            target_profile.id, target_group.id);
    REQUIRE_FALSE(missing_media.has_value());
    CHECK(missing_media.error().code == ErrorCode::kIo);
}

TEST_CASE("copied cards use the target profile's new-card allowance", "[core][copy]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto source_profile = env.create_profile(**core, "小满");
    auto source_group = env.create_group(**core, source_profile.id, "英语单词");
    auto target_profile = env.create_profile(**core, "小禾");
    auto target_group = env.create_group(**core, target_profile.id, "英语单词");
    auto source = env.add_card(**core, source_profile.id, source_group.id, "penguin", "企鹅");

    auto copied =
        (*core)->copy_card(source_profile.id, source.card.id, target_profile.id, target_group.id);
    REQUIRE(copied.has_value());

    auto target_home = (*core)->home(target_profile.id, target_group.id);
    REQUIRE(target_home.has_value());
    CHECK(target_home->total_cards == 1);
    CHECK(target_home->available_new_count == 1);

    auto plan = (*core)->build_session(target_profile.id, target_group.id);
    REQUIRE(plan.has_value());
    REQUIRE(plan->total_start == 1);
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    auto outcome = (*core)->submit_review(plan->session_id, plan->current.item_id,
                                          new_uuid_v7(), Rating::kGood);
    REQUIRE(outcome.has_value());
    CHECK(outcome->log.state_before == LearningState::kNew);
    CHECK(outcome->log.state_after == LearningState::kLearning);
    CHECK(daily_used(**core) == 1);

    auto used_home = (*core)->home(target_profile.id, target_group.id);
    REQUIRE(used_home.has_value());
    CHECK(used_home->available_new_count == 0);

    // The source profile keeps its own untouched new card.
    auto source_home = (*core)->home(source_profile.id, source_group.id);
    REQUIRE(source_home.has_value());
    CHECK(source_home->available_new_count == 1);
}

TEST_CASE("inbox drafts with only a word stay out of the garden and allowance", "[core][inbox]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);

    InboxDraftInput input;
    input.term = "penguin";
    auto draft = (*core)->save_inbox_draft(profile.id, input);
    REQUIRE(draft.has_value());
    CHECK(draft->term == "penguin");
    CHECK(draft->meaning_zh.empty());
    CHECK_FALSE(draft->image_path.has_value());
    CHECK_FALSE(draft->audio_path.has_value());

    auto inbox = (*core)->inbox(profile.id);
    REQUIRE(inbox.has_value());
    REQUIRE(inbox->size() == 1);
    CHECK(inbox->front().id == draft->id);
    CHECK(inbox->front().term == "penguin");

    auto cards = (*core)->cards(profile.id, std::nullopt, CardQuery{});
    REQUIRE(cards.has_value());
    CHECK(cards->empty());
    auto garden = (*core)->garden_summary(profile.id, std::nullopt);
    REQUIRE(garden.has_value());
    CHECK(garden->total_count == 0);
    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->total_cards == 0);
    CHECK(home->available_new_count == 0);

    // The draft does not consume any of today's new-card allowance.
    env.add_card(**core, profile.id, group.id, "apple", "苹果");
    auto after = (*core)->home(profile.id, group.id);
    REQUIRE(after.has_value());
    CHECK(after->total_cards == 1);
    CHECK(after->available_new_count == 1);
    CHECK((*core)->inbox(profile.id)->size() == 1);
}

TEST_CASE("inbox draft media is imported, kept, replaced and cleaned up", "[core][inbox]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);

    const fs::path first_image = env.root() / "first.png";
    write_bytes(first_image, png_bytes());
    const fs::path second_image = env.root() / "second.png";
    write_bytes(second_image, png_bytes());
    const fs::path audio = env.root() / "word.m4a";
    write_bytes(audio, m4a_bytes());

    InboxDraftInput create;
    create.term = "penguin";
    create.image_source_path = first_image.string();
    create.audio_source_path = audio.string();
    auto draft = (*core)->save_inbox_draft(profile.id, create);
    REQUIRE(draft.has_value());
    REQUIRE(draft->image_path.has_value());
    REQUIRE(draft->audio_path.has_value());
    const std::string image_path = *draft->image_path;
    const std::string audio_path = *draft->audio_path;
    CHECK(fs::exists((*core)->media_absolute_path(image_path)));
    CHECK(fs::exists((*core)->media_absolute_path(audio_path)));

    // Filling in the meaning keeps the stored picture and recording.
    InboxDraftInput keep;
    keep.draft_id = draft->id;
    keep.term = "penguin";
    keep.meaning_zh = "企鹅";
    keep.keep_existing_image = true;
    keep.keep_existing_audio = true;
    auto kept = (*core)->save_inbox_draft(profile.id, keep);
    REQUIRE(kept.has_value());
    CHECK(kept->meaning_zh == "企鹅");
    REQUIRE(kept->image_path.has_value());
    REQUIRE(kept->audio_path.has_value());
    CHECK(*kept->image_path == image_path);
    CHECK(*kept->audio_path == audio_path);
    CHECK(fs::exists((*core)->media_absolute_path(image_path)));
    CHECK(fs::exists((*core)->media_absolute_path(audio_path)));

    // Replacing the picture removes the superseded file but keeps the recording.
    InboxDraftInput replace;
    replace.draft_id = draft->id;
    replace.term = "penguin";
    replace.meaning_zh = "企鹅";
    replace.image_source_path = second_image.string();
    replace.keep_existing_audio = true;
    auto replaced = (*core)->save_inbox_draft(profile.id, replace);
    REQUIRE(replaced.has_value());
    REQUIRE(replaced->image_path.has_value());
    REQUIRE(replaced->audio_path.has_value());
    CHECK(*replaced->image_path != image_path);
    CHECK(*replaced->audio_path == audio_path);
    CHECK(fs::exists((*core)->media_absolute_path(*replaced->image_path)));
    CHECK(fs::exists((*core)->media_absolute_path(audio_path)));
    CHECK_FALSE(fs::exists((*core)->media_absolute_path(image_path)));

    // Deleting the draft cleans up every file it still owns.
    REQUIRE((*core)->delete_inbox_draft(profile.id, draft->id).has_value());
    CHECK((*core)->inbox(profile.id)->empty());
    CHECK_FALSE(fs::exists((*core)->media_absolute_path(*replaced->image_path)));
    CHECK_FALSE(fs::exists((*core)->media_absolute_path(audio_path)));
}

TEST_CASE("inbox rejects duplicate words ignoring case and terms with spaces", "[core][inbox]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);

    InboxDraftInput first;
    first.term = "Apple";
    auto draft = (*core)->save_inbox_draft(profile.id, first);
    REQUIRE(draft.has_value());

    InboxDraftInput duplicate;
    duplicate.term = "apple";
    duplicate.meaning_zh = "苹果";
    auto rejected = (*core)->save_inbox_draft(profile.id, duplicate);
    REQUIRE_FALSE(rejected.has_value());
    CHECK(rejected.error().code == ErrorCode::kDuplicate);
    CHECK(rejected.error().detail == draft->id);
    CHECK((*core)->inbox(profile.id)->size() == 1);

    InboxDraftInput spaced;
    spaced.term = "two words";
    auto invalid = (*core)->save_inbox_draft(profile.id, spaced);
    REQUIRE_FALSE(invalid.has_value());
    CHECK(invalid.error().code == ErrorCode::kInvalidArgument);

    // The same word is allowed in another profile's inbox.
    auto other = env.create_profile(**core, "小禾");
    InboxDraftInput other_input;
    other_input.term = "apple";
    auto other_draft = (*core)->save_inbox_draft(other.id, other_input);
    REQUIRE(other_draft.has_value());
    CHECK((*core)->inbox(other.id)->size() == 1);
}

TEST_CASE("converting an inbox draft moves its media into a new card", "[core][inbox]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto target = env.create_group(**core, profile.id, "英语单词");
    auto destination = env.create_group(**core, profile.id, "绘本单词");

    // A draft without meaning or picture cannot become a card yet.
    InboxDraftInput incomplete;
    incomplete.term = "banana";
    auto word_only = (*core)->save_inbox_draft(profile.id, incomplete);
    REQUIRE(word_only.has_value());
    auto rejected = (*core)->convert_inbox_draft(profile.id, word_only->id, destination.id);
    REQUIRE_FALSE(rejected.has_value());
    CHECK(rejected.error().code == ErrorCode::kInvalidArgument);
    CHECK((*core)->inbox(profile.id)->size() == 1);
    CHECK((*core)->cards(profile.id, destination.id, CardQuery{})->empty());

    // A fully filled draft with media.
    const fs::path image = env.root() / "apple.png";
    write_bytes(image, png_bytes());
    const fs::path audio = env.root() / "apple.m4a";
    write_bytes(audio, m4a_bytes());
    InboxDraftInput full;
    full.term = "apple";
    full.reading = "/ˈæpəl/";
    full.meaning_zh = "苹果";
    full.example = "An apple a day.";
    full.source = "课本";
    full.note = "收件箱备注";
    full.image_source_path = image.string();
    full.audio_source_path = audio.string();
    auto draft = (*core)->save_inbox_draft(profile.id, full);
    REQUIRE(draft.has_value());
    REQUIRE(draft->image_path.has_value());
    REQUIRE(draft->audio_path.has_value());

    // The word already exists in the target group: the draft and its media stay.
    auto existing = env.add_card(**core, profile.id, target.id, "apple", "苹果");
    auto duplicate = (*core)->convert_inbox_draft(profile.id, draft->id, target.id);
    REQUIRE_FALSE(duplicate.has_value());
    CHECK(duplicate.error().code == ErrorCode::kDuplicate);
    CHECK(duplicate.error().detail == existing.card.id);
    CHECK((*core)->inbox(profile.id)->size() == 2);
    auto target_cards = (*core)->cards(profile.id, target.id, CardQuery{});
    REQUIRE(target_cards.has_value());
    CHECK(target_cards->size() == 1);
    CHECK(fs::exists((*core)->media_absolute_path(*draft->image_path)));

    // A different group accepts the draft.
    auto converted = (*core)->convert_inbox_draft(profile.id, draft->id, destination.id);
    REQUIRE(converted.has_value());
    CHECK(converted->state.state == LearningState::kNew);
    CHECK(converted->card.term == "apple");
    CHECK(converted->card.reading == "/ˈæpəl/");
    CHECK(converted->card.meaning_zh == "苹果");
    CHECK(converted->card.example == "An apple a day.");
    CHECK(converted->card.source == "课本");
    CHECK(converted->card.note == "收件箱备注");
    REQUIRE(converted->card.image_path.has_value());
    REQUIRE(converted->card.audio_path.has_value());
    CHECK(fs::exists((*core)->media_absolute_path(*converted->card.image_path)));
    CHECK(fs::exists((*core)->media_absolute_path(*converted->card.audio_path)));

    // The draft disappears and its media rows now belong to the card.
    auto remaining = (*core)->inbox(profile.id);
    REQUIRE(remaining.has_value());
    REQUIRE(remaining->size() == 1);
    CHECK(remaining->front().id == word_only->id);
    CHECK(query_int(**core, "SELECT COUNT(*) FROM media WHERE card_id = ?",
                    {converted->card.id}) == 2);
}

TEST_CASE("inbox drafts and their media survive backup export and restore",
          "[core][inbox][backup]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);

    const fs::path image = env.root() / "penguin.png";
    write_bytes(image, png_bytes());
    const fs::path audio = env.root() / "penguin.m4a";
    write_bytes(audio, m4a_bytes());
    InboxDraftInput input;
    input.term = "penguin";
    input.meaning_zh = "企鹅";
    input.image_source_path = image.string();
    input.audio_source_path = audio.string();
    auto draft = (*core)->save_inbox_draft(profile.id, input);
    REQUIRE(draft.has_value());
    REQUIRE(draft->image_path.has_value());
    REQUIRE(draft->audio_path.has_value());

    const fs::path zip = env.root() / "inbox-backup.zip";
    auto exported = (*core)->export_backup(zip.string());
    REQUIRE(exported.has_value());
    CHECK(exported->valid);
    CHECK(exported->card_count == 0);
    CHECK(exported->media_count == 2);

    auto preflight = (*core)->preflight_backup(zip.string());
    REQUIRE(preflight.has_value());
    CHECK(preflight->valid);
    CHECK(preflight->media_count == 2);
    CHECK(preflight->missing_media.empty());

    // Database snapshots also accept draft-only media.
    auto snapshot = (*core)->create_snapshot();
    REQUIRE(snapshot.has_value());
    auto snapshot_preflight = (*core)->preflight_snapshot(snapshot->path);
    REQUIRE(snapshot_preflight.has_value());
    CHECK(snapshot_preflight->valid);
    CHECK(snapshot_preflight->media_count == 2);
    CHECK(snapshot_preflight->missing_media.empty());

    // Restore into a fresh data directory and finish the draft there.
    TestEnv target;
    auto restored_core = target.open();
    REQUIRE(restored_core.has_value());
    (void)target.create_profile(**restored_core, "临时");
    auto restore = (*restored_core)->restore_backup(zip.string());
    REQUIRE(restore.has_value());
    CHECK(restore->valid);

    auto profiles = (*restored_core)->profiles();
    REQUIRE(profiles.has_value());
    REQUIRE(profiles->size() == 1);
    auto restored_profile = profiles->front().profile;
    auto drafts = (*restored_core)->inbox(restored_profile.id);
    REQUIRE(drafts.has_value());
    REQUIRE(drafts->size() == 1);
    REQUIRE(drafts->front().image_path.has_value());
    REQUIRE(drafts->front().audio_path.has_value());
    CHECK(drafts->front().term == "penguin");
    CHECK(fs::exists(
        (*restored_core)->media_absolute_path(*drafts->front().image_path)));
    CHECK(fs::exists(
        (*restored_core)->media_absolute_path(*drafts->front().audio_path)));

    auto groups = (*restored_core)->groups(restored_profile.id);
    REQUIRE(groups.has_value());
    REQUIRE(groups->size() == 1);
    auto converted = (*restored_core)
                          ->convert_inbox_draft(restored_profile.id, drafts->front().id,
                                                groups->front().group.id);
    REQUIRE(converted.has_value());
    CHECK(converted->state.state == LearningState::kNew);
    REQUIRE(converted->card.image_path.has_value());
    CHECK(fs::exists(
        (*restored_core)->media_absolute_path(*converted->card.image_path)));
    CHECK((*restored_core)->inbox(restored_profile.id)->empty());
}

TEST_CASE("deleting a profile cascades its inbox drafts and media", "[core][inbox]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto survivor = env.create_profile(**core, "小禾");

    const fs::path image = env.root() / "penguin.png";
    write_bytes(image, png_bytes());
    const fs::path audio = env.root() / "penguin.m4a";
    write_bytes(audio, m4a_bytes());
    InboxDraftInput input;
    input.term = "penguin";
    input.image_source_path = image.string();
    input.audio_source_path = audio.string();
    auto draft = (*core)->save_inbox_draft(profile.id, input);
    REQUIRE(draft.has_value());
    REQUIRE(draft->image_path.has_value());
    REQUIRE(draft->audio_path.has_value());
    const std::string image_path = *draft->image_path;
    const std::string audio_path = *draft->audio_path;

    REQUIRE((*core)->delete_profile(profile.id, profile.name).has_value());
    auto gone = (*core)->inbox(profile.id);
    REQUIRE_FALSE(gone.has_value());
    CHECK(gone.error().code == ErrorCode::kNotFound);
    CHECK(query_int(**core, "SELECT COUNT(*) FROM inbox_drafts") == 0);
    CHECK_FALSE((*core)->media_exists(image_path));
    CHECK_FALSE((*core)->media_exists(audio_path));

    // The surviving profile still works normally.
    CHECK((*core)->inbox(survivor.id)->empty());
    env.add_card(**core, survivor.id, env.create_group(**core, survivor.id).id, "apple");
}

TEST_CASE("undo restores a new card and gives back the daily allowance", "[core][undo]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto card = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");

    auto before_home = (*core)->home(profile.id, group.id);
    REQUIRE(before_home.has_value());
    CHECK(before_home->available_new_count == 1);

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    const ReviewEventId event = new_uuid_v7();
    auto outcome = (*core)->submit_review(plan->session_id, plan->current.item_id, event,
                                          Rating::kGood);
    REQUIRE(outcome.has_value());
    CHECK(outcome->log.state_after == LearningState::kLearning);
    CHECK(outcome->card.state.state == LearningState::kLearning);
    CHECK(daily_used(**core) == 1);
    auto used_home = (*core)->home(profile.id, group.id);
    REQUIRE(used_home.has_value());
    CHECK(used_home->available_new_count == 0);

    auto undo = (*core)->undo_last_review(plan->session_id);
    REQUIRE(undo.has_value());
    CHECK(undo->item.item_id == plan->current.item_id);
    CHECK(undo->item.card.state.state == LearningState::kNew);
    CHECK(undo->log.id == event);
    CHECK_FALSE(undo->log.applied);
    REQUIRE(undo->log.reverted_at.has_value());
    CHECK(undo->card.state.state == LearningState::kNew);
    CHECK(undo->reviewed_count == 0);
    CHECK(undo->distinct_cards == 0);
    CHECK(undo->remaining == 1);
    CHECK(daily_used(**core) == 0);
    auto restored_home = (*core)->home(profile.id, group.id);
    REQUIRE(restored_home.has_value());
    CHECK(restored_home->available_new_count == 1);

    auto restored = (*core)->card(profile.id, card.card.id);
    REQUIRE(restored.has_value());
    CHECK(restored->state.state == LearningState::kNew);
    CHECK(restored->state.step == 0);
    CHECK(restored->state.reps == 0);
    CHECK(restored->state.lapses == 0);
    CHECK(restored->state.interval_seconds == 0);
    CHECK(restored->state.ease == kInitialEase);
    CHECK_FALSE(restored->state.due_at.has_value());
    CHECK_FALSE(restored->state.last_reviewed_at.has_value());

    // The undo chance is consumed after one successful call.
    auto second_undo = (*core)->undo_last_review(plan->session_id);
    REQUIRE_FALSE(second_undo.has_value());
    CHECK(second_undo.error().code == ErrorCode::kInvalidState);

    // The restored answer-side item can be graded again with a fresh event id.
    const ReviewEventId retry_event = new_uuid_v7();
    auto retried = (*core)->submit_review(plan->session_id, plan->current.item_id,
                                          retry_event, Rating::kGood);
    REQUIRE(retried.has_value());
    CHECK(retried->log.id == retry_event);
    CHECK(retried->log.state_before == LearningState::kNew);
    CHECK(daily_used(**core) == 1);

    auto undo_retry = (*core)->undo_last_review(plan->session_id);
    REQUIRE(undo_retry.has_value());
    CHECK(undo_retry->log.id == retry_event);
    CHECK(undo_retry->card.state.state == LearningState::kNew);
    CHECK(daily_used(**core) == 0);
}

TEST_CASE("undo also restores a new card rated again", "[core][undo]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto card = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    auto outcome = (*core)->submit_review(plan->session_id, plan->current.item_id,
                                          new_uuid_v7(), Rating::kAgain);
    REQUIRE(outcome.has_value());
    CHECK(outcome->log.state_before == LearningState::kNew);
    CHECK(outcome->log.state_after == LearningState::kLearning);
    CHECK(outcome->log.interval_after == 60);
    CHECK(daily_used(**core) == 1);

    auto undo = (*core)->undo_last_review(plan->session_id);
    REQUIRE(undo.has_value());
    CHECK(undo->log.applied == false);
    CHECK(undo->item.card.state.state == LearningState::kNew);
    CHECK(undo->card.state.state == LearningState::kNew);
    auto restored = (*core)->card(profile.id, card.card.id);
    REQUIRE(restored.has_value());
    CHECK(restored->state.state == LearningState::kNew);
    CHECK(restored->state.interval_seconds == 0);
    CHECK(restored->state.due_at == std::nullopt);
    CHECK(daily_used(**core) == 0);
    auto home = (*core)->home(profile.id, group.id);
    REQUIRE(home.has_value());
    CHECK(home->available_new_count == 1);
}

TEST_CASE("undo of a review rating restores the previous schedule exactly",
          "[core][undo][scheduler]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto first = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");
    auto second = env.add_card(**core, profile.id, group.id, "apple", "苹果");

    // New -> learning.
    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    REQUIRE((*core)->submit_review(plan->session_id, plan->current.item_id,
                                   new_uuid_v7(), Rating::kGood)
                .has_value());
    CHECK(daily_used(**core) == 1);

    // Learning -> review after the ten-minute step.
    env.now() += 10 * kMinuteMs + kMinuteMs;
    auto graduation = (*core)->build_session(profile.id, group.id);
    REQUIRE(graduation.has_value());
    CHECK(graduation->current.card.card.id == first.card.id);
    REQUIRE((*core)->reveal(graduation->session_id, graduation->current.item_id).has_value());
    auto graduated = (*core)->submit_review(graduation->session_id,
                                            graduation->current.item_id, new_uuid_v7(),
                                            Rating::kGood);
    REQUIRE(graduated.has_value());
    CHECK(graduated->log.state_after == LearningState::kReview);
    CHECK(graduated->log.interval_after == 86400);

    const auto before = (*core)->card(profile.id, first.card.id);
    REQUIRE(before.has_value());
    REQUIRE(before->state.state == LearningState::kReview);
    CHECK(before->state.reps == 2);
    CHECK(before->state.lapses == 0);

    // Review card graded again: back to relearning with a lapsed schedule.
    env.now() += kDayMs;
    auto review_plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(review_plan.has_value());
    CHECK(review_plan->current.card.card.id == first.card.id);
    REQUIRE((*core)->reveal(review_plan->session_id, review_plan->current.item_id)
                .has_value());
    auto lapsed = (*core)->submit_review(review_plan->session_id,
                                         review_plan->current.item_id, new_uuid_v7(),
                                         Rating::kAgain);
    REQUIRE(lapsed.has_value());
    CHECK(lapsed->log.state_before == LearningState::kReview);
    CHECK(lapsed->log.state_after == LearningState::kRelearning);
    CHECK(lapsed->log.interval_before == before->state.interval_seconds);
    CHECK(lapsed->log.interval_after == 600);
    CHECK(lapsed->card.state.lapses == before->state.lapses + 1);
    CHECK(daily_used(**core) == 1);

    auto allowance_before = (*core)->home(profile.id, group.id);
    REQUIRE(allowance_before.has_value());
    CHECK(allowance_before->available_new_count == 1);

    auto undo = (*core)->undo_last_review(review_plan->session_id);
    REQUIRE(undo.has_value());
    CHECK_FALSE(undo->log.applied);
    REQUIRE(undo->log.reverted_at.has_value());
    CHECK(undo->log.state_before == LearningState::kReview);
    CHECK(undo->log.state_after == LearningState::kRelearning);
    CHECK(undo->card.state.state == LearningState::kReview);
    CHECK(undo->card.state.due_at == before->state.due_at);
    CHECK(undo->card.state.interval_seconds == before->state.interval_seconds);
    CHECK(undo->card.state.ease == before->state.ease);
    CHECK(undo->card.state.lapses == before->state.lapses);
    CHECK(undo->card.state.reps == before->state.reps);
    CHECK(undo->card.state.step == before->state.step);
    CHECK(undo->card.state.last_reviewed_at == before->state.last_reviewed_at);

    auto allowance_after = (*core)->home(profile.id, group.id);
    REQUIRE(allowance_after.has_value());
    CHECK(allowance_after->available_new_count == allowance_before->available_new_count);
    CHECK(daily_used(**core) == 1);

    auto untouched = (*core)->card(profile.id, second.card.id);
    REQUIRE(untouched.has_value());
    CHECK(untouched->state.state == LearningState::kNew);
}

TEST_CASE("undo stops being available after leaving or changing the batch", "[core][undo]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto fetched = (*core)->profile(profile.id);
    REQUIRE(fetched.has_value());
    auto settings = *fetched;
    settings.settings.new_per_day = 5;
    REQUIRE((*core)->update_profile(settings).has_value());
    env.add_card(**core, profile.id, group.id, "penguin", "企鹅");

    // Leaving the batch forgets the undo slot.
    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    REQUIRE((*core)->submit_review(plan->session_id, plan->current.item_id,
                                   new_uuid_v7(), Rating::kGood)
                .has_value());
    REQUIRE((*core)->abandon_session(plan->session_id).has_value());
    auto abandoned = (*core)->undo_last_review(plan->session_id);
    REQUIRE_FALSE(abandoned.has_value());
    CHECK(abandoned.error().code == ErrorCode::kNotFound);

    // A rating that was superseded by a state change cannot be undone.
    auto second = env.add_card(**core, profile.id, group.id, "apple", "苹果");
    auto plan2 = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan2.has_value());
    CHECK(plan2->current.card.card.id == second.card.id);
    REQUIRE((*core)->reveal(plan2->session_id, plan2->current.item_id).has_value());
    auto outcome = (*core)->submit_review(plan2->session_id, plan2->current.item_id,
                                          new_uuid_v7(), Rating::kGood);
    REQUIRE(outcome.has_value());
    CHECK(outcome->log.state_after == LearningState::kLearning);
    REQUIRE((*core)->reset_card(profile.id, second.card.id).has_value());
    auto changed = (*core)->undo_last_review(plan2->session_id);
    REQUIRE_FALSE(changed.has_value());
    CHECK(changed.error().code == ErrorCode::kInvalidState);

    // Pausing the card after rating blocks the undo and keeps the pause.
    env.add_card(**core, profile.id, group.id, "banana", "香蕉");
    auto plan3 = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan3.has_value());
    const CardId third_id = plan3->current.card.card.id;
    REQUIRE((*core)->reveal(plan3->session_id, plan3->current.item_id).has_value());
    REQUIRE((*core)->submit_review(plan3->session_id, plan3->current.item_id,
                                   new_uuid_v7(), Rating::kGood)
                .has_value());
    REQUIRE((*core)->pause_card(profile.id, third_id).has_value());
    auto paused_undo = (*core)->undo_last_review(plan3->session_id);
    REQUIRE_FALSE(paused_undo.has_value());
    CHECK(paused_undo.error().code == ErrorCode::kInvalidState);
    auto paused_card = (*core)->card(profile.id, third_id);
    REQUIRE(paused_card.has_value());
    CHECK(paused_card->paused);
}

TEST_CASE("undo keeps the original rating in history and records an audit row",
          "[core][undo][history]") {
    TestEnv env;
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    auto card = env.add_card(**core, profile.id, group.id, "penguin", "企鹅");

    auto plan = (*core)->build_session(profile.id, group.id);
    REQUIRE(plan.has_value());
    REQUIRE((*core)->reveal(plan->session_id, plan->current.item_id).has_value());
    const ReviewEventId event = new_uuid_v7();
    REQUIRE((*core)->submit_review(plan->session_id, plan->current.item_id, event,
                                   Rating::kGood)
                .has_value());
    REQUIRE((*core)->undo_last_review(plan->session_id).has_value());

    auto history = (*core)->card_history(profile.id, card.card.id);
    REQUIRE(history.has_value());
    REQUIRE(history->size() == 1);
    CHECK(history->front().id == event);
    CHECK_FALSE(history->front().applied);
    REQUIRE(history->front().reverted_at.has_value());
    CHECK(query_int(**core,
                    "SELECT COUNT(*) FROM review_logs "
                    "WHERE applied = 0 AND reverted_at IS NOT NULL") == 1);
    CHECK(query_int(**core, "SELECT COUNT(*) FROM review_undos WHERE log_id = ?",
                    {event}) == 1);
}

TEST_CASE("offline speech keeps the platform container format", "[core][sync][v16]") {
    TestEnv env;
    int calls = 0;
    env.options().speech = SpeechProvider{
        [] { return true; },
        [&](const std::string&, const std::string& output_path) {
            ++calls;
            // Android TextToSpeech writes a WAV container; only the file
            // extension and MIME are asserted here, not the payload.
            std::string bytes(32, '\0');
            bytes.replace(0, 4, "RIFF");
            bytes.replace(8, 4, "WAVE");
            write_bytes(output_path, bytes);
            return Result<std::string>::ok(output_path);
        },
        ".wav",
        "audio/wav"};
    auto core = env.open();
    REQUIRE(core.has_value());
    auto profile = env.create_profile(**core);
    auto group = env.create_group(**core, profile.id);
    env.add_card(**core, profile.id, group.id, "penguin", "企鹅");
    execute_sql(**core,
                "UPDATE learning_states SET state = 'review', due_at = 0, "
                "interval_seconds = 86400, reps = 1, "
                "scheduler_version = 'sprout-srs-1'");
    SyncSettings settings;
    settings.enabled = true;
    settings.profile_id = profile.id;
    settings.group_id = group.id;
    REQUIRE((*core)->configure_sync(settings).has_value());
    auto device = (*core)->register_sync_device("客厅电视", "0123456789abcdef0123456789abcdef");
    REQUIRE(device.has_value());

    auto lease = (*core)->sync_create_lease(device->id, false);
    REQUIRE(lease.has_value());
    REQUIRE(lease->batch.cards.size() == 1);
    const auto& card = lease->batch.cards.front();
    CHECK_FALSE(card.speech_sha256.empty());
    CHECK(card.speech_mime == "audio/wav");
    CHECK(calls == 1);

    auto media = (*core)->sync_media(device->id, card.card_id, "speech");
    REQUIRE(media.has_value());
    CHECK(media->mime == "audio/wav");
    CHECK(media->absolute_path.size() > 4);
    CHECK(media->absolute_path.substr(media->absolute_path.size() - 4) == ".wav");

    // The same card draws from the cache instead of synthesizing twice.
    auto repeat = (*core)->sync_media(device->id, card.card_id, "speech");
    REQUIRE(repeat.has_value());
    CHECK(calls == 1);
}
