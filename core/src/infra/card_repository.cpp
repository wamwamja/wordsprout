#include "wordsprout/infra/card_repository.h"

#include <algorithm>

#include "wordsprout/common/strings.h"
#include "wordsprout/infra/row_mapping.h"

namespace ws {
namespace {

constexpr char kFrom[] =
    " FROM cards c JOIN learning_states s ON s.card_id = c.id "
    " JOIN groups g ON g.id = c.group_id AND g.profile_id = c.profile_id ";

/// First-letter bucket used by the A-Z index. Anything that is not an ASCII
/// letter (including Chinese terms and punctuation) belongs to "#".
constexpr char kLetterExpression[] =
    "CASE WHEN lower(substr(trim(c.term_normalized), 1, 1)) BETWEEN 'a' AND 'z' "
    "THEN upper(substr(trim(c.term_normalized), 1, 1)) ELSE '#' END";

std::string letter_key(const std::string& value) {
    if (value == "#") {
        return "#";
    }
    if (value.size() != 1) {
        return {};
    }
    const char c = value[0];
    if (c >= 'a' && c <= 'z') {
        return std::string(1, static_cast<char>(c - 'a' + 'A'));
    }
    if (c >= 'A' && c <= 'Z') {
        return std::string(1, c);
    }
    return {};
}

int letter_index(const std::string& key) {
    if (key.size() != 1) {
        return -1;
    }
    if (key == "#") {
        return 26;
    }
    return key[0] - 'A';
}

std::string archived_clause(const CardQuery& query) {
    if (query.archived_only) {
        return " AND c.archived_at IS NOT NULL";
    }
    if (!query.include_archived) {
        return " AND c.archived_at IS NULL";
    }
    return {};
}

std::string stage_clause(const CardQuery& query) {
    if (!query.stage) {
        return {};
    }
    // Paused cards are "休息中": they stay in "全部" but must not be counted in
    // a growth-stage filter, matching the garden summary (6.5 / 8.8).
    const std::string not_paused = " AND s.paused_at IS NULL";
    switch (*query.stage) {
        case Stage::kSeed:
            return " AND s.state = 'new'" + not_paused;
        case Stage::kSprout:
            return " AND s.state IN ('learning', 'relearning')" + not_paused;
        case Stage::kLeaf:
            return " AND s.state = 'review' AND s.interval_seconds < 1814400" + not_paused;
        case Stage::kBloom:
            return " AND s.state = 'review' AND s.interval_seconds >= 1814400" +
                   not_paused;
    }
    return {};
}

Result<CardView> read_one(Statement& statement) {
    auto row = statement.step();
    if (!row) {
        return Result<CardView>::fail(row.error());
    }
    if (!*row) {
        return Result<CardView>::fail(ErrorCode::kNotFound, "找不到这条记忆");
    }
    return Result<CardView>::ok(read_card_view(statement));
}

}  // namespace

Result<CardView> CardRepository::get(const ProfileId& profile, const CardId& card,
                                     bool include_archived) {
    const std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom +
                            "WHERE c.profile_id = ? AND c.id = ?" +
                            (include_archived ? "" : " AND c.archived_at IS NULL");
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<CardView>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, card);
    if (!status) {
        return Result<CardView>::fail(status.error());
    }
    return read_one(*statement);
}

Result<CardView> CardRepository::find_active_by_term(const ProfileId& profile,
                                                     const GroupId& group,
                                                     const std::string& normalized_term) {
    const std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom +
                            "WHERE c.profile_id = ? AND c.group_id = ? "
                            "AND c.term_normalized = ? AND c.archived_at IS NULL";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<CardView>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, group);
    if (status) status = statement->bind(3, normalized_term);
    if (!status) {
        return Result<CardView>::fail(status.error());
    }
    return read_one(*statement);
}

Result<std::vector<CardView>> CardRepository::list(const ProfileId& profile,
                                                   const std::optional<GroupId>& group,
                                                   const CardQuery& query) {
    return list_impl(profile, group, query, true);
}

