#include "wordsprout/app/core.h"

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <utility>

#include "wordsprout/common/strings.h"
#include "wordsprout/domain/scheduler.h"
#include "wordsprout/domain/validation.h"

namespace ws {
namespace {

MediaRecord media_record(const ProfileId& profile, const GroupId& group, const CardId& card,
                         const MediaStore::ImportedFile& file, Timestamp at) {
    MediaRecord record;
    record.id = new_uuid_v7();
    record.profile_id = profile;
    record.group_id = group;
    record.card_id = card;
    record.relative_path = file.relative_path;
    record.sha256 = file.sha256;
    record.mime = file.mime;
    record.bytes = file.bytes;
    record.created_at = at;
    return record;
}

}  // namespace

Result<CardView> Core::card(const ProfileId& profile_id, const CardId& card_id,
                            bool include_archived) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<CardView>::fail(active.error());
    }
    auto view = cards_->get(profile_id, card_id, include_archived);
    if (!view) {
        return view;
    }
    return hydrate(std::move(*view), active->settings);
}

Result<std::vector<CardView>> Core::cards(const ProfileId& profile_id,
                                          const std::optional<GroupId>& group_id,
                                          const CardQuery& query) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<std::vector<CardView>>::fail(active.error());
    }
    if (group_id) {
        auto group = groups_->get(profile_id, *group_id);
        if (!group) {
            return Result<std::vector<CardView>>::fail(group.error());
        }
    }
    auto list = cards_->list(profile_id, group_id, query);
    if (!list) {
        return Result<std::vector<CardView>>::fail(list.error());
    }
    return hydrate_all(std::move(*list), active->settings);
}

Result<GardenBrowse> Core::browse_cards(const ProfileId& profile_id,
                                       const std::optional<GroupId>& group_id,
                                       const CardQuery& query) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<GardenBrowse>::fail(active.error());
    }
    if (group_id) {
        auto group = groups_->get(profile_id, *group_id);
        if (!group) {
            return Result<GardenBrowse>::fail(group.error());
        }
    }
    auto browse = cards_->browse(profile_id, group_id, query);
    if (!browse) {
        return Result<GardenBrowse>::fail(browse.error());
    }
    auto hydrated = hydrate_all(std::move(browse->cards), active->settings);
    if (!hydrated) {
        return Result<GardenBrowse>::fail(hydrated.error());
    }
    browse->cards = std::move(*hydrated);
    return browse;
}

