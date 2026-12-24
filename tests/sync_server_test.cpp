#include <catch_amalgamated.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

#include "nlohmann/json.hpp"
#include "wordsprout/c_api/wordsprout.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/infra/database.h"
#include "wordsprout/infra/sync_server.h"

namespace fs = std::filesystem;
using json = nlohmann::json;

namespace {

class TempDir {
public:
    TempDir() {
        path_ = fs::current_path() / (".sync-http-test-" + ws::new_uuid_v7());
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

int free_port() {
    REQUIRE(ws::lan::initialize());
    const auto fd = ::socket(AF_INET, SOCK_STREAM, 0);
    REQUIRE(fd != ws::lan::invalid);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    REQUIRE(::bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) == 0);
    ws::lan::Length length = sizeof(address);
    REQUIRE(::getsockname(fd, reinterpret_cast<sockaddr*>(&address), &length) == 0);
    const int port = ntohs(address.sin_port);
    ws::lan::close(fd);
    return port;
}

void announce_tv(const std::string& pairing_id, int port, ws::Timestamp expires_at,
                 int repeat_ms) {
    REQUIRE(ws::lan::initialize());
    const auto fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    REQUIRE(fd != ws::lan::invalid);
    ws::lan::set_option(fd, SO_BROADCAST, 1);
    sockaddr_in target{};
    target.sin_family = AF_INET;
    target.sin_port = htons(47830);
    ::inet_pton(AF_INET, "127.0.0.1", &target.sin_addr);
    const std::string packet =
        json{{"service", "wordsprout-tv"},
             {"proto", 1},
             {"pairing_id", pairing_id},
             {"name", "客厅电视"},
             {"port", port},
             {"expires_at", expires_at}}
            .dump();
    const auto deadline = std::chrono::steady_clock::now() +
                          std::chrono::milliseconds(repeat_ms);
    while (std::chrono::steady_clock::now() < deadline) {
        ::sendto(fd, packet.data(), static_cast<ws::lan::BufferSize>(packet.size()), 0, reinterpret_cast<sockaddr*>(&target),
                 sizeof(target));
        std::this_thread::sleep_for(std::chrono::milliseconds(80));
    }
    ws::lan::close(fd);
}

std::string tiny_m4a() {
    std::string bytes(24, '\0');
    bytes.replace(4, 4, "ftyp");
    bytes.replace(8, 4, "M4A ");
    return bytes;
}

ws::Timestamp wall_now() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

}  // namespace

TEST_CASE("sync server handles HTTP requests and file responses", "[sync][http]") {
    ws::SyncServer server;
    const fs::path file = fs::current_path() / (".sync-media-" + ws::new_uuid_v7());
    {
        std::ofstream out(file, std::ios::binary);
        out << "hello media";
    }
    REQUIRE(server.start(0, [&file](const ws::SyncHttpRequest& request) {
                if (request.path == "/file") {
                    ws::SyncHttpResponse response;
                    response.content_type = "text/plain";
                    response.file_path = file.string();
                    return response;
                }
                return ws::SyncHttpResponse{
                    200, "application/json", json{{"ok", true},
                                                  {"echo", request.body},
                                                  {"auth", request.authorization}}
                                                 .dump(),
                    {}};
            })
                .has_value());
    auto response = ws::SyncServer::post_json("127.0.0.1", server.port(), "/echo",
                                             R"({"x":1})", "Bearer abc");
    REQUIRE(response.has_value());
    CHECK(response->status == 200);
    auto body = json::parse(response->body);
    CHECK(body["echo"] == R"({"x":1})");
    CHECK(body["auth"] == "Bearer abc");

    auto file_response = ws::SyncServer::request_json("GET", "127.0.0.1", server.port(),
                                                       "/file");
    REQUIRE(file_response.has_value());
    CHECK(file_response->body == "hello media");
    std::error_code ignored;
    fs::remove(file, ignored);
    server.stop();
}

TEST_CASE("desktop pairing, lease and review round trip over LAN HTTP", "[sync][http]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.1.0-test", &error);
    REQUIRE(core != nullptr);
    CHECK(error.code == 0);

