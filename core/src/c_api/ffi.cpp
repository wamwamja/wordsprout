#include "wordsprout/c_api/wordsprout.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <new>
#include <mutex>
#include <random>
#include <string>
#include <utility>
#include <vector>

#include "nlohmann/json.hpp"
#include "wordsprout/app/core.h"
#include "wordsprout/common/strings.h"
#include "wordsprout/common/time.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/domain/illustration.h"
#include "wordsprout/domain/settings_json.h"
#include "wordsprout/domain/sync.h"
#include "wordsprout/infra/crypto.h"
#include "wordsprout/infra/host_announcer.h"
#include "wordsprout/infra/sync_server.h"

struct WsCore {
    std::unique_ptr<ws::Core> core;
    std::mutex mutex;
    std::unique_ptr<ws::SyncServer> server;
    std::unique_ptr<ws::HostAnnouncer> announcer;
    /// User paused sharing from the home toggle; settings stay enabled so the
    /// icon remains visible and can resume without reconfiguring.
    bool sync_paused = false;
    std::map<std::string, ws::SyncDiscoveredTv> discovered;
    ws::Timestamp discovered_at = 0;
    std::string sync_error;
};

namespace {

using json = nlohmann::json;
using JsonResult = ws::Result<json>;

char* duplicate_string(const std::string& value) {
    char* out = static_cast<char*>(std::malloc(value.size() + 1));
    if (out == nullptr) {
        return nullptr;
    }
    std::memcpy(out, value.data(), value.size());
    out[value.size()] = '\0';
    return out;
}

void clear_error(WsError* error) {
    if (error == nullptr) {
        return;
    }
    error->code = 0;
    error->message = nullptr;
    error->detail = nullptr;
}

void set_error(WsError* error, ws::ErrorCode code, const std::string& message,
               const std::string& detail = {}) {
    if (error == nullptr) {
        return;
    }
    error->code = static_cast<int>(code);
    error->message = duplicate_string(message);
    error->detail = duplicate_string(detail);
}

void set_error(WsError* error, const ws::Error& value) {
    set_error(error, value.code, value.message, value.detail);
}

JsonResult ok(json value) { return JsonResult::ok(std::move(value)); }

json settings_json(const ws::ProfileSettings& settings) {
    json value;
    value["direction"] = ws::to_string(settings.direction);
    value["new_per_day"] = settings.new_per_day;
    value["session_chunk"] = settings.session_chunk;
    value["auto_play_audio"] = settings.auto_play_audio;
    value["extra_grades"] = settings.extra_grades;
    value["max_interval_days"] = settings.max_interval_days;
    value["reduce_motion"] = settings.reduce_motion;
    value["system_tts"] = settings.system_tts;
    return value;
}

json optional_string(const std::optional<std::string>& value) {
    return value ? json(*value) : json(nullptr);
}

std::optional<std::int64_t> duration_ms(const json& value, const char* name) {
    const auto it = value.find(name);
    if (it == value.end() || !it->is_number_integer()) return std::nullopt;
    const auto duration = it->get<std::int64_t>();
    // Ignore malformed or implausible telemetry without losing the rating.
    if (duration < 0 || duration > 7 * ws::kDayMs) return std::nullopt;
    return duration;
}

json optional_int(const std::optional<ws::Timestamp>& value) {
    return value ? json(*value) : json(nullptr);
}

json profile_json(const ws::Profile& profile) {
    json value;
    value["id"] = profile.id;
    value["name"] = profile.name;
    value["avatar"] = profile.avatar;
    value["mode"] = ws::to_string(profile.mode);
    value["active_group_id"] = optional_string(profile.active_group_id);
    value["settings"] = settings_json(profile.settings);
    value["created_at"] = profile.created_at;
    value["updated_at"] = profile.updated_at;
    value["archived_at"] = optional_int(profile.archived_at);
    return value;
}

json group_json(const ws::Group& group) {
    json value;
    value["id"] = group.id;
    value["profile_id"] = group.profile_id;
    value["name"] = group.name;
    value["learning_type"] = ws::to_string(group.learning_type);
    value["created_at"] = group.created_at;
    value["updated_at"] = group.updated_at;
    value["archived_at"] = optional_int(group.archived_at);
    return value;
}

json state_json(const ws::StudyState& state) {
    json value;
    value["state"] = ws::to_string(state.state);
    value["due_at"] = optional_int(state.due_at);
    value["paused_at"] = optional_int(state.paused_at);
    value["interval_seconds"] = state.interval_seconds;
    value["ease"] = state.ease;
    value["step"] = state.step;
    value["reps"] = state.reps;
    value["lapses"] = state.lapses;
    value["last_reviewed_at"] = optional_int(state.last_reviewed_at);
    value["scheduler_version"] = state.scheduler_version;
    value["updated_at"] = state.updated_at;
    return value;
}

json card_json(const ws::Core& core, const ws::CardView& view) {
    json value;
    value["id"] = view.card.id;
    value["profile_id"] = view.card.profile_id;
    value["group_id"] = view.card.group_id;
    value["term"] = view.card.term;
    value["reading"] = view.card.reading;
    value["meaning_zh"] = view.card.meaning_zh;
    value["image_path"] = optional_string(view.card.image_path);
    value["image_emoji"] = optional_string(view.card.image_emoji);
    value["audio_path"] = optional_string(view.card.audio_path);
    value["example"] = view.card.example;
    value["source"] = view.card.source;
    value["note"] = view.card.note;
    value["created_at"] = view.card.created_at;
    value["updated_at"] = view.card.updated_at;
    value["archived_at"] = optional_int(view.card.archived_at);
    value["image_absolute_path"] =
        view.card.image_path ? json(core.media_absolute_path(*view.card.image_path))
                             : json(nullptr);
    value["audio_absolute_path"] =
        view.card.audio_path ? json(core.media_absolute_path(*view.card.audio_path))
                             : json(nullptr);
    value["image_thumb_absolute_path"] =
        view.image_thumb_path ? json(core.media_absolute_path(*view.image_thumb_path))
                              : json(nullptr);
    value["image_missing"] = view.image_missing;
    value["audio_missing"] = view.audio_missing;
    value["usable"] = view.usable;
    value["prompt"] = ws::to_string(view.prompt);
    value["stage"] = ws::to_string(view.stage);
    value["paused"] = view.paused;
    value["needs_care"] = view.needs_care;
    value["state"] = state_json(view.state);
    return value;
}

json log_json(const ws::ReviewLog& log) {
    json value;
    value["id"] = log.id;
    value["session_id"] = log.session_id;
    value["session_item_id"] = log.session_item_id;
    value["card_id"] = log.card_id;
    value["profile_id"] = log.profile_id;
    value["group_id"] = log.group_id;
    value["reviewed_at"] = log.reviewed_at;
    value["local_date"] = log.local_date;
    value["rating"] = ws::to_string(log.rating);
    value["prompt_kind"] = ws::to_string(log.prompt_kind);
    value["due_after"] = log.due_after;
    value["state_before"] = ws::to_string(log.state_before);
    value["state_after"] = ws::to_string(log.state_after);
    value["interval_before"] = log.interval_before;
    value["interval_after"] = log.interval_after;
    value["ease_before"] = log.ease_before;
    value["ease_after"] = log.ease_after;
    value["elapsed_ms"] = optional_int(log.elapsed_ms);
    value["recall_ms"] = optional_int(log.recall_ms);
    value["answer_ms"] = optional_int(log.answer_ms);
    value["scheduler_version"] = log.scheduler_version;
    value["applied"] = log.applied;
    value["source"] = log.source;
    value["device_id"] = log.device_id ? json(*log.device_id) : json(nullptr);
    value["reverted_at"] = optional_int(log.reverted_at);
    return value;
}

json inbox_draft_json(ws::Core& core, const ws::InboxDraft& draft) {
    json value;
    value["id"] = draft.id;
    value["profile_id"] = draft.profile_id;
    value["group_id"] = draft.group_id ? json(*draft.group_id) : json(nullptr);
    value["term"] = draft.term;
    value["reading"] = draft.reading;
    value["meaning_zh"] = draft.meaning_zh;
    value["image_emoji"] = draft.image_emoji ? json(*draft.image_emoji) : json(nullptr);
    value["example"] = draft.example;
    value["source"] = draft.source;
    value["note"] = draft.note;
    value["image_absolute_path"] =
        draft.image_path ? json(core.media_absolute_path(*draft.image_path)) : json(nullptr);
    value["audio_absolute_path"] =
        draft.audio_path ? json(core.media_absolute_path(*draft.audio_path)) : json(nullptr);
    value["image_missing"] =
        draft.image_path ? !core.media_exists(*draft.image_path) : false;
    value["audio_missing"] =
        draft.audio_path ? !core.media_exists(*draft.audio_path) : false;
    value["created_at"] = draft.created_at;
    value["updated_at"] = draft.updated_at;
    return value;
}

json session_item_json(const ws::Core& core, const ws::SessionItem& item) {
    json value;
    value["item_id"] = item.item_id;
    value["card_id"] = item.card_id;
    value["prompt"] = ws::to_string(item.prompt);
    value["card"] = card_json(core, item.card);
    return value;
}

json preflight_json(const ws::BackupPreflight& preflight) {
    json value;
    value["valid"] = preflight.valid;
    value["source"] = preflight.source;
    value["created_at"] = preflight.created_at;
    value["schema_version"] = preflight.schema_version;
    value["profile_count"] = preflight.profile_count;
    value["card_count"] = preflight.card_count;
    value["media_count"] = preflight.media_count;
    value["profile_names"] = preflight.profile_names;
    value["missing_media"] = preflight.missing_media;
    value["missing_cards"] = preflight.missing_cards;
    value["warnings"] = preflight.warnings;
    return value;
}

ws::Timestamp wall_clock_now() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

std::string random_hex(int bytes) {
    std::random_device device;
    static constexpr char kHex[] = "0123456789abcdef";
    std::string out;
    out.reserve(static_cast<std::size_t>(bytes) * 2);
    for (int i = 0; i < bytes; ++i) {
        const unsigned char value = static_cast<unsigned char>(device() & 0xFFU);
        out.push_back(kHex[value >> 4]);
        out.push_back(kHex[value & 0xFU]);
    }
    return out;
}

std::vector<std::string> split_lines(const std::string& text) {
    std::vector<std::string> lines;
    std::string current;
    for (char c : text) {
        if (c == '\r') continue;
        if (c == '\n') {
            const std::string trimmed = ws::trim(current);
            if (!trimmed.empty()) lines.push_back(trimmed);
            current.clear();
        } else {
            current.push_back(c);
        }
    }
    const std::string trimmed = ws::trim(current);
    if (!trimmed.empty()) lines.push_back(trimmed);
    return lines;
}

json sync_lease_json(const std::optional<ws::SyncLease>& lease) {
    if (!lease || lease->id.empty()) return nullptr;
    return json{{"id", lease->id},
                {"device_id", lease->device_id},
                {"expires_at", lease->expires_at},
                {"created_at", lease->created_at},
                {"card_count", lease->card_count}};
}

json sync_device_json(const ws::SyncDevice& device) {
    return json{{"id", device.id},
                {"name", device.name},
                {"paired_at", device.paired_at},
                {"last_seen_at", device.last_seen_at},
                {"revoked_at", device.revoked_at ? json(*device.revoked_at) : json(nullptr)}};
}

json shared_profile_json(const ws::Profile& profile) {
    return json{{"id", profile.id},
                {"name", profile.name},
                {"avatar", profile.avatar},
                {"mode", ws::to_string(profile.mode)}};
}

json shared_group_json(const ws::Group& group) {
    return json{{"id", group.id}, {"name", group.name}};
}

json sync_media_json(const ws::SyncBatchCard& card, const std::string& kind) {
    const bool is_image = kind == "image";
    const auto& path = is_image ? card.image_relative_path : card.audio_relative_path;
    if (!path) return nullptr;
    return json{{"url", "/v1/media/" + card.card_id + "/" + kind},
                {"sha256", is_image ? card.image_sha256 : card.audio_sha256},
                {"mime", is_image ? card.image_mime : card.audio_mime},
                {"bytes", is_image ? card.image_bytes : card.audio_bytes}};
}

json sync_speech_json(const ws::SyncBatchCard& card) {
    if (card.speech_sha256.empty()) return nullptr;
    return json{{"url", "/v1/media/" + card.card_id + "/speech"},
                {"sha256", card.speech_sha256},
                {"mime", card.speech_mime},
                {"bytes", card.speech_bytes}};
}

json sync_batch_card_json(const ws::SyncBatchCard& card) {
    return json{{"item_id", card.item_id},
                {"card_id", card.card_id},
                {"term", card.term},
                {"reading", card.reading},
                {"meaning_zh", card.meaning_zh},
                {"image_emoji", card.image_emoji.empty() ? json(nullptr) : json(card.image_emoji)},
                {"prompt", ws::to_string(card.prompt)},
                {"prompt_version", card.prompt_version},
                {"state_version", card.state_version},
                {"scheduler_version", card.scheduler_version},
                {"state", ws::to_string(card.state)},
                {"due_at", card.due_at ? json(*card.due_at) : json(nullptr)},
                {"image", sync_media_json(card, "image")},
                {"audio", sync_media_json(card, "audio")},
                {"speech", sync_speech_json(card)}};
}

json sync_batch_json(const ws::SyncBatch& batch) {
    json cards = json::array();
    for (const auto& card : batch.cards) {
        cards.push_back(sync_batch_card_json(card));
    }
    return json{{"batch_id", batch.batch_id},
                {"due_count", batch.due_count},
                {"new_count", batch.new_count},
                {"cards", std::move(cards)}};
}

json sync_session_json(ws::Core& core, const ws::SyncSessionInfo& info) {
    return json{{"ok", true},
                {"desktop_name", core.device_name()},
                {"server_time", wall_clock_now()},
                {"study_stats_v1", true},
                {"profile", shared_profile_json(info.profile)},
                {"group", shared_group_json(info.group)},
                // v1 TVs use due_count alone to enable Start and Another batch.
                {"due_count", info.due_count + info.available_new_count},
                {"available_new_count", info.available_new_count},
                {"total_count", info.total_count},
                {"garden", json{{"total_count", info.garden.total_count},
                                {"sprouting_count", info.garden.sprouting_count},
                                {"blooming_count", info.garden.blooming_count}}},
                {"active_lease", sync_lease_json(info.active_lease)}};
}

json settings_json(const ws::SyncSettings& settings) {
    return json{{"enabled", settings.enabled},
                {"port", settings.port},
                {"profile_id", settings.profile_id ? json(*settings.profile_id) : json(nullptr)},
                {"group_id", settings.group_id ? json(*settings.group_id) : json(nullptr)}};
}

json sync_admin_json(WsCore& handle) {
    auto status = handle.core->sync_admin_status();
    if (!status) return json::object();
    const auto& value = *status;
    json devices = json::array();
    for (const auto& device : value.devices) {
        devices.push_back(sync_device_json(device));
    }
    const auto hosts = ws::SyncServer::local_ipv4_addresses();
    json host_list = json::array();
    for (const auto& host : hosts) host_list.push_back(host);
    json result;
    result["settings"] = settings_json(value.settings);
    result["enabled"] = value.settings.enabled;
    result["port"] = handle.server && handle.server->running() ? handle.server->port()
                                                               : value.settings.port;
    result["running"] = handle.server && handle.server->running();
    result["paused"] = handle.sync_paused;
    result["hosts"] = std::move(host_list);
    result["host"] = hosts.empty() ? "" : hosts.front();
    result["profile_id"] = value.settings.profile_id ? json(*value.settings.profile_id)
                                                     : json(nullptr);
    result["group_id"] = value.settings.group_id ? json(*value.settings.group_id)
                                                 : json(nullptr);
    result["device_id"] = handle.core->device_id();
    result["device_name"] = handle.core->device_name();
    result["profile_name"] = value.profile_name;
    result["group_name"] = value.group_name;
    result["devices"] = std::move(devices);
    result["active_lease"] = sync_lease_json(value.active_lease);
    result["batch_card_count"] = value.batch_card_count;
    result["error"] = handle.sync_error;
    return result;
}

json dictionary_lookup_json(const ws::DictionaryLookup& lookup) {
    json entries = json::array();
    for (const auto& entry : lookup.entries) {
        entries.push_back(json{{"word", entry.word},
                               {"phonetic", entry.phonetic},
                               {"translation", entry.translation},
                               {"meanings", split_lines(entry.translation)},
                               {"definition", entry.definition}});
    }
    return json{{"available", lookup.available},
                {"path", lookup.path},
                {"reason", lookup.reason},
                {"query", lookup.query},
                {"direction", lookup.direction},
                {"entries", std::move(entries)}};
}

json error_body(const std::string& code, const std::string& message) {
    return json{{"ok", false}, {"error", code}, {"message", message}};
}

int http_status(ws::ErrorCode code) {
    switch (code) {
        case ws::ErrorCode::kInvalidArgument:
        case ws::ErrorCode::kUnsupported:
            return 400;
        case ws::ErrorCode::kNotFound:
            return 404;
        case ws::ErrorCode::kConflict:
        case ws::ErrorCode::kDuplicate:
        case ws::ErrorCode::kArchived:
        case ws::ErrorCode::kPaused:
        case ws::ErrorCode::kNotDue:
        case ws::ErrorCode::kInvalidState:
        case ws::ErrorCode::kLimitExceeded:
            return 409;
        case ws::ErrorCode::kInstanceLocked:
            return 503;
        default:
            return 500;
    }
}

ws::SyncHttpResponse json_response(int status, json body) {
    ws::SyncHttpResponse response;
    response.status = status;
    response.body = body.dump();
    return response;
}

/// The shared target can disappear while a TV still holds a valid pairing:
/// sharing was cleared, or the profile/group was archived or deleted.
bool is_shared_target_unavailable(ws::ErrorCode code) {
    return code == ws::ErrorCode::kInvalidState || code == ws::ErrorCode::kArchived ||
           code == ws::ErrorCode::kNotFound;
}

ws::SyncHttpResponse core_error(const ws::Error& error) {
    return json_response(http_status(error.code), error_body("error", error.message));
}

std::optional<std::string> optional_id(const json& request, const char* key) {
    if (!request.contains(key) || request[key].is_null()) {
        return std::nullopt;
    }
    if (!request[key].is_string()) {
        return std::nullopt;
    }
    return request[key].get<std::string>();
}

ws::CardDraft parse_draft(const json& request) {
    ws::CardDraft draft;
    draft.group_id = request.value("group_id", std::string());
    draft.term = request.value("term", std::string());
    draft.reading = request.value("reading", std::string());
    draft.meaning_zh = request.value("meaning_zh", std::string());
    draft.image_emoji = request.value("image_emoji", std::string());
    draft.image_source_path = optional_id(request, "image_source_path");
    draft.image_thumb_source_path = optional_id(request, "image_thumb_source_path");
    draft.audio_source_path = optional_id(request, "audio_source_path");
    draft.keep_existing_image = request.value("keep_existing_image", false);
    draft.keep_existing_audio = request.value("keep_existing_audio", false);
    draft.example = request.value("example", std::string());
    draft.source = request.value("source", std::string());
    draft.note = request.value("note", std::string());
    return draft;
}

ws::InboxDraftInput parse_inbox_draft(const json& request) {
    ws::InboxDraftInput draft;
    draft.draft_id = request.value("draft_id", std::string());
    draft.group_id = optional_id(request, "group_id");
    draft.term = request.value("term", std::string());
    draft.reading = request.value("reading", std::string());
    draft.meaning_zh = request.value("meaning_zh", std::string());
    draft.image_emoji = request.value("image_emoji", std::string());
    draft.image_source_path = optional_id(request, "image_source_path");
    draft.audio_source_path = optional_id(request, "audio_source_path");
    draft.keep_existing_image = request.value("keep_existing_image", false);
    draft.keep_existing_audio = request.value("keep_existing_audio", false);
    draft.example = request.value("example", std::string());
    draft.source = request.value("source", std::string());
    draft.note = request.value("note", std::string());
    return draft;
}

ws::CardQuery parse_query(const json& request) {
    ws::CardQuery query;
    query.search = request.value("search", std::string());
    query.needs_care_only = request.value("needs_care", false);
    query.include_archived = request.value("include_archived", false);
    query.archived_only = request.value("archived_only", false);
    query.paused_only = request.value("paused_only", false);
    query.sort = request.value("sort", std::string("recent"));
    query.limit = request.value("limit", 100);
    query.offset = request.value("offset", 0);
    if (request.contains("letter") && request["letter"].is_string()) {
        const std::string raw = ws::trim(request["letter"].get<std::string>());
        if (raw.size() == 1 && raw[0] >= 'a' && raw[0] <= 'z') {
            query.letter = std::string(1, static_cast<char>(raw[0] - 'a' + 'A'));
        } else if (raw == "#") {
            query.letter = raw;
        } else if (raw.size() == 1 && raw[0] >= 'A' && raw[0] <= 'Z') {
            query.letter = raw;
        }
    }
    if (request.contains("stage") && request["stage"].is_string()) {
        const std::string stage = request["stage"].get<std::string>();
        if (stage == "seed") {
            query.stage = ws::Stage::kSeed;
        } else if (stage == "sprout") {
            query.stage = ws::Stage::kSprout;
        } else if (stage == "leaf") {
            query.stage = ws::Stage::kLeaf;
        } else if (stage == "bloom") {
            query.stage = ws::Stage::kBloom;
        }
    }
    return query;
}

json home_json(const ws::HomeSummary& summary) {
    json value;
    value["due_count"] = summary.due_count;
    value["available_new_count"] = summary.available_new_count;
    value["batch_size"] = summary.batch_size;
    value["total_cards"] = summary.total_cards;
    value["estimated_minutes"] = summary.estimated_minutes;
    value["backlogged"] = summary.backlogged;
    value["allowance_exhausted"] = summary.allowance_exhausted;
    value["has_any_cards"] = summary.has_any_cards;
    if (!summary.has_any_cards) {
        value["state"] = "empty";
    } else if (summary.due_count > 0) {
        value["state"] = "due";
    } else if (summary.available_new_count > 0) {
        value["state"] = "new";
    } else if (summary.allowance_exhausted) {
        value["state"] = "quota_done";
    } else {
        value["state"] = "done";
    }
    return value;
}

JsonResult dispatch(ws::Core& core, const std::string& method, const json& request);

JsonResult dispatch_list(ws::Core& core, const std::string& method, const json& request) {
    if (method == "profiles.list") {
        auto profiles = core.profiles();
        if (!profiles) return JsonResult::fail(profiles.error());
        json list = json::array();
        for (const auto& summary : *profiles) {
            json item;
            item["profile"] = profile_json(summary.profile);
            item["group_count"] = summary.group_count;
            item["card_count"] = summary.card_count;
            list.push_back(std::move(item));
        }
        return ok(std::move(list));
    }
    if (method == "profiles.get") {
        auto profile = core.profile(request.value("profile_id", std::string()));
        if (!profile) return JsonResult::fail(profile.error());
        return ok(profile_json(*profile));
    }
    if (method == "profiles.create") {
        auto mode = ws::profile_mode_from_string(request.value("mode", std::string("child")));
        if (!mode) return JsonResult::fail(ws::ErrorCode::kInvalidArgument, "档案模式无效");
        auto profile = core.create_profile(request.value("name", std::string()),
                                           request.value("avatar", std::string("🌱")), *mode);
        if (!profile) return JsonResult::fail(profile.error());
        return ok(profile_json(*profile));
    }
    if (method == "profiles.update") {
        const std::string id = request.value("profile_id", std::string());
        auto existing = core.profile(id);
        if (!existing) return JsonResult::fail(existing.error());
        ws::Profile profile = *existing;
        profile.name = request.value("name", profile.name);
        profile.avatar = request.value("avatar", profile.avatar);
        if (request.contains("mode") && request["mode"].is_string()) {
            auto mode = ws::profile_mode_from_string(request["mode"].get<std::string>());
            if (!mode) return JsonResult::fail(ws::ErrorCode::kInvalidArgument, "档案模式无效");
            profile.mode = *mode;
        }
        if (request.contains("settings")) {
            auto settings = ws::settings_from_json(request["settings"].dump());
            if (!settings) return JsonResult::fail(settings.error());
            profile.settings = *settings;
        }
        if (request.contains("active_group_id")) {
            profile.active_group_id = optional_id(request, "active_group_id");
        }
        auto updated = core.update_profile(profile);
        if (!updated) return JsonResult::fail(updated.error());
        return ok(profile_json(*updated));
    }
    if (method == "profiles.setActiveGroup") {
        auto profile = core.set_active_group(request.value("profile_id", std::string()),
                                             optional_id(request, "group_id"));
        if (!profile) return JsonResult::fail(profile.error());
        return ok(profile_json(*profile));
    }
    if (method == "profiles.delete") {
        auto status = core.delete_profile(request.value("profile_id", std::string()),
                                          request.value("confirm_name", std::string()));
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"deleted", true}});
    }
    if (method == "groups.list") {
        auto groups = core.groups(request.value("profile_id", std::string()),
                                  request.value("include_archived", false));
        if (!groups) return JsonResult::fail(groups.error());
        json list = json::array();
        for (const auto& summary : *groups) {
            json item;
            item["group"] = group_json(summary.group);
            item["card_count"] = summary.card_count;
            item["due_count"] = summary.due_count;
            list.push_back(std::move(item));
        }
        return ok(std::move(list));
    }
    if (method == "groups.get") {
        auto group = core.group(request.value("profile_id", std::string()),
                                request.value("group_id", std::string()),
                                request.value("include_archived", true));
        if (!group) return JsonResult::fail(group.error());
        return ok(group_json(*group));
    }
    if (method == "groups.create") {
        auto group = core.create_group(request.value("profile_id", std::string()),
                                       request.value("name", std::string()));
        if (!group) return JsonResult::fail(group.error());
        return ok(group_json(*group));
    }
    if (method == "groups.rename") {
        auto group = core.rename_group(request.value("profile_id", std::string()),
                                       request.value("group_id", std::string()),
                                       request.value("name", std::string()));
        if (!group) return JsonResult::fail(group.error());
        return ok(group_json(*group));
    }
    if (method == "groups.archive" || method == "groups.restore" ||
        method == "groups.delete") {
        const std::string profile_id = request.value("profile_id", std::string());
        const std::string group_id = request.value("group_id", std::string());
        ws::Status status = ws::Status::ok();
        if (method == "groups.archive") {
            status = core.archive_group(profile_id, group_id);
        } else if (method == "groups.restore") {
            status = core.restore_group(profile_id, group_id);
        } else {
            status = core.delete_group(profile_id, group_id);
        }
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}});
    }
    if (method == "cards.list") {
        auto cards = core.cards(request.value("profile_id", std::string()),
                                optional_id(request, "group_id"), parse_query(request));
        if (!cards) return JsonResult::fail(cards.error());
        json list = json::array();
        for (const auto& view : *cards) {
            list.push_back(card_json(core, view));
        }
        return ok(std::move(list));
    }
    if (method == "cards.get") {
        auto view = core.card(request.value("profile_id", std::string()),
                              request.value("card_id", std::string()),
                              request.value("include_archived", true));
        if (!view) return JsonResult::fail(view.error());
        return ok(card_json(core, *view));
    }
    if (method == "cards.add") {
        auto view = core.add_card(request.value("profile_id", std::string()), parse_draft(request));
        if (!view) return JsonResult::fail(view.error());
        return ok(card_json(core, *view));
    }
    if (method == "cards.update") {
        auto view = core.update_card(request.value("profile_id", std::string()),
                                     request.value("card_id", std::string()),
                                     parse_draft(request));
        if (!view) return JsonResult::fail(view.error());
        return ok(card_json(core, *view));
    }
    if (method == "cards.archive" || method == "cards.restore" || method == "cards.pause" ||
        method == "cards.resume" || method == "cards.reset" || method == "cards.delete") {
        const std::string profile_id = request.value("profile_id", std::string());
        const std::string card_id = request.value("card_id", std::string());
        ws::Status status = ws::Status::ok();
        if (method == "cards.archive") {
            status = core.archive_card(profile_id, card_id);
        } else if (method == "cards.restore") {
            status = core.restore_card(profile_id, card_id);
        } else if (method == "cards.pause") {
            status = core.pause_card(profile_id, card_id);
        } else if (method == "cards.resume") {
            status = core.resume_card(profile_id, card_id);
        } else if (method == "cards.reset") {
            status = core.reset_card(profile_id, card_id);
        } else {
            status = core.delete_card(profile_id, card_id);
        }
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}});
    }
    if (method == "cards.history") {
        auto logs = core.card_history(request.value("profile_id", std::string()),
                                      request.value("card_id", std::string()),
                                      request.value("limit", 50));
        if (!logs) return JsonResult::fail(logs.error());
        json list = json::array();
        for (const auto& log : *logs) {
            list.push_back(log_json(log));
        }
        return ok(std::move(list));
    }
    if (method == "cards.copy") {
        auto view = core.copy_card(request.value("profile_id", std::string()),
                                   request.value("card_id", std::string()),
                                   request.value("target_profile_id", std::string()),
                                   request.value("target_group_id", std::string()));
        if (!view) return JsonResult::fail(view.error());
        return ok(card_json(core, *view));
    }
    if (method == "inbox.list") {
        auto drafts = core.inbox(request.value("profile_id", std::string()));
        if (!drafts) return JsonResult::fail(drafts.error());
        json list = json::array();
        for (const auto& draft : *drafts) {
            list.push_back(inbox_draft_json(core, draft));
        }
        return ok(std::move(list));
    }
    if (method == "inbox.save") {
        auto draft = core.save_inbox_draft(request.value("profile_id", std::string()),
                                           parse_inbox_draft(request));
        if (!draft) return JsonResult::fail(draft.error());
        return ok(inbox_draft_json(core, *draft));
    }
    if (method == "inbox.delete") {
        auto status = core.delete_inbox_draft(request.value("profile_id", std::string()),
                                              request.value("draft_id", std::string()));
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}});
    }
    if (method == "inbox.convert") {
        auto view = core.convert_inbox_draft(
            request.value("profile_id", std::string()),
            request.value("draft_id", std::string()),
            request.value("group_id", std::string()));
        if (!view) return JsonResult::fail(view.error());
        return ok(card_json(core, *view));
    }
    if (method == "app.wipeLocalData") {
        auto status = core.wipe_local_data(request.value("confirm", std::string()));
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}});
    }
    if (method == "app.setDeviceName") {
        auto status = core.set_device_name(request.value("name", std::string()));
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}, {"device_name", core.device_name()}});
    }
    if (method == "app.clearWarning") {
        core.clear_last_warning();
        return ok(json{{"ok", true}});
    }
    if (method == "app.info") {
        json value;
        value["version"] = core.app_version();
        value["data_root"] = core.paths().root();
        value["generation"] = core.generation();
        value["now"] = core.now();
        value["local_date"] = core.local_date(core.now());
        value["degraded"] = core.degraded();
        if (core.degraded()) {
            // No repositories exist in this state, so only paths and the
            // recovery reason are safe to report.
            value["device_id"] = std::string();
            value["device_name"] = std::string();
            value["last_warning"] = core.recovery_reason();
            value["recovery_reason"] = core.recovery_reason();
        } else {
            value["device_id"] = core.device_id();
            value["device_name"] = core.device_name();
            value["last_warning"] = core.last_warning();
            value["recovery_reason"] = std::string();
        }
        return ok(std::move(value));
    }
    return JsonResult::fail(ws::ErrorCode::kNotFound, "未知接口：" + method);
}

