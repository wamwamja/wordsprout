#include <catch_amalgamated.hpp>

#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include "wordsprout/app/core.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/infra/database.h"

using namespace ws;
namespace fs = std::filesystem;

namespace {

class TempSyncDir {
public:
    TempSyncDir() {
        path_ = fs::current_path() / (".sync-test-" + new_uuid_v7());
        fs::create_directories(path_);
    }
    ~TempSyncDir() {
        std::error_code ignored;
        fs::remove_all(path_, ignored);
    }
    const fs::path& path() const { return path_; }

private:
    fs::path path_;
};

struct Fixture {
    TempSyncDir dir;
    std::shared_ptr<Timestamp> now = std::make_shared<Timestamp>(1'763'700'000'000);
    std::unique_ptr<Core> core;
    Profile profile;
    Group group;
    std::string device_id;

    Fixture() {
        CoreOptions options;
        options.data_root = dir.path().string();
        options.clock = [this] { return *now; };
        options.jitter = [] { return 1.0; };
        auto opened = Core::open(std::move(options));
        REQUIRE(opened.has_value());
        core = std::move(*opened);
        auto created_profile = core->create_profile("小满", "🌱", ProfileMode::kChild);
        REQUIRE(created_profile.has_value());
        profile = *created_profile;
        auto created_group = core->create_group(profile.id, "英语单词");
        REQUIRE(created_group.has_value());
        group = *created_group;
        profile = *core->profile(profile.id);
        auto device = core->register_sync_device("客厅电视", "0123456789abcdef0123456789abcdef");
        REQUIRE(device.has_value());
        device_id = device->id;
        SyncSettings settings;
        settings.enabled = true;
        settings.profile_id = profile.id;
        settings.group_id = group.id;
        REQUIRE(core->configure_sync(settings).has_value());
    }

    CardView add_card(const std::string& term, const std::string& meaning,
                      const std::string& image_source = {}) {
        CardDraft draft;
        draft.group_id = group.id;
        draft.term = term;
        draft.meaning_zh = meaning;
        if (!image_source.empty()) draft.image_source_path = image_source;
        auto card = core->add_card(profile.id, draft);
        REQUIRE(card.has_value());
        return *card;
    }

    void make_due(const std::vector<CardId>& cards) {
        auto db = Database::open(core->paths().database_path(core->generation()));
        REQUIRE(db.has_value());
        for (const auto& card : cards) {
            REQUIRE(db->exec("UPDATE learning_states SET state = 'review', "
                             "due_at = 1000, interval_seconds = 86400, ease = 2.5, "
                             "step = 0, reps = 1, scheduler_version = 'sprout-srs-1', "
                             "updated_at = 1700000000000 WHERE card_id = '" +
                             card + "'")
                        .has_value());
        }
        db->close();
    }

    SyncLeaseResult lease(bool force = false) {
        auto result = core->sync_create_lease(device_id, force);
        REQUIRE(result.has_value());
        return *result;
    }

    RemoteReviewEvent event_for(const SyncBatchCard& card, Rating rating = Rating::kGood) {
        RemoteReviewEvent event;
        event.event_id = new_uuid_v7();
        event.card_id = card.card_id;
        event.item_id = card.item_id;
        event.prompt = card.prompt;
        event.prompt_version = card.prompt_version;
        event.state_version = card.state_version;
        event.scheduler_version = card.scheduler_version;
        event.rating = rating;
        event.reviewed_at = *now;
        event.elapsed_ms = 4200;
        return event;
    }

    RemoteReviewResult submit(const SyncLease& lease, const RemoteReviewEvent& event) {
        auto result = core->sync_submit_events(device_id, lease.id, {event});
        REQUIRE(result.has_value());
        REQUIRE(result->results.size() == 1);
        return result->results.front();
    }
};

}  // namespace