    auto profile = call(core, "profiles.create", {{"name", "小满"}, {"avatar", "🌱"}});
    REQUIRE(profile.ok);
    const std::string profile_id = profile.value["id"].get<std::string>();
    // Exercise the recorded-audio path independently of installed voices.
    auto settings = profile.value["settings"];
    settings["system_tts"] = false;
    REQUIRE(call(core, "profiles.update", {{"profile_id", profile_id}, {"settings", settings}}).ok);
    auto group = call(core, "groups.create", {{"profile_id", profile_id}, {"name", "英语单词"}});
    REQUIRE(group.ok);
    const std::string group_id = group.value["id"].get<std::string>();
    auto card = call(core, "cards.add",
                     {{"profile_id", profile_id},
                      {"group_id", group_id},
                      {"term", "penguin"},
                      {"meaning_zh", "企鹅"},
                      {"note", "家长备注不能出现在电视上"}});
    REQUIRE(card.ok);
    const std::string card_id = card.value["id"].get<std::string>();
    const fs::path image_source = fs::path(__FILE__).parent_path() / "fixtures/two-frame.gif";
    std::ifstream gif_file(image_source, std::ios::binary);
    REQUIRE(gif_file.is_open());
    const std::string gif_bytes((std::istreambuf_iterator<char>(gif_file)),
                                std::istreambuf_iterator<char>());
    auto with_image = call(core, "cards.add",
                           {{"profile_id", profile_id},
                            {"group_id", group_id},
                            {"term", "banana"},
                            {"meaning_zh", "香蕉"},
                            {"image_source_path", image_source.string()}});
    REQUIRE(with_image.ok);
    const std::string image_card_id = with_image.value["id"].get<std::string>();
    const std::string image_relative = with_image.value["image_path"].get<std::string>();
    CHECK(fs::path(image_relative).extension() == ".gif");

    // Make the new card due without waiting for the learning steps.
    auto info = call(core, "app.info", json::object());
    REQUIRE(info.ok);
    const fs::path db_path = fs::path(info.value["data_root"].get<std::string>()) /
                             "data" / info.value["generation"].get<std::string>() /
                             "wordsprout.db";
    {
        auto db = ws::Database::open(db_path.string());
        REQUIRE(db.has_value());
        REQUIRE(db->exec("UPDATE learning_states SET state = 'review', due_at = 1000, "
                         "interval_seconds = 86400, reps = 1, "
                         "scheduler_version = 'sprout-srs-1', "
                         "updated_at = 1700000000000 WHERE card_id IN ('" +
                         card_id + "','" + image_card_id + "')")
                    .has_value());
    }

    const std::string pairing_id = ws::new_uuid_v7();
    std::string captured_token;
    std::string captured_device_id;
    ws::SyncServer fake_tv;
    REQUIRE(fake_tv
                .start(0, [&](const ws::SyncHttpRequest& request) {
                    json request_body = json::parse(request.body, nullptr, false);
                    if (request.path != "/v1/pair" || request_body.is_discarded()) {
                        return ws::SyncHttpResponse{404, "application/json",
                                                    R"({"ok":false,"error":"not_found"})", {}};
                    }
                    captured_token = request_body.value("device_token", std::string());
                    captured_device_id = request_body.value("device_id", std::string());
                    if (request_body.value("code", std::string()) != "123456") {
                        return ws::SyncHttpResponse{
                            403, "application/json",
                            R"({"ok":false,"error":"bad_code","message":"配对码不正确"})", {}};
                    }
                    return ws::SyncHttpResponse{
                        200, "application/json",
                        json{{"ok", true},
                             {"device_id", captured_device_id},
                             {"device_name", "客厅电视"}}
                            .dump(),
                        {}};
                })
                .has_value());

    const int desktop_port = free_port();
    auto configured = call(core, "sync.configure",
                           {{"enabled", true},
                            {"port", desktop_port},
                            {"profile_id", profile_id},
                            {"group_id", group_id}});
    REQUIRE(configured.ok);
    CHECK(configured.value["running"] == true);
    CHECK(configured.value["port"] == desktop_port);

    auto pairing_id_value = pairing_id;
    std::thread announcer([&] { announce_tv(pairing_id_value, fake_tv.port(),
                                            wall_now() + 120000, 2200); });
    auto discovered = call(core, "sync.discover", json::object());
    announcer.join();
    REQUIRE(discovered.ok);
    REQUIRE(discovered.value.size() >= 1);

    auto wrong = call(core, "sync.pair", {{"pairing_id", pairing_id}, {"code", "000000"}});
    CHECK_FALSE(wrong.ok);
    if (!wrong.ok) ws_error_free(&wrong.error);

    auto paired = call(core, "sync.pair", {{"pairing_id", pairing_id}, {"code", "123456"}});
    REQUIRE(paired.ok);
    CHECK_FALSE(captured_token.empty());
    CHECK(paired.value["device"]["name"] == "客厅电视");
    // The TV stores the device id the desktop sent; the registered row must
    // use the same id (sync-protocol 44).
    CHECK(paired.value["device"]["id"] == captured_device_id);