JsonResult dispatch_study(ws::Core& core, const std::string& method, const json& request) {
    if (method == "study.home") {
        auto summary = core.home(request.value("profile_id", std::string()),
                                 request.value("group_id", std::string()));
        if (!summary) return JsonResult::fail(summary.error());
        return ok(home_json(*summary));
    }
    if (method == "study.dictation") {
        int count = request.value("count", 0);
        if (count < 0) {
            return JsonResult::fail(ws::ErrorCode::kInvalidArgument, "抽取张数不能为负数");
        }
        auto plan = core.build_dictation(request.value("profile_id", std::string()),
                                         request.value("group_id", std::string()), count);
        if (!plan) return JsonResult::fail(plan.error());
        json cards = json::array();
        for (const auto& card : plan->cards) {
            cards.push_back(card_json(core, card));
        }
        return ok(json{{"available_count", plan->available_count},
                       {"cards", std::move(cards)}});
    }
    if (method == "study.buildSession") {
        const std::string profile_id = request.value("profile_id", std::string());
        const std::string group_id = request.value("group_id", std::string());
        const bool single = request.contains("card_id") && request["card_id"].is_string() &&
                            !request["card_id"].get<std::string>().empty();
        const bool force = request.value("force", false);
        auto plan = single
                        ? core.build_card_session(profile_id, group_id,
                                                  request["card_id"].get<std::string>(), force)
                        : core.build_session(profile_id, group_id, force);
        if (!plan) return JsonResult::fail(plan.error());
        json value;
        value["session_id"] = plan->session_id;
        value["total_start"] = plan->total_start;
        value["due_count"] = plan->due_count;
        value["new_count"] = plan->new_count;
        value["position"] = plan->position;
        value["current"] = session_item_json(core, plan->current);
        return ok(std::move(value));
    }
    if (method == "study.reveal") {
        auto item = core.reveal(request.value("session_id", std::string()),
                                request.value("item_id", std::string()));
        if (!item) return JsonResult::fail(item.error());
        // Returns the current session item: the card may have changed if a
        // stale item was skipped, and the client needs the new item id.
        return ok(session_item_json(core, *item));
    }
    if (method == "study.stats") {
        return core.study_stats(request.value("profile_id", std::string()),
                                optional_id(request, "group_id"), request.value("summary_only", false));
    }
    if (method == "study.dayRecords") {
        return core.day_records(request.value("profile_id", std::string()),
                                optional_id(request, "group_id"), request.value("date", ""),
                                request.value("offset", 0));
    }
    if (method == "study.submit") {
        auto rating = ws::rating_from_string(request.value("rating", std::string()));
        if (!rating) return JsonResult::fail(ws::ErrorCode::kInvalidArgument, "评分无效");
        std::optional<std::int64_t> elapsed;
        if (request.contains("elapsed_ms") && request["elapsed_ms"].is_number_integer()) {
            elapsed = request["elapsed_ms"].get<std::int64_t>();
        }
        auto outcome = core.submit_review(
            request.value("session_id", std::string()),
            request.value("item_id", std::string()),
            request.value("event_id", std::string()), *rating,
            request.value("explicit_extra", false), elapsed,
            duration_ms(request, "recall_ms"), duration_ms(request, "answer_ms"));
        if (!outcome) return JsonResult::fail(outcome.error());
        json value;
        value["log"] = log_json(outcome->log);
        value["card"] = card_json(core, outcome->card);
        value["duplicate"] = outcome->duplicate;
        value["next"] = outcome->next ? session_item_json(core, *outcome->next) : json(nullptr);
        value["reviewed_count"] = outcome->reviewed_count;
        value["remaining"] = outcome->remaining;
        value["distinct_cards"] = outcome->distinct_cards;
        value["bloomed_cards"] = outcome->bloomed_cards;
        value["completed"] = outcome->completed;
        return ok(std::move(value));
    }
    if (method == "study.abandon") {
        auto status = core.abandon_session(request.value("session_id", std::string()));
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}});
    }
    if (method == "study.undo") {
        auto outcome =
            core.undo_last_review(request.value("session_id", std::string()));
        if (!outcome) return JsonResult::fail(outcome.error());
        json value;
        value["log"] = log_json(outcome->log);
        value["item"] = session_item_json(core, outcome->item);
        value["card"] = card_json(core, outcome->card);
        value["reviewed_count"] = outcome->reviewed_count;
        value["remaining"] = outcome->remaining;
        value["distinct_cards"] = outcome->distinct_cards;
        value["bloomed_cards"] = outcome->bloomed_cards;
        value["completed"] = false;
        return ok(std::move(value));
    }
    if (method == "garden.summary") {
        auto summary = core.garden_summary(request.value("profile_id", std::string()),
                                           optional_id(request, "group_id"));
        if (!summary) return JsonResult::fail(summary.error());
        json value;
        value["total_count"] = summary->total_count;
        value["sprouting_count"] = summary->sprouting_count;
        value["blooming_count"] = summary->blooming_count;
        value["needs_care_count"] = summary->needs_care_count;
        return ok(std::move(value));
    }
    if (method == "garden.browse") {
        auto browse = core.browse_cards(request.value("profile_id", std::string()),
                                        optional_id(request, "group_id"),
                                        parse_query(request));
        if (!browse) return JsonResult::fail(browse.error());
        json cards = json::array();
        for (const auto& view : browse->cards) {
            cards.push_back(card_json(core, view));
        }
        json letters = json::object();
        for (int i = 0; i < 26; ++i) {
            letters[std::string(1, static_cast<char>('A' + i))] =
                browse->letters[static_cast<std::size_t>(i)];
        }
        letters["#"] = browse->letters[26];
        return ok(json{{"cards", std::move(cards)},
                       {"total", browse->total},
                       {"scope_total", browse->scope_total},
                       {"letters", std::move(letters)}});
    }
    if (method == "parent.overview") {
        auto overview = core.parent_overview(request.value("profile_id", std::string()),
                                             optional_id(request, "group_id"));
        if (!overview) return JsonResult::fail(overview.error());
        json value;
        value["total_count"] = overview->total_count;
        value["due_count"] = overview->due_count;
        value["pending_count"] = overview->pending_count;
        value["added_this_week"] = overview->added_this_week;
        value["needs_care_count"] = overview->needs_care_count;
        value["backlog_count"] = overview->backlog_count;
        value["suggested_days"] = overview->suggested_days;
        value["recent"] = json::array();
        for (const auto& view : overview->recent) {
            value["recent"].push_back(card_json(core, view));
        }
        value["needs_care"] = json::array();
        for (const auto& view : overview->needs_care) {
            value["needs_care"].push_back(card_json(core, view));
        }
        return ok(std::move(value));
    }
    return JsonResult::fail(ws::ErrorCode::kNotFound, "未知接口：" + method);
}