Result<CardView> Core::add_card(const ProfileId& profile_id, const CardDraft& draft) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<CardView>::fail(active.error());
    }
    auto group = require_active_group(profile_id, draft.group_id);
    if (!group) {
        return Result<CardView>::fail(group.error());
    }
    if (group->learning_type != LearningType::kEnWord) {
        return Result<CardView>::fail(ErrorCode::kUnsupported,
                                      "这个分组不是英语单词分组");
    }
    if (auto status = validate_card_draft(draft, false, false); !status) {
        return Result<CardView>::fail(status.error());
    }

    const std::string term = trim(draft.term);
    const std::string normalized = normalize_term(term);
    auto duplicate = cards_->find_active_by_term(profile_id, draft.group_id, normalized);
    if (duplicate) {
        return Result<CardView>::fail(
            ErrorCode::kDuplicate,
            "`" + term + "` 已经在当前分组里了。要打开它吗？", duplicate->card.id);
    }

    const Timestamp at = now();
    const CardId card_id = new_uuid_v7();
    std::vector<MediaStore::ImportedFile> imported;
    std::vector<MediaRecord> media;
    Card card;
    card.id = card_id;
    card.profile_id = profile_id;
    card.group_id = draft.group_id;
    card.term = term;
    card.term_normalized = normalized;
    card.reading = trim(draft.reading);
    card.meaning_zh = trim(draft.meaning_zh);
    card.example = trim(draft.example);
    card.source = trim(draft.source);
    card.note = trim(draft.note);
    card.created_at = at;
    card.updated_at = at;

    if (draft.image_source_path) {
        auto file = media_->import_image(profile_id, *draft.image_source_path);
        if (!file) {
            return Result<CardView>::fail(file.error());
        }
        imported.push_back(*file);
        media.push_back(media_record(profile_id, draft.group_id, card_id, *file, at));
        card.image_path = file->relative_path;
        if (draft.image_thumb_source_path) {
            auto thumb = media_->import_image_thumbnail(
                profile_id, *draft.image_thumb_source_path, *card.image_path);
            if (!thumb) {
                for (const auto& entry : imported) {
                    media_->remove(entry.relative_path);
                }
                return Result<CardView>::fail(thumb.error());
            }
            imported.push_back(*thumb);
            media.push_back(media_record(profile_id, draft.group_id, card_id, *thumb, at));
        }
    } else if (!trim(draft.image_emoji).empty()) {
        card.image_emoji = trim(draft.image_emoji);
    }
    if (draft.audio_source_path) {
        auto file = media_->import_audio(profile_id, *draft.audio_source_path);
        if (!file) {
            for (const auto& entry : imported) {
                media_->remove(entry.relative_path);
            }
            return Result<CardView>::fail(file.error());
        }
        imported.push_back(*file);
        media.push_back(media_record(profile_id, draft.group_id, card_id, *file, at));
        card.audio_path = file->relative_path;
    }

    StudyState state;
    state.card_id = card_id;
    state.profile_id = profile_id;
    state.group_id = draft.group_id;
    state.state = LearningState::kNew;
    state.interval_seconds = 0;
    state.ease = kInitialEase;
    state.scheduler_version = kSchedulerVersion;
    state.updated_at = at;

    const auto cleanup = [this, &imported] {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
    };

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        cleanup();
        return Result<CardView>::fail(tx.error());
    }
    auto created = cards_->create(card, state);
    if (!created) {
        cleanup();
        return Result<CardView>::fail(created.error());
    }
    for (const auto& record : media) {
        if (auto status = media_rows_->insert(record); !status) {
            cleanup();
            return Result<CardView>::fail(status.error());
        }
    }
    if (auto status = tx->commit(); !status) {
        cleanup();
        return Result<CardView>::fail(status.error());
    }
    invalidate_media_cache();
    auto view = cards_->get(profile_id, card_id);
    if (!view) {
        return Result<CardView>::fail(view.error());
    }
    return hydrate(std::move(*view), active->settings);
}

