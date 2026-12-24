#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <map>
#include <random>
#include <set>
#include <utility>

#include "nlohmann/json.hpp"
#include "wordsprout/app/core.h"
#include "wordsprout/common/strings.h"
#include "wordsprout/domain/scheduler.h"
#include "wordsprout/infra/crypto.h"
#include "wordsprout/infra/media_store.h"

namespace fs = std::filesystem;

namespace ws {
namespace {

using json = nlohmann::json;

constexpr Timestamp kSyncLeaseMs = 15 * 60 * 1000;
constexpr int kSyncBatchSize = 8;
constexpr int kSyncPracticeSize = 5;

bool contains_cjk(const std::string& text) {
    std::size_t index = 0;
    while (index < text.size()) {
        const unsigned char lead = static_cast<unsigned char>(text[index]);
        if (lead < 0x80) {
            ++index;
            continue;
        }
        std::uint32_t codepoint = 0;
        int length = 0;
        if ((lead & 0xE0) == 0xC0) {
            codepoint = lead & 0x1F;
            length = 2;
        } else if ((lead & 0xF0) == 0xE0) {
            codepoint = lead & 0x0F;
            length = 3;
        } else if ((lead & 0xF8) == 0xF0) {
            codepoint = lead & 0x07;
            length = 4;
        } else {
            ++index;
            continue;
        }
        if (index + static_cast<std::size_t>(length) > text.size()) {
            break;
        }
        for (int offset = 1; offset < length; ++offset) {
            codepoint = (codepoint << 6) |
                        (static_cast<unsigned char>(text[index + offset]) & 0x3F);
        }
        if ((codepoint >= 0x3400 && codepoint <= 0x4DBF) ||
            (codepoint >= 0x4E00 && codepoint <= 0x9FFF) ||
            (codepoint >= 0xF900 && codepoint <= 0xFAFF) ||
            (codepoint >= 0x20000 && codepoint <= 0x2FA1F)) {
            return true;
        }
        index += static_cast<std::size_t>(length);
    }
    return false;
}

bool has_sync_media(const MediaStore& store, const std::optional<std::string>& path) {
    if (!path || !store.exists(*path)) {
        return false;
    }
    std::error_code error;
    return fs::file_size(store.absolute_path(*path), error) > 0 && !error;
}

json snapshot_entry(const SyncBatchCard& card) {
    return json{{"item_id", card.item_id},
                {"card_id", card.card_id},
                {"prompt", to_string(card.prompt)},
                {"prompt_version", card.prompt_version},
                {"state_version", card.state_version},
                {"scheduler_version", card.scheduler_version},
                {"state", to_string(card.state)},
                {"due_at", card.due_at ? json(*card.due_at) : json(nullptr)}};
}

json snapshot_json(const SyncBatch& batch) {
    json cards = json::array();
    for (const auto& card : batch.cards) {
        cards.push_back(snapshot_entry(card));
    }
    return json{{"batch_id", batch.batch_id}, {"cards", std::move(cards)}};
}

const json* find_snapshot_entry(const json& snapshot, const std::string& item_id,
                                const std::string& card_id) {
    if (!snapshot.is_object() || !snapshot.contains("cards") || !snapshot["cards"].is_array()) {
        return nullptr;
    }
    for (const auto& entry : snapshot["cards"]) {
        if (!entry.is_object()) {
            continue;
        }
        if (entry.value("item_id", std::string()) == item_id &&
            entry.value("card_id", std::string()) == card_id) {
            return &entry;
        }
    }
    return nullptr;
}

Timestamp json_int(const json& value, const char* key, Timestamp fallback = 0) {
    if (!value.contains(key) || !value[key].is_number_integer()) {
        return fallback;
    }
    return value[key].get<std::int64_t>();
}

std::string json_text(const json& value, const char* key) {
    if (!value.contains(key) || !value[key].is_string()) {
        return {};
    }
    return value[key].get<std::string>();
}

bool setting_bool(const std::optional<std::string>& value) {
    return value && (*value == "1" || *value == "true");
}

int setting_int(const std::optional<std::string>& value, int fallback) {
    if (!value) {
        return fallback;
    }
    try {
        return std::stoi(*value);
    } catch (...) {
        return fallback;
    }
}

}  // namespace

// ---------------------------------------------------------------------------
// Offline dictionary
// ---------------------------------------------------------------------------

Status Core::open_dictionary(const std::string& path) {
    if (path.empty()) {
        dictionary_.reset();
        return Status::ok();
    }
    auto dictionary = Dictionary::open(path);
    if (!dictionary) {
        dictionary_.reset();
        return Status::fail(dictionary.error());
    }
    dictionary_ = std::make_unique<Dictionary>(std::move(*dictionary));
    return Status::ok();
}

Result<DictionaryLookup> Core::dictionary_lookup(const std::string& word) {
    DictionaryLookup lookup;
    lookup.query = trim(word);
    if (lookup.query.empty()) {
        return Result<DictionaryLookup>::fail(ErrorCode::kInvalidArgument,
                                              "请先输入要查的英文单词或中文释义");
    }
    lookup.direction = contains_cjk(lookup.query) ? "zh-en" : "en-zh";
    if (dictionary_ == nullptr) {
        lookup.available = false;
        lookup.reason = "词典还没有加载，可以照常手填释义";
        return Result<DictionaryLookup>::ok(std::move(lookup));
    }
    lookup.available = dictionary_->available();
    lookup.path = dictionary_->path();
    if (!lookup.available) {
        lookup.reason = dictionary_->unavailable_reason();
        return Result<DictionaryLookup>::ok(std::move(lookup));
    }
    auto entries = lookup.direction == "zh-en"
                       ? dictionary_->lookup_reverse(lookup.query)
                       : dictionary_->lookup(lookup.query);
    if (!entries) {
        return Result<DictionaryLookup>::fail(entries.error());
    }
    for (auto& entry : *entries) {
        DictionarySense sense;
        sense.word = std::move(entry.word);
        sense.phonetic = std::move(entry.phonetic);
        sense.translation = std::move(entry.translation);
        sense.definition = std::move(entry.definition);
        lookup.entries.push_back(std::move(sense));
    }
    return Result<DictionaryLookup>::ok(std::move(lookup));
}

// ---------------------------------------------------------------------------
// Settings and devices
// ---------------------------------------------------------------------------

bool Core::sync_paused() { return setting_bool(meta_->get_setting("sync_paused")); }

Status Core::set_sync_paused(bool paused) {
    return meta_->set_setting("sync_paused", paused ? "1" : "0");
}

SyncSettings Core::sync_settings() {
    SyncSettings settings;
    settings.enabled = setting_bool(meta_->get_setting("sync_enabled"));
    settings.port = setting_int(meta_->get_setting("sync_port"), 47820);
    if (settings.port < 1024 || settings.port > 65535) {
        settings.port = 47820;
    }
    if (auto value = meta_->get_setting("sync_profile_id"); value && !value->empty()) {
        settings.profile_id = *value;
    }
    if (auto value = meta_->get_setting("sync_group_id"); value && !value->empty()) {
        settings.group_id = *value;
    }
    return settings;
}

Status Core::configure_sync(const SyncSettings& input) {
    SyncSettings settings = input;
    if (settings.port < 1024 || settings.port > 65535) {
        return Status::fail(ErrorCode::kInvalidArgument, "端口需要在 1024 到 65535 之间");
    }
    if (settings.enabled) {
        if (!settings.profile_id || !settings.group_id) {
            return Status::fail(ErrorCode::kInvalidArgument,
                                "请先选择要共享给电视的档案和分组");
        }
        auto profile = require_active_profile(*settings.profile_id);
        if (!profile) {
            return Status::fail(profile.error());
        }
        auto group = require_active_group(*settings.profile_id, *settings.group_id);
        if (!group) {
            return Status::fail(group.error());
        }
        if (group->learning_type != LearningType::kEnWord) {
            return Status::fail(ErrorCode::kUnsupported, "电视复习当前只支持英语单词分组");
        }
    }

    const SyncSettings previous = sync_settings();
    if (!settings.enabled) {
        if (previous.profile_id) {
            sync_->end_active_leases(*previous.profile_id, now());
        }
    } else if (previous.profile_id && previous.profile_id != settings.profile_id) {
        sync_->end_active_leases(*previous.profile_id, now());
    }

    Status status = meta_->set_setting("sync_enabled", settings.enabled ? "1" : "0");
    if (status) status = meta_->set_setting("sync_port", std::to_string(settings.port));
    if (status) {
        status = meta_->set_setting("sync_profile_id",
                                    settings.profile_id.value_or(std::string()));
    }
    if (status) {
        status = meta_->set_setting("sync_group_id", settings.group_id.value_or(std::string()));
    }
    return status;
}

Result<SyncDevice> Core::sync_authenticate(const std::string& token) {
    if (token.size() < 32 || token.size() > 256) {
        return Result<SyncDevice>::fail(ErrorCode::kNotFound, "配对已失效，请重新配对");
    }
    auto device = sync_->device_by_token_hash(sha256_hex(token));
    if (!device) {
        return Result<SyncDevice>::fail(ErrorCode::kNotFound, "配对已失效，请重新配对");
    }
    if (device->revoked_at) {
        return Result<SyncDevice>::fail(ErrorCode::kInvalidState, "这台电视的配对已被移除");
    }
    sync_->touch_device(device->id, now());
    return Result<SyncDevice>::ok(*device);
}

Result<SyncDevice> Core::register_sync_device(const std::string& name,
                                             const std::string& token,
                                             const std::string& device_id) {
    const std::string trimmed = trim(name);
    if (trimmed.empty()) {
        return Result<SyncDevice>::fail(ErrorCode::kInvalidArgument, "电视名称不能为空");
    }
    if (token.size() < 32 || token.size() > 256) {
        return Result<SyncDevice>::fail(ErrorCode::kInvalidArgument, "设备令牌无效");
    }
    if (!device_id.empty() && !looks_like_uuid(device_id)) {
        return Result<SyncDevice>::fail(ErrorCode::kInvalidArgument, "设备标识无效");
    }
    SyncDevice device;
    device.id = device_id.empty() ? new_uuid_v7() : device_id;
    device.name = trimmed.substr(0, 100);
    device.token_hash = sha256_hex(token);
    device.paired_at = now();
    device.last_seen_at = device.paired_at;
    return sync_->insert_device(device);
}

std::optional<SyncLease> Core::active_sync_lease() {
    const SyncSettings settings = sync_settings();
    if (!settings.profile_id) {
        return std::nullopt;
    }
    return sync_->active_lease(*settings.profile_id, now());
}

// ---------------------------------------------------------------------------
// Shared target and batches
// ---------------------------------------------------------------------------

Result<std::pair<Profile, Group>> Core::sync_shared_target() {
    const SyncSettings settings = sync_settings();
    if (!settings.profile_id || !settings.group_id) {
        return Result<std::pair<Profile, Group>>::fail(
            ErrorCode::kInvalidState, "还没有选择要共享给电视的档案和分组");
    }
    auto profile = require_active_profile(*settings.profile_id);
    if (!profile) {
        return Result<std::pair<Profile, Group>>::fail(profile.error());
    }
    auto group = require_active_group(*settings.profile_id, *settings.group_id);
    if (!group) {
        return Result<std::pair<Profile, Group>>::fail(group.error());
    }
    if (group->learning_type != LearningType::kEnWord) {
        return Result<std::pair<Profile, Group>>::fail(ErrorCode::kUnsupported,
                                                       "电视复习当前只支持英语单词分组");
    }
    return Result<std::pair<Profile, Group>>::ok({*profile, *group});
}

bool Core::local_speech_enabled(const Profile& profile) const {
    return profile.settings.system_tts && speech_.available && speech_.available();
}

Result<Core::SyncMedia> Core::ensure_speech(const Profile& profile,
                                           const std::string& text) {
    const std::string trimmed = trim(text);
    if (!profile.settings.system_tts) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "这个档案没有开启本机朗读");
    }
    if (trimmed.empty()) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "这张卡没有可朗读的单词");
    }
    if (!speech_.available || !speech_.available() || !speech_.synthesize) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "本机没有可用的英文语音");
    }
    std::error_code error;
    const std::string directory = paths_.speech_root(generation_);
    fs::create_directories(directory, error);
    if (error) {
        return Result<SyncMedia>::fail(ErrorCode::kIo, "无法创建语音缓存目录");
    }
    const std::string extension =
        speech_.extension.empty() ? ".m4a" : speech_.extension;
    const std::string mime = speech_.mime.empty() ? "audio/mp4" : speech_.mime;
    // Include the MIME type in the cache key so switching the platform voice
    // format never serves an old container under a new MIME type.
    const std::string key =
        sha256_hex(speech_.cache_tag + "|" + mime + ":" + trimmed);
    const fs::path target = fs::path(directory) / (key + extension);
    if (!fs::exists(target, error) || error ||
        fs::file_size(target, error) == 0 || error) {
        const fs::path temporary = fs::path(directory) / (key + ".tmp" + extension);
        auto synthesized = speech_.synthesize(trimmed, temporary.string());
        if (!synthesized) {
            fs::remove(temporary, error);
            return Result<SyncMedia>::fail(synthesized.error());
        }
        fs::rename(temporary, target, error);
        if (error) {
            fs::remove(temporary, error);
            return Result<SyncMedia>::fail(ErrorCode::kIo, "无法保存本机语音");
        }
    }
    SyncMedia media;
    media.absolute_path = target.string();
    media.mime = mime;
    media.bytes = static_cast<std::int64_t>(fs::file_size(target, error));
    if (error) {
        return Result<SyncMedia>::fail(ErrorCode::kIo, "无法读取本机语音");
    }
    auto hash = sha256_file(media.absolute_path);
    if (!hash) {
        return Result<SyncMedia>::fail(hash.error());
    }
    media.sha256 = *hash;
    return Result<SyncMedia>::ok(std::move(media));
}