JsonResult dispatch_backup(ws::Core& core, const std::string& method, const json& request) {
    if (method == "backup.snapshots") {
        auto snapshots = core.list_snapshots();
        if (!snapshots) return JsonResult::fail(snapshots.error());
        json list = json::array();
        for (const auto& snapshot : *snapshots) {
            list.push_back(json{{"path", snapshot.path},
                                {"created_at", snapshot.created_at},
                                {"bytes", snapshot.bytes}});
        }
        return ok(std::move(list));
    }
    if (method == "backup.createSnapshot") {
        auto snapshot = core.create_snapshot();
        if (!snapshot) return JsonResult::fail(snapshot.error());
        return ok(json{{"path", snapshot->path},
                       {"created_at", snapshot->created_at},
                       {"bytes", snapshot->bytes}});
    }
    if (method == "backup.export") {
        const std::string destination = request.value("destination", std::string());
        auto preflight = core.export_backup(destination);
        if (!preflight) return JsonResult::fail(preflight.error());
        auto value = preflight_json(*preflight);
        value["path"] = destination;
        return ok(std::move(value));
    }
    if (method == "backup.preflight") {
        auto preflight = core.preflight_backup(request.value("zip_path", std::string()));
        if (!preflight) return JsonResult::fail(preflight.error());
        return ok(preflight_json(*preflight));
    }
    if (method == "backup.preflightSnapshot") {
        auto preflight = core.preflight_snapshot(request.value("snapshot_path", std::string()));
        if (!preflight) return JsonResult::fail(preflight.error());
        return ok(preflight_json(*preflight));
    }
    if (method == "backup.restore") {
        auto preflight = core.restore_backup(request.value("zip_path", std::string()));
        if (!preflight) return JsonResult::fail(preflight.error());
        auto value = preflight_json(*preflight);
        value["generation"] = core.generation();
        return ok(std::move(value));
    }
    if (method == "backup.cleanupMedia") {
        auto removed = core.cleanup_orphan_media();
        if (!removed) return JsonResult::fail(removed.error());
        return ok(json{{"removed", *removed}});
    }
    if (method == "backup.restoreSnapshot") {
        auto preflight =
            core.restore_snapshot(request.value("snapshot_path", std::string()));
        if (!preflight) return JsonResult::fail(preflight.error());
        auto value = preflight_json(*preflight);
        value["generation"] = core.generation();
        return ok(std::move(value));
    }
    return JsonResult::fail(ws::ErrorCode::kNotFound, "未知接口：" + method);
}

