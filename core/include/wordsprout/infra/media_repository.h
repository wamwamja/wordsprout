#pragma once

#include <string>
#include <vector>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

struct MediaRecord {
    MediaId id;
    ProfileId profile_id;
    GroupId group_id;
    CardId card_id;
    std::string relative_path;
    std::string sha256;
    std::string mime;
    std::int64_t bytes = 0;
    Timestamp created_at = 0;
};

class MediaRepository {
public:
    explicit MediaRepository(Database& db) : db_(db) {}

    Status insert(const MediaRecord& record);
    Result<std::vector<MediaRecord>> list_all();
    Result<std::vector<MediaRecord>> list_for_card(const ProfileId& profile,
                                                   const CardId& card);
    Result<int> count_for_profile(const ProfileId& profile);
    Result<bool> is_referenced(const std::string& relative_path);
    Status remove_for_profile(const ProfileId& profile);
    Status replace_for_card(const ProfileId& profile, const CardId& card,
                            const std::vector<MediaRecord>& records);

private:
    Database& db_;
};

}  // namespace ws
