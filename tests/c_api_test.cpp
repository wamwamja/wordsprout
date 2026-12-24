#include <catch_amalgamated.hpp>

#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "nlohmann/json.hpp"
#include "wordsprout/c_api/wordsprout.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/infra/database.h"

namespace fs = std::filesystem;
using json = nlohmann::json;

namespace {

class TempDir {
public:
    explicit TempDir(const std::string& prefix = ".c-api-test-") {
        path_ = fs::current_path() / (prefix + ws::new_uuid_v7());
        fs::create_directories(path_);
    }
    ~TempDir() {
        std::error_code ignored;
        fs::remove_all(path_, ignored);
    }
    const fs::path& path() const { return path_; }

private:
    fs::path path_;
};

struct CallResult {
    bool ok = false;
    json value;
    WsError error{};
};

CallResult call(WsCore* core, const std::string& method, const json& request) {
    CallResult result;
    const std::string payload = request.dump();
    char* output = ws_core_call(core, method.c_str(), payload.c_str(), &result.error);
    if (output != nullptr) {
        result.ok = true;
        result.value = json::parse(output, nullptr, false);
        ws_string_free(output);
    }
    return result;
}

}  // namespace

TEST_CASE("C ABI supports the first-run flow", "[c_api]") {
    TempDir dir(".c-api-test-词芽-");
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.0.0-test", &error);
    REQUIRE(core != nullptr);
    CHECK(error.code == 0);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    const std::string profile_id = profile.value["id"].get<std::string>();
    CHECK(profile.value["mode"] == "child");
    CHECK(profile.value["settings"]["new_per_day"] == 2);

    auto group = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "英语单词"}});
    REQUIRE(group.ok);
    const std::string group_id = group.value["id"].get<std::string>();

    auto card = call(core, "cards.add",
                     {{"profile_id", profile_id},
                      {"group_id", group_id},
                      {"term", "penguin"},
                      {"meaning_zh", "企鹅"}});
    REQUIRE(card.ok);
    CHECK(card.value["term"] == "penguin");
    CHECK(card.value["usable"] == true);
    CHECK(card.value["prompt"] == "meaning_to_word");
    const std::string card_id = card.value["id"].get<std::string>();

    auto duplicate = call(core, "cards.add",
                          {{"profile_id", profile_id},
                           {"group_id", group_id},
                           {"term", "Penguin"},
                           {"meaning_zh", "企鹅"}});
    CHECK_FALSE(duplicate.ok);
    CHECK(duplicate.error.code == 4);  // kDuplicate
    ws_error_free(&duplicate.error);

    auto home = call(core, "study.home", {{"profile_id", profile_id}, {"group_id", group_id}});
    REQUIRE(home.ok);
    CHECK(home.value["available_new_count"] == 1);
    CHECK(home.value["state"] == "new");

    auto plan = call(core, "study.buildSession",
                     {{"profile_id", profile_id}, {"group_id", group_id}});
    REQUIRE(plan.ok);
    const std::string session_id = plan.value["session_id"].get<std::string>();
    const std::string item_id = plan.value["current"]["item_id"].get<std::string>();
    CHECK(plan.value["current"]["card"]["id"] == card_id);

    auto revealed = call(core, "study.reveal",
                         {{"session_id", session_id}, {"item_id", item_id}});
    REQUIRE(revealed.ok);

    auto outcome = call(core, "study.submit",
                        {{"session_id", session_id},
                         {"item_id", item_id},
                         {"event_id", ws::new_uuid_v7()},
                         {"rating", "good"}});
    REQUIRE(outcome.ok);
    CHECK(outcome.value["completed"] == true);
    CHECK(outcome.value["log"]["state_after"] == "learning");

    ws_core_close(core);

    // Reopening sees the persisted card and state.
    core = ws_core_open(dir.path().string().c_str(), "1.0.0-test", &error);
    REQUIRE(core != nullptr);
    auto cards = call(core, "cards.list", {{"profile_id", profile_id}});
    REQUIRE(cards.ok);
    REQUIRE(cards.value.size() == 1);
    CHECK(cards.value[0]["id"] == card_id);
    CHECK(cards.value[0]["state"]["state"] == "learning");
    ws_core_close(core);
}