Result<SyncBatch> Core::build_sync_batch(const Profile& profile, const Group& group,
                                         Timestamp at) {
    const int limit = std::min(kSyncBatchSize, profile.settings.session_chunk);
    auto queue = review_batch(profile, group.id, at, limit);
    if (!queue) return Result<SyncBatch>::fail(queue.error());

    SyncBatch batch;
    batch.batch_id = new_uuid_v7();
    for (const auto& view : *queue) {
        if (view.state.state == LearningState::kNew) {
            ++batch.new_count;
        } else {
            ++batch.due_count;
        }
        SyncBatchCard card;
        card.item_id = new_uuid_v7();
        card.card_id = view.card.id;
        card.term = view.card.term;
        card.reading = view.card.reading;
        card.meaning_zh = view.card.meaning_zh;
        card.image_emoji = view.card.image_emoji.value_or("");
        card.prompt = view.prompt;
        card.prompt_version = view.card.updated_at;
        card.state_version = view.state.updated_at;
        card.scheduler_version = view.state.scheduler_version;
        card.state = view.state.state;
        card.due_at = view.state.due_at;
        card.image_relative_path = view.card.image_path;
        card.audio_relative_path = view.card.audio_path;
        if (!has_sync_media(*media_, card.image_relative_path)) {
            card.image_relative_path.reset();
        }
        if (!has_sync_media(*media_, card.audio_relative_path)) {
            // A recording whose file disappeared is treated like no recording,
            // so offline speech can take over (12.6).
            card.audio_relative_path.reset();
        }

        auto media = media_rows_->list_for_card(profile.id, view.card.id);
        if (!media) {
            return Result<SyncBatch>::fail(media.error());
        }
        for (const auto& record : *media) {
            if (card.image_relative_path && record.relative_path == *card.image_relative_path) {
                card.image_sha256 = record.sha256;
                card.image_mime = record.mime;
                card.image_bytes = record.bytes;
            }
            if (card.audio_relative_path && record.relative_path == *card.audio_relative_path) {
                card.audio_sha256 = record.sha256;
                card.audio_mime = record.mime;
                card.audio_bytes = record.bytes;
            }
        }
        batch.cards.push_back(std::move(card));
    }
    for (auto& card : batch.cards) {
        if (card.audio_relative_path) {
            continue;
        }
        auto speech = ensure_speech(profile, card.term);
        if (!speech) {
            continue;
        }
        card.speech_sha256 = speech->sha256;
        card.speech_mime = speech->mime;
        card.speech_bytes = speech->bytes;
    }
    return Result<SyncBatch>::ok(std::move(batch));
}