ws::SyncHttpResponse handle_sync_http(WsCore& handle, const ws::SyncHttpRequest& request) {
    ws::Core& core = *handle.core;

    const std::string auth = request.authorization;
    std::string token;
    if (auth.size() > 7 && ws::starts_with(ws::ascii_lower(auth), "bearer ")) {
        token = ws::trim(auth.substr(7));
    }
    auto device = core.sync_authenticate(token);
    if (!device) {
        return json_response(401, error_body("unauthorized", "配对已失效，请重新配对"));
    }

    if (request.method == "GET" && request.path == "/v1/ping") {
        return json_response(200, json{{"ok", true}, {"server_time", wall_clock_now()}});
    }
    if (request.method == "GET" && request.path == "/v1/study-stats") {
        if (!request.query.empty() || !request.body.empty()) {
            return json_response(400, error_body("bad_request", "仅允许查看当前共享分组"));
        }
        auto stats = core.sync_study_stats();
        if (!stats) {
            if (is_shared_target_unavailable(stats.error().code)) {
                return json_response(409, error_body("not_configured", stats.error().message));
            }
            return core_error(stats.error());
        }
        return json_response(200, *stats);
    }
    if (request.method == "GET" && request.path == "/v1/session") {
        auto info = core.sync_session_info();
        if (!info) {
            if (is_shared_target_unavailable(info.error().code)) {
                return json_response(
                    409, error_body("not_configured", info.error().message));
            }
            return core_error(info.error());
        }
        return json_response(200, sync_session_json(core, *info));
    }
    if (request.method == "POST" && request.path == "/v1/lease") {
        json body = json::object();
        if (!request.body.empty()) {
            body = json::parse(request.body, nullptr, false);
            if (body.is_discarded() || !body.is_object()) {
                return json_response(400, error_body("bad_request", "请求格式不正确"));
            }
        }
        if (body.contains("force") && !body["force"].is_boolean()) {
            return json_response(400, error_body("bad_request", "force 需要是布尔值"));
        }
        auto lease = core.sync_create_lease(device->id, body.value("force", false));
        if (!lease) {
            if (lease.error().code == ws::ErrorCode::kConflict) {
                json extra = error_body("lease_active", lease.error().message);
                extra["lease"] = sync_lease_json(core.active_sync_lease());
                return json_response(409, std::move(extra));
            }
            if (is_shared_target_unavailable(lease.error().code)) {
                return json_response(
                    409, error_body("not_configured", lease.error().message));
            }
            return core_error(lease.error());
        }
        json value{{"ok", true},
                   {"server_time", wall_clock_now()},
                   {"lease", sync_lease_json(lease->lease)},
                   {"batch", sync_batch_json(lease->batch)}};
        auto settings = core.sync_settings();
        if (settings.profile_id) {
            auto profile = core.profile(*settings.profile_id);
            if (profile) value["profile"] = shared_profile_json(*profile);
        }
        if (settings.profile_id && settings.group_id) {
            auto group = core.group(*settings.profile_id, *settings.group_id);
            if (group) value["group"] = shared_group_json(*group);
        }
        return json_response(200, std::move(value));
    }
    if (request.method == "POST" && request.path == "/v1/practice") {
        json body = json::object();
        if (!request.body.empty()) {
            body = json::parse(request.body, nullptr, false);
            if (body.is_discarded() || !body.is_object()) {
                return json_response(400, error_body("bad_request", "请求格式不正确"));
            }
        }
        int count = 5;
        if (body.contains("count")) {
            if (!body["count"].is_number_integer()) {
                return json_response(400, error_body("bad_request", "count 需要是整数"));
            }
            const auto& value = body["count"];
            if (value < 1 || value > 5) {
                return json_response(400, error_body("bad_request", "count 必须在 1 到 5 之间"));
            }
            count = value.get<int>();
        }
        auto practice = core.sync_create_practice(count);
        if (!practice) {
            if (is_shared_target_unavailable(practice.error().code)) {
                return json_response(
                    409, error_body("not_configured", practice.error().message));
            }
            return core_error(practice.error());
        }
        json cards = json::array();
        for (const auto& card : practice->cards) {
            cards.push_back(sync_batch_card_json(card));
        }
        return json_response(200, json{{"ok", true},
                                       {"server_time", wall_clock_now()},
                                       {"practice_id", practice->practice_id},
                                       {"profile", shared_profile_json(practice->profile)},
                                       {"group", shared_group_json(practice->group)},
                                       {"cards", std::move(cards)}});
    }
    if (request.method == "POST" && request.path == "/v1/reviews") {
        json body = json::parse(request.body, nullptr, false);
        if (body.is_discarded() || !body.is_object() || !body.contains("events") ||
            !body["events"].is_array()) {
            return json_response(400, error_body("bad_request", "请求格式不正确"));
        }
        const std::string lease_id = body.value("lease_id", std::string());
        std::vector<ws::RemoteReviewEvent> events;
        for (const auto& item : body["events"]) {
            if (!item.is_object()) continue;
            ws::RemoteReviewEvent event;
            event.event_id = item.value("event_id", std::string());
            event.card_id = item.value("card_id", std::string());
            event.item_id = item.value("item_id", std::string());
            const auto prompt = ws::prompt_kind_from_string(
                item.value("prompt", std::string()));
            if (!prompt) {
                return json_response(400, error_body("bad_request", "题面类型无效"));
            }
            event.prompt = *prompt;
            event.prompt_version = item.value("prompt_version", static_cast<ws::Timestamp>(0));
            event.state_version = item.value("state_version", static_cast<ws::Timestamp>(0));
            event.scheduler_version = item.value("scheduler_version", std::string());
            const auto rating =
                ws::rating_from_string(item.value("rating", std::string()));
            if (!rating) {
                return json_response(400, error_body("bad_request", "评分无效"));
            }
            event.rating = *rating;
            if (item.contains("reviewed_at") && item["reviewed_at"].is_number_integer()) {
                event.reviewed_at = item["reviewed_at"].get<ws::Timestamp>();
            }
            event.recall_ms = duration_ms(item, "recall_ms");
            event.answer_ms = duration_ms(item, "answer_ms");
            if (item.contains("elapsed_ms") && item["elapsed_ms"].is_number_integer()) {
                event.elapsed_ms = item["elapsed_ms"].get<std::int64_t>();
            }
            events.push_back(std::move(event));
        }
        auto outcome = core.sync_submit_events(device->id, lease_id, events);
        if (!outcome) return core_error(outcome.error());
        json results = json::array();
        for (const auto& result : outcome->results) {
            results.push_back(json{{"event_id", result.event_id},
                                   {"status", result.status},
                                   {"duplicate", result.duplicate},
                                   {"due_at", result.due_at ? json(*result.due_at) : json(nullptr)},
                                   {"state", ws::to_string(result.state)},
                                   {"message", result.message}});
        }
        return json_response(200, json{{"ok", true},
                                       {"server_time", wall_clock_now()},
                                       {"results", std::move(results)}});
    }
    if (request.method == "POST" && request.path == "/v1/lease/release") {
        json body = json::parse(request.body, nullptr, false);
        const std::string lease_id =
            body.is_object() ? body.value("lease_id", std::string()) : std::string();
        if (auto status = core.sync_release_lease(device->id, lease_id); !status) {
            return core_error(status.error());
        }
        return json_response(200, json{{"ok", true}});
    }
    if (request.method == "GET" && ws::starts_with(request.path, "/v1/media/")) {
        const std::string rest = request.path.substr(std::strlen("/v1/media/"));
        const std::size_t slash = rest.rfind('/');
        if (slash == std::string::npos) {
            return json_response(404, error_body("not_found", "找不到媒体"));
        }
        const std::string card_id = rest.substr(0, slash);
        const std::string kind = rest.substr(slash + 1);
        auto media = core.sync_media(device->id, card_id, kind);
        if (!media) {
            if (media.error().code == ws::ErrorCode::kNotFound) {
                return json_response(404, error_body("media_missing", media.error().message));
            }
            return core_error(media.error());
        }
        ws::SyncHttpResponse response;
        response.status = 200;
        response.content_type = media->mime;
        response.file_path = media->absolute_path;
        return response;
    }
    return json_response(404, error_body("not_found", "未知接口"));
}