TEST_CASE("C ABI exposes v1.2 group due counts and dictation", "[c_api]") {
    TempDir dir;
    CHECK(std::string(ws_core_version()) == "1.6.4");
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.2.0-test", &error);
    REQUIRE(core != nullptr);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    const std::string profile_id = profile.value["id"].get<std::string>();
    auto group = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "英语单词"}});
    REQUIRE(group.ok);
    const std::string group_id = group.value["id"].get<std::string>();

    std::vector<std::string> card_ids;
    for (const auto& term : {"alpha", "bravo", "charlie", "delta", "echo", "foxtrot"}) {
        auto card = call(core, "cards.add",
                         {{"profile_id", profile_id},
                          {"group_id", group_id},
                          {"term", term},
                          {"meaning_zh", "释义"}});
        REQUIRE(card.ok);
        card_ids.push_back(card.value["id"].get<std::string>());
    }

    // New cards are not due yet. A paused card must not be drawn for dictation.
    auto paused = call(core, "cards.pause",
                       {{"profile_id", profile_id}, {"card_id", card_ids.front()}});
    REQUIRE(paused.ok);

    auto groups = call(core, "groups.list", {{"profile_id", profile_id}});
    REQUIRE(groups.ok);
    REQUIRE(groups.value.size() == 1);
    CHECK(groups.value[0]["due_count"] == 0);
    CHECK(groups.value[0]["card_count"] == 6);

    auto available = call(core, "study.dictation",
                          {{"profile_id", profile_id}, {"group_id", group_id}, {"count", 0}});
    REQUIRE(available.ok);
    CHECK(available.value["available_count"] == 5);
    CHECK(available.value["cards"].empty());

    auto drawn = call(core, "study.dictation",
                      {{"profile_id", profile_id}, {"group_id", group_id}, {"count", 3}});
    REQUIRE(drawn.ok);
    CHECK(drawn.value["available_count"] == 5);
    REQUIRE(drawn.value["cards"].size() == 3);
    for (const auto& card : drawn.value["cards"]) {
        CHECK(card["id"] != card_ids.front());
        CHECK(card["term"].get<std::string>() != "alpha");
    }

    auto too_many = call(core, "study.dictation",
                         {{"profile_id", profile_id}, {"group_id", group_id}, {"count", 99}});
    REQUIRE(too_many.ok);
    CHECK(too_many.value["cards"].size() == 5);

    auto negative = call(core, "study.dictation",
                         {{"profile_id", profile_id}, {"group_id", group_id}, {"count", -1}});
    CHECK_FALSE(negative.ok);
    CHECK(negative.error.code == 1);  // kInvalidArgument
    ws_error_free(&negative.error);

    ws_core_close(core);
}

TEST_CASE("C ABI reports structured errors and frees them", "[c_api]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), nullptr, &error);
    REQUIRE(core != nullptr);

    auto unknown = call(core, "does.notExist", json::object());
    CHECK_FALSE(unknown.ok);
    CHECK(unknown.error.code == 2);  // kNotFound
    CHECK(unknown.error.message != nullptr);
    ws_error_free(&unknown.error);
    CHECK(unknown.error.message == nullptr);

    char* output = nullptr;
    WsError parse_error{};
    output = ws_core_call(core, "profiles.list", "{", &parse_error);
    CHECK(output == nullptr);
    CHECK(parse_error.code == 1);  // kInvalidArgument
    ws_error_free(&parse_error);

    auto created = call(core, "profiles.create", {{"name", ""}, {"avatar", "🌱"}});
    CHECK_FALSE(created.ok);
    CHECK(created.error.code == 1);
    ws_error_free(&created.error);

    ws_core_close(core);
    ws_core_close(nullptr);
}


