#include "wordsprout/infra/group_repository.h"

#include "wordsprout/infra/row_mapping.h"

namespace ws {
namespace {

constexpr char kSelect[] =
    "SELECT id, profile_id, name, learning_type, created_at, updated_at, archived_at "
    "FROM groups";

Result<Group> read_group(Statement& statement) {
    Group group;
    group.id = statement.text(0);
    group.profile_id = statement.text(1);
    group.name = statement.text(2);
    auto type = learning_type_from_string(statement.text(3));
    if (!type) {
        return Result<Group>::fail(ErrorCode::kDatabase, "分组学习类型数据损坏");
    }
    group.learning_type = *type;
    group.created_at = statement.int64(4);
    group.updated_at = statement.int64(5);
    if (!statement.is_null(6)) {
        group.archived_at = statement.int64(6);
    }
    return Result<Group>::ok(std::move(group));
}

Result<Group> read_one(Statement& statement) {
    auto row = statement.step();
    if (!row) {
        return Result<Group>::fail(row.error());
    }
    if (!*row) {
        return Result<Group>::fail(ErrorCode::kNotFound, "找不到这个分组");
    }
    return read_group(statement);
}

}  // namespace

Result<std::vector<Group>> GroupRepository::list(const ProfileId& profile,
                                                 bool include_archived) {
    const std::string sql = std::string(kSelect) + " WHERE profile_id = ?" +
                            (include_archived ? "" : " AND archived_at IS NULL") +
                            " ORDER BY created_at ASC, id ASC";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<Group>>::fail(statement.error());
    }
    if (auto status = statement->bind(1, profile); !status) {
        return Result<std::vector<Group>>::fail(status.error());
    }
    std::vector<Group> groups;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<Group>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        auto group = read_group(*statement);
        if (!group) {
            return Result<std::vector<Group>>::fail(group.error());
        }
        groups.push_back(std::move(*group));
    }
    return Result<std::vector<Group>>::ok(std::move(groups));
}

Result<Group> GroupRepository::get(const ProfileId& profile, const GroupId& group,
                                   bool include_archived) {
    const std::string sql = std::string(kSelect) + " WHERE profile_id = ? AND id = ?" +
                            (include_archived ? "" : " AND archived_at IS NULL");
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<Group>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, group);
    if (!status) {
        return Result<Group>::fail(status.error());
    }
    return read_one(*statement);
}

Result<Group> GroupRepository::create(const Group& group) {
    auto statement = db_.prepare(
        "INSERT INTO groups(id, profile_id, name, learning_type, created_at, updated_at, "
        "archived_at) VALUES(?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Result<Group>::fail(statement.error());
    }
    Status status = statement->bind(1, group.id);
    if (status) status = statement->bind(2, group.profile_id);
    if (status) status = statement->bind(3, group.name);
    if (status) status = statement->bind(4, std::string(to_string(group.learning_type)));
    if (status) status = statement->bind(5, group.created_at);
    if (status) status = statement->bind(6, group.updated_at);
    if (status) {
        if (group.archived_at) {
            status = statement->bind(7, *group.archived_at);
        } else {
            status = statement->bind_null(7);
        }
    }
    if (!status) {
        return Result<Group>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<Group>::fail(step.error());
    }
    return get(group.profile_id, group.id);
}

Result<Group> GroupRepository::rename(const ProfileId& profile, const GroupId& group,
                                      const std::string& name, Timestamp now) {
    auto statement = db_.prepare(
        "UPDATE groups SET name = ?, updated_at = ? WHERE profile_id = ? AND id = ? "
        "AND archived_at IS NULL");
    if (!statement) {
        return Result<Group>::fail(statement.error());
    }
    Status status = statement->bind(1, name);
    if (status) status = statement->bind(2, now);
    if (status) status = statement->bind(3, profile);
    if (status) status = statement->bind(4, group);
    if (!status) {
        return Result<Group>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<Group>::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Result<Group>::fail(ErrorCode::kNotFound, "找不到这个分组");
    }
    return get(profile, group);
}

Status GroupRepository::archive(const ProfileId& profile, const GroupId& group,
                                Timestamp now) {
    auto statement = db_.prepare(
        "UPDATE groups SET archived_at = ?, updated_at = ? WHERE profile_id = ? AND id = ? "
        "AND archived_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, now);
    if (status) status = statement->bind(2, now);
    if (status) status = statement->bind(3, profile);
    if (status) status = statement->bind(4, group);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这个分组");
    }
    return Status::ok();
}

Status GroupRepository::restore(const ProfileId& profile, const GroupId& group,
                                Timestamp now) {
    auto statement = db_.prepare(
        "UPDATE groups SET archived_at = NULL, updated_at = ? WHERE profile_id = ? AND id = ? "
        "AND archived_at IS NOT NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, now);
    if (status) status = statement->bind(2, profile);
    if (status) status = statement->bind(3, group);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这个分组");
    }
    return Status::ok();
}

Status GroupRepository::remove(const ProfileId& profile, const GroupId& group) {
    auto statement = db_.prepare(
        "DELETE FROM groups WHERE profile_id = ? AND id = ? AND archived_at IS NOT NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, group);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kInvalidState, "请先归档分组，再永久删除");
    }
    return Status::ok();
}

Result<int> GroupRepository::count(const ProfileId& profile, bool include_archived) {
    const std::string sql =
        "SELECT COUNT(*) FROM groups WHERE profile_id = ?" +
        std::string(include_archived ? "" : " AND archived_at IS NULL");
    auto statement = db_.prepare(sql);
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
    if (!*row) {
        return Result<int>::ok(0);
    }
    return Result<int>::ok(static_cast<int>(statement->int64(0)));
}

Result<std::vector<GroupSummary>> GroupRepository::summaries(const ProfileId& profile,
                                                             Timestamp now,
                                                             bool include_archived) {
    const std::string sql =
        "SELECT g.id, g.profile_id, g.name, g.learning_type, g.created_at, g.updated_at, "
        "g.archived_at, "
        "(SELECT COUNT(*) FROM cards c WHERE c.group_id = g.id AND c.archived_at IS NULL), "
        "(SELECT COUNT(*) FROM cards c JOIN learning_states s ON s.card_id = c.id "
        " WHERE c.group_id = g.id AND c.archived_at IS NULL AND s.paused_at IS NULL "
        " AND s.state <> 'new' AND s.due_at IS NOT NULL AND s.due_at <= ?) "
        "FROM groups g WHERE g.profile_id = ?" +
        std::string(include_archived ? "" : " AND g.archived_at IS NULL") +
        " ORDER BY g.created_at ASC, g.id ASC";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<GroupSummary>>::fail(statement.error());
    }
    Status status = statement->bind(1, now);
    if (status) status = statement->bind(2, profile);
    if (!status) {
        return Result<std::vector<GroupSummary>>::fail(status.error());
    }
    std::vector<GroupSummary> summaries;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<GroupSummary>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        auto group = read_group(*statement);
        if (!group) {
            return Result<std::vector<GroupSummary>>::fail(group.error());
        }
        GroupSummary summary;
        summary.group = std::move(*group);
        summary.card_count = static_cast<int>(statement->int64(7));
        summary.due_count = static_cast<int>(statement->int64(8));
        summaries.push_back(std::move(summary));
    }
    return Result<std::vector<GroupSummary>>::ok(std::move(summaries));
}

}  // namespace ws