Result<CardView> Core::update_card(const ProfileId& profile_id, const CardId& card_id,
                                   const CardDraft& draft) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<CardView>::fail(active.error());
    }
    auto existing = require_active_card(profile_id, card_id);
    if (!existing) {
        return Result<CardView>::fail(existing.error());
    }
    auto group = groups_->get(profile_id, existing->card.group_id);
    if (!group) {
        return Result<CardView>::fail(group.error());
    }
    if (group->archived_at) {
        return Result<CardView>::fail(ErrorCode::kArchived, "这个分组已经归档");
    }
    if (draft.group_id != existing->card.group_id) {
        return Result<CardView>::fail(ErrorCode::kUnsupported,
                                      "v1 暂不支持把记忆移动到其他分组");
    }
    const bool existing_image_available =
        existing->card.image_path && cached_media_exists(*existing->card.image_path);
    const bool existing_audio_available =
        existing->card.audio_path && cached_media_exists(*existing->card.audio_path);
    if (auto status =
            validate_card_draft(draft, existing_image_available, existing_audio_available);
        !status) {
        return Result<CardView>::fail(status.error());
    }

    const std::string term = trim(draft.term);
    const std::string normalized = normalize_term(term);
    auto duplicate = cards_->find_active_by_term(profile_id, existing->card.group_id, normalized);
    if (duplicate && duplicate->card.id != card_id) {
        return Result<CardView>::fail(
            ErrorCode::kDuplicate,
            "`" + term + "` 已经在当前分组里了。要打开它吗？", duplicate->card.id);
    }

    const Timestamp at = now();
    Card updated = existing->card;
    updated.term = term;
    updated.term_normalized = normalized;
    updated.reading = trim(draft.reading);
    updated.meaning_zh = trim(draft.meaning_zh);
    updated.example = trim(draft.example);
    updated.source = trim(draft.source);
    updated.note = trim(draft.note);
    updated.updated_at = at;

    std::vector<MediaStore::ImportedFile> imported;
    std::vector<MediaRecord> media;
    const std::string emoji = trim(draft.image_emoji);

    if (draft.image_source_path) {
        auto file = media_->import_image(profile_id, *draft.image_source_path);
        if (!file) {
            return Result<CardView>::fail(file.error());
        }
        imported.push_back(*file);
        media.push_back(media_record(profile_id, updated.group_id, card_id, *file, at));
        updated.image_path = file->relative_path;
        updated.image_emoji = std::nullopt;
        if (draft.image_thumb_source_path) {
            auto thumb = media_->import_image_thumbnail(
                profile_id, *draft.image_thumb_source_path, *updated.image_path);
            if (!thumb) {
                for (const auto& entry : imported) {
                    media_->remove(entry.relative_path);
                }
                return Result<CardView>::fail(thumb.error());
            }
            imported.push_back(*thumb);
            media.push_back(media_record(profile_id, updated.group_id, card_id, *thumb, at));
        }
    } else if (!emoji.empty()) {
        updated.image_emoji = emoji;
        updated.image_path = std::nullopt;
    } else if (draft.keep_existing_image && existing->card.image_path) {
        updated.image_path = existing->card.image_path;
        updated.image_emoji = std::nullopt;
    } else {
        updated.image_path = std::nullopt;
        updated.image_emoji = std::nullopt;
    }

    if (draft.audio_source_path) {
        auto file = media_->import_audio(profile_id, *draft.audio_source_path);
        if (!file) {
            for (const auto& entry : imported) {
                media_->remove(entry.relative_path);
            }
            return Result<CardView>::fail(file.error());
        }
        imported.push_back(*file);
        media.push_back(media_record(profile_id, updated.group_id, card_id, *file, at));
        updated.audio_path = file->relative_path;
    } else if (draft.keep_existing_audio && existing->card.audio_path) {
        updated.audio_path = existing->card.audio_path;
    } else {
        updated.audio_path = std::nullopt;
    }

    // If a kept image is still present, keep its media index row too.
    if (updated.image_path && (!draft.image_source_path.has_value()) && draft.keep_existing_image) {
        auto rows = media_rows_->list_for_card(profile_id, card_id);
        if (!rows) {
            for (const auto& entry : imported) {
                media_->remove(entry.relative_path);
            }
            return Result<CardView>::fail(rows.error());
        }
        const std::string thumb_prefix = *updated.image_path + ".thumb.";
        for (const auto& row : *rows) {
            if (row.relative_path == *updated.image_path ||
                starts_with(row.relative_path, thumb_prefix)) {
                media.push_back(row);
            }
        }
    }
    if (updated.audio_path && (!draft.audio_source_path.has_value()) && draft.keep_existing_audio) {
        auto rows = media_rows_->list_for_card(profile_id, card_id);
        if (!rows) {
            for (const auto& entry : imported) {
                media_->remove(entry.relative_path);
            }
            return Result<CardView>::fail(rows.error());
        }
        for (const auto& row : *rows) {
            if (row.relative_path == *updated.audio_path) {
                media.push_back(row);
            }
        }
    }

    auto old_rows = media_rows_->list_for_card(profile_id, card_id);
    if (!old_rows) {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
        return Result<CardView>::fail(old_rows.error());
    }
    std::vector<std::string> old_paths;
    for (const auto& row : *old_rows) {
        old_paths.push_back(row.relative_path);
    }

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
        return Result<CardView>::fail(tx.error());
    }
    auto written = cards_->update(updated);
    if (!written) {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
        return Result<CardView>::fail(written.error());
    }
    if (auto status = media_rows_->replace_for_card(profile_id, card_id, media); !status) {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
        return Result<CardView>::fail(status.error());
    }
    if (auto status = tx->commit(); !status) {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
        return Result<CardView>::fail(status.error());
    }

    invalidate_media_cache();
    for (const auto& path : old_paths) {
        bool keep = false;
        for (const auto& record : media) {
            if (record.relative_path == path) {
                keep = true;
                break;
            }
        }
        if (!keep) {
            auto referenced = media_rows_->is_referenced(path);
            if (referenced && !*referenced) {
                media_->remove(path);
            }
        }
    }

    auto view = cards_->get(profile_id, card_id);
    if (!view) {
        return Result<CardView>::fail(view.error());
    }
    return hydrate(std::move(*view), active->settings);
}

