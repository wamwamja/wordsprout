#include "wordsprout/app/core.h"

#include <sqlite3.h>

#include <algorithm>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <random>

#include "nlohmann/json.hpp"
#include "wordsprout/common/ids.h"
#include "wordsprout/common/strings.h"
#include "wordsprout/domain/scheduler.h"
#include "wordsprout/domain/settings_json.h"
#include "wordsprout/domain/validation.h"
#include "wordsprout/infra/schema.h"
#include "wordsprout/infra/speech.h"

namespace fs = std::filesystem;

namespace ws {
namespace {

std::string snapshot_name(const std::string& prefix, const std::string& local_date,
                          const std::string& suffix) {
    return prefix + "-" + local_date + suffix + ".db";
}

}  // namespace

Core::Core(CoreOptions options)
    : options_(std::move(options)),
      app_version_(options_.app_version),
      clock_(options_.clock),
      jitter_(options_.jitter),
      speech_(options_.speech) {
    if (!clock_) {
        clock_ = [] { return system_now_ms(); };
    }
    if (!speech_.available || !speech_.synthesize) {
        speech_ = default_speech_provider();
    }
    if (!jitter_) {
        jitter_ = [] {
            static thread_local std::mt19937_64 engine([] {
                std::random_device device;
                std::seed_seq seed{device(), device(), device(), device()};
                return std::mt19937_64(seed);
            }());
            std::uniform_real_distribution<double> distribution(0.9, 1.1);
            return distribution(engine);
        };
    }
    if (options_.calendar) {
        // Calendar injection is handled by daily_snapshot_if_needed via
        // options_.calendar; nothing to copy here.
    }
}

Core::~Core() = default;

Result<std::unique_ptr<Core>> Core::open(CoreOptions options) {
    auto core = std::unique_ptr<Core>(new Core(std::move(options)));
    if (auto status = core->initialize(); !status) {
        return Result<std::unique_ptr<Core>>::fail(status.error());
    }
    return Result<std::unique_ptr<Core>>::ok(std::move(core));
}

Status Core::initialize() {
    if (options_.data_root.empty()) {
        return Status::fail(ErrorCode::kInvalidArgument, "数据目录不能为空");
    }
    auto paths = AppPaths::create(options_.data_root);
    if (!paths) {
        return Status::fail(paths.error());
    }
    paths_ = std::move(*paths);

    if (options_.acquire_lock) {
        auto lock = FileLock::acquire(paths_.lock_path());
        if (!lock) {
            return Status::fail(lock.error());
        }
        lock_ = std::make_unique<FileLock>(std::move(*lock));
    }

    if (auto status = recover_interrupted_restore(); !status) {
        return status;
    }
    auto generation = paths_.ensure_generation();
    if (!generation) {
        return Status::fail(generation.error());
    }
    generation_ = *generation;

    if (auto status = open_database(); !status) {
        return enter_degraded(status.error());
    }
    if (auto status = ensure_meta(); !status) {
        return enter_degraded(status.error());
    }
    daily_snapshot_if_needed();
    return Status::ok();
}

Status Core::enter_degraded(const Error& error) {
    // No database means no repositories: drop anything open_database() had
    // already built, then keep the paths/lock so backup recovery still works.
    db_.reset();
    profiles_.reset();
    groups_.reset();
    cards_.reset();
    study_.reset();
    inbox_.reset();
    sync_.reset();
    media_rows_.reset();
    meta_.reset();
    media_.reset();
    sessions_.clear();
    media_cache_.clear();
    degraded_ = true;
    recovery_reason_ = error.message;
    if (!error.detail.empty()) {
        recovery_reason_ += "（" + error.detail + "）";
    }
    return Status::ok();
}

Status Core::open_database() {
    auto database = Database::open(paths_.database_path(generation_));
    if (!database) {
        return Status::fail(database.error());
    }
    db_ = std::make_unique<Database>(std::move(*database));
    if (auto status = db_->configure(); !status) {
        return status;
    }
    auto version = read_user_version(*db_);
    if (!version) {
        return Status::fail(version.error());
    }
    if (*version > kCurrentSchemaVersion) {
        return Status::fail(ErrorCode::kUnsupported,
                            "这个数据库由更新版本的词芽创建，请先升级应用");
    }
    if (*version > 0 && *version < kCurrentSchemaVersion) {
        std::error_code error;
        fs::create_directories(paths_.migration_snapshots_dir(), error);
        if (!error) {
            const std::string target =
                (fs::path(paths_.migration_snapshots_dir()) /
                 snapshot_name("pre-migration-v" + std::to_string(*version), local_date(now()), ""))
                    .string();
            if (auto status = snapshot_database_to(target); !status) {
                return status;
            }
        }
    }
    if (auto status = migrate(*db_); !status) {
        return status;
    }
    if (auto status = db_->checkpoint(); !status) {
        // A checkpoint failure is not fatal; backups use the online API.
    }

    profiles_ = std::make_unique<ProfileRepository>(*db_);
    groups_ = std::make_unique<GroupRepository>(*db_);
    cards_ = std::make_unique<CardRepository>(*db_);
    study_ = std::make_unique<StudyRepository>(*db_);
    inbox_ = std::make_unique<InboxRepository>(*db_);
    sync_ = std::make_unique<SyncRepository>(*db_);
    media_rows_ = std::make_unique<MediaRepository>(*db_);
    meta_ = std::make_unique<MetaRepository>(*db_);
    media_ = std::make_unique<MediaStore>(paths_, generation_);

    if (auto status = ensure_meta(); !status) {
        return status;
    }
    if (!options_.dictionary_path.empty()) {
        if (auto status = open_dictionary(options_.dictionary_path); !status) {
            last_warning_ = status.error().message;
        }
    }
    return Status::ok();
}

Status Core::recover_interrupted_restore() {
    const fs::path journal_path(paths_.restore_journal_path());
    std::error_code error;
    if (!fs::exists(journal_path, error)) {
        return Status::ok();
    }
    nlohmann::json journal;
    {
        std::ifstream stream(journal_path);
        if (stream) {
            journal = nlohmann::json::parse(stream, nullptr, false);
        }
    }
    const std::string from = journal.is_object() && journal.contains("from") &&
                                     journal["from"].is_string()
                                 ? journal["from"].get<std::string>()
                                 : std::string();
    const std::string to = journal.is_object() && journal.contains("to") &&
                                   journal["to"].is_string()
                               ? journal["to"].get<std::string>()
                               : std::string();

    // A generation counts as usable only when its database passes SQLite's
    // integrity check and has a schema this build understands (6.8).
    const auto generation_is_usable = [this](const std::string& generation) -> bool {
        if (!looks_like_uuid(generation)) {
            return false;
        }
        const fs::path db_path =
            fs::path(paths_.generation_dir(generation)) / "wordsprout.db";
        std::error_code error;
        if (!fs::is_regular_file(db_path, error)) {
            return false;
        }
        auto db = Database::open_read_only(db_path.string());
        if (!db) {
            return false;
        }
        auto check = db->prepare("PRAGMA integrity_check;");
        if (!check) {
            return false;
        }
        auto row = check->step();
        if (!row || !*row || check->text(0) != "ok") {
            return false;
        }
        auto version = read_user_version(*db);
        return version.has_value() && *version >= 1 && *version <= kCurrentSchemaVersion;
    };

    std::string current;
    if (auto pointer = paths_.read_current_generation(); pointer) {
        current = *pointer;
    }

    if (!to.empty() && current == to) {
        if (!generation_is_usable(to)) {
            if (!from.empty() && generation_is_usable(from)) {
                paths_.write_current_generation(from);
                paths_.remove_tree(paths_.generation_dir(to));
            } else {
                return Status::fail(ErrorCode::kBackupInvalid,
                                    "恢复未完成，且原数据目录不可用");
            }
        }
    } else if (!to.empty() && current != to) {
        // The pointer never switched (or the new directory is unreadable):
        // keep using the old generation and discard the staged target.
        if (!from.empty() && generation_is_usable(from) && current.empty()) {
            paths_.write_current_generation(from);
        }
        if (!to.empty()) {
            paths_.remove_tree(paths_.generation_dir(to));
        }
    }
    fs::remove(journal_path, error);
    // Clean leftovers from interrupted staging.
    for (const auto& entry : fs::directory_iterator(paths_.data_root(), error)) {
        if (entry.is_directory() &&
            starts_with(entry.path().filename().string(), ".stage-")) {
            paths_.remove_tree(entry.path().string());
        }
    }
    return Status::ok();
}

Status Core::ensure_meta() {
    if (auto status = meta_->set_meta("app_version", app_version_); !status) {
        return status;
    }
    if (!meta_->get_meta("created_at")) {
        if (auto status = meta_->set_meta("created_at", std::to_string(now())); !status) {
            return status;
        }
    }
    meta_->device_id();
    if (!meta_->get_meta("device_name")) {
        if (auto status = meta_->set_meta("device_name", kDefaultDeviceName); !status) {
            return status;
        }
    }
    if (!meta_->get_setting("schema_version")) {
        if (auto status =
                meta_->set_setting("schema_version", std::to_string(kCurrentSchemaVersion));
            !status) {
            return status;
        }
    }
    return Status::ok();
}

Timestamp Core::now() const { return clock_(); }

std::string Core::local_date(Timestamp at) const {
    if (options_.calendar) {
        return options_.calendar->local_date(at);
    }
    SystemCalendar calendar;
    return calendar.local_date(at);
}

std::string Core::device_id() { return meta_->device_id(); }

std::string Core::device_name() {
    auto value = meta_->get_meta("device_name");
    const std::string name = value ? trim(*value) : std::string();
    return name.empty() ? std::string(kDefaultDeviceName) : name;
}

Status Core::set_device_name(const std::string& name) {
    const std::string trimmed = trim(name);
    const std::size_t chars = static_cast<std::size_t>(
        std::count_if(trimmed.begin(), trimmed.end(),
                      [](unsigned char c) { return (c & 0xC0) != 0x80; }));
    if (trimmed.empty() || chars == 0) {
        return Status::fail(ErrorCode::kInvalidArgument, "设备名称不能为空");
    }
    if (chars > 32) {
        return Status::fail(ErrorCode::kInvalidArgument, "设备名称不能超过 32 个字符");
    }
    const bool control = std::any_of(trimmed.begin(), trimmed.end(), [](unsigned char c) {
        return (c < 0x20 && c != '\t') || c == 0x7F;
    });
    if (control) {
        return Status::fail(ErrorCode::kInvalidArgument, "设备名称包含无法识别的字符");
    }
    return meta_->set_meta("device_name", trimmed);
}

std::string Core::media_absolute_path(const std::string& relative) const {
    if (relative.empty()) {
        return {};
    }
    return media_->absolute_path(relative);
}

bool Core::media_exists(const std::string& relative) {
    return cached_media_exists(relative);
}

bool Core::cached_media_exists(const std::string& relative) {
    if (relative.empty()) {
        return false;
    }
    // Always confirm with the filesystem: media can be removed or repaired
    // outside the app (for example after restoring a snapshot). The cache only
    // records the latest observation for diagnostics.
    const bool exists = media_->exists(relative);
    media_cache_[relative] = exists;
    return exists;
}

void Core::invalidate_media_cache() { media_cache_.clear(); }

Result<CardView> Core::hydrate(CardView view, const ProfileSettings& settings) {
    if (view.card.image_path) {
        view.image_missing = !cached_media_exists(*view.card.image_path);
        for (const char* extension : {".thumb.jpg", ".thumb.png", ".thumb.webp"}) {
            const std::string candidate = *view.card.image_path + extension;
            if (cached_media_exists(candidate)) {
                view.image_thumb_path = candidate;
                break;
            }
        }
    }
    if (view.card.audio_path) {
        view.audio_missing = !cached_media_exists(*view.card.audio_path);
    }
    view.paused = view.state.paused_at.has_value();
    view.stage = stage_of(view.state);
    view.needs_care = is_needs_care(view.state);
    const auto prompt = prompt_for(settings, view.card, !view.image_missing);
    if (prompt) {
        view.prompt = *prompt;
        view.usable = true;
    } else {
        view.usable = false;
    }
    return Result<CardView>::ok(std::move(view));
}

Result<std::vector<CardView>> Core::hydrate_all(std::vector<CardView> views,
                                                const ProfileSettings& settings) {
    for (auto& view : views) {
        auto hydrated = hydrate(std::move(view), settings);
        if (!hydrated) {
            return Result<std::vector<CardView>>::fail(hydrated.error());
        }
        view = std::move(*hydrated);
    }
    return Result<std::vector<CardView>>::ok(std::move(views));
}

Result<Profile> Core::require_active_profile(const ProfileId& profile_id) {
    auto profile = profiles_->get(profile_id);
    if (!profile) {
        return profile;
    }
    if (profile->archived_at) {
        return Result<Profile>::fail(ErrorCode::kArchived, "这个档案已经归档");
    }
    return profile;
}

Result<Group> Core::require_active_group(const ProfileId& profile_id, const GroupId& group_id) {
    auto group = groups_->get(profile_id, group_id);
    if (!group) {
        return group;
    }
    if (group->archived_at) {
        return Result<Group>::fail(ErrorCode::kArchived, "这个分组已经归档");
    }
    return group;
}

Result<CardView> Core::require_active_card(const ProfileId& profile_id, const CardId& card_id) {
    auto card = cards_->get(profile_id, card_id);
    if (!card) {
        return card;
    }
    if (card->card.archived_at) {
        return Result<CardView>::fail(ErrorCode::kArchived, "这条记忆已经归档");
    }
    return card;
}

// ---------------------------------------------------------------------------
// Profiles
// ---------------------------------------------------------------------------

Result<std::vector<ProfileSummary>> Core::profiles() {
    auto list = profiles_->list(false);
    if (!list) {
        return Result<std::vector<ProfileSummary>>::fail(list.error());
    }
    std::vector<ProfileSummary> summaries;
    for (auto& profile : *list) {
        ProfileSummary summary;
        summary.profile = std::move(profile);
        auto group_count = groups_->count(summary.profile.id);
        if (!group_count) {
            return Result<std::vector<ProfileSummary>>::fail(group_count.error());
        }
        summary.group_count = *group_count;
        auto card_count = cards_->total_count(summary.profile.id);
        if (!card_count) {
            return Result<std::vector<ProfileSummary>>::fail(card_count.error());
        }
        summary.card_count = *card_count;
        summaries.push_back(std::move(summary));
    }
    return Result<std::vector<ProfileSummary>>::ok(std::move(summaries));
}

Result<Profile> Core::profile(const ProfileId& id) {
    return require_active_profile(id);
}

Result<Profile> Core::create_profile(const std::string& name, const std::string& avatar,
                                     ProfileMode mode) {
    if (auto status = validate_profile_name(name); !status) {
        return Result<Profile>::fail(status.error());
    }
    const std::string trimmed_avatar = trim(avatar);
    if (trimmed_avatar.empty() || trimmed_avatar.size() > 32) {
        return Result<Profile>::fail(ErrorCode::kInvalidArgument, "请选择一个头像");
    }
    auto count = profiles_->active_count();
    if (!count) {
        return Result<Profile>::fail(count.error());
    }
    if (*count >= kMaxProfiles) {
        return Result<Profile>::fail(ErrorCode::kLimitExceeded,
                                     "最多只能创建 6 个档案");
    }
    const Timestamp at = now();
    Profile profile;
    profile.id = new_uuid_v7();
    profile.name = trim(name);
    profile.avatar = trimmed_avatar;
    profile.mode = mode;
    profile.settings = default_settings(mode);
    profile.created_at = at;
    profile.updated_at = at;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<Profile>::fail(tx.error());
    }
    auto created = profiles_->create(profile);
    if (!created) {
        return created;
    }
    if (auto status = tx->commit(); !status) {
        return Result<Profile>::fail(status.error());
    }
    return created;
}

