#include "wordsprout/infra/media_repository.h"

namespace ws {
namespace {

MediaRecord read_media(Statement& statement) {
    MediaRecord record;
    record.id = statement.text(0);
    record.profile_id = statement.text(1);
    record.group_id = statement.text(2);
    record.card_id = statement.text(3);
    record.relative_path = statement.text(4);
    record.sha256 = statement.text(5);
    record.mime = statement.text(6);
    record.bytes = statement.int64(7);
    record.created_at = statement.int64(8);
    return record;
}

constexpr char kSelect[] =
    "SELECT id, profile_id, group_id, card_id, relative_path, sha256, mime, bytes, "
    "created_at FROM media";

}  // namespace

Status MediaRepository::insert(const MediaRecord& record) {
    auto statement = db_.prepare(
        "INSERT INTO media(id, profile_id, group_id, card_id, relative_path, sha256, mime, "
        "bytes, created_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Status::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, record.id);
    if (status) status = statement->bind(index++, record.profile_id);
    if (status) status = statement->bind(index++, record.group_id);
    if (status) status = statement->bind(index++, record.card_id);
    if (status) status = statement->bind(index++, record.relative_path);
    if (status) status = statement->bind(index++, record.sha256);
    if (status) status = statement->bind(index++, record.mime);
    if (status) status = statement->bind(index++, record.bytes);
    if (status) status = statement->bind(index++, record.created_at);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Result<std::vector<MediaRecord>> MediaRepository::list_all() {
    auto statement = db_.prepare(std::string(kSelect) + " ORDER BY relative_path ASC");
    if (!statement) {
        return Result<std::vector<MediaRecord>>::fail(statement.error());
    }
    std::vector<MediaRecord> records;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<MediaRecord>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        records.push_back(read_media(*statement));
    }
    return Result<std::vector<MediaRecord>>::ok(std::move(records));
}

Result<std::vector<MediaRecord>> MediaRepository::list_for_card(const ProfileId& profile,
                                                                const CardId& card) {
    auto statement = db_.prepare(std::string(kSelect) +
                                 " WHERE profile_id = ? AND card_id = ? ORDER BY created_at ASC");
    if (!statement) {
        return Result<std::vector<MediaRecord>>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, card);
    if (!status) {
        return Result<std::vector<MediaRecord>>::fail(status.error());
    }
    std::vector<MediaRecord> records;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<MediaRecord>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        records.push_back(read_media(*statement));
    }
    return Result<std::vector<MediaRecord>>::ok(std::move(records));
}

Result<int> MediaRepository::count_for_profile(const ProfileId& profile) {
    auto statement = db_.prepare("SELECT COUNT(*) FROM media WHERE profile_id = ?");
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    if (auto status = statement->bind(1, profile); !status) {
        return Result<int>::fail(status.error());
    }
    auto row = statement->step();
    if (!row) {
        return Result<int>::fail(row.error());
    }
    return Result<int>::ok(*row ? static_cast<int>(statement->int64(0)) : 0);
}

Result<bool> MediaRepository::is_referenced(const std::string& relative_path) {
    auto statement = db_.prepare("SELECT 1 FROM media WHERE relative_path = ? LIMIT 1");
    if (!statement) {
        return Result<bool>::fail(statement.error());
    }
    if (auto status = statement->bind(1, relative_path); !status) {
        return Result<bool>::fail(status.error());
    }
    auto row = statement->step();
    if (!row) {
        return Result<bool>::fail(row.error());
    }
    return Result<bool>::ok(*row);
}

Status MediaRepository::replace_for_card(const ProfileId& profile, const CardId& card,
                                         const std::vector<MediaRecord>& records) {
    auto remove = db_.prepare("DELETE FROM media WHERE profile_id = ? AND card_id = ?");
    if (!remove) {
        return Status::fail(remove.error());
    }
    Status status = remove->bind(1, profile);
    if (status) status = remove->bind(2, card);
    if (!status) {
        return status;
    }
    auto step = remove->step();
    if (!step) {
        return Status::fail(step.error());
    }
    for (const auto& record : records) {
        if (auto insert_status = insert(record); !insert_status) {
            return insert_status;
        }
    }
    return Status::ok();
}

Status MediaRepository::remove_for_profile(const ProfileId& profile) {
    auto statement = db_.prepare("DELETE FROM media WHERE profile_id = ?");
    if (!statement) {
        return Status::fail(statement.error());
    }
    if (auto status = statement->bind(1, profile); !status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

}  // namespace ws
