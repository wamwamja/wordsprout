#pragma once

#include <optional>
#include <vector>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

class StudyRepository {
public:
    explicit StudyRepository(Database& db) : db_(db) {}

    Result<std::vector<CardView>> due_cards(const ProfileId& profile,
                                            const std::optional<GroupId>& group, Timestamp now,
                                            int limit, int offset = 0);
    Result<std::vector<CardView>> new_cards(const ProfileId& profile,
                                            const std::optional<GroupId>& group, int limit,
                                            int offset = 0);
    Result<int> due_count(const ProfileId& profile, const std::optional<GroupId>& group,
                          Timestamp now);
    Result<int> new_count(const ProfileId& profile, const std::optional<GroupId>& group);
    Result<int> added_since(const ProfileId& profile, const std::optional<GroupId>& group,
                            Timestamp since);

    Result<int> daily_used(const ProfileId& profile, const std::string& local_date);
    Status increment_daily(const ProfileId& profile, const std::string& local_date, int delta);
    /// Gives back one unit of the daily new-card allowance, never below zero.
    Status restore_daily(const ProfileId& profile, const std::string& local_date, int delta);

    Result<StudyState> state_for(const ProfileId& profile, const CardId& card);
    Status update_state(const StudyState& state);

    std::optional<ReviewLog> find_log(const ReviewEventId& event_id);
    Status insert_log(const ReviewLog& log);
    /// Marks the rating as reverted: it stays in history but no longer counts as
    /// an applied review. Fails when it was already reverted or is not applied.
    Status mark_log_reverted(const ReviewEventId& event_id, Timestamp at);
    Status insert_undo(const ReviewUndo& undo);
    Result<std::vector<ReviewLog>> history(const ProfileId& profile, const CardId& card,
                                           int limit);

    Result<GardenSummary> garden_summary(const ProfileId& profile,
                                         const std::optional<GroupId>& group);
    Result<std::vector<CardView>> needs_care(const ProfileId& profile, int limit);

private:
    Database& db_;
};

}  // namespace ws
