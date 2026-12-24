#include <catch_amalgamated.hpp>

#include <algorithm>
#include <filesystem>
#include <string>
#include <vector>

#include "wordsprout/common/ids.h"
#include "wordsprout/domain/settings_json.h"
#include "wordsprout/domain/validation.h"
#include "wordsprout/infra/card_repository.h"
#include "wordsprout/infra/database.h"
#include "wordsprout/infra/group_repository.h"
#include "wordsprout/infra/profile_repository.h"
#include "wordsprout/infra/schema.h"
#include "wordsprout/infra/study_repository.h"

using namespace ws;
namespace fs = std::filesystem;

namespace {

class TempDatabase {
public:
    TempDatabase() {
        root_ = fs::current_path() / (".test-data-" + new_uuid_v7());
        fs::create_directories(root_);
        path_ = (root_ / "wordsprout.db").string();
    }
    ~TempDatabase() {
        std::error_code ignored;
        fs::remove_all(root_, ignored);
    }
    const std::string& path() const { return path_; }

private:
    fs::path root_;
    std::string path_;
};

Profile make_profile(const std::string& name) {
    const Timestamp at = 1'763'700'000'000;
    Profile profile;
    profile.id = new_uuid_v7();
    profile.name = name;
    profile.avatar = "🌱";
    profile.mode = ProfileMode::kChild;
    profile.settings = default_settings(ProfileMode::kChild);
    profile.created_at = at;
    profile.updated_at = at;
    return profile;
}

Group make_group(const ProfileId& profile, const std::string& name) {
    Group group;
    group.id = new_uuid_v7();
    group.profile_id = profile;
    group.name = name;
    group.learning_type = LearningType::kEnWord;
    group.created_at = 1'763'700'000'000;
    group.updated_at = group.created_at;
    return group;
}

Card make_card(const Group& group, const std::string& term) {
    Card card;
    card.id = new_uuid_v7();
    card.profile_id = group.profile_id;
    card.group_id = group.id;
    card.term = term;
    card.term_normalized = normalize_term(term);
    card.meaning_zh = "测试";
    card.created_at = 1'763'700'000'000;
    card.updated_at = card.created_at;
    return card;
}

StudyState make_state(const Card& card) {
    StudyState state;
    state.card_id = card.id;
    state.profile_id = card.profile_id;
    state.group_id = card.group_id;
    state.updated_at = card.created_at;
    return state;
}

}  // namespace

TEST_CASE("fresh database migrates to the current schema", "[database]") {
    TempDatabase temp;
    auto db = Database::open(temp.path());
    REQUIRE(db.has_value());
    REQUIRE(db->configure().has_value());
    CHECK(*read_user_version(*db) == 0);
    REQUIRE(migrate(*db).has_value());
    CHECK(*read_user_version(*db) == kCurrentSchemaVersion);

    auto tables = db->prepare(
        "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name");
    REQUIRE(tables.has_value());
    std::vector<std::string> names;
    while (true) {
        auto row = tables->step();
        REQUIRE(row.has_value());
        if (!*row) {
            break;
        }
        names.push_back(tables->text(0));
    }
    CHECK(std::find(names.begin(), names.end(), "profiles") != names.end());
    CHECK(std::find(names.begin(), names.end(), "groups") != names.end());
    CHECK(std::find(names.begin(), names.end(), "cards") != names.end());
    CHECK(std::find(names.begin(), names.end(), "learning_states") != names.end());
    CHECK(std::find(names.begin(), names.end(), "review_logs") != names.end());
    CHECK(std::find(names.begin(), names.end(), "media") != names.end());
    CHECK(std::find(names.begin(), names.end(), "sync_devices") != names.end());
    CHECK(std::find(names.begin(), names.end(), "inbox_drafts") != names.end());
    CHECK(std::find(names.begin(), names.end(), "review_undos") != names.end());

    // review_logs gained the undo marker in schema v3.
    auto log_columns = db->prepare("PRAGMA table_info(review_logs)");
    REQUIRE(log_columns.has_value());
    std::vector<std::string> columns;
    while (true) {
        auto column = log_columns->step();
        REQUIRE(column.has_value());
        if (!*column) {
            break;
        }
        columns.push_back(log_columns->text(1));
    }
    CHECK(std::find(columns.begin(), columns.end(), "applied") != columns.end());
    CHECK(std::find(columns.begin(), columns.end(), "reverted_at") != columns.end());

    // Migration is idempotent.
    CHECK(migrate(*db).has_value());
}

