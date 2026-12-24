#include "wordsprout/infra/inbox_repository.h"

#include <algorithm>

namespace ws {
namespace {

constexpr char kSelectColumns[] =
    "id, profile_id, group_id, term, term_normalized, reading, meaning_zh, "
    "image_path, image_emoji, image_sha256, image_mime, image_bytes, "
    "audio_path, audio_sha256, audio_mime, audio_bytes, example, source, note, "
    "created_at, updated_at";

std::optional<std::string> optional_text(Statement& statement, int column) {
    if (statement.is_null(column)) {
        return std::nullopt;
    }
    return statement.text(column);
}

InboxDraft read_draft(Statement& statement) {
    InboxDraft draft;
    draft.id = statement.text(0);
    draft.profile_id = statement.text(1);
    draft.group_id = optional_text(statement, 2);
    draft.term = statement.text(3);
    draft.term_normalized = statement.text(4);
    draft.reading = statement.text(5);
    draft.meaning_zh = statement.text(6);
    draft.image_path = optional_text(statement, 7);
    draft.image_emoji = optional_text(statement, 8);
    draft.image_sha256 = optional_text(statement, 9);
    draft.image_mime = optional_text(statement, 10);
    draft.image_bytes = statement.int64(11);
    draft.audio_path = optional_text(statement, 12);
    draft.audio_sha256 = optional_text(statement, 13);
    draft.audio_mime = optional_text(statement, 14);
    draft.audio_bytes = statement.int64(15);
    draft.example = statement.text(16);
    draft.source = statement.text(17);
    draft.note = statement.text(18);
    draft.created_at = statement.int64(19);
    draft.updated_at = statement.int64(20);
    return draft;
}

Status bind_optional(Statement& statement, int index, const std::optional<std::string>& value) {
    if (value) {
        return statement.bind(index, *value);
    }
    return statement.bind_null(index);
}

Status bind_draft(Statement& statement, const InboxDraft& draft) {
    int index = 1;
    Status status = statement.bind(index++, draft.id);
    if (status) status = statement.bind(index++, draft.profile_id);
    if (status) status = bind_optional(statement, index++, draft.group_id);
    if (status) status = statement.bind(index++, draft.term);
    if (status) status = statement.bind(index++, draft.term_normalized);
    if (status) status = statement.bind(index++, draft.reading);
    if (status) status = statement.bind(index++, draft.meaning_zh);
    if (status) status = bind_optional(statement, index++, draft.image_path);
    if (status) status = bind_optional(statement, index++, draft.image_emoji);
    if (status) status = bind_optional(statement, index++, draft.image_sha256);
    if (status) status = bind_optional(statement, index++, draft.image_mime);
    if (status) status = statement.bind(index++, draft.image_bytes);
    if (status) status = bind_optional(statement, index++, draft.audio_path);
    if (status) status = bind_optional(statement, index++, draft.audio_sha256);
    if (status) status = bind_optional(statement, index++, draft.audio_mime);
    if (status) status = statement.bind(index++, draft.audio_bytes);
    if (status) status = statement.bind(index++, draft.example);
    if (status) status = statement.bind(index++, draft.source);
    if (status) status = statement.bind(index++, draft.note);
    if (status) status = statement.bind(index++, draft.created_at);
    if (status) status = statement.bind(index++, draft.updated_at);
    return status;
}

Result<InboxDraft> read_one(Statement& statement) {
    auto row = statement.step();
    if (!row) {
        return Result<InboxDraft>::fail(row.error());
    }
    if (!*row) {
        return Result<InboxDraft>::fail(ErrorCode::kNotFound, "找不到这条草稿");
    }
    return Result<InboxDraft>::ok(read_draft(statement));
}

}  // namespace

Result<std::vector<InboxDraft>> InboxRepository::list(const ProfileId& profile) {
    auto statement = db_.prepare(std::string("SELECT ") + kSelectColumns +
                                 " FROM inbox_drafts WHERE profile_id = ? "
                                 "ORDER BY created_at DESC, id DESC");
    if (!statement) {
        return Result<std::vector<InboxDraft>>::fail(statement.error());
    }
    auto status = statement->bind(1, profile);
    if (!status) {
        return Result<std::vector<InboxDraft>>::fail(status.error());
    }
    std::vector<InboxDraft> drafts;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<InboxDraft>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        drafts.push_back(read_draft(*statement));
    }
    return Result<std::vector<InboxDraft>>::ok(std::move(drafts));
}

Result<InboxDraft> InboxRepository::get(const ProfileId& profile, const std::string& draft) {
    auto statement = db_.prepare(std::string("SELECT ") + kSelectColumns +
                                 " FROM inbox_drafts WHERE profile_id = ? AND id = ?");
    if (!statement) {
        return Result<InboxDraft>::fail(statement.error());
    }
    auto status = statement->bind(1, profile);
    if (status) status = statement->bind(2, draft);
    if (!status) {
        return Result<InboxDraft>::fail(status.error());
    }
    return read_one(*statement);
}