Result<Profile> Core::update_profile(const Profile& input) {
    auto existing = require_active_profile(input.id);
    if (!existing) {
        return existing;
    }
    if (auto status = validate_profile_name(input.name); !status) {
        return Result<Profile>::fail(status.error());
    }
    const std::string avatar = trim(input.avatar);
    if (avatar.empty() || avatar.size() > 32) {
        return Result<Profile>::fail(ErrorCode::kInvalidArgument, "请选择一个头像");
    }
    if (auto status = validate_settings(input.settings); !status) {
        return Result<Profile>::fail(status.error());
    }
    if (input.active_group_id) {
        auto group = require_active_group(input.id, *input.active_group_id);
        if (!group) {
            return Result<Profile>::fail(group.error());
        }
    }
    Profile updated = *existing;
    updated.name = trim(input.name);
    updated.avatar = avatar;
    updated.mode = input.mode;
    updated.active_group_id = input.active_group_id;
    updated.settings = input.settings;
    updated.updated_at = now();
    return profiles_->update(updated);
}

Result<Profile> Core::set_active_group(const ProfileId& profile_id,
                                       const std::optional<GroupId>& group_id) {
    auto existing = require_active_profile(profile_id);
    if (!existing) {
        return existing;
    }
    if (group_id) {
        auto group = require_active_group(profile_id, *group_id);
        if (!group) {
            return Result<Profile>::fail(group.error());
        }
    }
    Profile updated = *existing;
    updated.active_group_id = group_id;
    updated.updated_at = now();
    return profiles_->update(updated);
}