void stop_host_announcer(WsCore& handle) {
    if (!handle.announcer) return;
    handle.announcer->stop();
    handle.announcer.reset();
}

/// Starts the presence broadcast after the HTTP server is listening. Failures
/// are non-fatal: TVs can still pair manually with a saved address.
void start_host_announcer(WsCore& handle) {
    stop_host_announcer(handle);
    if (!handle.core || !handle.server || !handle.server->running()) return;
    auto announcer = std::make_unique<ws::HostAnnouncer>();
    if (announcer->start(handle.core->device_id(), handle.core->device_name(),
                         handle.server->port())) {
        handle.announcer = std::move(announcer);
    }
}

ws::Status start_sync_server(WsCore& handle) {
    if (!handle.core) {
        return ws::Status::fail(ws::ErrorCode::kInvalidState, "核心尚未打开");
    }
    const auto settings = handle.core->sync_settings();
    if (!settings.enabled || handle.sync_paused) {
        handle.sync_error.clear();
        return ws::Status::ok();
    }
    if (handle.server && handle.server->running() && handle.server->port() == settings.port) {
        return ws::Status::ok();
    }
    if (handle.server) {
        handle.server->stop();
        handle.server.reset();
    }
    auto server = std::make_unique<ws::SyncServer>();
    auto status = server->start(settings.port, [&handle](const ws::SyncHttpRequest& request) {
        std::unique_lock<std::mutex> lock(handle.mutex, std::defer_lock);
        if (!lock.try_lock()) {
            return json_response(503, error_body("busy", "电脑正忙，请稍后重试"));
        }
        try {
            return handle_sync_http(handle, request);
        } catch (const std::exception& exception) {
            return json_response(500, error_body("internal", exception.what()));
        } catch (...) {
            return json_response(500, error_body("internal", "内部错误"));
        }
    });
    if (!status) {
        handle.sync_error = status.error().message;
        return status;
    }
    handle.server = std::move(server);
    handle.sync_error.clear();
    start_host_announcer(handle);
    return ws::Status::ok();
}

