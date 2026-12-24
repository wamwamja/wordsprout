#include "wordsprout/infra/study_repository.h"

#include <algorithm>

#include "wordsprout/infra/row_mapping.h"

namespace ws {
namespace {

constexpr char kFrom[] =
    " FROM cards c JOIN learning_states s ON s.card_id = c.id "
    " JOIN groups g ON g.id = c.group_id AND g.profile_id = c.profile_id ";

std::string group_clause(const std::optional<GroupId>& group) {
    return group ? " AND c.group_id = ?" : "";
}

Result<StudyState> read_state(Statement& statement) {
    StudyState state;
    auto value = learning_state_from_string(statement.text(0));
    if (!value) {
        return Result<StudyState>::fail(ErrorCode::kDatabase, "学习状态数据损坏");
    }
    state.state = *value;
    if (!statement.is_null(1)) state.paused_at = statement.int64(1);
    if (!statement.is_null(2)) state.due_at = statement.int64(2);
    state.interval_seconds = statement.int64(3);
    state.ease = statement.number(4);
    state.step = static_cast<int>(statement.int64(5));
    state.reps = static_cast<int>(statement.int64(6));
    state.lapses = static_cast<int>(statement.int64(7));
    if (!statement.is_null(8)) state.last_reviewed_at = statement.int64(8);
    state.scheduler_version = statement.text(9);
    state.updated_at = statement.int64(10);
    return Result<StudyState>::ok(state);
}

ReviewLog read_log(Statement& statement) {
    ReviewLog log;
    log.id = statement.text(0);
    log.card_id = statement.text(1);
    log.profile_id = statement.text(2);
    log.group_id = statement.text(3);
    log.session_id = statement.text(4);
    log.session_item_id = statement.text(5);
    log.reviewed_at = statement.int64(6);
    log.local_date = statement.text(7);
    if (auto value = rating_from_string(statement.text(8)); value) log.rating = *value;
    if (auto value = prompt_kind_from_string(statement.text(9)); value) {
        log.prompt_kind = *value;
    }
    log.due_after = statement.int64(10);
    if (auto value = learning_state_from_string(statement.text(11)); value) {
        log.state_before = *value;
    }
    if (auto value = learning_state_from_string(statement.text(12)); value) {
        log.state_after = *value;
    }
    log.interval_before = statement.int64(13);
    log.interval_after = statement.int64(14);
    log.ease_before = statement.number(15);
    log.ease_after = statement.number(16);
    if (!statement.is_null(17)) log.elapsed_ms = statement.int64(17);
    log.scheduler_version = statement.text(18);
    log.applied = statement.int64(19) != 0;
    log.source = statement.text(20);
    if (!statement.is_null(21)) log.device_id = statement.text(21);
    if (!statement.is_null(22)) log.reverted_at = statement.int64(22);
    if (!statement.is_null(23)) log.recall_ms = statement.int64(23);
    if (!statement.is_null(24)) log.answer_ms = statement.int64(24);
    return log;
}

}  // namespace

Result<std::vector<CardView>> StudyRepository::due_cards(const ProfileId& profile,
                                                         const std::optional<GroupId>& group,
                                                         Timestamp now, int limit, int offset) {
    std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom +
                      "WHERE c.profile_id = ?" + group_clause(group) +
                      " AND c.archived_at IS NULL AND g.archived_at IS NULL AND s.paused_at IS NULL"
                      " AND s.state <> 'new' AND s.due_at IS NOT NULL AND s.due_at <= ?"
                      " ORDER BY CASE s.state WHEN 'learning' THEN 0 "
                      "WHEN 'relearning' THEN 0 ELSE 1 END, s.due_at ASC, c.id ASC LIMIT ? OFFSET ?";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<CardView>>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (status) status = statement->bind(index++, now);
    if (status) status = statement->bind(index++, static_cast<std::int64_t>(std::clamp(limit, 1, 500)));
    if (status) status = statement->bind(index++, static_cast<std::int64_t>(std::max(0, offset)));
    if (!status) {
        return Result<std::vector<CardView>>::fail(status.error());
    }
    std::vector<CardView> cards;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<CardView>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        cards.push_back(read_card_view(*statement));
    }
    return Result<std::vector<CardView>>::ok(std::move(cards));
}