Status Core::delete_profile(const ProfileId& profile_id, const std::string& confirm_name) {
    auto existing = profiles_->get(profile_id);
    if (!existing) {
        return Status::fail(existing.error());
    }
    if (trim(confirm_name) != existing->name) {
        return Status::fail(ErrorCode::kInvalidArgument, "请完整输入档案名以确认删除");
    }
    auto all_media = media_rows_->list_all();
    if (!all_media) {
        return Status::fail(all_media.error());
    }
    std::vector<std::string> files;
    for (const auto& row : *all_media) {
        if (row.profile_id == profile_id) {
            files.push_back(row.relative_path);
        }
    }
    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Status::fail(tx.error());
    }
    if (auto status = profiles_->remove(profile_id); !status) {
        return status;
    }
    if (auto status = tx->commit(); !status) {
        return status;
    }
    for (const auto& path : files) {
        media_->remove(path);
    }
    paths_.remove_tree((fs::path(paths_.media_root(generation_)) / profile_id).string());
    invalidate_media_cache();
    sessions_.clear();
    return Status::ok();
}

// ---------------------------------------------------------------------------
// Groups
// ---------------------------------------------------------------------------

Result<std::vector<GroupSummary>> Core::groups(const ProfileId& profile_id,
                                               bool include_archived) {
    if (auto active = require_active_profile(profile_id); !active) {
        return Result<std::vector<GroupSummary>>::fail(active.error());
    }
    const Timestamp at = now();
    auto summaries = groups_->summaries(profile_id, at, include_archived);
    if (!summaries) {
        return Result<std::vector<GroupSummary>>::fail(summaries.error());
    }
    // Keep the count on the home page identical to what starting a review for
    // that group would pick: exclude paused cards, cards that have never been
    // learned and cards without usable prompt material.
    for (auto& summary : *summaries) {
        auto due = usable_due_count(profile_id, summary.group.id, at);
        if (!due) {
            return Result<std::vector<GroupSummary>>::fail(due.error());
        }
        summary.due_count = *due;
    }
    return Result<std::vector<GroupSummary>>::ok(std::move(*summaries));
}

