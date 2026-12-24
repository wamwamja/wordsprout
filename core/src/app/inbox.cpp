#include "wordsprout/app/core.h"

#include <filesystem>
#include <utility>

#include "wordsprout/common/strings.h"
#include "wordsprout/domain/scheduler.h"
#include "wordsprout/domain/validation.h"

namespace fs = std::filesystem;

namespace ws {
namespace {

MediaRecord draft_media_record(const ProfileId& profile, const GroupId& group,
                               const CardId& card, const std::string& relative_path,
                               const std::optional<std::string>& sha256,
                               const std::optional<std::string>& mime,
                               std::int64_t bytes, Timestamp at,
                               const MediaStore& store) {
    MediaRecord record;
    record.id = new_uuid_v7();
    record.profile_id = profile;
    record.group_id = group;
    record.card_id = card;
    record.relative_path = relative_path;
    record.mime = mime ? *mime : MediaStore::mime_for_path(relative_path);
    record.created_at = at;
    std::error_code error;
    const auto absolute = store.absolute_path(relative_path);
    if (auto size = fs::file_size(absolute, error); !error) {
        record.bytes = static_cast<std::int64_t>(size);
    } else {
        record.bytes = bytes;
    }
    if (sha256 && !sha256->empty()) {
        record.sha256 = *sha256;
    } else if (auto hash = store.file_sha256(relative_path); hash) {
        record.sha256 = *hash;
    }
    return record;
}

}  // namespace

Result<std::vector<InboxDraft>> Core::inbox(const ProfileId& profile_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<std::vector<InboxDraft>>::fail(active.error());
    }
    return inbox_->list(profile_id);
}