void stop_sync_server(WsCore& handle) {
    stop_host_announcer(handle);
    if (!handle.server) return;
    handle.server->stop();
    handle.server.reset();
}

JsonResult dispatch_sync(WsCore& handle, const std::string& method, const json& request) {
    ws::Core& core = *handle.core;
    if (method == "dictionary.lookup") {
        auto lookup = core.dictionary_lookup(request.value("word", std::string()));
        if (!lookup) return JsonResult::fail(lookup.error());
        return ok(dictionary_lookup_json(*lookup));
    }
    if (method == "sync.status") {
        return ok(sync_admin_json(handle));
    }
    if (method == "sync.setPaused") {
        const bool paused = request.value("paused", false);
        if (auto status = core.set_sync_paused(paused); !status) {
            return JsonResult::fail(status.error());
        }
        handle.sync_paused = paused;
        stop_sync_server(handle);
        if (!handle.sync_paused) {
            if (auto status = start_sync_server(handle); !status) {
                return JsonResult::fail(status.error());
            }
        }
        return ok(sync_admin_json(handle));
    }
    if (method == "sync.configure") {
        // Re-saving the sharing settings always resumes a paused host.
        handle.sync_paused = false;
        if (auto status = core.set_sync_paused(false); !status) {
            return JsonResult::fail(status.error());
        }
        ws::SyncSettings settings = core.sync_settings();
        if (request.contains("enabled")) settings.enabled = request.value("enabled", false);
        if (request.contains("port") && request["port"].is_number_integer()) {
            settings.port = request["port"].get<int>();
        }
        if (request.contains("profile_id")) {
            settings.profile_id = optional_id(request, "profile_id");
        }
        if (request.contains("group_id")) {
            settings.group_id = optional_id(request, "group_id");
        }
        if (auto status = core.configure_sync(settings); !status) {
            return JsonResult::fail(status.error());
        }
        stop_sync_server(handle);
        if (auto status = start_sync_server(handle); !status) {
            return JsonResult::fail(status.error());
        }
        return ok(sync_admin_json(handle));
    }
    if (method == "sync.discover") {
        if (!handle.server) {
            handle.server = std::make_unique<ws::SyncServer>();
        }
        auto discovered = handle.server->discover(2000);
        if (!discovered) return JsonResult::fail(discovered.error());
        handle.discovered.clear();
        handle.discovered_at = wall_clock_now();
        json list = json::array();
        for (const auto& tv : *discovered) {
            handle.discovered[tv.pairing_id] = tv;
            list.push_back(json{{"pairing_id", tv.pairing_id},
                                {"name", tv.name},
                                {"host", tv.host},
                                {"port", tv.port},
                                {"expires_at", tv.expires_at}});
        }
        return ok(std::move(list));
    }
    if (method == "sync.pair") {
        const std::string pairing_id = request.value("pairing_id", std::string());
        const std::string code = request.value("code", std::string());
        auto found = handle.discovered.find(pairing_id);
        if (found == handle.discovered.end()) {
            return JsonResult::fail(ws::ErrorCode::kNotFound,
                                    "没有发现这台电视，请先在电视上开始配对");
        }
        const ws::SyncDiscoveredTv tv = found->second;
        const ws::Timestamp at = wall_clock_now();
        if (tv.expires_at <= at || at - handle.discovered_at > 120000) {
            return JsonResult::fail(ws::ErrorCode::kInvalidState,
                                    "配对码已过期，请在电视上重新开始");
        }
        if (code.size() != 6 ||
            !std::all_of(code.begin(), code.end(),
                         [](unsigned char c) { return std::isdigit(c) != 0; })) {
            return JsonResult::fail(ws::ErrorCode::kInvalidArgument, "请输入电视上的 6 位配对码");
        }
        if (!handle.server || !handle.server->running()) {
            return JsonResult::fail(ws::ErrorCode::kInvalidState, "请先开启电视共享");
        }
        const std::string device_id = ws::new_uuid_v7();
        const std::string device_token = random_hex(32);
        const auto hosts = ws::SyncServer::local_ipv4_addresses();
        const std::string desktop_host = hosts.empty() ? "127.0.0.1" : hosts.front();
        json body{{"code", code},
                  {"pairing_id", pairing_id},
                  {"device_id", device_id},
                  {"device_name", tv.name},
                  {"device_token", device_token},
                  {"desktop_device_id", core.device_id()},
                  {"desktop_name", core.device_name()},
                  {"desktop_host", desktop_host},
                  {"desktop_port", handle.server->port()}};
        auto response = ws::SyncServer::post_json(tv.host, tv.port, "/v1/pair", body.dump());
        if (!response) {
            return JsonResult::fail(response.error());
        }
        json parsed = json::parse(response->body, nullptr, false);
        if (response->status != 200 || parsed.is_discarded() ||
            !parsed.value("ok", false)) {
            std::string message = "电视拒绝了配对，请核对配对码";
            if (parsed.is_object() && parsed.contains("message") &&
                parsed["message"].is_string()) {
                message = parsed["message"].get<std::string>();
            }
            return JsonResult::fail(ws::ErrorCode::kInvalidArgument, message);
        }
        auto device = core.register_sync_device(tv.name, device_token, device_id);
        if (!device) return JsonResult::fail(device.error());
        handle.discovered.erase(found);
        return ok(json{{"ok", true}, {"device", sync_device_json(*device)}});
    }
    if (method == "sync.revokeDevice") {
        if (auto status = core.revoke_sync_device(request.value("device_id", std::string()));
            !status) {
            return JsonResult::fail(status.error());
        }
        return ok(json{{"ok", true}});
    }
    if (method == "sync.endLease") {
        if (auto status = core.sync_end_lease(); !status) {
            return JsonResult::fail(status.error());
        }
        return ok(json{{"ok", true}});
    }
    return JsonResult::fail(ws::ErrorCode::kNotFound, "未知接口：" + method);
}