TEST_CASE("repository operations are profile scoped", "[database]") {
    TempDatabase temp;
    auto db = Database::open(temp.path());
    REQUIRE(db.has_value());
    REQUIRE(db->configure().has_value());
    REQUIRE(migrate(*db).has_value());

    ProfileRepository profiles(*db);
    GroupRepository groups(*db);
    CardRepository cards(*db);
    StudyRepository study(*db);

    auto profile_a = profiles.create(make_profile("小满"));
    auto profile_b = profiles.create(make_profile("小禾"));
    REQUIRE(profile_a.has_value());
    REQUIRE(profile_b.has_value());

    auto group_a = groups.create(make_group(profile_a->id, "英语单词"));
    auto group_b = groups.create(make_group(profile_b->id, "英语单词"));
    REQUIRE(group_a.has_value());
    REQUIRE(group_b.has_value());

    auto card_a = make_card(*group_a, "penguin");
    REQUIRE(cards.create(card_a, make_state(card_a)).has_value());
    auto card_b = make_card(*group_b, "apple");
    REQUIRE(cards.create(card_b, make_state(card_b)).has_value());

    auto list_a = cards.list(profile_a->id, std::nullopt, CardQuery{});
    REQUIRE(list_a.has_value());
    REQUIRE(list_a->size() == 1);
    CHECK(list_a->front().card.term == "penguin");

    auto list_b = cards.list(profile_b->id, std::nullopt, CardQuery{});
    REQUIRE(list_b.has_value());
    REQUIRE(list_b->size() == 1);
    CHECK(list_b->front().card.term == "apple");

    // A profile cannot read another profile's card.
    CHECK_FALSE(cards.get(profile_b->id, card_a.id).has_value());
    CHECK_FALSE(groups.get(profile_b->id, group_a->id).has_value());

    REQUIRE(study.daily_used(profile_a->id, "2026-11-21").has_value());
    CHECK(*study.daily_used(profile_a->id, "2026-11-21") == 0);
    CHECK(study.increment_daily(profile_a->id, "2026-11-21", 2).has_value());
    CHECK(*study.daily_used(profile_a->id, "2026-11-21") == 2);
    CHECK(*study.daily_used(profile_b->id, "2026-11-21") == 0);
}

TEST_CASE("duplicate terms are rejected inside a group", "[database]") {
    TempDatabase temp;
    auto db = Database::open(temp.path());
    REQUIRE(db.has_value());
    REQUIRE(db->configure().has_value());
    REQUIRE(migrate(*db).has_value());

    ProfileRepository profiles(*db);
    GroupRepository groups(*db);
    CardRepository cards(*db);

    auto profile = profiles.create(make_profile("小满"));
    REQUIRE(profile.has_value());
    auto group = groups.create(make_group(profile->id, "英语单词"));
    REQUIRE(group.has_value());

    auto first = make_card(*group, "Penguin");
    REQUIRE(cards.create(first, make_state(first)).has_value());

    auto second = make_card(*group, "penguin");
    auto duplicate = cards.create(second, make_state(second));
    REQUIRE_FALSE(duplicate.has_value());
    CHECK(duplicate.error().code == ErrorCode::kDatabase);

    // The same word is allowed in a different group.
    auto other_group = groups.create(make_group(profile->id, "绘本"));
    REQUIRE(other_group.has_value());
    auto third = make_card(*other_group, "penguin");
    CHECK(cards.create(third, make_state(third)).has_value());
}

TEST_CASE("archiving and restoring cards preserve progress", "[database]") {
    TempDatabase temp;
    auto db = Database::open(temp.path());
    REQUIRE(db.has_value());
    REQUIRE(db->configure().has_value());
    REQUIRE(migrate(*db).has_value());

    ProfileRepository profiles(*db);
    GroupRepository groups(*db);
    CardRepository cards(*db);
    StudyRepository study(*db);

    auto profile = profiles.create(make_profile("小满"));
    REQUIRE(profile.has_value());
    auto group = groups.create(make_group(profile->id, "英语单词"));
    REQUIRE(group.has_value());

    auto card = make_card(*group, "penguin");
    auto state = make_state(card);
    state.state = LearningState::kReview;
    state.interval_seconds = 5 * 86400;
    state.ease = 2.2;
    state.lapses = 2;
    state.due_at = 1'763'800'000'000;
    REQUIRE(cards.create(card, state).has_value());

    CHECK(cards.archive(profile->id, card.id, 1'763'700'100'000).has_value());
    auto archived = cards.get(profile->id, card.id);
    REQUIRE(archived.has_value());
    CHECK(archived->card.archived_at.has_value());
    CHECK(archived->state.lapses == 2);

    auto active = cards.list(profile->id, std::nullopt, CardQuery{});
    REQUIRE(active.has_value());
    CHECK(active->empty());

    CHECK(cards.restore(profile->id, card.id, 1'763'700'200'000).has_value());
    auto restored = cards.get(profile->id, card.id);
    REQUIRE(restored.has_value());
    CHECK_FALSE(restored->card.archived_at.has_value());
    CHECK(restored->state.state == LearningState::kReview);
    CHECK(restored->state.interval_seconds == 5 * 86400);
}