Result<std::vector<CardView>> CardRepository::list_impl(const ProfileId& profile,
                                                        const std::optional<GroupId>& group,
                                                        const CardQuery& query,
                                                        bool paginate) {
    std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom +
                      "WHERE c.profile_id = ?";
    if (group) {
        sql += " AND c.group_id = ?";
    }
    sql += " AND g.archived_at IS NULL";
    sql += archived_clause(query);
    if (query.paused_only) {
        sql += " AND s.paused_at IS NOT NULL";
    }
    if (query.needs_care_only) {
        sql += " AND s.lapses >= 4";
    }
    sql += stage_clause(query);
    const std::string search = trim(query.search);
    if (!search.empty()) {
        sql += " AND (c.term_normalized LIKE ? ESCAPE '\\' OR c.meaning_zh LIKE ? ESCAPE '\\')";
    }
    if (query.sort == "term") {
        sql += " ORDER BY c.term_normalized ASC, c.id ASC";
    } else if (query.sort == "due") {
        sql += " ORDER BY s.due_at IS NULL, s.due_at ASC, c.created_at ASC, c.id ASC";
    } else {
        sql += " ORDER BY c.created_at DESC, c.id DESC";
    }
    const int limit = std::clamp(query.limit, 1, 200);
    const int offset = std::max(0, query.offset);
    if (paginate) {
        sql += " LIMIT ? OFFSET ?";
    }

    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<CardView>>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, profile);
    if (group) {
        if (status) status = statement->bind(index++, *group);
    }
    if (!search.empty()) {
        const std::string pattern = "%" + escape_like(search) + "%";
        const std::string lowered = ascii_lower(search);
        if (status) status = statement->bind(index++, "%" + escape_like(lowered) + "%");
        if (status) status = statement->bind(index++, pattern);
    }
    if (paginate) {
        if (status) status = statement->bind(index++, static_cast<std::int64_t>(limit));
        if (status) status = statement->bind(index++, static_cast<std::int64_t>(offset));
    }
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