Status Core::archive_card(const ProfileId& profile_id, const CardId& card_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Status::fail(active.error());
    }
    auto card = require_active_card(profile_id, card_id);
    if (!card) {
        return Status::fail(card.error());
    }
    return cards_->archive(profile_id, card_id, now());
}

Status Core::restore_card(const ProfileId& profile_id, const CardId& card_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Status::fail(active.error());
    }
    auto card = cards_->get(profile_id, card_id);
    if (!card) {
        return Status::fail(card.error());
    }
    if (!card->card.archived_at) {
        return Status::fail(ErrorCode::kInvalidState, "这条记忆没有被归档");
    }
    auto group = groups_->get(profile_id, card->card.group_id);
    if (!group) {
        return Status::fail(group.error());
    }
    if (group->archived_at) {
        return Status::fail(ErrorCode::kArchived, "请先恢复分组，再恢复这条记忆");
    }
    auto duplicate =
        cards_->find_active_by_term(profile_id, card->card.group_id, card->card.term_normalized);
    if (duplicate) {
        return Status::fail(ErrorCode::kConflict,
                            "这个分组里已经有 `" + card->card.term + "` 了，请先处理冲突");
    }
    return cards_->restore(profile_id, card_id, now());
}

Status Core::pause_card(const ProfileId& profile_id, const CardId& card_id) {
    auto card = require_active_card(profile_id, card_id);
    if (!card) {
        return Status::fail(card.error());
    }
    if (card->state.paused_at) {
        return Status::ok();
    }
    auto state = study_->state_for(profile_id, card_id);
    if (!state) {
        return Status::fail(state.error());
    }
    state->paused_at = now();
    state->updated_at = now();
    state->scheduler_version = kSchedulerVersion;
    return study_->update_state(*state);
}

Status Core::resume_card(const ProfileId& profile_id, const CardId& card_id) {
    auto card = require_active_card(profile_id, card_id);
    if (!card) {
        return Status::fail(card.error());
    }
    auto state = study_->state_for(profile_id, card_id);
    if (!state) {
        return Status::fail(state.error());
    }
    if (!state->paused_at) {
        return Status::ok();
    }
    state->paused_at = std::nullopt;
    state->updated_at = now();
    state->scheduler_version = kSchedulerVersion;
    return study_->update_state(*state);
}

Status Core::reset_card(const ProfileId& profile_id, const CardId& card_id) {
    auto card = require_active_card(profile_id, card_id);
    if (!card) {
        return Status::fail(card.error());
    }
    auto state = study_->state_for(profile_id, card_id);
    if (!state) {
        return Status::fail(state.error());
    }
    state->state = LearningState::kNew;
    state->paused_at = std::nullopt;
    state->due_at = std::nullopt;
    state->interval_seconds = 0;
    state->ease = kInitialEase;
    state->step = 0;
    state->reps = 0;
    state->lapses = 0;
    state->last_reviewed_at = std::nullopt;
    state->scheduler_version = kSchedulerVersion;
    state->updated_at = now();
    return study_->update_state(*state);
}

Status Core::delete_card(const ProfileId& profile_id, const CardId& card_id) {
    auto card = cards_->get(profile_id, card_id);
    if (!card) {
        return Status::fail(card.error());
    }
    if (!card->card.archived_at) {
        return Status::fail(ErrorCode::kInvalidState, "请先归档这条记忆，再永久删除");
    }
    auto rows = media_rows_->list_for_card(profile_id, card_id);
    if (!rows) {
        return Status::fail(rows.error());
    }
    std::vector<std::string> paths;
    for (const auto& row : *rows) {
        paths.push_back(row.relative_path);
    }
    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Status::fail(tx.error());
    }
    if (auto status = cards_->remove(profile_id, card_id); !status) {
        return status;
    }
    if (auto status = tx->commit(); !status) {
        return status;
    }
    for (const auto& path : paths) {
        media_->remove(path);
    }
    invalidate_media_cache();
    sessions_.clear();
    return Status::ok();
}