Result<SyncPractice> Core::sync_create_practice(int count) {
    count = std::clamp(count, 1, kSyncPracticeSize);
    auto target = sync_shared_target();
    if (!target) {
        return Result<SyncPractice>::fail(target.error());
    }
    const Profile& profile = target->first;
    const Group& group = target->second;

    auto candidates = cards_->dictation_candidates(profile.id, group.id);
    if (!candidates) {
        return Result<SyncPractice>::fail(candidates.error());
    }

    struct Candidate {
        CardView view;
        bool has_audio;
        bool has_image;
    };
    std::vector<Candidate> usable;
    const bool can_speak = local_speech_enabled(profile);
    for (auto& view : *candidates) {
        if (view.card.archived_at || view.paused) {
            continue;
        }
        const bool has_emoji =
            view.card.image_emoji && !trim(*view.card.image_emoji).empty();
        const bool has_image = has_sync_media(*media_, view.card.image_path);
        if (!has_emoji && !has_image) {
            continue;
        }
        const bool has_audio = has_sync_media(*media_, view.card.audio_path);
        if (!has_audio && !can_speak) {
            continue;
        }
        usable.push_back(Candidate{std::move(view), has_audio, has_image});
    }

    std::mt19937_64 engine(std::random_device{}());
    std::shuffle(usable.begin(), usable.end(), engine);

    SyncPractice practice;
    practice.practice_id = new_uuid_v7();
    practice.profile = profile;
    practice.group = group;
    for (auto& candidate : usable) {
        if (static_cast<int>(practice.cards.size()) >= count) {
            break;
        }
        CardView& view = candidate.view;
        SyncBatchCard card;
        card.item_id = new_uuid_v7();
        card.card_id = view.card.id;
        card.term = view.card.term;
        card.reading = view.card.reading;
        card.meaning_zh = view.card.meaning_zh;
        card.image_emoji = view.card.image_emoji.value_or("");
        // Practice always starts from the picture: the child says the word
        // before the answer flips (12.6).
        card.prompt = PromptKind::kImageToWord;
        card.prompt_version = view.card.updated_at;
        card.state_version = view.state.updated_at;
        card.scheduler_version = view.state.scheduler_version;
        card.state = view.state.state;
        card.due_at = view.state.due_at;
        card.image_relative_path = candidate.has_image ? view.card.image_path : std::nullopt;
        card.audio_relative_path = candidate.has_audio ? view.card.audio_path : std::nullopt;

        auto media = media_rows_->list_for_card(profile.id, view.card.id);
        if (!media) {
            return Result<SyncPractice>::fail(media.error());
        }
        for (const auto& record : *media) {
            if (card.image_relative_path && record.relative_path == *card.image_relative_path) {
                card.image_sha256 = record.sha256;
                card.image_mime = record.mime;
                card.image_bytes = record.bytes;
            }
            if (card.audio_relative_path && record.relative_path == *card.audio_relative_path) {
                card.audio_sha256 = record.sha256;
                card.audio_mime = record.mime;
                card.audio_bytes = record.bytes;
            }
        }
        if (!card.audio_relative_path) {
            auto speech = ensure_speech(profile, card.term);
            if (!speech) {
                // No recording and no usable offline voice: skip the card so
                // every practice card has a pronunciation (12.6).
                continue;
            }
            card.speech_sha256 = speech->sha256;
            card.speech_mime = speech->mime;
            card.speech_bytes = speech->bytes;
        }
        practice.cards.push_back(std::move(card));
    }
    return Result<SyncPractice>::ok(std::move(practice));
}