TEST_CASE("TV and host share new cards, daily slots and the next review", "[sync][new]") {
    Fixture f;
    for (const auto* word : {"apple", "pear", "orange"}) {
        f.add_card(word, "水果");
        ++*f.now;
    }
    auto host = f.core->build_session(f.profile.id, f.group.id);
    REQUIRE(host.has_value());
    REQUIRE(host->new_count == 2);
    REQUIRE(f.core->abandon_session(host->session_id).has_value());

    auto info = f.core->sync_session_info();
    REQUIRE(info.has_value());
    CHECK(info->due_count == 0);
    CHECK(info->available_new_count == 2);
    const auto lease = f.lease();
    REQUIRE(lease.batch.cards.size() == 2);
    CHECK(lease.batch.new_count == host->new_count);
    CHECK(lease.batch.due_count == 0);
    const auto& first = lease.batch.cards.front();
    CHECK(first.card_id == host->current.card_id);
    CHECK(first.state == LearningState::kNew);
    CHECK_FALSE(first.due_at.has_value());
    CHECK(f.core->home(f.profile.id, f.group.id)->available_new_count == 2);

    const auto event = f.event_for(first, Rating::kAgain);
    const auto applied = f.submit(lease.lease, event);
    CHECK(applied.status == "applied");
    CHECK(applied.state == LearningState::kLearning);
    CHECK(applied.due_at == *f.now + 60000);
    CHECK(f.submit(lease.lease, event).duplicate);
    CHECK(f.core->home(f.profile.id, f.group.id)->available_new_count == 1);
    REQUIRE(f.core->sync_release_lease(f.device_id, lease.lease.id).has_value());

    host = f.core->build_session(f.profile.id, f.group.id);
    REQUIRE(host.has_value());
    CHECK(host->new_count == 1);
    CHECK(host->current.card_id == lease.batch.cards.back().card_id);
    REQUIRE(f.core->reveal(host->session_id, host->current.item_id).has_value());
    REQUIRE(f.core->submit_review(host->session_id, host->current.item_id, new_uuid_v7(),
                                   Rating::kGood).has_value());
    CHECK(f.lease().batch.cards.empty());
    *f.now += 60000;
    const auto next = f.lease();
    REQUIRE(next.batch.cards.size() == 1);
    CHECK(next.batch.cards.front().card_id == first.card_id);
    CHECK(next.batch.due_count == 1);
    CHECK(next.batch.new_count == 0);
}

TEST_CASE("TV cannot spend a new card slot after expiry or a quota change", "[sync][new]") {
    Fixture f;
    f.add_card("apple", "苹果");
    const auto lease = f.lease();
    REQUIRE(lease.batch.cards.size() == 1);
    SECTION("expired lease") {
        *f.now = lease.lease.expires_at;
    }
    SECTION("no remaining allowance") {
        f.profile.settings.new_per_day = 0;
        REQUIRE(f.core->update_profile(f.profile).has_value());
    }
    const auto& card = lease.batch.cards.front();
    CHECK(f.submit(lease.lease, f.event_for(card)).status == "history_only");
    CHECK(f.core->card(f.profile.id, card.card_id)->state.state == LearningState::kNew);
    f.profile.settings.new_per_day = 1;
    REQUIRE(f.core->update_profile(f.profile).has_value());
    CHECK(f.core->home(f.profile.id, f.group.id)->available_new_count == 1);
}

TEST_CASE("sync lease batches due cards and applies remote two-key reviews", "[sync]") {
    Fixture fixture;
    auto first = fixture.add_card("penguin", "企鹅");
    auto second = fixture.add_card("apple", "苹果");
    fixture.make_due({first.card.id, second.card.id});

    auto session = fixture.core->sync_session_info();
    REQUIRE(session.has_value());
    CHECK(session->due_count == 2);
    CHECK(session->total_count == 2);
    CHECK_FALSE(session->active_lease.has_value());

    const auto lease = fixture.lease();
    REQUIRE(lease.batch.cards.size() == 2);
    CHECK(lease.batch.due_count == 2);
    CHECK(lease.batch.new_count == 0);
    CHECK(lease.lease.expires_at > *fixture.now);

    const auto& card = lease.batch.cards.front();
    auto event = fixture.event_for(card, Rating::kGood);
    event.reviewed_at = *fixture.now - 8000;  // TV clock, a few seconds behind
    auto result = fixture.submit(lease.lease, event);
    CHECK(result.status == "applied");
    CHECK_FALSE(result.duplicate);
    REQUIRE(result.due_at.has_value());
    CHECK(*result.due_at > *fixture.now);

    // The review log is marked as a TV event and history remains available.
    auto history = fixture.core->card_history(fixture.profile.id, card.card_id);
    REQUIRE(history.has_value());
    REQUIRE(history->size() == 1);
    CHECK(history->front().applied);
    CHECK(history->front().source == "tv");
    CHECK(history->front().device_id == fixture.device_id);
    // The device-side timestamp is kept in the log, not the desktop receive
    // time (sync-protocol 241).
    CHECK(history->front().reviewed_at == *fixture.now - 8000);

    // Re-sending the same event is idempotent and does not append a log.
    auto duplicate = fixture.submit(lease.lease, event);
    CHECK(duplicate.duplicate);
    CHECK(duplicate.status == "applied");
    history = fixture.core->card_history(fixture.profile.id, card.card_id);
    REQUIRE(history.has_value());
    CHECK(history->size() == 1);
}