Result<CardView> Core::copy_card(const ProfileId& profile_id, const CardId& card_id,
                                  const ProfileId& target_profile_id,
                                  const GroupId& target_group_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<CardView>::fail(active.error());
    }
    auto source = require_active_card(profile_id, card_id);
    if (!source) {
        return Result<CardView>::fail(source.error());
    }
    auto source_group = require_active_group(profile_id, source->card.group_id);
    if (!source_group) {
        return Result<CardView>::fail(source_group.error());
    }
    auto target_profile = require_active_profile(target_profile_id);
    if (!target_profile) {
        return Result<CardView>::fail(target_profile.error());
    }
    auto target_group = require_active_group(target_profile_id, target_group_id);
    if (!target_group) {
        return Result<CardView>::fail(target_group.error());
    }
    if (target_group->learning_type != source_group->learning_type) {
        return Result<CardView>::fail(ErrorCode::kUnsupported,
                                      "只能复制到相同学习类型的分组");
    }
    if (target_profile_id == profile_id && target_group_id == source->card.group_id) {
        return Result<CardView>::fail(ErrorCode::kInvalidArgument,
                                      "请选择另一个分组，原分组里已经有这张卡了");
    }
    const std::string term = trim(source->card.term);
    const std::string normalized = normalize_term(term);
    auto duplicate =
        cards_->find_active_by_term(target_profile_id, target_group_id, normalized);
    if (duplicate) {
        return Result<CardView>::fail(
            ErrorCode::kDuplicate,
            "目标分组里已经有 `" + term + "` 了，已保留原来那张",
            duplicate->card.id);
    }

    const Timestamp at = now();
    const CardId new_card_id = new_uuid_v7();
    std::vector<MediaStore::ImportedFile> imported;
    std::vector<MediaRecord> media;
    const auto cleanup = [this, &imported] {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
    };

    Card card;
    card.id = new_card_id;
    card.profile_id = target_profile_id;
    card.group_id = target_group_id;
    card.term = term;
    card.term_normalized = normalized;
    card.reading = source->card.reading;
    card.meaning_zh = source->card.meaning_zh;
    card.example = source->card.example;
    card.source = source->card.source;
    // Personal notes stay with the source card; they are not shared content.
    card.created_at = at;
    card.updated_at = at;

    if (source->card.image_path) {
        const std::string absolute = media_->absolute_path(*source->card.image_path);
        if (!media_->exists(*source->card.image_path)) {
            return Result<CardView>::fail(ErrorCode::kIo,
                                          "原卡片的图片文件不见了，暂时不能复制",
                                          *source->card.image_path);
        }
        auto file = media_->import_image(target_profile_id, absolute);
        if (!file) {
            return Result<CardView>::fail(file.error());
        }
        imported.push_back(*file);
        media.push_back(
            media_record(target_profile_id, target_group_id, new_card_id, *file, at));
        card.image_path = file->relative_path;
        std::optional<std::string> source_thumb;
        for (const char* extension : {".thumb.jpg", ".thumb.png", ".thumb.webp"}) {
            const std::string candidate = *source->card.image_path + extension;
            if (media_->exists(candidate)) {
                source_thumb = candidate;
                break;
            }
        }
        if (source_thumb) {
            const std::string thumb_absolute = media_->absolute_path(*source_thumb);
            auto thumb = media_->import_image_thumbnail(target_profile_id, thumb_absolute,
                                                       *card.image_path);
            if (!thumb) {
                cleanup();
                return Result<CardView>::fail(thumb.error());
            }
            imported.push_back(*thumb);
            media.push_back(
                media_record(target_profile_id, target_group_id, new_card_id, *thumb, at));
        }
    } else if (source->card.image_emoji) {
        card.image_emoji = source->card.image_emoji;
    }
    if (source->card.audio_path) {
        const std::string absolute = media_->absolute_path(*source->card.audio_path);
        if (!media_->exists(*source->card.audio_path)) {
            cleanup();
            return Result<CardView>::fail(ErrorCode::kIo,
                                          "原卡片的录音文件不见了，暂时不能复制",
                                          *source->card.audio_path);
        }
        auto file = media_->import_audio(target_profile_id, absolute);
        if (!file) {
            cleanup();
            return Result<CardView>::fail(file.error());
        }
        imported.push_back(*file);
        media.push_back(
            media_record(target_profile_id, target_group_id, new_card_id, *file, at));
        card.audio_path = file->relative_path;
    }

    StudyState state;
    state.card_id = new_card_id;
    state.profile_id = target_profile_id;
    state.group_id = target_group_id;
    state.state = LearningState::kNew;
    state.interval_seconds = 0;
    state.ease = kInitialEase;
    state.scheduler_version = kSchedulerVersion;
    state.updated_at = at;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        cleanup();
        return Result<CardView>::fail(tx.error());
    }
    auto created = cards_->create(card, state);
    if (!created) {
        cleanup();
        return Result<CardView>::fail(created.error());
    }
    for (const auto& record : media) {
        if (auto status = media_rows_->insert(record); !status) {
            cleanup();
            return Result<CardView>::fail(status.error());
        }
    }
    if (auto status = tx->commit(); !status) {
        cleanup();
        return Result<CardView>::fail(status.error());
    }
    invalidate_media_cache();
    auto view = cards_->get(target_profile_id, new_card_id);
    if (!view) {
        return Result<CardView>::fail(view.error());
    }
    return hydrate(std::move(*view), target_profile->settings);
}

