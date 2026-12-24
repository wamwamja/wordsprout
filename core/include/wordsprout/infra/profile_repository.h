#pragma once

#include <vector>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

class ProfileRepository {
public:
    explicit ProfileRepository(Database& db) : db_(db) {}

    Result<std::vector<Profile>> list(bool include_archived = false);
    Result<Profile> get(const ProfileId& profile, bool include_archived = true);
    Result<Profile> create(const Profile& profile);
    Result<Profile> update(const Profile& profile);
    Result<int> active_count();
    Status archive(const ProfileId& profile, Timestamp now);
    Status remove(const ProfileId& profile);

private:
    Database& db_;
};

}  // namespace ws