TEST_CASE("C ABI exposes offline dictionary lookup and degrades without it", "[c_api][dictionary]") {
    TempDir dir;
    const fs::path dictionary = dir.path() / "ecdict.sqlite";
    {
        auto db = ws::Database::open(dictionary.string());
        REQUIRE(db.has_value());
        REQUIRE(db->exec("CREATE TABLE stardict (word TEXT, phonetic TEXT, "
                         "translation TEXT, definition TEXT)")
                    .has_value());
        REQUIRE(db->exec("INSERT INTO stardict(word, phonetic, translation, definition) "
                         "VALUES('bank', 'bæŋk', 'n. 银行, 堤, 岸\n[医] 库', '')")
                    .has_value());
        REQUIRE(db->exec("CREATE TABLE stardict_cn (term TEXT, word TEXT, rank INTEGER)")
                    .has_value());
        REQUIRE(db->exec("INSERT INTO stardict_cn(term, word, rank) "
                         "VALUES('银行', 'bank', 0)")
                    .has_value());
    }

    WsError error{};
    WsCore* core = ws_core_open_v2(dir.path().string().c_str(), "1.1.0-test",
                                   dictionary.string().c_str(), &error);
    REQUIRE(core != nullptr);
    CHECK(error.code == 0);

    auto missing = call(core, "dictionary.lookup", {{"word", "penguin"}});
    REQUIRE(missing.ok);
    CHECK(missing.value["available"] == true);
    CHECK(missing.value["entries"].empty());

    auto found = call(core, "dictionary.lookup", {{"word", "  BANK "}});
    REQUIRE(found.ok);
    CHECK(found.value["available"] == true);
    CHECK(found.value["query"] == "BANK");
    CHECK(found.value["direction"] == "en-zh");
    REQUIRE(found.value["entries"].size() == 1);
    CHECK(found.value["entries"][0]["word"] == "bank");
    CHECK(found.value["entries"][0]["phonetic"] == "bæŋk");
    REQUIRE(found.value["entries"][0]["meanings"].size() == 2);
    CHECK(found.value["entries"][0]["meanings"][0] == "n. 银行, 堤, 岸");
    CHECK(found.value["entries"][0]["meanings"][1] == "[医] 库");

    auto reverse = call(core, "dictionary.lookup", {{"word", " 银行 "}});
    REQUIRE(reverse.ok);
    CHECK(reverse.value["available"] == true);
    CHECK(reverse.value["query"] == "银行");
    CHECK(reverse.value["direction"] == "zh-en");
    REQUIRE(reverse.value["entries"].size() == 1);
    CHECK(reverse.value["entries"][0]["word"] == "bank");
    CHECK(reverse.value["entries"][0]["translation"] == "n. 银行, 堤, 岸\n[医] 库");
    ws_core_close(core);

    core = ws_core_open_v2(dir.path().string().c_str(), "1.1.0-test", "", &error);
    REQUIRE(core != nullptr);
    auto unavailable = call(core, "dictionary.lookup", {{"word", "bank"}});
    REQUIRE(unavailable.ok);
    CHECK(unavailable.value["available"] == false);
    CHECK_FALSE(unavailable.value["reason"].get<std::string>().empty());
    ws_core_close(core);
}

