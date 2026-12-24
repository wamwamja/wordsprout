#pragma once

#include <string>

#include "wordsprout/domain/model.h"
#include "wordsprout/infra/database.h"

namespace ws {

/// Column list shared by every card query. Keep in sync with read_card_view.
constexpr char kCardSelectColumns[] =
    "c.id, c.profile_id, c.group_id, c.term, c.term_normalized, c.reading, "
    "c.meaning_zh, c.image_path, c.image_emoji, c.audio_path, c.example, c.source, "
    "c.note, c.created_at, c.updated_at, c.archived_at, "
    "s.state, s.paused_at, s.due_at, s.interval_seconds, s.ease, s.step, s.reps, "
    "s.lapses, s.last_reviewed_at, s.scheduler_version, s.updated_at";

CardView read_card_view(Statement& statement);
Card read_card(Statement& statement);
StudyState read_study_state(Statement& statement, int first_column);

std::optional<std::string> optional_text(Statement& statement, int column);

}  // namespace ws
