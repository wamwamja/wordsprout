#include "wordsprout/app/core.h"

#include "wordsprout/infra/row_mapping.h"

namespace ws {
namespace {
using Json = nlohmann::json;
using Report = Result<Json>;

// Filter before ranking: undoing a grade must also remove it from the
// first-attempt denominator. Use the stored study day even for delayed TV events.
constexpr char kEffective[] = R"sql(
 FROM review_logs l JOIN groups g ON g.id=l.group_id AND g.profile_id=l.profile_id
 WHERE l.profile_id=?1 AND (?2 IS NULL OR l.group_id=?2)
   AND g.archived_at IS NULL AND l.applied=1 AND l.reverted_at IS NULL
)sql";

Status bind_scope(Statement& statement, const ProfileId& profile,
                  const std::optional<GroupId>& group, const std::string& day) {
    auto status = statement.bind(1, profile);
    if (status) status = group ? statement.bind(2, *group) : statement.bind_null(2);
    if (status) status = statement.bind(3, day);
    return status;
}
}  // namespace

Report Core::study_stats(const ProfileId& profile, const std::optional<GroupId>& group,
                         bool summary_only) {
    auto owner = require_active_profile(profile);
    if (!owner) return Report::fail(owner.error());
    if (group) {
        auto scope = require_active_group(profile, *group);
        if (!scope) return Report::fail(scope.error());
    }
    const auto at = now();
    const auto day = local_date(at);
    // 26 calendar weeks plus the 89 preceding days for the longest window.
    const std::string sql = std::string(R"sql(
        WITH ranked AS (
          SELECT local_date, state_before, rating, recall_ms, answer_ms,
             row_number() OVER (PARTITION BY local_date, card_id ORDER BY reviewed_at, l.id) AS seq
    )sql") + kEffective + R"sql(
           AND local_date BETWEEN date(?3,?4) AND ?3
        )
        SELECT local_date, count(*), sum(state_before='new'), sum(seq=1),
           sum(seq=1 AND state_before='review'),
           sum(seq=1 AND state_before='review' AND rating!='again'),
           sum(rating='again'), sum(rating='hard'), sum(rating='good'), sum(rating='easy'),
           count(recall_ms+answer_ms),
           sum(CASE WHEN answer_ms IS NOT NULL THEN recall_ms END),
           sum(CASE WHEN recall_ms IS NOT NULL THEN answer_ms END)
        FROM ranked GROUP BY local_date
    )sql";
    auto stmt = db_->prepare(sql);
    if (!stmt) return Report::fail(stmt.error());
    auto status = bind_scope(*stmt, profile, group, day);
    if (status) status = stmt->bind(4, std::string(summary_only ? "-6 days" : "-270 days"));
    if (!status) return Report::fail(status.error());
    Json days = Json::object();
    while (true) {
        auto row = stmt->step();
        if (!row) return Report::fail(row.error());
        if (!*row) break;
        auto& bucket = days[stmt->text(0)];
        bucket = {{"total", stmt->int64(1)}, {"new", stmt->int64(2)}};
        if (summary_only) continue;
        int column = 3;
        for (const auto key : {"cards", "first", "remembered", "again", "hard", "good", "easy",
                               "timed", "recall_ms", "answer_ms"}) {
            bucket[key] = stmt->int64(column++);
        }
    }

    // Use the same prompt eligibility as the review queue. An extra day on
    // either side accommodates clock changes; bucket by civil day, not 24h.
    auto due = db_->prepare(std::string("SELECT ") + kCardSelectColumns + R"sql(
        FROM cards c JOIN learning_states s ON c.id=s.card_id
        JOIN groups g ON c.group_id=g.id AND c.profile_id=g.profile_id
        WHERE c.profile_id=?1 AND (?2 IS NULL OR c.group_id=?2)
          AND g.archived_at IS NULL AND c.archived_at IS NULL AND s.paused_at IS NULL
          AND s.state!='new' AND s.due_at>?3 AND s.due_at<=?4
    )sql");
    if (!due) return Report::fail(due.error());
    status = due->bind(1, profile);
    if (status) status = group ? due->bind(2, *group) : due->bind_null(2);
    if (status) status = due->bind(3, at);
    if (status) status = due->bind(4, at + 9 * kDayMs);
    if (!status) return Report::fail(status.error());
    auto end = db_->prepare("SELECT date(?, '+7 days')");
    if (!end) return Report::fail(end.error());
    if (auto bound = end->bind(1, day); !bound) return Report::fail(bound.error());
    auto result = end->step();
    if (!result) return Report::fail(result.error());
    const auto last = end->text(0);
    std::map<std::string, int> forecast;
    while (true) {
        auto row = due->step();
        if (!row) return Report::fail(row.error());
        if (!*row) break;
        auto view = read_card_view(*due);
        const auto date = local_date(*view.state.due_at);
        if (date <= day || date > last) continue;
        auto card = hydrate(std::move(view), owner->settings);
        if (!card) return Report::fail(card.error());
        if (card->usable) ++forecast[date];
    }
    return Report::ok({{"ok", true}, {"profile_id", profile}, {"group_id", group.value_or("")},
                       {"today", day}, {"generated_at", at}, {"days", std::move(days)},
                       {"due", forecast}});
}