Result<GardenBrowse> CardRepository::browse(const ProfileId& profile,
                                            const std::optional<GroupId>& group,
                                            const CardQuery& query) {
    const std::string search = trim(query.search);
    const std::string letter = letter_key(query.letter);

    std::string where = " WHERE c.profile_id = ?";
    if (group) {
        where += " AND c.group_id = ?";
    }
    where += " AND g.archived_at IS NULL";
    where += archived_clause(query);
    if (query.paused_only) {
        where += " AND s.paused_at IS NOT NULL";
    }
    if (query.needs_care_only) {
        where += " AND s.lapses >= 4";
    }
    where += stage_clause(query);
    if (!search.empty()) {
        where +=
            " AND (c.term_normalized LIKE ? ESCAPE '\\' OR c.meaning_zh LIKE ? ESCAPE '\\')";
    }

    const auto bind_common = [&](Statement& statement, int& index) -> Status {
        Status status = statement.bind(index++, profile);
        if (status && group) {
            status = statement.bind(index++, *group);
        }
        if (status && !search.empty()) {
            const std::string pattern = "%" + escape_like(search) + "%";
            const std::string lowered = ascii_lower(search);
            status = statement.bind(index++, "%" + escape_like(lowered) + "%");
            if (status) {
                status = statement.bind(index++, pattern);
            }
        }
        return status;
    };

    GardenBrowse result;

    // Cards in the chosen group scope, before search/stage/letter: used to
    // distinguish "nothing here yet" from "nothing matches these filters".
    {
        std::string sql =
            std::string("SELECT COUNT(*)") +
            " FROM cards c JOIN groups g ON g.id = c.group_id AND g.profile_id = c.profile_id"
            " WHERE c.profile_id = ?";
        if (group) {
            sql += " AND c.group_id = ?";
        }
        sql += " AND g.archived_at IS NULL";
        sql += archived_clause(query);
        auto statement = db_.prepare(sql);
        if (!statement) {
            return Result<GardenBrowse>::fail(statement.error());
        }
        int index = 1;
        Status status = statement->bind(index++, profile);
        if (status && group) {
            status = statement->bind(index++, *group);
        }
        if (!status) {
            return Result<GardenBrowse>::fail(status.error());
        }
        auto row = statement->step();
        if (!row) {
            return Result<GardenBrowse>::fail(row.error());
        }
        if (*row) {
            result.scope_total = static_cast<int>(statement->int64(0));
        }
    }

    // Total with every filter, including the selected letter.
    {
        std::string sql = std::string("SELECT COUNT(*)") + kFrom + where;
        if (!letter.empty()) {
            sql += std::string(" AND ") + kLetterExpression + " = ?";
        }
        auto statement = db_.prepare(sql);
        if (!statement) {
            return Result<GardenBrowse>::fail(statement.error());
        }
        int index = 1;
        Status status = bind_common(*statement, index);
        if (status && !letter.empty()) {
            status = statement->bind(index++, letter);
        }
        if (!status) {
            return Result<GardenBrowse>::fail(status.error());
        }
        auto row = statement->step();
        if (!row) {
            return Result<GardenBrowse>::fail(row.error());
        }
        if (*row) {
            result.total = static_cast<int>(statement->int64(0));
        }
    }

    // Letter availability ignores the selected letter but keeps the search,
    // stage and archive filters (12.5).
    {
        const std::string sql = std::string("SELECT ") + kLetterExpression +
                                " AS letter, COUNT(*)" + kFrom + where +
                                " GROUP BY letter";
        auto statement = db_.prepare(sql);
        if (!statement) {
            return Result<GardenBrowse>::fail(statement.error());
        }
        int index = 1;
        Status status = bind_common(*statement, index);
        if (!status) {
            return Result<GardenBrowse>::fail(status.error());
        }
        while (true) {
            auto row = statement->step();
            if (!row) {
                return Result<GardenBrowse>::fail(row.error());
            }
            if (!*row) {
                break;
            }
            const int index = letter_index(statement->text(0));
            const int count = static_cast<int>(statement->int64(1));
            if (index >= 0 && index < 27) {
                result.letters[static_cast<std::size_t>(index)] = count;
            }
        }
    }

    {
        std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom + where;
        if (!letter.empty()) {
            sql += std::string(" AND ") + kLetterExpression + " = ?";
        }
        if (query.sort == "term") {
            sql += " ORDER BY c.term_normalized ASC, c.id ASC";
        } else if (query.sort == "due") {
            sql += " ORDER BY s.due_at IS NULL, s.due_at ASC, c.created_at ASC, c.id ASC";
        } else {
            sql += " ORDER BY c.created_at DESC, c.id DESC";
        }
        sql += " LIMIT ? OFFSET ?";

        auto statement = db_.prepare(sql);
        if (!statement) {
            return Result<GardenBrowse>::fail(statement.error());
        }
        int index = 1;
        Status status = bind_common(*statement, index);
        if (status && !letter.empty()) {
            status = statement->bind(index++, letter);
        }
        const int limit = std::clamp(query.limit, 1, 200);
        const int offset = std::max(0, query.offset);
        if (status) {
            status = statement->bind(index++, static_cast<std::int64_t>(limit));
        }
        if (status) {
            status = statement->bind(index++, static_cast<std::int64_t>(offset));
        }
        if (!status) {
            return Result<GardenBrowse>::fail(status.error());
        }
        while (true) {
            auto row = statement->step();
            if (!row) {
                return Result<GardenBrowse>::fail(row.error());
            }
            if (!*row) {
                break;
            }
            result.cards.push_back(read_card_view(*statement));
        }
    }

    return Result<GardenBrowse>::ok(std::move(result));
}