TEST_CASE("C ABI copies cards between profiles and reports conflicts", "[c_api][copy]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.3.0-test", &error);
    REQUIRE(core != nullptr);

    auto mom = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(mom.ok);
    const std::string mom_id = mom.value["id"].get<std::string>();
    auto mom_group =
        call(core, "groups.create", {{"profile_id", mom_id}, {"name", "英语单词"}});
    REQUIRE(mom_group.ok);
    const std::string mom_group_id = mom_group.value["id"].get<std::string>();

    auto kid = call(core, "profiles.create", {{"name", "小禾"}, {"avatar", "🌱"}});
    REQUIRE(kid.ok);
    const std::string kid_id = kid.value["id"].get<std::string>();
    auto kid_group =
        call(core, "groups.create", {{"profile_id", kid_id}, {"name", "英语单词"}});
    REQUIRE(kid_group.ok);
    const std::string kid_group_id = kid_group.value["id"].get<std::string>();
    auto spare_group =
        call(core, "groups.create", {{"profile_id", kid_id}, {"name", "绘本单词"}});
    REQUIRE(spare_group.ok);
    const std::string spare_group_id = spare_group.value["id"].get<std::string>();

    const fs::path image = dir.path() / "penguin.png";
    static const unsigned char png[] = {
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49,
        0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06,
        0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44,
        0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D,
        0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42,
        0x60, 0x82};
    {
        std::ofstream stream(image, std::ios::binary | std::ios::trunc);
        stream.write(reinterpret_cast<const char*>(png), sizeof(png));
    }

    auto source = call(core, "cards.add",
                       {{"profile_id", mom_id},
                        {"group_id", mom_group_id},
                        {"term", "penguin"},
                        {"meaning_zh", "企鹅"},
                        {"reading", "/ˈpeŋɡwɪn/"},
                        {"note", "妈妈的备注"},
                        {"image_source_path", image.string()}});
    REQUIRE(source.ok);
    REQUIRE(source.value["image_absolute_path"].is_string());
    const std::string source_card_id = source.value["id"].get<std::string>();
    const std::string source_image =
        source.value["image_absolute_path"].get<std::string>();

    auto copied = call(core, "cards.copy",
                       {{"profile_id", mom_id},
                        {"card_id", source_card_id},
                        {"target_profile_id", kid_id},
                        {"target_group_id", kid_group_id}});
    REQUIRE(copied.ok);
    CHECK(copied.value["id"] != source_card_id);
    CHECK(copied.value["profile_id"] == kid_id);
    CHECK(copied.value["group_id"] == kid_group_id);
    CHECK(copied.value["state"]["state"] == "new");
    CHECK(copied.value["note"] == "");
    CHECK(copied.value["reading"] == "/ˈpeŋɡwɪn/");
    CHECK(copied.value["meaning_zh"] == "企鹅");
    REQUIRE(copied.value["image_absolute_path"].is_string());
    const std::string copied_image =
        copied.value["image_absolute_path"].get<std::string>();
    CHECK(copied_image != source_image);
    CHECK(fs::exists(copied_image));
    CHECK(fs::exists(source_image));
    const std::string copied_card_id = copied.value["id"].get<std::string>();

    // Copying the same word into the same group is a duplicate (code 4) and the
    // error detail names the card that already exists there.
    auto duplicate = call(core, "cards.copy",
                          {{"profile_id", mom_id},
                           {"card_id", source_card_id},
                           {"target_profile_id", kid_id},
                           {"target_group_id", kid_group_id}});
    CHECK_FALSE(duplicate.ok);
    CHECK(duplicate.error.code == 4);
    REQUIRE(duplicate.error.detail != nullptr);
    CHECK(std::string(duplicate.error.detail) == copied_card_id);
    ws_error_free(&duplicate.error);

    // Copying into an archived group reports kArchived (code 5).
    auto archived = call(core, "groups.archive",
                         {{"profile_id", kid_id}, {"group_id", spare_group_id}});
    REQUIRE(archived.ok);
    auto archived_copy = call(core, "cards.copy",
                              {{"profile_id", mom_id},
                               {"card_id", source_card_id},
                               {"target_profile_id", kid_id},
                               {"target_group_id", spare_group_id}});
    CHECK_FALSE(archived_copy.ok);
    CHECK(archived_copy.error.code == 5);
    ws_error_free(&archived_copy.error);

    ws_core_close(core);
}

TEST_CASE("C ABI inbox save, list, convert and delete round-trip", "[c_api][inbox]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.3.0-test", &error);
    REQUIRE(core != nullptr);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    const std::string profile_id = profile.value["id"].get<std::string>();
    auto group = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "英语单词"}});
    REQUIRE(group.ok);
    const std::string group_id = group.value["id"].get<std::string>();

    auto saved = call(core, "inbox.save", {{"profile_id", profile_id}, {"term", "penguin"}});
    REQUIRE(saved.ok);
    const std::string draft_id = saved.value["id"].get<std::string>();
    CHECK(saved.value["term"] == "penguin");
    CHECK(saved.value["meaning_zh"] == "");
    CHECK(saved.value["image_absolute_path"].is_null());
    CHECK(saved.value["image_missing"] == false);

    auto list = call(core, "inbox.list", {{"profile_id", profile_id}});
    REQUIRE(list.ok);
    REQUIRE(list.value.size() == 1);
    CHECK(list.value[0]["id"] == draft_id);

    auto duplicate =
        call(core, "inbox.save", {{"profile_id", profile_id}, {"term", "Penguin"}});
    CHECK_FALSE(duplicate.ok);
    CHECK(duplicate.error.code == 4);  // kDuplicate
    ws_error_free(&duplicate.error);

    // A word-only draft cannot become a card yet.
    auto incomplete = call(core, "inbox.convert", {{"profile_id", profile_id},
                                                   {"draft_id", draft_id},
                                                   {"group_id", group_id}});
    CHECK_FALSE(incomplete.ok);
    CHECK(incomplete.error.code == 1);  // kInvalidArgument
    ws_error_free(&incomplete.error);

    auto filled = call(core, "inbox.save", {{"profile_id", profile_id},
                                            {"draft_id", draft_id},
                                            {"term", "penguin"},
                                            {"meaning_zh", "企鹅"}});
    REQUIRE(filled.ok);
    CHECK(filled.value["meaning_zh"] == "企鹅");

    auto converted = call(core, "inbox.convert", {{"profile_id", profile_id},
                                                  {"draft_id", draft_id},
                                                  {"group_id", group_id}});
    REQUIRE(converted.ok);
    CHECK(converted.value["id"] != draft_id);
    CHECK(converted.value["term"] == "penguin");
    CHECK(converted.value["meaning_zh"] == "企鹅");
    CHECK(converted.value["state"]["state"] == "new");
    CHECK(converted.value["group_id"] == group_id);
    auto emptied = call(core, "inbox.list", {{"profile_id", profile_id}});
    REQUIRE(emptied.ok);
    CHECK(emptied.value.empty());

    // Deleting a draft removes it without creating a card.
    auto extra = call(core, "inbox.save", {{"profile_id", profile_id}, {"term", "apple"}});
    REQUIRE(extra.ok);
    auto deleted = call(core, "inbox.delete", {{"profile_id", profile_id},
                                               {"draft_id", extra.value["id"]}});
    REQUIRE(deleted.ok);
    CHECK(deleted.value["ok"] == true);
    auto empty_again = call(core, "inbox.list", {{"profile_id", profile_id}});
    REQUIRE(empty_again.ok);
    CHECK(empty_again.value.empty());

    ws_core_close(core);
}