Report Core::sync_study_stats() {
    auto scope = sync_shared_target();
    if (!scope) return Report::fail(scope.error());
    return study_stats(scope->first.id, scope->second.id, true);
}

Report Core::day_records(const ProfileId& profile, const std::optional<GroupId>& group,
                         const std::string& date, int offset) {
    if (date.size() != 10 || offset < 0) {
        return Report::fail(ErrorCode::kInvalidArgument, "学习日期或分页位置无效");
    }
    auto owner = require_active_profile(profile);
    if (!owner) return Report::fail(owner.error());
    if (group) {
        auto scope = require_active_group(profile, *group);
        if (!scope) return Report::fail(scope.error());
    }
    // Page cards first so repeated grades cannot straddle two pages.
    const auto sql = std::string(R"sql(
        WITH events AS (
          SELECT l.id, l.card_id, l.reviewed_at, l.rating, l.state_before, g.name,
                 l.recall_ms, l.answer_ms
    )sql") + kEffective + R"sql(
           AND l.local_date=?3
        ), page AS (
          SELECT card_id, min(reviewed_at) AS first_at, count(*) OVER () AS total
          FROM events GROUP BY card_id ORDER BY first_at, card_id LIMIT 30 OFFSET ?4
        )
        SELECT c.id, c.term, c.archived_at, e.name, e.rating, e.state_before,
               e.recall_ms, e.answer_ms, p.total
          FROM page p JOIN events e ON e.card_id=p.card_id JOIN cards c ON c.id=p.card_id
          ORDER BY p.first_at, p.card_id, e.reviewed_at, e.id
    )sql";
    auto stmt = db_->prepare(sql);
    if (!stmt) return Report::fail(stmt.error());
    auto status = bind_scope(*stmt, profile, group, date);
    if (status) status = stmt->bind(4, offset);
    if (!status) return Report::fail(status.error());
    Json cards = Json::array();
    std::int64_t total = 0;
    while (true) {
        auto row = stmt->step();
        if (!row) return Report::fail(row.error());
        if (!*row) break;
        if (cards.empty() || cards.back()["id"] != stmt->text(0)) {
            cards.push_back({{"id", stmt->text(0)}, {"term", stmt->text(1)},
                             {"archived", !stmt->is_null(2)}, {"group", stmt->text(3)},
                             {"events", Json::array()}});
        }
        Json event = {{"rating", stmt->text(4)}, {"new", stmt->text(5) == "new"}};
        if (!stmt->is_null(6)) event["recall_ms"] = stmt->int64(6);
        if (!stmt->is_null(7)) event["answer_ms"] = stmt->int64(7);
        cards.back()["events"].push_back(std::move(event));
        total = stmt->int64(8);
    }
    return Report::ok({{"cards", std::move(cards)}, {"total", total}});
}
}  // namespace ws