Result<std::vector<ReviewLog>> Core::card_history(const ProfileId& profile_id,
                                                  const CardId& card_id, int limit) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<std::vector<ReviewLog>>::fail(active.error());
    }
    auto card = cards_->get(profile_id, card_id);
    if (!card) {
        return Result<std::vector<ReviewLog>>::fail(card.error());
    }
    return study_->history(profile_id, card_id, limit);
}

Result<GardenSummary> Core::garden_summary(const ProfileId& profile_id,
                                           const std::optional<GroupId>& group_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<GardenSummary>::fail(active.error());
    }
    if (group_id) {
        auto group = groups_->get(profile_id, *group_id);
        if (!group) {
            return Result<GardenSummary>::fail(group.error());
        }
    }
    return study_->garden_summary(profile_id, group_id);
}

Result<ParentOverview> Core::parent_overview(const ProfileId& profile_id,
                                             const std::optional<GroupId>& group_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<ParentOverview>::fail(active.error());
    }
    if (group_id) {
        auto group = groups_->get(profile_id, *group_id);
        if (!group) {
            return Result<ParentOverview>::fail(group.error());
        }
    }
    const Timestamp at = now();
    ParentOverview overview;
    auto due = group_id ? usable_due_count(profile_id, *group_id, at)
                        : study_->due_count(profile_id, std::nullopt, at);
    if (!due) {
        return Result<ParentOverview>::fail(due.error());
    }
    overview.due_count = *due;
    overview.backlog_count = *due;
    overview.suggested_days =
        *due == 0 ? 0 : static_cast<int>(std::ceil(
                              static_cast<double>(*due) / active->settings.session_chunk));
    auto added = study_->added_since(profile_id, group_id, at - 7 * kDayMs);
    if (!added) {
        return Result<ParentOverview>::fail(added.error());
    }
    overview.added_this_week = *added;
    auto pending = study_->new_count(profile_id, group_id);
    if (!pending) {
        return Result<ParentOverview>::fail(pending.error());
    }
    overview.pending_count = *pending;

    auto garden = study_->garden_summary(profile_id, group_id);
    if (!garden) {
        return Result<ParentOverview>::fail(garden.error());
    }
    overview.total_count = garden->total_count;
    overview.needs_care_count = garden->needs_care_count;

    CardQuery recent_query;
    recent_query.limit = 5;
    recent_query.sort = "recent";
    auto recent = cards_->list(profile_id, group_id, recent_query);
    if (!recent) {
        return Result<ParentOverview>::fail(recent.error());
    }
    auto recent_hydrated = hydrate_all(std::move(*recent), active->settings);
    if (!recent_hydrated) {
        return Result<ParentOverview>::fail(recent_hydrated.error());
    }
    overview.recent = std::move(*recent_hydrated);

    auto care = study_->needs_care(profile_id, 10);
    if (!care) {
        return Result<ParentOverview>::fail(care.error());
    }
    std::vector<CardView> care_filtered;
    for (auto& view : *care) {
        if (!group_id || view.card.group_id == *group_id) {
            care_filtered.push_back(std::move(view));
        }
    }
    auto care_hydrated = hydrate_all(std::move(care_filtered), active->settings);
    if (!care_hydrated) {
        return Result<ParentOverview>::fail(care_hydrated.error());
    }
    overview.needs_care = std::move(*care_hydrated);
    return Result<ParentOverview>::ok(std::move(overview));
}

}  // namespace ws
