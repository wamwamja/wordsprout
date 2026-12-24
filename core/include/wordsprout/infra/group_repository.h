#pragma once

#include <vector>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

class GroupRepository {
public:
    explicit GroupRepository(Database& db) : db_(db) {}

    Result<std::vector<Group>> list(const ProfileId& profile, bool include_archived = false);
    Result<Group> get(const ProfileId& profile, const GroupId& group,
                      bool include_archived = true);
    Result<Group> create(const Group& group);
    Result<Group> rename(const ProfileId& profile, const GroupId& group,
                         const std::string& name, Timestamp now);
    Status archive(const ProfileId& profile, const GroupId& group, Timestamp now);
    Status restore(const ProfileId& profile, const GroupId& group, Timestamp now);
    Status remove(const ProfileId& profile, const GroupId& group);
    Result<int> count(const ProfileId& profile, bool include_archived = false);
    Result<std::vector<GroupSummary>> summaries(const ProfileId& profile, Timestamp now,
                                                bool include_archived = false);

private:
    Database& db_;
};

}  // namespace ws