Result<Group> Core::group(const ProfileId& profile_id, const GroupId& group_id,
                          bool include_archived) {
    return groups_->get(profile_id, group_id, include_archived);
}

Result<Group> Core::create_group(const ProfileId& profile_id, const std::string& name,
                                 LearningType type) {
    if (type != LearningType::kEnWord) {
        return Result<Group>::fail(ErrorCode::kUnsupported,
                                   "v1 只支持英语单词分组，汉字和词组会在后续版本加入");
    }
    if (auto status = validate_group_name(name); !status) {
        return Result<Group>::fail(status.error());
    }
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<Group>::fail(active.error());
    }
    const std::string trimmed = trim(name);
    auto existing_groups = groups_->list(profile_id, false);
    if (!existing_groups) {
        return Result<Group>::fail(existing_groups.error());
    }
    for (const auto& item : *existing_groups) {
        if (item.name == trimmed) {
            return Result<Group>::fail(ErrorCode::kDuplicate, "已经有同名的分组了");
        }
    }
    const Timestamp at = now();
    Group group;
    group.id = new_uuid_v7();
    group.profile_id = profile_id;
    group.name = trimmed;
    group.learning_type = LearningType::kEnWord;
    group.created_at = at;
    group.updated_at = at;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<Group>::fail(tx.error());
    }
    auto created = groups_->create(group);
    if (!created) {
        return created;
    }
    if (!active->active_group_id) {
        Profile updated = *active;
        updated.active_group_id = created->id;
        updated.updated_at = at;
        if (auto status = profiles_->update(updated); !status) {
            return Result<Group>::fail(status.error());
        }
    }
    if (auto status = tx->commit(); !status) {
        return Result<Group>::fail(status.error());
    }
    return created;
}

