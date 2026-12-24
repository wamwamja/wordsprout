#include "wordsprout/infra/profile_repository.h"

#include "wordsprout/domain/settings_json.h"
#include "wordsprout/infra/row_mapping.h"

namespace ws {
namespace {

constexpr char kSelect[] =
    "SELECT id, name, avatar, mode, active_group_id, settings_json, created_at, "
    "updated_at, archived_at FROM profiles";

Result<Profile> read_profile(Statement& statement) {
    Profile profile;
    profile.id = statement.text(0);
    profile.name = statement.text(1);
    profile.avatar = statement.text(2);
    auto mode = profile_mode_from_string(statement.text(3));
    if (!mode) {
        return Result<Profile>::fail(ErrorCode::kDatabase, "档案模式数据损坏");
    }
    profile.mode = *mode;
    profile.active_group_id = optional_text(statement, 4);
    auto settings = settings_from_json(statement.text(5));
    if (!settings) {
        return Result<Profile>::fail(settings.error());
    }
    profile.settings = *settings;
    profile.created_at = statement.int64(6);
    profile.updated_at = statement.int64(7);
    if (!statement.is_null(8)) {
        profile.archived_at = statement.int64(8);
    }
    return Result<Profile>::ok(std::move(profile));
}

Result<Profile> read_one(Statement& statement) {
    auto row = statement.step();
    if (!row) {
        return Result<Profile>::fail(row.error());
    }
    if (!*row) {
        return Result<Profile>::fail(ErrorCode::kNotFound, "找不到这个档案");
    }
    return read_profile(statement);
}

}  // namespace

Result<std::vector<Profile>> ProfileRepository::list(bool include_archived) {
    const std::string sql = std::string(kSelect) +
                            (include_archived ? "" : " WHERE archived_at IS NULL") +
                            " ORDER BY created_at ASC, id ASC";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<Profile>>::fail(statement.error());
    }
    std::vector<Profile> profiles;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<Profile>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        auto profile = read_profile(*statement);
        if (!profile) {
            return Result<std::vector<Profile>>::fail(profile.error());
        }
        profiles.push_back(std::move(*profile));
    }
    return Result<std::vector<Profile>>::ok(std::move(profiles));
}

Result<Profile> ProfileRepository::get(const ProfileId& profile, bool include_archived) {
    const std::string sql =
        std::string(kSelect) + " WHERE id = ?" +
        (include_archived ? "" : " AND archived_at IS NULL");
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<Profile>::fail(statement.error());
    }
    if (auto status = statement->bind(1, profile); !status) {
        return Result<Profile>::fail(status.error());
    }
    return read_one(*statement);
}

Result<Profile> ProfileRepository::create(const Profile& profile) {
    auto statement = db_.prepare(
        "INSERT INTO profiles(id, name, avatar, mode, active_group_id, settings_json, "
        "created_at, updated_at, archived_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Result<Profile>::fail(statement.error());
    }
    int index = 1;
    Status status = Status::ok();
    status = statement->bind(index++, profile.id);
    if (status) status = statement->bind(index++, profile.name);
    if (status) status = statement->bind(index++, profile.avatar);
    if (status) status = statement->bind(index++, std::string(to_string(profile.mode)));
    if (profile.active_group_id) {
        if (status) status = statement->bind(index++, *profile.active_group_id);
    } else {
        if (status) status = statement->bind_null(index++);
    }
    if (status) status = statement->bind(index++, settings_to_json(profile.settings));
    if (status) status = statement->bind(index++, profile.created_at);
    if (status) status = statement->bind(index++, profile.updated_at);
    if (status) status = statement->bind_null(index++);
    if (!status) {
        return Result<Profile>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<Profile>::fail(step.error());
    }
    return Result<Profile>::ok(profile);
}

Result<Profile> ProfileRepository::update(const Profile& profile) {
    auto statement = db_.prepare(
        "UPDATE profiles SET name = ?, avatar = ?, mode = ?, active_group_id = ?, "
        "settings_json = ?, updated_at = ? WHERE id = ?");
    if (!statement) {
        return Result<Profile>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile.name);
    if (status) status = statement->bind(index++, profile.avatar);
    if (status) status = statement->bind(index++, std::string(to_string(profile.mode)));
    if (profile.active_group_id) {
        if (status) status = statement->bind(index++, *profile.active_group_id);
    } else {
        if (status) status = statement->bind_null(index++);
    }
    if (status) status = statement->bind(index++, settings_to_json(profile.settings));
    if (status) status = statement->bind(index++, profile.updated_at);
    if (status) status = statement->bind(index++, profile.id);
    if (!status) {
        return Result<Profile>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<Profile>::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Result<Profile>::fail(ErrorCode::kNotFound, "找不到这个档案");
    }
    return get(profile.id);
}

Result<int> ProfileRepository::active_count() {
    auto statement = db_.prepare("SELECT COUNT(*) FROM profiles WHERE archived_at IS NULL");
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    auto row = statement->step();
    if (!row) {
        return Result<int>::fail(row.error());
    }
    if (!*row) {
        return Result<int>::ok(0);
    }
    return Result<int>::ok(static_cast<int>(statement->int64(0)));
}

Status ProfileRepository::archive(const ProfileId& profile, Timestamp now) {
    auto statement = db_.prepare(
        "UPDATE profiles SET archived_at = ?, updated_at = ?, active_group_id = NULL "
        "WHERE id = ? AND archived_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, now);
    if (status) status = statement->bind(2, now);
    if (status) status = statement->bind(3, profile);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这个档案");
    }
    return Status::ok();
}

Status ProfileRepository::remove(const ProfileId& profile) {
    auto statement = db_.prepare("DELETE FROM profiles WHERE id = ?");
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
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这个档案");
    }
    return Status::ok();
}

}  // namespace ws