    // The session endpoint only exposes shared profile/group fields.
    auto session = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/session", {}, "Bearer " + captured_token);
    REQUIRE(session.has_value());
    REQUIRE(session->status == 200);
    auto session_json = json::parse(session->body);
    CHECK(session_json["profile"]["name"] == "小满");
    CHECK_FALSE(session_json["profile"].contains("settings"));
    CHECK(session_json["group"]["name"] == "英语单词");
    CHECK(session_json["due_count"] == 2);

    // Random picture practice draws only cards with a picture and a sound and
    // never creates a lease (12.6).
    const fs::path audio_source = dir.path() / "song.m4a";
    {
        std::ofstream out(audio_source, std::ios::binary);
        out << tiny_m4a();
    }
    auto practice_card = call(core, "cards.add",
                              {{"profile_id", profile_id},
                               {"group_id", group_id},
                               {"term", "song"},
                               {"meaning_zh", "歌曲"},
                               {"image_emoji", "🎵"},
                               {"audio_source_path", audio_source.string()}});
    REQUIRE(practice_card.ok);
    auto practice = ws::SyncServer::post_json(
        "127.0.0.1", desktop_port, "/v1/practice", R"({"count":5})",
        "Bearer " + captured_token);
    REQUIRE(practice.has_value());
    REQUIRE(practice->status == 200);
    auto practice_json = json::parse(practice->body);
    REQUIRE(practice_json["cards"].size() == 1);
    CHECK(practice_json["cards"][0]["term"] == "song");
    CHECK_FALSE(practice_json["cards"][0]["audio"].is_null());
    CHECK(practice_json.contains("practice_id"));

    auto updated = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/session", {}, "Bearer " + captured_token);
    REQUIRE(updated.has_value());
    const auto counts = json::parse(updated->body);
    CHECK(counts["study_stats_v1"] == true);
    CHECK(counts["due_count"] == 3);
    CHECK(counts["available_new_count"] == 1);

    // Wrong token is rejected before any data is returned.
    auto unauthorized = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/session", {}, "Bearer wrong");
    REQUIRE(unauthorized.has_value());
    CHECK(unauthorized->status == 401);