Result<SyncSessionInfo> Core::sync_session_info() {
    auto target = sync_shared_target();
    if (!target) {
        return Result<SyncSessionInfo>::fail(target.error());
    }
    const Profile& profile = target->first;
    const Group& group = target->second;
    const Timestamp at = now();

    auto summary = home(profile.id, group.id);
    if (!summary) return Result<SyncSessionInfo>::fail(summary.error());
    auto garden = study_->garden_summary(profile.id, group.id);
    if (!garden) {
        return Result<SyncSessionInfo>::fail(garden.error());
    }
    SyncSessionInfo info;
    info.profile = profile;
    info.group = group;
    info.total_count = summary->total_cards;
    info.due_count = summary->due_count;
    info.available_new_count = summary->available_new_count;
    info.garden = *garden;
    info.active_lease = sync_->active_lease(profile.id, at);
    return Result<SyncSessionInfo>::ok(std::move(info));
}

Result<SyncLeaseResult> Core::sync_create_lease(const std::string& device_id, bool force) {
    const Timestamp at = now();
    auto target = sync_shared_target();
    if (!target) {
        return Result<SyncLeaseResult>::fail(target.error());
    }
    Profile& profile = target->first;
    Group& group = target->second;

    auto device = sync_->device(device_id);
    if (!device || device->revoked_at) {
        return Result<SyncLeaseResult>::fail(ErrorCode::kNotFound, "这台电视尚未配对");
    }
    auto active = sync_->active_lease(profile.id, at);
    if (active && active->device_id != device_id && !force) {
        return Result<SyncLeaseResult>::fail(
            ErrorCode::kConflict, "电脑上已经有另一台电视在复习", active->id);
    }

    auto batch = build_sync_batch(profile, group, at);
    if (!batch) {
        return Result<SyncLeaseResult>::fail(batch.error());
    }
    SyncLeaseResult result;
    result.batch = std::move(*batch);
    if (result.batch.cards.empty()) {
        // No available cards: end any previous lease so the desktop is not blocked
        // by a batch that has nothing to show. The synthetic lease lets the
        // TV finish its end-of-batch flow without a database row.
        sync_->end_active_leases(profile.id, at);
        result.lease.id = new_uuid_v7();
        result.lease.profile_id = profile.id;
        result.lease.group_id = group.id;
        result.lease.device_id = device_id;
        result.lease.created_at = at;
        result.lease.expires_at = at + 60 * 1000;
        result.lease.card_count = 0;
        return Result<SyncLeaseResult>::ok(std::move(result));
    }

    SyncLease lease;
    lease.id = new_uuid_v7();
    lease.profile_id = profile.id;
    lease.group_id = group.id;
    lease.device_id = device_id;
    lease.created_at = at;
    lease.expires_at = at + kSyncLeaseMs;
    lease.card_count = static_cast<int>(result.batch.cards.size());

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<SyncLeaseResult>::fail(tx.error());
    }
    if (auto status = sync_->end_active_leases(profile.id, at); !status) {
        return Result<SyncLeaseResult>::fail(status.error());
    }
    if (auto status = sync_->insert_lease(lease, snapshot_json(result.batch).dump());
        !status) {
        return Result<SyncLeaseResult>::fail(status.error());
    }
    if (auto status = tx->commit(); !status) {
        return Result<SyncLeaseResult>::fail(status.error());
    }
    result.lease = lease;
    return Result<SyncLeaseResult>::ok(std::move(result));
}