Result<std::vector<CardView>> CardRepository::dictation_candidates(const ProfileId& profile,
                                                                   const GroupId& group) {
    const std::string sql = std::string("SELECT ") + kCardSelectColumns + kFrom +
                            "WHERE c.profile_id = ? AND c.group_id = ? "
                            "AND c.archived_at IS NULL AND g.archived_at IS NULL "
                            "AND s.paused_at IS NULL "
                            "ORDER BY c.created_at ASC, c.id ASC";
    auto statement = db_.prepare(sql);
    if (!statement) {
        return Result<std::vector<CardView>>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, group);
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

Result<std::vector<CardView>> CardRepository::recent(const ProfileId& profile, int limit) {
    CardQuery query;
    query.limit = limit;
    query.sort = "recent";
    return list(profile, std::nullopt, query);
}

Result<int> CardRepository::total_count(const ProfileId& profile,
                                        const std::optional<GroupId>& group,
                                        bool include_archived) {
    std::string sql =
        "SELECT COUNT(*) FROM cards c JOIN groups g ON g.id = c.group_id "
        "WHERE c.profile_id = ? AND g.archived_at IS NULL";
    if (group) {
        sql += " AND c.group_id = ?";
    }
    if (!include_archived) {
        sql += " AND c.archived_at IS NULL";
    }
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

Result<Card> CardRepository::create(const Card& card, const StudyState& state) {
    auto statement = db_.prepare(
        "INSERT INTO cards(id, profile_id, group_id, term, term_normalized, reading, "
        "meaning_zh, image_path, image_emoji, audio_path, example, source, note, created_at, "
        "updated_at, archived_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!statement) {
        return Result<Card>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, card.id);
    if (status) status = statement->bind(index++, card.profile_id);
    if (status) status = statement->bind(index++, card.group_id);
    if (status) status = statement->bind(index++, card.term);
    if (status) status = statement->bind(index++, card.term_normalized);
    if (status) status = statement->bind(index++, card.reading);
    if (status) status = statement->bind(index++, card.meaning_zh);
    if (status) {
        if (card.image_path) {
            status = statement->bind(index++, *card.image_path);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) {
        if (card.image_emoji) {
            status = statement->bind(index++, *card.image_emoji);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) {
        if (card.audio_path) {
            status = statement->bind(index++, *card.audio_path);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) status = statement->bind(index++, card.example);
    if (status) status = statement->bind(index++, card.source);
    if (status) status = statement->bind(index++, card.note);
    if (status) status = statement->bind(index++, card.created_at);
    if (status) status = statement->bind(index++, card.updated_at);
    if (status) status = statement->bind_null(index++);
    if (!status) {
        return Result<Card>::fail(status.error());
    }

    auto insert_state = db_.prepare(
        "INSERT INTO learning_states(card_id, profile_id, group_id, state, paused_at, due_at, "
        "interval_seconds, ease, step, reps, lapses, last_reviewed_at, scheduler_version, "
        "updated_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
    if (!insert_state) {
        return Result<Card>::fail(insert_state.error());
    }
    int state_index = 1;
    Status state_status = insert_state->bind(state_index++, state.card_id);
    if (state_status) state_status = insert_state->bind(state_index++, state.profile_id);
    if (state_status) state_status = insert_state->bind(state_index++, state.group_id);
    if (state_status) {
        state_status = insert_state->bind(state_index++, std::string(to_string(state.state)));
    }
    if (state_status) {
        if (state.paused_at) {
            state_status = insert_state->bind(state_index++, *state.paused_at);
        } else {
            state_status = insert_state->bind_null(state_index++);
        }
    }
    if (state_status) {
        if (state.due_at) {
            state_status = insert_state->bind(state_index++, *state.due_at);
        } else {
            state_status = insert_state->bind_null(state_index++);
        }
    }
    if (state_status) state_status = insert_state->bind(state_index++, state.interval_seconds);
    if (state_status) state_status = insert_state->bind(state_index++, state.ease);
    if (state_status) state_status = insert_state->bind(state_index++, state.step);
    if (state_status) state_status = insert_state->bind(state_index++, state.reps);
    if (state_status) state_status = insert_state->bind(state_index++, state.lapses);
    if (state_status) {
        if (state.last_reviewed_at) {
            state_status = insert_state->bind(state_index++, *state.last_reviewed_at);
        } else {
            state_status = insert_state->bind_null(state_index++);
        }
    }
    if (state_status) {
        state_status = insert_state->bind(state_index++, state.scheduler_version);
    }
    if (state_status) state_status = insert_state->bind(state_index++, state.updated_at);
    if (!state_status) {
        return Result<Card>::fail(state_status.error());
    }

    auto step = statement->step();
    if (!step) {
        return Result<Card>::fail(step.error());
    }
    auto state_step = insert_state->step();
    if (!state_step) {
        return Result<Card>::fail(state_step.error());
    }
    return Result<Card>::ok(card);
}

Result<Card> CardRepository::update(const Card& card) {
    auto statement = db_.prepare(
        "UPDATE cards SET term = ?, term_normalized = ?, reading = ?, meaning_zh = ?, "
        "image_path = ?, image_emoji = ?, audio_path = ?, example = ?, source = ?, note = ?, "
        "updated_at = ? WHERE profile_id = ? AND id = ? AND archived_at IS NULL");
    if (!statement) {
        return Result<Card>::fail(statement.error());
    }
    int index = 1;
    Status status = statement->bind(index++, card.term);
    if (status) status = statement->bind(index++, card.term_normalized);
    if (status) status = statement->bind(index++, card.reading);
    if (status) status = statement->bind(index++, card.meaning_zh);
    if (status) {
        if (card.image_path) {
            status = statement->bind(index++, *card.image_path);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) {
        if (card.image_emoji) {
            status = statement->bind(index++, *card.image_emoji);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) {
        if (card.audio_path) {
            status = statement->bind(index++, *card.audio_path);
        } else {
            status = statement->bind_null(index++);
        }
    }
    if (status) status = statement->bind(index++, card.example);
    if (status) status = statement->bind(index++, card.source);
    if (status) status = statement->bind(index++, card.note);
    if (status) status = statement->bind(index++, card.updated_at);
    if (status) status = statement->bind(index++, card.profile_id);
    if (status) status = statement->bind(index++, card.id);
    if (!status) {
        return Result<Card>::fail(status.error());
    }
    auto step = statement->step();
    if (!step) {
        return Result<Card>::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Result<Card>::fail(ErrorCode::kNotFound, "找不到这条记忆");
    }
    return Result<Card>::ok(card);
}

Status CardRepository::archive(const ProfileId& profile, const CardId& card, Timestamp now) {
    auto statement = db_.prepare(
        "UPDATE cards SET archived_at = ?, updated_at = ? "
        "WHERE profile_id = ? AND id = ? AND archived_at IS NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, now);
    if (status) status = statement->bind(2, now);
    if (status) status = statement->bind(3, profile);
    if (status) status = statement->bind(4, card);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这条记忆");
    }
    return Status::ok();
}

Status CardRepository::restore(const ProfileId& profile, const CardId& card, Timestamp now) {
    auto statement = db_.prepare(
        "UPDATE cards SET archived_at = NULL, updated_at = ? "
        "WHERE profile_id = ? AND id = ? AND archived_at IS NOT NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, now);
    if (status) status = statement->bind(2, profile);
    if (status) status = statement->bind(3, card);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kNotFound, "找不到这条记忆");
    }
    return Status::ok();
}

Status CardRepository::remove(const ProfileId& profile, const CardId& card) {
    auto statement = db_.prepare(
        "DELETE FROM cards WHERE profile_id = ? AND id = ? AND archived_at IS NOT NULL");
    if (!statement) {
        return Status::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, card);
    if (!status) {
        return status;
    }
    auto step = statement->step();
    if (!step) {
        return Status::fail(step.error());
    }
    if (db_.changes() == 0) {
        return Status::fail(ErrorCode::kInvalidState, "请先归档这条记忆，再永久删除");
    }
    return Status::ok();
}

Result<std::vector<std::string>> CardRepository::media_paths(const ProfileId& profile,
                                                             const CardId& card) {
    auto statement = db_.prepare(
        "SELECT relative_path FROM media WHERE profile_id = ? AND card_id = ?");
    if (!statement) {
        return Result<std::vector<std::string>>::fail(statement.error());
    }
    Status status = statement->bind(1, profile);
    if (status) status = statement->bind(2, card);
    if (!status) {
        return Result<std::vector<std::string>>::fail(status.error());
    }
    std::vector<std::string> paths;
    while (true) {
        auto row = statement->step();
        if (!row) {
            return Result<std::vector<std::string>>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        paths.push_back(statement->text(0));
    }
    return Result<std::vector<std::string>>::ok(std::move(paths));
}

}  // namespace ws
