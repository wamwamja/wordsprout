#pragma once

#include <optional>
#include <vector>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

class CardRepository {
public:
    explicit CardRepository(Database& db) : db_(db) {}

    Result<CardView> get(const ProfileId& profile, const CardId& card,
                         bool include_archived = true);
    Result<CardView> find_active_by_term(const ProfileId& profile, const GroupId& group,
                                         const std::string& normalized_term);
    Result<std::vector<CardView>> list(const ProfileId& profile,
                                       const std::optional<GroupId>& group,
                                       const CardQuery& query);
    /// Cross-group garden browsing: one page plus the total and per-letter
    /// counts computed with the same filters (12.5).
    Result<GardenBrowse> browse(const ProfileId& profile,
                                const std::optional<GroupId>& group,
                                const CardQuery& query);
    Result<std::vector<CardView>> recent(const ProfileId& profile, int limit);
    /// Unarchived, unpaused cards in an active group, without pagination.
    /// Used by practice-only dictation, which must consider the whole group.
    Result<std::vector<CardView>> dictation_candidates(const ProfileId& profile,
                                                       const GroupId& group);
    Result<int> total_count(const ProfileId& profile,
                            const std::optional<GroupId>& group = std::nullopt,
                            bool include_archived = false);

    Result<Card> create(const Card& card, const StudyState& state);
    Result<Card> update(const Card& card);
    Status archive(const ProfileId& profile, const CardId& card, Timestamp now);
    Status restore(const ProfileId& profile, const CardId& card, Timestamp now);
    Status remove(const ProfileId& profile, const CardId& card);
    Result<std::vector<std::string>> media_paths(const ProfileId& profile,
                                                 const CardId& card);

private:
    Database& db_;
    Result<std::vector<CardView>> list_impl(const ProfileId& profile,
                                            const std::optional<GroupId>& group,
                                            const CardQuery& query, bool paginate);
};

}  // namespace ws