Status Core::sync_release_lease(const std::string& device_id, const std::string& lease_id) {
    auto lease = sync_->lease(lease_id);
    if (!lease) {
        return Status::ok();  // Already gone; releasing must be idempotent.
    }
    if (lease->device_id != device_id) {
        return Status::fail(ErrorCode::kNotFound, "找不到这次电视复习");
    }
    return sync_->end_lease(lease_id, now());
}

Status Core::revoke_sync_device(const std::string& device_id) {
    auto device = sync_->device(device_id);
    if (!device) {
        return Status::fail(ErrorCode::kNotFound, "找不到这台电视");
    }
    const Timestamp at = now();
    auto leases = db_->prepare("SELECT id FROM sync_leases WHERE device_id = ? AND ended_at IS NULL");
    if (leases) {
        if (auto status = leases->bind(1, device_id); !status) {
            return status;
        }
        std::vector<std::string> ids;
        while (true) {
            auto row = leases->step();
            if (!row) {
                return Status::fail(row.error());
            }
            if (!*row) break;
            ids.push_back(leases->text(0));
        }
        for (const auto& id : ids) {
            if (auto status = sync_->end_lease(id, at); !status) {
                return status;
            }
        }
    }
    return sync_->revoke_device(device_id, at);
}

Status Core::sync_end_lease() {
    const SyncSettings settings = sync_settings();
    if (!settings.profile_id) {
        return Status::ok();
    }
    auto ended = sync_->end_active_leases(*settings.profile_id, now());
    if (!ended) {
        return Status::fail(ended.error());
    }
    return Status::ok();
}