    auto lease = ws::SyncServer::post_json(
        "127.0.0.1", desktop_port, "/v1/lease", R"({"force":false})",
        "Bearer " + captured_token);
    REQUIRE(lease.has_value());
    REQUIRE(lease->status == 200);
    auto lease_json = json::parse(lease->body);
    REQUIRE(lease_json["batch"]["cards"].size() == 3);
    CHECK(lease_json["batch"]["due_count"] == 2);
    CHECK(lease_json["batch"]["new_count"] == 1);
    CHECK(lease_json["batch"]["cards"][2]["term"] == "song");
    CHECK(lease_json["batch"]["cards"][2]["state"] == "new");
    CHECK(lease_json["batch"]["cards"][2]["due_at"].is_null());
    json batch_card;
    json gif_card;
    for (const auto& candidate : lease_json["batch"]["cards"]) {
        if (candidate["term"] == "penguin") batch_card = candidate;
        if (candidate["term"] == "banana") gif_card = candidate;
    }
    REQUIRE(gif_card["image"].is_object());
    CHECK(gif_card["image"]["mime"] == "image/gif");
    CHECK(gif_card["image"]["bytes"] == gif_bytes.size());
    auto gif_download = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, gif_card["image"]["url"].get<std::string>(), {},
        "Bearer " + captured_token);
    REQUIRE(gif_download.has_value());
    REQUIRE(gif_download->status == 200);
    CHECK(gif_download->body == gif_bytes);
    REQUIRE_FALSE(batch_card.is_null());
    CHECK_FALSE(batch_card.contains("note"));
    CHECK_FALSE(batch_card.contains("source"));
    CHECK(batch_card["term"] == "penguin");

    const auto grade = [](const json& card) {
        return json{{"event_id", ws::new_uuid_v7()},
                    {"card_id", card["card_id"]},
                    {"item_id", card["item_id"]},
                    {"prompt", card["prompt"]},
                    {"prompt_version", card["prompt_version"]},
                    {"state_version", card["state_version"]},
                    {"scheduler_version", card["scheduler_version"]},
                    {"rating", "good"},
                    {"reviewed_at", wall_now()},
                    {"elapsed_ms", 3000}, {"recall_ms", 8000}, {"answer_ms", 2000}};
    };
    const json review_body{
        {"lease_id", lease_json["lease"]["id"]},
        {"events", json::array({grade(batch_card), grade(lease_json["batch"]["cards"][2])})}};
    auto review = ws::SyncServer::post_json("127.0.0.1", desktop_port, "/v1/reviews",
                                            review_body.dump(),
                                            "Bearer " + captured_token);
    REQUIRE(review.has_value());
    REQUIRE(review->status == 200);
    auto review_json = json::parse(review->body);
    REQUIRE(review_json["results"].size() == 2);
    CHECK(review_json["results"][0]["status"] == "applied");
    CHECK(review_json["results"][1]["status"] == "applied");
    CHECK(review_json["results"][1]["state"] == "learning");
    auto home = call(core, "study.home", {{"profile_id", profile_id}, {"group_id", group_id}});
    REQUIRE(home.ok);
    CHECK(home.value["due_count"] == 1);
    CHECK(home.value["available_new_count"] == 0);

    auto tv_report = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/study-stats", {}, "Bearer " + captured_token);
    REQUIRE(tv_report);
    REQUIRE(tv_report->status == 200);
    const auto shared = json::parse(tv_report->body);
    CHECK(shared["group_id"] == group_id);
    const auto today = shared["today"].get<std::string>();
    CHECK(shared["days"][today]["total"].get<int>() >= 2);
    CHECK(shared["days"][today].size() == 2);
    CHECK(tv_report->body.find("penguin") == std::string::npos);
    auto stats = call(core, "study.stats", {{"profile_id", profile_id}, {"group_id", group_id}});
    REQUIRE(stats.ok);
    CHECK(stats.value["days"][today]["recall_ms"] == 16000);
    CHECK(stats.value["days"][today]["answer_ms"] == 4000);
    auto denied = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/study-stats?group_id=other", {}, "Bearer " + captured_token);
    REQUIRE(denied);
    CHECK(denied->status == 400);
    // Desktop cannot start another batch while the TV lease is live, but can
    // force-take-over after confirming with the parent.
    auto blocked = call(core, "study.buildSession",
                        {{"profile_id", profile_id}, {"group_id", group_id}});
    CHECK_FALSE(blocked.ok);
    if (!blocked.ok) {
        CHECK(blocked.error.code == 3);
        ws_error_free(&blocked.error);
    }
    auto taken = call(core, "study.buildSession",
                      {{"profile_id", profile_id}, {"group_id", group_id}, {"force", true}});
    CHECK(taken.ok);

    // Missing media answers with the protocol's `media_missing` code.
    const fs::path media_absolute =
        fs::path(info.value["data_root"].get<std::string>()) / "data" /
        info.value["generation"].get<std::string>() / image_relative;
    std::error_code removed_error;
    fs::remove(media_absolute, removed_error);
    auto missing_media = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/media/" + image_card_id + "/image", {},
        "Bearer " + captured_token);
    REQUIRE(missing_media.has_value());
    CHECK(missing_media->status == 404);
    CHECK(json::parse(missing_media->body)["error"] == "media_missing");

    // Archiving the shared group answers `not_configured` on both endpoints.
    auto archived_group = call(core, "groups.archive",
                               {{"profile_id", profile_id}, {"group_id", group_id}});
    REQUIRE(archived_group.ok);
    auto no_session = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/session", {}, "Bearer " + captured_token);
    REQUIRE(no_session.has_value());
    CHECK(no_session->status == 409);
    CHECK(json::parse(no_session->body)["error"] == "not_configured");
    auto no_lease = ws::SyncServer::post_json(
        "127.0.0.1", desktop_port, "/v1/lease", R"({"force":false})",
        "Bearer " + captured_token);
    REQUIRE(no_lease.has_value());
    CHECK(no_lease->status == 409);
    CHECK(json::parse(no_lease->body)["error"] == "not_configured");

    // Revoked devices lose access immediately.
    auto status = call(core, "sync.status", json::object());
    REQUIRE(status.ok);
    REQUIRE(status.value["devices"].size() == 1);
    auto revoked = call(core, "sync.revokeDevice",
                        {{"device_id", status.value["devices"][0]["id"]}});
    REQUIRE(revoked.ok);
    auto after_revoke = ws::SyncServer::request_json(
        "GET", "127.0.0.1", desktop_port, "/v1/session", {}, "Bearer " + captured_token);
    REQUIRE(after_revoke.has_value());
    CHECK(after_revoke->status == 401);

    fake_tv.stop();
    ws_core_close(core);
}