Result<std::vector<CardView>> StudyRepository::new_cards(const ProfileId& profile,
                                                         const std::optional<GroupId>& group,
                                                         int limit, int offset) {
    std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom +
                      "WHERE c.profile_id = ?" + group_clause(group) +
                      " AND c.archived_at IS NULL AND g.archived_at IS NULL AND s.paused_at IS NULL"
                      " AND s.state = 'new'"
                      " ORDER BY c.created_at ASC, c.id ASC LIMIT ? OFFSET ?";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<CardView>>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (status) status = statement->bind(index++, static_cast<std::int64_t>(std::clamp(limit, 1, 500)));
    if (status) status = statement->bind(index++, static_cast<std::int64_t>(std::max(0, offset)));
    if (!status) {
        return Result<std::vector<CardView>>::fail(status.error());
    }
    std::vector<CardView> cards;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<CardView>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        cards.push_back(read_card_view(*statement));
    }
    return Result<std::vector<CardView>>::ok(std::move(cards));
}

Result<int> StudyRepository::due_count(const ProfileId& profile,
                                       const std::optional<GroupId>& group, Timestamp now) {
    std::string sql =
        "SELECT COUNT(*)" + std::string(kFrom) + "WHERE c.profile_id = ?" + group_clause(group) +
        " AND c.archived_at IS NULL AND g.archived_at IS NULL AND s.paused_at IS NULL"
        " AND s.state <> 'new'"
        " AND s.due_at IS NOT NULL AND s.due_at <= ?";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (status) status = statement->bind(index++, now);
    if (!status) {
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

Result<int> StudyRepository::new_count(const ProfileId& profile,
                                       const std::optional<GroupId>& group) {
    std::string sql = "SELECT COUNT(*)" + std::string(kFrom) +
                      "WHERE c.profile_id = ?" + group_clause(group) +
                      " AND c.archived_at IS NULL AND g.archived_at IS NULL AND s.paused_at IS NULL"
                      " AND s.state = 'new'";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (!status) {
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

Result<int> StudyRepository::added_since(const ProfileId& profile,
                                         const std::optional<GroupId>& group,
                                         Timestamp since) {
    std::string sql =
        "SELECT COUNT(*) FROM cards c JOIN groups g ON g.id = c.group_id "
        "WHERE c.profile_id = ? AND g.archived_at IS NULL" +
        std::string(group ? " AND c.group_id = ?" : "") +
        " AND c.archived_at IS NULL AND c.created_at >= ?";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (status) status = statement->bind(index++, since);
    if (!status) {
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

Result<int> StudyRepository::daily_used(const ProfileId& profile,
                                        const std::string& local_date) {
    auto statement = db_.prepare(
        "SELECT used_count FROM daily_new_usage WHERE profile_id = ? AND local_date = ?");
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, local_date);
    if (!status) {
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

Status StudyRepository::increment_daily(const ProfileId& profile,
                                        const std::string& local_date, int delta) {
    auto statement = db_.prepare(
        "INSERT INTO daily_new_usage(profile_id, local_date, used_count) VALUES(?, ?, ?) "
        "ON CONFLICT(profile_id, local_date) DO UPDATE SET used_count = used_count + ?");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, local_date);
    if (status) status = statement->bind(3, static_cast<std::int64_t>(delta));
    if (status) status = statement->bind(4, static_cast<std::int64_t>(delta));
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Status StudyRepository::restore_daily(const ProfileId& profile,
                                        const std::string& local_date, int delta) {
    auto statement = db_.prepare(
        "UPDATE daily_new_usage SET used_count = MAX(0, used_count - ?) "
        "WHERE profile_id = ? AND local_date = ?");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, static_cast<std::int64_t>(std::max(0, delta)));
    if (status) status = statement->bind(2, profile);
    if (status) status = statement->bind(3, local_date);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Status StudyRepository::mark_log_reverted(const ReviewEventId& event_id, Timestamp at) {
    auto statement = db_.prepare(
        "UPDATE review_logs SET applied = 0, reverted_at = ? "
        "WHERE id = ? AND applied = 1 AND reverted_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, at);
    if (status) status = statement->bind(2, event_id);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kInvalidState, "这次评分已经撤销过了");
    }
    return Status::ok();
}

Status StudyRepository::insert_undo(const ReviewUndo& undo) {
    auto statement = db_.prepare(
        "INSERT INTO review_undos(id, log_id, card_id, profile_id, group_id, "
        "session_id, undone_at) VALUES(?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Status::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, undo.id);
    if (status) status = statement->bind(index++, undo.log_id);
    if (status) status = statement->bind(index++, undo.card_id);
    if (status) status = statement->bind(index++, undo.profile_id);
    if (status) status = statement->bind(index++, undo.group_id);
    if (status) status = statement->bind(index++, undo.session_id);
    if (status) status = statement->bind(index++, undo.undone_at);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Result<StudyState> StudyRepository::state_for(const ProfileId& profile, const CardId& card) {
    auto statement = db_.prepare(
        "SELECT state, paused_at, due_at, interval_seconds, ease, step, reps, lapses, "
        "last_reviewed_at, scheduler_version, updated_at FROM learning_states "
        "WHERE profile_id = ? AND card_id = ?");
    if (!statement) {
        return Result<StudyState>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, card);
    if (!status) {
        return Result<StudyState>::fail(status.error());
    }
    auto row = statement->step();
    if (!row) {
        return Result<StudyState>::fail(row.error());
    }
    if (!*row) {
        return Result<StudyState>::fail(ErrorCode::kNotFound, "找不到学习状态");
    }
    auto state = read_state(*statement);
    if (!state) {
        return state;
    }
    state->profile_id = profile;
    state->card_id = card;
    return state;
}

Status StudyRepository::update_state(const StudyState& state) {
    auto statement = db_.prepare(
        "UPDATE learning_states SET state = ?, paused_at = ?, due_at = ?, "
        "interval_seconds = ?, ease = ?, step = ?, reps = ?, lapses = ?, "
        "last_reviewed_at = ?, scheduler_version = ?, updated_at = ? WHERE card_id = ?");
    if (!statement) {
        return Status::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, std::string(to_string(state.state)));
    if (status) {
        if (state.paused_at) {
            status = statement->bind(index++, *state.paused_at);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) {
        if (state.due_at) {
            status = statement->bind(index++, *state.due_at);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) status = statement->bind(index++, state.interval_seconds);
    if (status) status = statement->bind(index++, state.ease);
    if (status) status = statement->bind(index++, state.step);
    if (status) status = statement->bind(index++, state.reps);
    if (status) status = statement->bind(index++, state.lapses);
    if (status) {
        if (state.last_reviewed_at) {
            status = statement->bind(index++, *state.last_reviewed_at);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) status = statement->bind(index++, state.scheduler_version);
    if (status) status = statement->bind(index++, state.updated_at);
    if (status) status = statement->bind(index++, state.card_id);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到学习状态");
    }
    return Status::ok();
}

std::optional<ReviewLog> StudyRepository::find_log(const ReviewEventId& event_id) {
    auto statement = db_.prepare(
        "SELECT id, card_id, profile_id, group_id, session_id, session_item_id, reviewed_at, "
        "local_date, rating, prompt_kind, due_after, state_before, state_after, "
        "interval_before, interval_after, ease_before, ease_after, elapsed_ms, "
        "scheduler_version, applied, source, device_id, reverted_at, recall_ms, answer_ms "
        "FROM review_logs WHERE id = ?");
    if (!statement) {
        return std::nullopt;
    }
    if (!statement->bind(1, event_id)) {
        return std::nullopt;
    }
    auto row = statement->step();
    if (!row || !*row) {
        return std::nullopt;
    }
    return read_log(*statement);
}

Status StudyRepository::insert_log(const ReviewLog& log) {
    auto statement = db_.prepare(
        "INSERT INTO review_logs(id, card_id, profile_id, group_id, session_id, "
        "session_item_id, reviewed_at, local_date, rating, prompt_kind, due_after, "
        "state_before, state_after, interval_before, interval_after, ease_before, "
        "ease_after, elapsed_ms, scheduler_version, applied, source, device_id, recall_ms, answer_ms) "
        "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Status::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, log.id);
    if (status) status = statement->bind(index++, log.card_id);
    if (status) status = statement->bind(index++, log.profile_id);
    if (status) status = statement->bind(index++, log.group_id);
    if (status) status = statement->bind(index++, log.session_id);
    if (status) status = statement->bind(index++, log.session_item_id);
    if (status) status = statement->bind(index++, log.reviewed_at);
    if (status) status = statement->bind(index++, log.local_date);
    if (status) status = statement->bind(index++, std::string(to_string(log.rating)));
    if (status) status = statement->bind(index++, std::string(to_string(log.prompt_kind)));
    if (status) status = statement->bind(index++, log.due_after);
    if (status) status = statement->bind(index++, std::string(to_string(log.state_before)));
    if (status) status = statement->bind(index++, std::string(to_string(log.state_after)));
    if (status) status = statement->bind(index++, log.interval_before);
    if (status) status = statement->bind(index++, log.interval_after);
    if (status) status = statement->bind(index++, log.ease_before);
    if (status) status = statement->bind(index++, log.ease_after);
    if (status) {
        if (log.elapsed_ms) {
            status = statement->bind(index++, *log.elapsed_ms);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) status = statement->bind(index++, log.scheduler_version);
    if (status) status = statement->bind(index++, log.applied ? 1 : 0);
    if (status) status = statement->bind(index++, log.source);
    if (status) {
        if (log.device_id) {
            status = statement->bind(index++, *log.device_id);
        } else {
            status = statement->bind_null(index++);
        }
    }
    for (const auto value : {log.recall_ms, log.answer_ms}) {
        if (!status) break;
        status = value ? statement->bind(index++, *value) : statement->bind_null(index++);
    }
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    return Status::ok();
}

Result<std::vector<ReviewLog>> StudyRepository::history(const ProfileId& profile,
                                                        const CardId& card, int limit) {
    auto statement = db_.prepare(
        "SELECT id, card_id, profile_id, group_id, session_id, session_item_id, reviewed_at, "
        "local_date, rating, prompt_kind, due_after, state_before, state_after, "
        "interval_before, interval_after, ease_before, ease_after, elapsed_ms, "
        "scheduler_version, applied, source, device_id, reverted_at, recall_ms, answer_ms "
        "FROM review_logs WHERE profile_id = ? AND card_id = ? "
        "ORDER BY reviewed_at DESC, id DESC LIMIT ?");
    if (!statement) {
        return Result<std::vector<ReviewLog>>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, card);
    if (status) {
        status = statement->bind(3, static_cast<std::int64_t>(std::clamp(limit, 1, 500)));
    }
    if (!status) {
        return Result<std::vector<ReviewLog>>::fail(status.error());
    }
    std::vector<ReviewLog> logs;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<ReviewLog>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        logs.push_back(read_log(*statement));
    }
    return Result<std::vector<ReviewLog>>::ok(std::move(logs));
}

Result<GardenSummary> StudyRepository::garden_summary(const ProfileId& profile,
                                                      const std::optional<GroupId>& group) {
    std::string sql =
        "SELECT COUNT(*), "
        "COALESCE(SUM(CASE WHEN s.state IN ('learning','relearning') "
        "  AND s.paused_at IS NULL THEN 1 ELSE 0 END), 0), "
        "COALESCE(SUM(CASE WHEN s.state = 'review' AND s.interval_seconds >= 1814400 "
        "  AND s.paused_at IS NULL THEN 1 ELSE 0 END), 0), "
        "COALESCE(SUM(CASE WHEN s.lapses >= 4 THEN 1 ELSE 0 END), 0) " +
        std::string(kFrom) +
        "WHERE c.profile_id = ? AND c.archived_at IS NULL AND g.archived_at IS NULL" +
        group_clause(group);
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<GardenSummary>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (!status) {
        return Result<GardenSummary>::fail(status.error());
    }
    auto row = statement->step();
    if (!row) {
        return Result<GardenSummary>::fail(row.error());
    }
    GardenSummary summary;
    if (*row) {
        summary.total_count = static_cast<int>(statement->int64(0));
        summary.sprouting_count = static_cast<int>(statement->int64(1));
        summary.blooming_count = static_cast<int>(statement->int64(2));
        summary.needs_care_count = static_cast<int>(statement->int64(3));
    }
    return Result<GardenSummary>::ok(summary);
}

Result<std::vector<CardView>> StudyRepository::needs_care(const ProfileId& profile, int limit) {
    CardQuery query;
    query.needs_care_only = true;
    query.limit = limit;
    query.sort = "due";
    auto helper = db_.prepare(
        std::string("SELECT ") + kCardSelectColumns + kFrom +
        "WHERE c.profile_id = ? AND c.archived_at IS NULL AND g.archived_at IS NULL "
        "AND s.lapses >= 4 "
        "ORDER BY s.lapses DESC, c.created_at ASC LIMIT ?");
    if (!helper) {
        return Result<std::vector<CardView>>::fail(helper.error());
    }
    Status status = helper->bind(1, profile);
    if (status) status = helper->bind(2, static_cast<std::int64_t>(std::clamp(limit, 1, 50)));
    if (!status) {
        return Result<std::vector<CardView>>::fail(status.error());
    }
    std::vector<CardView> cards;
    while (true) {
        auto row = helper->step();
        if (!row) {
            return Result<std::vector<CardView>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        cards.push_back(read_card_view(*helper));
    }
    return Result<std::vector<CardView>>::ok(std::move(cards));
}

}  // namespace ws