TEST_CASE("foreign keys cascade when a profile is removed", "[database]") {
    TempDatabase temp;
    auto db = Database::open(temp.path());
    REQUIRE(db.has_value());
    REQUIRE(db->configure().has_value());
    REQUIRE(migrate(*db).has_value());

    ProfileRepository profiles(*db);
    GroupRepository groups(*db);
    CardRepository cards(*db);

    auto profile = profiles.create(make_profile("小满"));
    REQUIRE(profile.has_value());
    auto group = groups.create(make_group(profile->id, "英语单词"));
    REQUIRE(group.has_value());
    auto card = make_card(*group, "penguin");
    REQUIRE(cards.create(card, make_state(card)).has_value());

    REQUIRE(profiles.remove(profile->id).has_value());
    CHECK_FALSE(cards.get(profile->id, card.id, true).has_value());
    CHECK_FALSE(groups.get(profile->id, group->id, true).has_value());
}

TEST_CASE("v1 databases migrate to v3 and keep existing review logs", "[database][migration]") {
    TempDatabase temp;
    auto db = Database::open(temp.path());
    REQUIRE(db.has_value());
    REQUIRE(db->configure().has_value());
    REQUIRE(db->exec(schema_v1_sql()).has_value());
    REQUIRE(*read_user_version(*db) == 1);

    // A v1 row without the new columns must survive the additive migration.
    REQUIRE(db->exec("INSERT INTO profiles(id, name, avatar, mode, created_at, updated_at) "
                     "VALUES('019a0000-0000-7000-8000-000000000001', '小满', '🌱', "
                     "'child', 1, 1)")
                .has_value());
    REQUIRE(db->exec("INSERT INTO groups(id, profile_id, name, learning_type, created_at, "
                     "updated_at) VALUES('019a0000-0000-7000-8000-000000000002', "
                     "'019a0000-0000-7000-8000-000000000001', '英语单词', 'en_word', 1, 1)")
                .has_value());
    REQUIRE(db->exec("INSERT INTO cards(id, profile_id, group_id, term, term_normalized, "
                     "meaning_zh, created_at, updated_at) VALUES("
                     "'019a0000-0000-7000-8000-000000000003', "
                     "'019a0000-0000-7000-8000-000000000001', "
                     "'019a0000-0000-7000-8000-000000000002', 'bank', 'bank', "
                     "'银行', 1, 1)")
                .has_value());
    REQUIRE(db->exec("INSERT INTO learning_states(card_id, profile_id, group_id, state, "
                     "scheduler_version, updated_at) VALUES("
                     "'019a0000-0000-7000-8000-000000000003', "
                     "'019a0000-0000-7000-8000-000000000001', "
                     "'019a0000-0000-7000-8000-000000000002', 'new', "
                     "'sprout-srs-1', 1)")
                .has_value());
    REQUIRE(db->exec("INSERT INTO review_logs(id, card_id, profile_id, group_id, session_id, "
                     "session_item_id, reviewed_at, local_date, rating, prompt_kind, "
                     "due_after, state_before, state_after, interval_before, interval_after, "
                     "ease_before, ease_after, scheduler_version) VALUES("
                     "'019a0000-0000-7000-8000-000000000004', "
                     "'019a0000-0000-7000-8000-000000000003', "
                     "'019a0000-0000-7000-8000-000000000001', "
                     "'019a0000-0000-7000-8000-000000000002', "
                     "'019a0000-0000-7000-8000-000000000005', "
                     "'019a0000-0000-7000-8000-000000000006', 1, '2026-11-21', 'good', "
                     "'meaning_to_word', 1000, 'new', 'learning', 0, 600, 2.5, 2.5, "
                     "'sprout-srs-1')")
                .has_value());

    REQUIRE(migrate(*db).has_value());
    CHECK(*read_user_version(*db) == kCurrentSchemaVersion);
    const auto has_table = [&db](const std::string& name) {
        auto statement =
            db->prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?");
        if (!statement) {
            return false;
        }
        if (!statement->bind(1, name)) {
            return false;
        }
        auto row = statement->step();
        return row.has_value() && *row;
    };
    CHECK(has_table("sync_devices"));
    CHECK(has_table("inbox_drafts"));
    CHECK(has_table("review_undos"));

    // The v3 undo marker column exists and defaults to NULL for old rows.
    auto log_columns = db->prepare("PRAGMA table_info(review_logs)");
    REQUIRE(log_columns.has_value());
    std::vector<std::string> columns;
    while (true) {
        auto column = log_columns->step();
        REQUIRE(column.has_value());
        if (!*column) {
            break;
        }
        columns.push_back(log_columns->text(1));
    }
    CHECK(std::find(columns.begin(), columns.end(), "reverted_at") != columns.end());

    auto log = db->prepare("SELECT applied, source, device_id, reverted_at, recall_ms, answer_ms FROM review_logs");
    REQUIRE(log.has_value());
    auto row = log->step();
    REQUIRE(row.has_value());
    REQUIRE(*row);
    CHECK(log->int64(0) == 1);
    CHECK(log->text(1) == "desktop");
    CHECK(log->is_null(2));
    CHECK(log->is_null(3));
    CHECK(log->is_null(4));
    CHECK(log->is_null(5));
}
