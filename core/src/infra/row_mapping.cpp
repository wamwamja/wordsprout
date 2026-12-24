#include "wordsprout/infra/row_mapping.h"

namespace ws {

std::optional<std::string> optional_text(Statement& statement, int column) {
    if (statement.is_null(column)) {
        return std::nullopt;
    }
    return statement.text(column);
}

Card read_card(Statement& statement) {
    Card card;
    card.id = statement.text(0);
    card.profile_id = statement.text(1);
    card.group_id = statement.text(2);
    card.term = statement.text(3);
    card.term_normalized = statement.text(4);
    card.reading = statement.text(5);
    card.meaning_zh = statement.text(6);
    card.image_path = optional_text(statement, 7);
    card.image_emoji = optional_text(statement, 8);
    card.audio_path = optional_text(statement, 9);
    card.example = statement.text(10);
    card.source = statement.text(11);
    card.note = statement.text(12);
    card.created_at = statement.int64(13);
    card.updated_at = statement.int64(14);
    if (!statement.is_null(15)) {
        card.archived_at = statement.int64(15);
    }
    return card;
}

StudyState read_study_state(Statement& statement, int first_column) {
    StudyState state;
    if (auto value = learning_state_from_string(statement.text(first_column)); value) {
        state.state = *value;
    }
    if (!statement.is_null(first_column + 1)) {
        state.paused_at = statement.int64(first_column + 1);
    }
    if (!statement.is_null(first_column + 2)) {
        state.due_at = statement.int64(first_column + 2);
    }
    state.interval_seconds = statement.int64(first_column + 3);
    state.ease = statement.number(first_column + 4);
    state.step = static_cast<int>(statement.int64(first_column + 5));
    state.reps = static_cast<int>(statement.int64(first_column + 6));
    state.lapses = static_cast<int>(statement.int64(first_column + 7));
    if (!statement.is_null(first_column + 8)) {
        state.last_reviewed_at = statement.int64(first_column + 8);
    }
    state.scheduler_version = statement.text(first_column + 9);
    state.updated_at = statement.int64(first_column + 10);
    return state;
}

CardView read_card_view(Statement& statement) {
    CardView view;
    view.card = read_card(statement);
    view.state = read_study_state(statement, 16);
    view.state.card_id = view.card.id;
    view.state.profile_id = view.card.profile_id;
    view.state.group_id = view.card.group_id;
    view.paused = view.state.paused_at.has_value();
    view.stage = stage_of(view.state);
    view.needs_care = is_needs_care(view.state);
    return view;
}

}  // namespace ws