TEST_CASE("sync records stale reviews as history only", "[sync]") {
    Fixture fixture;
    auto card = fixture.add_card("penguin", "企鹅");
    fixture.make_due({card.card.id});

    const auto lease = fixture.lease();
    REQUIRE(lease.batch.cards.size() == 1);
    const auto snapshot = lease.batch.cards.front();

    // Desktop takes over the profile (force ends the TV lease) and grades the
    // card locally before the TV uploads its offline event.
    auto session = fixture.core->build_session(fixture.profile.id, fixture.group.id, true);
    REQUIRE(session.has_value());
    REQUIRE(session->current.card.card.id == snapshot.card_id);
    REQUIRE(fixture.core->reveal(session->session_id, session->current.item_id).has_value());
    auto desktop = fixture.core->submit_review(session->session_id, session->current.item_id,
                                               new_uuid_v7(), Rating::kGood, true);
    REQUIRE(desktop.has_value());
    const Timestamp scheduled = *desktop->card.state.due_at;

    auto event = fixture.event_for(snapshot, Rating::kAgain);
    auto result = fixture.submit(lease.lease, event);
    CHECK(result.status == "history_only");
    CHECK(result.due_at.has_value());
    CHECK(*result.due_at == scheduled);

    auto after = fixture.core->card(fixture.profile.id, snapshot.card_id);
    REQUIRE(after.has_value());
    CHECK(*after->state.due_at == scheduled);

    auto history = fixture.core->card_history(fixture.profile.id, snapshot.card_id);
    REQUIRE(history.has_value());
    REQUIRE(history->size() == 2);
    CHECK_FALSE(history->front().applied);
    CHECK(history->front().source == "tv");
}

TEST_CASE("expired lease keeps state and records history", "[sync]") {
    Fixture fixture;
    auto card = fixture.add_card("penguin", "企鹅");
    fixture.make_due({card.card.id});
    const auto lease = fixture.lease();
    REQUIRE(lease.batch.cards.size() == 1);
    const auto snapshot = lease.batch.cards.front();
    const Timestamp before = *fixture.core->card(fixture.profile.id, snapshot.card_id)
                                  ->state.due_at;

    *fixture.now += 16 * 60 * 1000;
    auto result = fixture.submit(lease.lease, fixture.event_for(snapshot));
    CHECK(result.status == "history_only");
    CHECK(*fixture.core->card(fixture.profile.id, snapshot.card_id)->state.due_at == before);
}

TEST_CASE("one active lease per profile and force takeover", "[sync]") {
    Fixture fixture;
    auto card = fixture.add_card("penguin", "企鹅");
    fixture.make_due({card.card.id});
    const auto first = fixture.lease();

    auto second_device = fixture.core->register_sync_device("卧室电视", "abcdef0123456789abcdef0123456789");
    REQUIRE(second_device.has_value());
    auto conflict = fixture.core->sync_create_lease(second_device->id, false);
    REQUIRE_FALSE(conflict.has_value());
    CHECK(conflict.error().code == ErrorCode::kConflict);

    auto forced = fixture.core->sync_create_lease(second_device->id, true);
    REQUIRE(forced.has_value());
    CHECK(forced->batch.cards.size() == 1);
    CHECK(forced->lease.id != first.lease.id);

    auto old_event = fixture.event_for(first.batch.cards.front());
    auto outcome = fixture.core->sync_submit_events(second_device->id, first.lease.id,
                                                    {old_event});
    REQUIRE(outcome.has_value());
    REQUIRE(outcome->results.size() == 1);
    // A lease owned by another device is reported per event, not as a request
    // error, so a re-paired TV can drop its stale pending ratings (protocol 252).
    CHECK(outcome->results.front().status == "rejected");

    // The old device's lease is ended; its event is history only, not applied.
    auto old_outcome = fixture.core->sync_submit_events(
        fixture.device_id, first.lease.id, {fixture.event_for(first.batch.cards.front())});
    REQUIRE(old_outcome.has_value());
    CHECK(old_outcome->results.front().status == "history_only");
}