Result<InboxDraft> InboxRepository::find_by_term(const ProfileId& profile,
                                                 const std::string& normalized_term) {
    auto statement = db_.prepare(std::string("SELECT ") + kSelectColumns +
                                 " FROM inbox_drafts WHERE profile_id = ? "
                                 "AND term_normalized = ?");
    if (!statement) {
        return Result<InboxDraft>::fail(statement.error());
    }
    auto status = statement->bind(1, profile);
    if (status) status = statement->bind(2, normalized_term);
    if (!status) {
        return Result<InboxDraft>::fail(status.error());
    }
    return read_one(*statement);
}

Result<InboxDraft> InboxRepository::create(const InboxDraft& draft) {
    auto statement = db_.prepare(
        "INSERT INTO inbox_drafts(id, profile_id, group_id, term, term_normalized, "
        "reading, meaning_zh, image_path, image_emoji, image_sha256, image_mime, "
        "image_bytes, audio_path, audio_sha256, audio_mime, audio_bytes, example, "
        "source, note, created_at, updated_at) "
        "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Result<InboxDraft>::fail(statement.error());
    }
    if (auto status = bind_draft(*statement, draft); !status) {
        return Result<InboxDraft>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<InboxDraft>::fail(step.error());
    }
    return Result<InboxDraft>::ok(draft);
}

Result<InboxDraft> InboxRepository::update(const InboxDraft& draft) {
    auto statement = db_.prepare(
        "UPDATE inbox_drafts SET group_id = ?, term = ?, term_normalized = ?, "
        "reading = ?, meaning_zh = ?, image_path = ?, image_emoji = ?, "
        "image_sha256 = ?, image_mime = ?, image_bytes = ?, audio_path = ?, "
        "audio_sha256 = ?, audio_mime = ?, audio_bytes = ?, example = ?, "
        "source = ?, note = ?, updated_at = ? "
        "WHERE profile_id = ? AND id = ?");
    if (!statement) {
        return Result<InboxDraft>::fail(statement.error());
    }
    int index = 1;
    Status status = bind_optional(*statement, index++, draft.group_id);
    if (status) status = statement->bind(index++, draft.term);
    if (status) status = statement->bind(index++, draft.term_normalized);
    if (status) status = statement->bind(index++, draft.reading);
    if (status) status = statement->bind(index++, draft.meaning_zh);
    if (status) status = bind_optional(*statement, index++, draft.image_path);
    if (status) status = bind_optional(*statement, index++, draft.image_emoji);
    if (status) status = bind_optional(*statement, index++, draft.image_sha256);
    if (status) status = bind_optional(*statement, index++, draft.image_mime);
    if (status) status = statement->bind(index++, draft.image_bytes);
    if (status) status = bind_optional(*statement, index++, draft.audio_path);
    if (status) status = bind_optional(*statement, index++, draft.audio_sha256);
    if (status) status = bind_optional(*statement, index++, draft.audio_mime);
    if (status) status = statement->bind(index++, draft.audio_bytes);
    if (status) status = statement->bind(index++, draft.example);
    if (status) status = statement->bind(index++, draft.source);
    if (status) status = statement->bind(index++, draft.note);
    if (status) status = statement->bind(index++, draft.updated_at);
    if (status) status = statement->bind(index++, draft.profile_id);
    if (status) status = statement->bind(index++, draft.id);
    if (!status) {
        return Result<InboxDraft>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<InboxDraft>::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Result<InboxDraft>::fail(ErrorCode::kNotFound, "找不到这条草稿");
    }
    return Result<InboxDraft>::ok(draft);
}

Status InboxRepository::remove(const ProfileId& profile, const std::string& draft) {
    auto statement =
        db_.prepare("DELETE FROM inbox_drafts WHERE profile_id = ? AND id = ?");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, draft);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这条草稿");
    }
    return Status::ok();
}

Result<std::vector<std::string>> InboxRepository::media_paths(const ProfileId& profile,
                                                              const std::string& draft) {
    auto value = get(profile, draft);
    if (!value) {
        return Result<std::vector<std::string>>::fail(value.error());
    }
    std::vector<std::string> paths;
    if (value->image_path) paths.push_back(*value->image_path);
    if (value->audio_path) paths.push_back(*value->audio_path);
    return Result<std::vector<std::string>>::ok(std::move(paths));
}

Result<std::vector<InboxMedia>> InboxRepository::list_media() {
    auto statement = db_.prepare(
        "SELECT image_path, image_sha256 FROM inbox_drafts WHERE image_path IS NOT NULL "
        "UNION ALL "
        "SELECT audio_path, audio_sha256 FROM inbox_drafts WHERE audio_path IS NOT NULL");
    if (!statement) {
        return Result<std::vector<InboxMedia>>::fail(statement.error());
    }
    std::vector<InboxMedia> media;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<InboxMedia>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        InboxMedia item;
        item.relative_path = statement->text(0);
        item.sha256 = statement->is_null(1) ? std::string() : statement->text(1);
        media.push_back(std::move(item));
    }
    return Result<std::vector<InboxMedia>>::ok(std::move(media));
}

}  // namespace ws