TEST_CASE("C ABI study undo restores the previous card and log", "[c_api][undo]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.3.0-test", &error);
    REQUIRE(core != nullptr);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    const std::string profile_id = profile.value["id"].get<std::string>();
    auto group = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "英语单词"}});
    REQUIRE(group.ok);
    const std::string group_id = group.value["id"].get<std::string>();
    auto card = call(core, "cards.add", {{"profile_id", profile_id},
                                         {"group_id", group_id},
                                         {"term", "penguin"},
                                         {"meaning_zh", "企鹅"}});
    REQUIRE(card.ok);
    const std::string card_id = card.value["id"].get<std::string>();

    auto plan = call(core, "study.buildSession",
                     {{"profile_id", profile_id}, {"group_id", group_id}});
    REQUIRE(plan.ok);
    const std::string session_id = plan.value["session_id"].get<std::string>();
    const std::string item_id = plan.value["current"]["item_id"].get<std::string>();
    auto revealed = call(core, "study.reveal",
                         {{"session_id", session_id}, {"item_id", item_id}});
    REQUIRE(revealed.ok);

    const std::string event_id = ws::new_uuid_v7();
    auto outcome = call(core, "study.submit",
                        {{"session_id", session_id},
                         {"item_id", item_id},
                         {"event_id", event_id},
                         {"rating", "good"}});
    REQUIRE(outcome.ok);
    CHECK(outcome.value["card"]["state"]["state"] == "learning");
    CHECK(outcome.value["completed"] == true);

    auto undo = call(core, "study.undo", {{"session_id", session_id}});
    REQUIRE(undo.ok);
    CHECK(undo.value["log"]["id"] == event_id);
    CHECK(undo.value["log"]["applied"] == false);
    REQUIRE(undo.value["log"]["reverted_at"].is_number());
    CHECK(undo.value["item"]["item_id"] == item_id);
    CHECK(undo.value["item"]["card"]["state"]["state"] == "new");
    CHECK(undo.value["card"]["state"]["state"] == "new");
    CHECK(undo.value["card"]["state"]["reps"] == 0);
    CHECK(undo.value["card"]["state"]["interval_seconds"] == 0);
    CHECK(undo.value["completed"] == false);
    CHECK(undo.value["reviewed_count"] == 0);
    CHECK(undo.value["distinct_cards"] == 0);

    // The undo slot is consumed after one successful call.
    auto second = call(core, "study.undo", {{"session_id", session_id}});
    CHECK_FALSE(second.ok);
    CHECK(second.error.code == 12);  // kInvalidState
    ws_error_free(&second.error);

    // History keeps the reverted rating with its audit fields.
    auto history = call(core, "cards.history",
                        {{"profile_id", profile_id}, {"card_id", card_id}});
    REQUIRE(history.ok);
    REQUIRE(history.value.size() == 1);
    CHECK(history.value[0]["id"] == event_id);
    CHECK(history.value[0]["applied"] == false);
    REQUIRE(history.value[0]["reverted_at"].is_number());
    CHECK(history.value[0]["state_after"] == "learning");

    ws_core_close(core);
}