JsonResult dispatch_illustration(ws::Core& core, const std::string& method,
                                 const json& request) {
    if (method == "illustration.config") {
        const auto settings = core.illustration_settings();
        return ok(json{{"provider", settings.provider},
                       {"model", settings.model},
                       {"base_url", settings.base_url},
                       {"default_provider", ws::kDefaultIllustrationProvider},
                       {"default_model",
                        ws::default_illustration_model(settings.provider)}});
    }
    if (method == "illustration.configure") {
        std::string provider;
        if (request.contains("provider") && request["provider"].is_string()) {
            provider = request["provider"].get<std::string>();
        }
        std::string model;
        if (request.contains("model") && request["model"].is_string()) {
            model = request["model"].get<std::string>();
        }
        std::string base_url;
        if (request.contains("base_url") && request["base_url"].is_string()) {
            base_url = request["base_url"].get<std::string>();
        }
        auto settings = core.configure_illustration(provider, model, base_url);
        if (!settings) return JsonResult::fail(settings.error());
        return ok(json{{"provider", settings->provider},
                       {"model", settings->model},
                       {"base_url", settings->base_url},
                       {"default_provider", ws::kDefaultIllustrationProvider},
                       {"default_model",
                        ws::default_illustration_model(settings->provider)}});
    }
    return JsonResult::fail(ws::ErrorCode::kNotFound, "未知接口：" + method);
}