Result<InboxDraft> Core::save_inbox_draft(const ProfileId& profile_id,
                                          const InboxDraftInput& input) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<InboxDraft>::fail(active.error());
    }
    const bool creating = trim(input.draft_id).empty();
    InboxDraft draft;
    std::optional<InboxDraft> existing;
    if (!creating) {
        auto loaded = inbox_->get(profile_id, input.draft_id);
        if (!loaded) {
            return Result<InboxDraft>::fail(loaded.error());
        }
        existing = *loaded;
        draft = *loaded;
    } else {
        draft.id = new_uuid_v7();
        draft.profile_id = profile_id;
    }
    const bool existing_image =
        existing && existing->image_path && media_->exists(*existing->image_path);
    const bool existing_audio =
        existing && existing->audio_path && media_->exists(*existing->audio_path);
    if (auto status = validate_inbox_draft(input, existing_image, existing_audio); !status) {
        return Result<InboxDraft>::fail(status.error());
    }
    if (input.group_id) {
        auto group = require_active_group(profile_id, *input.group_id);
        if (!group) {
            return Result<InboxDraft>::fail(group.error());
        }
    }

    const Timestamp at = now();
    const std::string term = trim(input.term);
    const std::string normalized = normalize_term(term);
    auto duplicate = inbox_->find_by_term(profile_id, normalized);
    if (duplicate && (!existing || duplicate->id != existing->id)) {
        return Result<InboxDraft>::fail(
            ErrorCode::kDuplicate,
            "收件箱里已经有 `" + term + "` 了，打开它继续补全吧",
            duplicate->id);
    }

    draft.group_id = input.group_id;
    draft.term = term;
    draft.term_normalized = normalized;
    draft.reading = trim(input.reading);
    draft.meaning_zh = trim(input.meaning_zh);
    draft.example = trim(input.example);
    draft.source = trim(input.source);
    draft.note = trim(input.note);
    draft.updated_at = at;
    if (creating) {
        draft.created_at = at;
    }

    std::vector<MediaStore::ImportedFile> imported;
    std::vector<std::string> old_paths;
    if (existing) {
        if (existing->image_path) old_paths.push_back(*existing->image_path);
        if (existing->audio_path) old_paths.push_back(*existing->audio_path);
    }
    const auto cleanup_imported = [this, &imported] {
        for (const auto& entry : imported) {
            media_->remove(entry.relative_path);
        }
    };
    const auto clear_image = [&draft] {
        draft.image_path = std::nullopt;
        draft.image_emoji = std::nullopt;
        draft.image_sha256 = std::nullopt;
        draft.image_mime = std::nullopt;
        draft.image_bytes = 0;
    };
    const auto clear_audio = [&draft] {
        draft.audio_path = std::nullopt;
        draft.audio_sha256 = std::nullopt;
        draft.audio_mime = std::nullopt;
        draft.audio_bytes = 0;
    };

    const std::string emoji = trim(input.image_emoji);
    if (input.image_source_path) {
        auto file = media_->import_image(profile_id, *input.image_source_path);
        if (!file) {
            cleanup_imported();
            return Result<InboxDraft>::fail(file.error());
        }
        imported.push_back(*file);
        draft.image_path = file->relative_path;
        draft.image_emoji = std::nullopt;
        draft.image_sha256 = file->sha256;
        draft.image_mime = file->mime;
        draft.image_bytes = file->bytes;
    } else if (!emoji.empty()) {
        draft.image_emoji = emoji;
        draft.image_path = std::nullopt;
        draft.image_sha256 = std::nullopt;
        draft.image_mime = std::nullopt;
        draft.image_bytes = 0;
    } else if (input.keep_existing_image && existing_image) {
        // Keep the stored picture and its metadata.
    } else {
        clear_image();
    }

    if (input.audio_source_path) {
        auto file = media_->import_audio(profile_id, *input.audio_source_path);
        if (!file) {
            cleanup_imported();
            return Result<InboxDraft>::fail(file.error());
        }
        imported.push_back(*file);
        draft.audio_path = file->relative_path;
        draft.audio_sha256 = file->sha256;
        draft.audio_mime = file->mime;
        draft.audio_bytes = file->bytes;
    } else if (input.keep_existing_audio && existing_audio) {
        // Keep the stored recording and its metadata.
    } else {
        clear_audio();
    }

    auto saved = creating ? inbox_->create(draft) : inbox_->update(draft);
    if (!saved) {
        cleanup_imported();
        return saved;
    }
    // Remove replaced files that no card or draft references any more.
    for (const auto& path : old_paths) {
        const bool kept = (draft.image_path && *draft.image_path == path) ||
                          (draft.audio_path && *draft.audio_path == path);
        if (kept || !media_->exists(path)) {
            continue;
        }
        auto referenced = media_rows_->is_referenced(path);
        if (referenced && !*referenced) {
            media_->remove(path);
        }
    }
    invalidate_media_cache();
    return saved;
}

Status Core::delete_inbox_draft(const ProfileId& profile_id, const std::string& draft_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Status::fail(active.error());
    }
    auto draft = inbox_->get(profile_id, draft_id);
    if (!draft) {
        return Status::fail(draft.error());
    }
    std::vector<std::string> paths;
    if (draft->image_path) paths.push_back(*draft->image_path);
    if (draft->audio_path) paths.push_back(*draft->audio_path);
    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Status::fail(tx.error());
    }
    if (auto status = inbox_->remove(profile_id, draft_id); !status) {
        return status;
    }
    if (auto status = tx->commit(); !status) {
        return status;
    }
    for (const auto& path : paths) {
        if (!media_->exists(path)) {
            continue;
        }
        auto referenced = media_rows_->is_referenced(path);
        if (referenced && !*referenced) {
            media_->remove(path);
        }
    }
    invalidate_media_cache();
    return Status::ok();
}