Result<Group> Core::rename_group(const ProfileId& profile_id, const GroupId& group_id,
                                 const std::string& name) {
    if (auto status = validate_group_name(name); !status) {
        return Result<Group>::fail(status.error());
    }
    if (auto active = require_active_group(profile_id, group_id); !active) {
        return Result<Group>::fail(active.error());
    }
    const std::string trimmed = trim(name);
    auto existing_groups = groups_->list(profile_id, false);
    if (!existing_groups) {
        return Result<Group>::fail(existing_groups.error());
    }
    for (const auto& item : *existing_groups) {
        if (item.id != group_id && item.name == trimmed) {
            return Result<Group>::fail(ErrorCode::kDuplicate, "已经有同名的分组了");
        }
    }
    return groups_->rename(profile_id, group_id, trimmed, now());
}

Status Core::archive_group(const ProfileId& profile_id, const GroupId& group_id) {
    auto active = require_active_group(profile_id, group_id);
    if (!active) {
        return Status::fail(active.error());
    }
    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Status::fail(tx.error());
    }
    if (auto status = groups_->archive(profile_id, group_id, now()); !status) {
        return status;
    }
    auto profile = profiles_->get(profile_id);
    if (!profile) {
        return Status::fail(profile.error());
    }
    if (profile->active_group_id && *profile->active_group_id == group_id) {
        auto remaining = groups_->list(profile_id, false);
        if (!remaining) {
            return Status::fail(remaining.error());
        }
        std::optional<GroupId> next;
        for (const auto& item : *remaining) {
            if (item.id != group_id) {
                next = item.id;
                break;
            }
        }
        Profile updated = *profile;
        updated.active_group_id = next;
        updated.updated_at = now();
        if (auto status = profiles_->update(updated); !status) {
            return Status::fail(status.error());
        }
    }
    return tx->commit();
}