JsonResult dispatch(ws::Core& core, const std::string& method, const json& request) {
    if (method == "replication.capture") return core.replica_capture();
    if (method == "replication.commit") {
        auto status = core.replica_commit(request);
        if (!status) return JsonResult::fail(status.error());
        return ok(json{{"ok", true}});
    }
    if (ws::starts_with(method, "illustration.")) {
        return dispatch_illustration(core, method, request);
    }
    if (ws::starts_with(method, "profiles.") || ws::starts_with(method, "groups.") ||
        ws::starts_with(method, "cards.") || ws::starts_with(method, "inbox.") ||
        ws::starts_with(method, "app.")) {
        return dispatch_list(core, method, request);
    }
    if (ws::starts_with(method, "study.") || ws::starts_with(method, "garden.") ||
        ws::starts_with(method, "parent.")) {
        return dispatch_study(core, method, request);
    }
    if (ws::starts_with(method, "backup.")) {
        return dispatch_backup(core, method, request);
    }
    return JsonResult::fail(ws::ErrorCode::kNotFound, "未知接口：" + method);
}

}  // namespace

extern "C" {

const char* ws_core_version(void) { return "1.6.4"; }

WsCore* ws_core_open_v2(const char* data_root, const char* app_version,
                        const char* dictionary_path, WsError* error) {
    clear_error(error);
    if (data_root == nullptr || data_root[0] == '\0') {
        set_error(error, ws::ErrorCode::kInvalidArgument, "数据目录不能为空");
        return nullptr;
    }
    try {
        ws::CoreOptions options;
        options.data_root = data_root;
        if (app_version != nullptr && app_version[0] != '\0') {
            options.app_version = app_version;
        }
        if (dictionary_path != nullptr && dictionary_path[0] != '\0') {
            options.dictionary_path = dictionary_path;
        }
        auto core = ws::Core::open(std::move(options));
        if (!core) {
            set_error(error, core.error());
            return nullptr;
        }
        auto* handle = new (std::nothrow) WsCore();
        if (handle == nullptr) {
            set_error(error, ws::ErrorCode::kInternal, "内存不足");
            return nullptr;
        }
        handle->core = std::move(*core);
        {
            std::lock_guard<std::mutex> guard(handle->mutex);
            if (!handle->core->degraded()) {
                handle->sync_paused = handle->core->sync_paused();
            }
            if (!handle->core->degraded() && handle->core->sync_settings().enabled &&
                !handle->sync_paused) {
                // A port conflict is reported by sync.status; it must not stop
                // the desktop from opening its own data.
                start_sync_server(*handle);
            }
        }
        return handle;
    } catch (const std::exception& exception) {
        set_error(error, ws::ErrorCode::kInternal, "无法打开核心", exception.what());
        return nullptr;
    } catch (...) {
        set_error(error, ws::ErrorCode::kInternal, "无法打开核心");
        return nullptr;
    }
}

WsCore* ws_core_open(const char* data_root, const char* app_version, WsError* error) {
    return ws_core_open_v2(data_root, app_version, nullptr, error);
}

void ws_core_close(WsCore* core) {
    if (core == nullptr) {
        return;
    }
    {
        std::lock_guard<std::mutex> guard(core->mutex);
        stop_sync_server(*core);
        core->core.reset();
    }
    delete core;
}

char* ws_core_call(WsCore* core, const char* method, const char* request_json,
                   WsError* error) {
    clear_error(error);
    if (core == nullptr) {
        set_error(error, ws::ErrorCode::kInvalidState, "核心尚未打开");
        return nullptr;
    }
    if (method == nullptr || method[0] == '\0') {
        set_error(error, ws::ErrorCode::kInvalidArgument, "缺少接口名称");
        return nullptr;
    }
    try {
        json request = json::object();
        if (request_json != nullptr && request_json[0] != '\0') {
            request = json::parse(request_json, nullptr, false);
            if (request.is_discarded() || !request.is_object()) {
                set_error(error, ws::ErrorCode::kInvalidArgument, "请求不是有效的 JSON 对象");
                return nullptr;
            }
        }
        std::lock_guard<std::mutex> guard(core->mutex);
        if (!core->core) {
            set_error(error, ws::ErrorCode::kInvalidState, "核心已经关闭");
            return nullptr;
        }
        if (core->core->degraded()) {
            const std::string name(method);
            const bool recovery_call =
                name == "app.info" || name == "app.wipeLocalData" ||
                name == "app.clearWarning" ||
                name == "backup.snapshots" ||
                name == "backup.preflight" || name == "backup.preflightSnapshot" ||
                name == "backup.restore" || name == "backup.restoreSnapshot";
            if (!recovery_call) {
                set_error(error, ws::ErrorCode::kInvalidState,
                          "数据暂时打不开，请先从快照或备份恢复");
                return nullptr;
            }
        }
        auto result = (ws::starts_with(method, "sync.") ||
                       ws::starts_with(method, "dictionary."))
                          ? dispatch_sync(*core, method, request)
                          : dispatch(*core->core, method, request);
        if (!result) {
            set_error(error, result.error());
            return nullptr;
        }
        if (std::strcmp(method, "app.setDeviceName") == 0) {
            // The next presence packet must carry the new name so the TV host
            // list updates without re-pairing (v1.6, 4.5).
            start_host_announcer(*core);
        }
        return duplicate_string(result->dump());
    } catch (const std::exception& exception) {
        set_error(error, ws::ErrorCode::kInternal, "内部错误", exception.what());
        return nullptr;
    } catch (...) {
        set_error(error, ws::ErrorCode::kInternal, "内部错误");
        return nullptr;
    }
}

void ws_string_free(char* value) { std::free(value); }

void ws_error_free(WsError* error) {
    if (error == nullptr) {
        return;
    }
    std::free(error->message);
    std::free(error->detail);
    error->message = nullptr;
    error->detail = nullptr;
    error->code = 0;
}

}  // extern "C"