Result<CardView> Core::convert_inbox_draft(const ProfileId& profile_id,
                                           const std::string& draft_id,
                                           const GroupId& group_id) {
    auto active = require_active_profile(profile_id);
    if (!active) {
        return Result<CardView>::fail(active.error());
    }
    auto group = require_active_group(profile_id, group_id);
    if (!group) {
        return Result<CardView>::fail(group.error());
    }
    if (group->learning_type != LearningType::kEnWord) {
        return Result<CardView>::fail(ErrorCode::kUnsupported,
                                      "这个分组不是英语单词分组");
    }
    auto loaded = inbox_->get(profile_id, draft_id);
    if (!loaded) {
        return Result<CardView>::fail(loaded.error());
    }
    const InboxDraft draft = *loaded;
    auto duplicate =
        cards_->find_active_by_term(profile_id, group_id, draft.term_normalized);
    if (duplicate) {
        return Result<CardView>::fail(
            ErrorCode::kDuplicate,
            "`" + draft.term + "` 已经在目标分组里了，草稿还留在收件箱",
            duplicate->card.id);
    }
    const bool has_image_path = draft.image_path.has_value();
    if (has_image_path && !media_->exists(*draft.image_path)) {
        return Result<CardView>::fail(ErrorCode::kIo,
                                      "草稿的图片文件不见了，请重新选择图片",
                                      *draft.image_path);
    }
    if (draft.audio_path && !media_->exists(*draft.audio_path)) {
        return Result<CardView>::fail(ErrorCode::kIo,
                                      "草稿的录音文件不见了，请重新录音",
                                      *draft.audio_path);
    }
    const bool has_meaning = !trim(draft.meaning_zh).empty();
    const bool has_emoji = draft.image_emoji && !trim(*draft.image_emoji).empty();
    if (!has_meaning && !has_emoji && !has_image_path) {
        return Result<CardView>::fail(
            ErrorCode::kInvalidArgument, "请先补上中文释义或图片，再保存为卡片");
    }

    const Timestamp at = now();
    Card card;
    card.id = new_uuid_v7();
    card.profile_id = profile_id;
    card.group_id = group_id;
    card.term = draft.term;
    card.term_normalized = draft.term_normalized;
    card.reading = draft.reading;
    card.meaning_zh = draft.meaning_zh;
    card.image_path = draft.image_path;
    card.image_emoji = draft.image_emoji;
    card.audio_path = draft.audio_path;
    card.example = draft.example;
    card.source = draft.source;
    card.note = draft.note;
    card.created_at = at;
    card.updated_at = at;

    std::vector<MediaRecord> media;
    if (draft.image_path) {
        media.push_back(draft_media_record(profile_id, group_id, card.id,
                                           *draft.image_path, draft.image_sha256,
                                           draft.image_mime, draft.image_bytes, at,
                                           *media_));
    }
    if (draft.audio_path) {
        media.push_back(draft_media_record(profile_id, group_id, card.id,
                                           *draft.audio_path, draft.audio_sha256,
                                           draft.audio_mime, draft.audio_bytes, at,
                                           *media_));
    }
    for (const auto& record : media) {
        if (record.sha256.empty()) {
            return Result<CardView>::fail(ErrorCode::kIo,
                                          "草稿的媒体文件无法校验，请重新选择",
                                          record.relative_path);
        }
    }

    StudyState state;
    state.card_id = card.id;
    state.profile_id = profile_id;
    state.group_id = group_id;
    state.state = LearningState::kNew;
    state.interval_seconds = 0;
    state.ease = kInitialEase;
    state.scheduler_version = kSchedulerVersion;
    state.updated_at = at;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<CardView>::fail(tx.error());
    }
    auto created = cards_->create(card, state);
    if (!created) {
        return Result<CardView>::fail(created.error());
    }
    for (const auto& record : media) {
        if (auto status = media_rows_->insert(record); !status) {
            return Result<CardView>::fail(status.error());
        }
    }
    if (auto status = inbox_->remove(profile_id, draft_id); !status) {
        return Result<CardView>::fail(status.error());
    }
    if (auto status = tx->commit(); !status) {
        return Result<CardView>::fail(status.error());
    }
    invalidate_media_cache();
    auto view = cards_->get(profile_id, card.id);
    if (!view) {
        return Result<CardView>::fail(view.error());
    }
    return hydrate(std::move(*view), active->settings);
}

}  // namespace ws