TEST_CASE("sync rejects cards that left the shared group", "[sync]") {
    Fixture fixture;
    auto card = fixture.add_card("penguin", "企鹅");
    fixture.make_due({card.card.id});
    const auto lease = fixture.lease();
    REQUIRE(lease.batch.cards.size() == 1);
    const auto snapshot = lease.batch.cards.front();
    REQUIRE(fixture.core->pause_card(fixture.profile.id, snapshot.card_id).has_value());
    auto result = fixture.submit(lease.lease, fixture.event_for(snapshot));
    CHECK(result.status == "rejected");
    auto history = fixture.core->card_history(fixture.profile.id, snapshot.card_id);
    REQUIRE(history.has_value());
    CHECK(history->empty());
}

TEST_CASE("sync media is limited to the shared group and exposes metadata", "[sync]") {
    Fixture fixture;
    const fs::path image = fixture.dir.path() / "penguin.png";
    {
        std::ofstream out(image, std::ios::binary);
        REQUIRE(out.good());
        const unsigned char bytes[] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A,
                                       0x00, 0x01, 0x02, 0x03};
        out.write(reinterpret_cast<const char*>(bytes), sizeof(bytes));
    }
    auto card = fixture.add_card("penguin", "企鹅", image.string());
    fixture.make_due({card.card.id});
    const auto lease = fixture.lease();
    REQUIRE(lease.batch.cards.size() == 1);
    const auto snapshot = lease.batch.cards.front();
    CHECK_FALSE(snapshot.image_sha256.empty());
    CHECK(snapshot.image_mime == "image/png");
    CHECK(snapshot.image_bytes > 0);

    auto media = fixture.core->sync_media(fixture.device_id, snapshot.card_id, "image");
    REQUIRE(media.has_value());
    CHECK(media->mime == "image/png");
    CHECK(fs::exists(media->absolute_path));
    CHECK(media->sha256 == snapshot.image_sha256);
}

TEST_CASE("sync device authentication is revoked immediately", "[sync]") {
    Fixture fixture;
    auto good = fixture.core->sync_authenticate("0123456789abcdef0123456789abcdef");
    REQUIRE(good.has_value());
    CHECK(good->id == fixture.device_id);

    auto bad = fixture.core->sync_authenticate("wrong-token-wrong-token-wrong-token");
    CHECK_FALSE(bad.has_value());

    REQUIRE(fixture.core->revoke_sync_device(fixture.device_id).has_value());
    auto revoked = fixture.core->sync_authenticate("0123456789abcdef0123456789abcdef");
    CHECK_FALSE(revoked.has_value());
}

TEST_CASE("an empty batch returns a synthetic lease without blocking the desktop", "[sync]") {
    Fixture fixture;
    auto card = fixture.add_card("penguin", "企鹅");
    fixture.make_due({card.card.id});
    const auto first = fixture.lease();
    REQUIRE(first.batch.cards.size() == 1);
    const auto result = fixture.submit(first.lease, fixture.event_for(first.batch.cards.front()));
    REQUIRE(result.status == "applied");

    const auto empty = fixture.lease();
    CHECK(empty.batch.cards.empty());
    CHECK_FALSE(empty.lease.id.empty());
    CHECK(empty.lease.card_count == 0);
    auto status = fixture.core->sync_admin_status();
    REQUIRE(status.has_value());
    CHECK_FALSE(status->active_lease.has_value());

    // The synthetic lease is not persisted; releasing it is still safe.
    CHECK(fixture.core->sync_release_lease(fixture.device_id, empty.lease.id).has_value());
}