TEST_CASE("C ABI garden browse returns counts and cross-group cards", "[c_api][garden]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.5.1-test", &error);
    REQUIRE(core != nullptr);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    const std::string profile_id = profile.value["id"].get<std::string>();
    auto first = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "绘本"}});
    REQUIRE(first.ok);
    auto second = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "课本"}});
    REQUIRE(second.ok);
    const std::string first_id = first.value["id"].get<std::string>();
    const std::string second_id = second.value["id"].get<std::string>();
    REQUIRE(call(core, "cards.add",
                 {{"profile_id", profile_id},
                  {"group_id", first_id},
                  {"term", "map"},
                  {"meaning_zh", "地图"}})
                .ok);
    REQUIRE(call(core, "cards.add",
                 {{"profile_id", profile_id},
                  {"group_id", second_id},
                  {"term", "map"},
                  {"meaning_zh", "地图"}})
                .ok);
    REQUIRE(call(core, "cards.add",
                 {{"profile_id", profile_id},
                  {"group_id", first_id},
                  {"term", "moon"},
                  {"meaning_zh", "月亮"}})
                .ok);

    auto browse = call(core, "garden.browse",
                       {{"profile_id", profile_id}, {"letter", "m"}, {"sort", "term"}});
    REQUIRE(browse.ok);
    CHECK(browse.value["total"] == 3);
    CHECK(browse.value["scope_total"] == 3);
    CHECK(browse.value["cards"].size() == 3);
    CHECK(browse.value["letters"]["M"] == 3);
    CHECK(browse.value["cards"][0]["group_id"] == first_id);

    auto search = call(core, "garden.browse",
                       {{"profile_id", profile_id}, {"search", "月亮"}});
    REQUIRE(search.ok);
    CHECK(search.value["total"] == 1);
    CHECK(search.value["cards"][0]["term"] == "moon");

    auto empty = call(core, "garden.browse",
                      {{"profile_id", profile_id}, {"letter", "Q"}});
    REQUIRE(empty.ok);
    CHECK(empty.value["total"] == 0);
    CHECK(empty.value["letters"]["M"] == 3);

    ws_core_close(core);
}

TEST_CASE("C ABI names the device and rejects invalid TV display names", "[c_api][v16]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.6.1-test", &error);
    REQUIRE(core != nullptr);

    auto initial = call(core, "app.info", json::object());
    REQUIRE(initial.ok);
    CHECK(initial.value["device_name"] == std::string("词芽"));

    auto renamed = call(core, "app.setDeviceName", {{"name", "  爸爸的手机  "}});
    REQUIRE(renamed.ok);
    CHECK(renamed.value["device_name"] == "爸爸的手机");
    CHECK(call(core, "app.info", json::object()).value["device_name"] == "爸爸的手机");

    // The TV host list relies on this name, so blanks, control characters and
    // over-long names are rejected instead of being truncated silently.
    CHECK_FALSE(call(core, "app.setDeviceName", {{"name", "   "}}).ok);
    CHECK_FALSE(call(core, "app.setDeviceName", {{"name", "bad\nname"}}).ok);
    CHECK_FALSE(call(core, "app.setDeviceName", {{"name", std::string(33, 'a')}}).ok);
    CHECK(call(core, "app.info", json::object()).value["device_name"] == "爸爸的手机");

    ws_core_close(core);
}

TEST_CASE("C ABI can pause TV sharing without changing the saved settings",
          "[c_api][v161]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.6.1-test", &error);
    REQUIRE(core != nullptr);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    auto group = call(core, "groups.create",
                      {{"profile_id", profile.value["id"]},
                       {"name", "英语单词"}});
    REQUIRE(group.ok);
    auto configured = call(core, "sync.configure",
                           {{"enabled", true},
                            {"port", 48999},
                            {"profile_id", profile.value["id"]},
                            {"group_id", group.value["id"]}});
    REQUIRE(configured.ok);
    CHECK(configured.value["running"] == true);
    CHECK(configured.value["paused"] == false);

    auto paused = call(core, "sync.setPaused", {{"paused", true}});
    REQUIRE(paused.ok);
    CHECK(paused.value["enabled"] == true);
    CHECK(paused.value["running"] == false);
    CHECK(paused.value["paused"] == true);

    auto resumed = call(core, "sync.setPaused", {{"paused", false}});
    REQUIRE(resumed.ok);
    CHECK(resumed.value["running"] == true);
    CHECK(resumed.value["paused"] == false);

    // Dismissing the restore/migration warning must survive a fresh app.info.
    CHECK(call(core, "app.clearWarning", json::object()).ok);
    CHECK(call(core, "app.info", json::object()).value["last_warning"] == "");

    ws_core_close(core);
}