// ---------------------------------------------------------------------------
// Remote review events
// ---------------------------------------------------------------------------

Result<RemoteReviewResult> Core::apply_remote_event(
    const SyncDevice& device, const SyncLease& lease,
    const std::optional<std::string>& batch_json, const RemoteReviewEvent& input_event,
    Timestamp at, const std::string& local_day) {
    RemoteReviewEvent event = input_event;
    RemoteReviewResult result;
    result.event_id = event.event_id;

    const auto reject = [&result](const std::string& message) {
        result.status = "rejected";
        result.message = message;
        return Result<RemoteReviewResult>::ok(result);
    };

    if (!looks_like_uuid(event.event_id) || !looks_like_uuid(event.card_id) ||
        !looks_like_uuid(event.item_id)) {
        return reject("评分事件标识无效");
    }
    if (event.rating != Rating::kAgain && event.rating != Rating::kGood) {
        return reject("电视复习只支持两键评分");
    }

    if (auto existing = study_->find_log(event.event_id); existing) {
        result.status = existing->applied ? "applied" : "history_only";
        result.duplicate = true;
        result.due_at = existing->due_after;
        result.state = existing->state_after;
        result.message = "已记录";
        return Result<RemoteReviewResult>::ok(std::move(result));
    }

    if (!batch_json) {
        return reject("这次复习的批次已经失效，请刷新");
    }
    json snapshot = json::parse(*batch_json, nullptr, false);
    if (snapshot.is_discarded()) {
        return reject("这次复习的批次已经失效，请刷新");
    }
    const json* entry = find_snapshot_entry(snapshot, event.item_id, event.card_id);
    if (entry == nullptr) {
        return reject("这次复习的批次已经失效，请刷新");
    }

    auto view = cards_->get(lease.profile_id, event.card_id);
    if (!view) {
        return reject("这个单词已经不在共享分组里了");
    }
    if (view->card.archived_at) {
        return reject("这个单词已经归档");
    }
    if (view->card.group_id != lease.group_id) {
        return reject("这个单词不属于当前共享分组");
    }
    auto profile = profiles_->get(lease.profile_id);
    if (!profile) {
        return Result<RemoteReviewResult>::fail(profile.error());
    }
    auto hydrated = hydrate(std::move(*view), profile->settings);
    if (!hydrated) {
        return Result<RemoteReviewResult>::fail(hydrated.error());
    }
    if (hydrated->paused) {
        return reject("这个单词正在休息");
    }
    if (json_text(*entry, "prompt") != to_string(event.prompt)) {
        return reject("题面已经变化，请刷新");
    }
    const Timestamp prompt_version = json_int(*entry, "prompt_version");
    if (event.prompt_version == 0) event.prompt_version = prompt_version;
    if (event.prompt_version != prompt_version ||
        hydrated->card.updated_at != prompt_version) {
        return reject("这张卡刚刚被修改过，请刷新");
    }

    const Timestamp state_version = json_int(*entry, "state_version");
    if (event.state_version == 0) event.state_version = state_version;
    const std::string scheduler_version = json_text(*entry, "scheduler_version");
    if (event.scheduler_version.empty()) event.scheduler_version = scheduler_version;

    const bool lease_live = !lease.ended_at.has_value() && lease.expires_at > at;
    const bool state_matches = event.state_version == state_version &&
                               hydrated->state.updated_at == state_version &&
                               event.scheduler_version == scheduler_version &&
                               hydrated->state.scheduler_version == scheduler_version;
    const bool introduced = hydrated->state.state == LearningState::kNew;
    bool eligible = lease_live && state_matches &&
                    json_text(*entry, "state") == to_string(hydrated->state.state);
    if (eligible && introduced) {
        // Leasing does not reserve quota. Recheck the host's learning day on receipt.
        auto remaining = remaining_new_slots(*profile, local_day);
        if (!remaining) return Result<RemoteReviewResult>::fail(remaining.error());
        eligible = *remaining > 0;
    } else if (eligible) {
        eligible = hydrated->state.due_at && *hydrated->state.due_at <= at;
    }
    if (!eligible) {
        // Keep the parent's observation as history only. The desktop state is
        // authoritative; this event never changes scheduling or growth counts.
        StudyState before = hydrated->state;
        ReviewLog log;
        log.id = event.event_id;
        log.session_id = lease.id;
        log.session_item_id = event.item_id;
        log.card_id = before.card_id;
        log.profile_id = lease.profile_id;
        log.group_id = lease.group_id;
        // Device time is recorded for history; scheduling still uses `at`.
        log.reviewed_at =
            event.reviewed_at && *event.reviewed_at > 0 ? *event.reviewed_at : at;
        log.local_date = local_day;
        log.rating = event.rating;
        log.prompt_kind = event.prompt;
        log.due_after = before.due_at.value_or(0);
        log.state_before = before.state;
        log.state_after = before.state;
        log.interval_before = before.interval_seconds;
        log.interval_after = before.interval_seconds;
        log.ease_before = before.ease;
        log.ease_after = before.ease;
        log.elapsed_ms = event.elapsed_ms;
        log.recall_ms = event.recall_ms;
        log.answer_ms = event.answer_ms;
        log.scheduler_version = kSchedulerVersion;
        log.applied = false;
        log.source = "tv";
        log.device_id = device.id;

        auto tx = Transaction::begin(*db_);
        if (!tx) {
            return Result<RemoteReviewResult>::fail(tx.error());
        }
        if (auto status = study_->insert_log(log); !status) {
            return Result<RemoteReviewResult>::fail(status.error());
        }
        if (auto status = tx->commit(); !status) {
            return Result<RemoteReviewResult>::fail(status.error());
        }
        result.status = "history_only";
        result.due_at = before.due_at;
        result.state = before.state;
        result.message = "这次评分只记入历史";
        return Result<RemoteReviewResult>::ok(std::move(result));
    }

    const StudyState before = hydrated->state;
    auto transition =
        apply_review(before, event.rating, at, profile->settings.max_interval_days,
                     random_jitter());
    if (!transition) {
        return Result<RemoteReviewResult>::fail(transition.error());
    }
    StudyState after = before;
    after.state = transition->state;
    after.step = transition->step;
    after.interval_seconds = transition->interval_seconds;
    after.ease = transition->ease;
    after.lapses = transition->lapses;
    after.reps = transition->reps;
    after.due_at = transition->due_at;
    after.last_reviewed_at = transition->last_reviewed_at;
    after.scheduler_version = kSchedulerVersion;
    after.updated_at = transition->last_reviewed_at;

    ReviewLog log;
    log.id = event.event_id;
    log.session_id = lease.id;
    log.session_item_id = event.item_id;
    log.card_id = before.card_id;
    log.profile_id = lease.profile_id;
    log.group_id = lease.group_id;
    // Device time is recorded for history; scheduling still uses `at`.
    log.reviewed_at =
        event.reviewed_at && *event.reviewed_at > 0 ? *event.reviewed_at : at;
    log.local_date = local_day;
    log.rating = event.rating;
    log.prompt_kind = event.prompt;
    log.due_after = transition->due_at;
    log.state_before = before.state;
    log.state_after = after.state;
    log.interval_before = before.interval_seconds;
    log.interval_after = after.interval_seconds;
    log.ease_before = before.ease;
    log.ease_after = after.ease;
    log.elapsed_ms = event.elapsed_ms;
    log.recall_ms = event.recall_ms;
    log.answer_ms = event.answer_ms;
    log.scheduler_version = kSchedulerVersion;
    log.applied = true;
    log.source = "tv";
    log.device_id = device.id;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<RemoteReviewResult>::fail(tx.error());
    }
    if (auto status = study_->update_state(after); !status) {
        return Result<RemoteReviewResult>::fail(status.error());
    }
    if (auto status = study_->insert_log(log); !status) {
        return Result<RemoteReviewResult>::fail(status.error());
    }
    if (introduced) {
        if (auto status = study_->increment_daily(profile->id, local_day, 1); !status) {
            return Result<RemoteReviewResult>::fail(status.error());
        }
    }
    if (auto status = tx->commit(); !status) {
        return Result<RemoteReviewResult>::fail(status.error());
    }

    result.status = "applied";
    result.due_at = transition->due_at;
    result.state = after.state;
    result.message = "已记录";
    return Result<RemoteReviewResult>::ok(std::move(result));
}