Status Core::restore_group(const ProfileId& profile_id, const GroupId& group_id) {
    auto group = groups_->get(profile_id, group_id);
    if (!group) {
        return Status::fail(group.error());
    }
    if (!group->archived_at) {
        return Status::fail(ErrorCode::kInvalidState, "这个分组没有被归档");
    }
    auto existing_groups = groups_->list(profile_id, false);
    if (!existing_groups) {
        return Status::fail(existing_groups.error());
    }
    for (const auto& item : *existing_groups) {
        if (item.name == group->name) {
            return Status::fail(ErrorCode::kDuplicate, "已经有同名的分组了");
        }
    }
    return groups_->restore(profile_id, group_id, now());
}

Status Core::delete_group(const ProfileId& profile_id, const GroupId& group_id) {
    auto group = groups_->get(profile_id, group_id);
    if (!group) {
        return Status::fail(group.error());
    }
    if (!group->archived_at) {
        return Status::fail(ErrorCode::kInvalidState, "请先归档分组，再永久删除");
    }
    auto all_media = media_rows_->list_all();
    if (!all_media) {
        return Status::fail(all_media.error());
    }
    std::vector<std::string> files;
    for (const auto& row : *all_media) {
        if (row.profile_id == profile_id && row.group_id == group_id) {
            files.push_back(row.relative_path);
        }
    }
    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Status::fail(tx.error());
    }
    if (auto status = groups_->remove(profile_id, group_id); !status) {
        return status;
    }
    if (auto status = tx->commit(); !status) {
        return status;
    }
    for (const auto& path : files) {
        media_->remove(path);
    }
    invalidate_media_cache();
    sessions_.clear();
    return Status::ok();
}

}  // namespace ws