Result<RemoteReviewOutcome> Core::sync_submit_events(
    const std::string& device_id, const std::string& lease_id,
    const std::vector<RemoteReviewEvent>& events) {
    auto device = sync_->device(device_id);
    if (!device || device->revoked_at) {
        return Result<RemoteReviewOutcome>::fail(ErrorCode::kNotFound, "这台电视尚未配对");
    }
    auto lease = sync_->lease(lease_id);
    if (!lease) {
        RemoteReviewOutcome outcome;
        for (const auto& event : events) {
            RemoteReviewResult result;
            result.event_id = event.event_id;
            result.status = "rejected";
            result.message = "找不到这次电视复习，请刷新";
            outcome.results.push_back(std::move(result));
        }
        return Result<RemoteReviewOutcome>::ok(std::move(outcome));
    }
    if (lease->device_id != device_id) {
        // The lease belongs to another device: the TV was revoked and paired
        // again, or another TV forced a takeover. Answer each event with
        // `rejected` (sync-protocol 252) so the client can drop it instead of
        // retrying the whole request forever against a 404.
        RemoteReviewOutcome outcome;
        for (const auto& event : events) {
            RemoteReviewResult result;
            result.event_id = event.event_id;
            result.status = "rejected";
            result.message = "这次电视复习已经失效，请刷新";
            outcome.results.push_back(std::move(result));
        }
        return Result<RemoteReviewOutcome>::ok(std::move(outcome));
    }
    const Timestamp at = now();
    const std::string day = local_date(at);
    const auto batch_json = sync_->lease_batch_json(lease_id);
    RemoteReviewOutcome outcome;
    for (const auto& event : events) {
        auto result =
            apply_remote_event(*device, *lease, batch_json, event, at, day);
        if (!result) {
            return Result<RemoteReviewOutcome>::fail(result.error());
        }
        outcome.results.push_back(std::move(*result));
    }
    return Result<RemoteReviewOutcome>::ok(std::move(outcome));
}

Result<Core::SyncMedia> Core::sync_media(const std::string& device_id,
                                         const CardId& card_id, const std::string& kind) {
    auto device = sync_->device(device_id);
    if (!device || device->revoked_at) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "这台电视尚未配对");
    }
    auto target = sync_shared_target();
    if (!target) {
        return Result<SyncMedia>::fail(target.error());
    }
    if (kind != "image" && kind != "audio" && kind != "speech") {
        return Result<SyncMedia>::fail(ErrorCode::kInvalidArgument, "未知的媒体类型");
    }
    auto card = cards_->get(target->first.id, card_id);
    if (!card || card->card.group_id != target->second.id) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "找不到这张卡");
    }
    if (kind == "speech") {
        // Generated clips live under the generation's speech cache and are
        // regenerated on demand; there is no media row for them.
        return ensure_speech(target->first, card->card.term);
    }
    const auto relative = kind == "image" ? card->card.image_path : card->card.audio_path;
    if (!relative) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "这张卡没有对应的媒体");
    }
    if (!has_sync_media(*media_, relative)) {
        return Result<SyncMedia>::fail(ErrorCode::kNotFound, "媒体文件已经不见了");
    }
    SyncMedia media;
    media.absolute_path = media_->absolute_path(*relative);
    auto records = media_rows_->list_for_card(target->first.id, card_id);
    if (records) {
        for (const auto& record : *records) {
            if (record.relative_path == *relative) {
                media.mime = record.mime;
                media.bytes = record.bytes;
                media.sha256 = record.sha256;
                break;
            }
        }
    }
    if (media.mime.empty()) {
        media.mime = MediaStore::mime_for_path(*relative);
    }
    if (media.bytes == 0) {
        std::error_code error;
        media.bytes = static_cast<std::int64_t>(fs::file_size(media.absolute_path, error));
        if (error) media.bytes = 0;
    }
    if (media.sha256.empty()) {
        auto hash = media_->file_sha256(*relative);
        if (hash) media.sha256 = *hash;
    }
    return Result<SyncMedia>::ok(std::move(media));
}

Result<SyncAdminStatus> Core::sync_admin_status() {
    SyncAdminStatus status;
    status.settings = sync_settings();
    status.port = status.settings.port;
    auto devices = sync_->devices();
    if (!devices) {
        return Result<SyncAdminStatus>::fail(devices.error());
    }
    status.devices = std::move(*devices);
    if (status.settings.profile_id) {
        auto profile = profiles_->get(*status.settings.profile_id);
        if (profile) {
            status.profile_name = profile->name;
        }
        if (status.settings.group_id) {
            auto group = groups_->get(*status.settings.profile_id, *status.settings.group_id);
            if (group) status.group_name = group->name;
        }
        status.active_lease = sync_->active_lease(*status.settings.profile_id, now());
        if (status.active_lease) {
            status.batch_card_count = status.active_lease->card_count;
        }
    }
    return Result<SyncAdminStatus>::ok(std::move(status));
}

}  // namespace ws
