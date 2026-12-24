#include "wordsprout/app/core.h"

#include <algorithm>
#include <cmath>
#include <random>
#include <utility>

#include "wordsprout/common/strings.h"
#include "wordsprout/domain/scheduler.h"

namespace ws {
namespace {

StudyState applied_state(const StudyState& before, const Transition& transition) {
    StudyState state = before;
    state.state = transition.state;
    state.step = transition.step;
    state.interval_seconds = transition.interval_seconds;
    state.ease = transition.ease;
    state.lapses = transition.lapses;
    state.reps = transition.reps;
    state.due_at = transition.due_at;
    state.last_reviewed_at = transition.last_reviewed_at;
    state.scheduler_version = kSchedulerVersion;
    state.updated_at = transition.last_reviewed_at;
    return state;
}

}  // namespace

double Core::random_jitter() const {
    if (!jitter_) {
        return 1.0;
    }
    return std::clamp(jitter_(), kMinJitter, kMaxJitter);
}

Status Core::prune_sessions() {
    const Timestamp cutoff = now() - 4 * kHourMs;
    for (auto it = sessions_.begin(); it != sessions_.end();) {
        if (it->second.created_at < cutoff) {
            it = sessions_.erase(it);
        } else {
            ++it;
        }
    }
    while (sessions_.size() > 16) {
        auto oldest = std::min_element(
            sessions_.begin(), sessions_.end(),
            [](const auto& a, const auto& b) { return a.second.created_at < b.second.created_at; });
        if (oldest == sessions_.end()) {
            break;
        }
        sessions_.erase(oldest);
    }
    return Status::ok();
}

void Core::clear_sessions() { sessions_.clear(); }

Core::SessionState* Core::find_session(const SessionId& id) {
    auto found = sessions_.find(id);
    return found == sessions_.end() ? nullptr : &found->second;
}

Result<int> Core::usable_due_count(const ProfileId& profile_id, const GroupId& group_id,
                                   Timestamp at) {
    auto raw = study_->due_count(profile_id, group_id, at);
    if (!raw) {
        return raw;
    }
    if (*raw == 0) {
        return Result<int>::ok(0);
    }
    auto profile = profiles_->get(profile_id);
    if (!profile) {
        return Result<int>::fail(profile.error());
    }
    // In adult word-to-meaning mode every due card has a usable prompt, so the
    // raw count already matches the queue's filter.
    if (profile->settings.direction == PromptDirection::kWordToMeaning) {
        return raw;
    }
    // A group can have a larger backlog than one review batch. Count every
    // page so the number shown on the home page matches the queue exactly,
    // including cards whose only prompt material is a missing image.
    int usable = 0;
    int offset = 0;
    constexpr int kPageSize = 500;
    while (offset < *raw) {
        auto due = study_->due_cards(profile_id, group_id, at, kPageSize, offset);
        if (!due) {
            return Result<int>::fail(due.error());
        }
        if (due->empty()) {
            break;
        }
        for (auto& view : *due) {
            auto hydrated = hydrate(std::move(view), profile->settings);
            if (!hydrated) {
                return Result<int>::fail(hydrated.error());
            }
            if (hydrated->usable) {
                ++usable;
            }
        }
        offset += static_cast<int>(due->size());
    }
    return Result<int>::ok(usable);
}

Result<int> Core::remaining_new_slots(const Profile& profile, const std::string& day) {
    auto used = study_->daily_used(profile.id, day);
    if (!used) return Result<int>::fail(used.error());
    return Result<int>::ok(std::max(0, profile.settings.new_per_day - *used));
}

Result<std::vector<CardView>> Core::usable_new_cards(const Profile& profile,
                                                     const GroupId& group, int limit) {
    std::vector<CardView> cards;
    constexpr int kPageSize = 32;
    for (int offset = 0; static_cast<int>(cards.size()) < limit; offset += kPageSize) {
        auto page = study_->new_cards(profile.id, group, kPageSize, offset);
        if (!page) return Result<std::vector<CardView>>::fail(page.error());
        for (auto& view : *page) {
            auto card = hydrate(std::move(view), profile.settings);
            if (!card) return Result<std::vector<CardView>>::fail(card.error());
            if (card->usable) cards.push_back(std::move(*card));
            if (static_cast<int>(cards.size()) == limit) break;
        }
        if (page->size() < kPageSize) break;
    }
    return Result<std::vector<CardView>>::ok(std::move(cards));
}

Result<std::vector<CardView>> Core::review_batch(const Profile& profile, const GroupId& group,
                                                 Timestamp at, int limit) {
    std::vector<CardView> cards;
    constexpr int kPageSize = 64;
    for (int offset = 0;; offset += kPageSize) {
        auto page = study_->due_cards(profile.id, group, at, kPageSize, offset);
        if (!page) return Result<std::vector<CardView>>::fail(page.error());
        for (auto& view : *page) {
            auto card = hydrate(std::move(view), profile.settings);
            if (!card) return Result<std::vector<CardView>>::fail(card.error());
            if (!card->usable) continue;
            cards.push_back(std::move(*card));
            if (static_cast<int>(cards.size()) == limit) {
                return Result<std::vector<CardView>>::ok(std::move(cards));
            }
        }
        if (page->size() < kPageSize) break;
    }

    // Due cards always fill the batch first, so a backlog never admits new cards.
    auto remaining = remaining_new_slots(profile, local_date(at));
    if (!remaining) return Result<std::vector<CardView>>::fail(remaining.error());
    const int slots = std::min(*remaining, limit - static_cast<int>(cards.size()));
    auto fresh = usable_new_cards(profile, group, slots);
    if (!fresh) return Result<std::vector<CardView>>::fail(fresh.error());
    for (auto& card : *fresh) cards.push_back(std::move(card));
    return Result<std::vector<CardView>>::ok(std::move(cards));
}

Result<HomeSummary> Core::home(const ProfileId& profile_id, const GroupId& group_id) {
    auto profile = require_active_profile(profile_id);
    if (!profile) {
        return Result<HomeSummary>::fail(profile.error());
    }
    auto group = require_active_group(profile_id, group_id);
    if (!group) {
        return Result<HomeSummary>::fail(group.error());
    }
    const Timestamp at = now();
    const std::string day = local_date(at);
    HomeSummary summary;

    auto total = cards_->total_count(profile_id, group_id);
    if (!total) {
        return Result<HomeSummary>::fail(total.error());
    }
    summary.total_cards = *total;
    summary.has_any_cards = *total > 0;

    auto due_usable = usable_due_count(profile_id, group_id, at);
    if (!due_usable) {
        return Result<HomeSummary>::fail(due_usable.error());
    }
    summary.due_count = *due_usable;
    // Backlog counts what the queue can actually show; cards without usable
    // prompt material must not suppress new cards (8.5 / 11).
    summary.backlogged = *due_usable > 3 * profile->settings.session_chunk;

    auto remaining = remaining_new_slots(*profile, day);
    if (!remaining) return Result<HomeSummary>::fail(remaining.error());
    const int allowance = summary.backlogged ? 0 : *remaining;
    auto fresh = usable_new_cards(*profile, group_id, allowance);
    if (!fresh) return Result<HomeSummary>::fail(fresh.error());
    summary.available_new_count = static_cast<int>(fresh->size());
    if (allowance == 0 && profile->settings.new_per_day > 0) {
        auto remaining_new = study_->new_count(profile_id, group_id);
        if (!remaining_new) {
            return Result<HomeSummary>::fail(remaining_new.error());
        }
        summary.allowance_exhausted = *remaining_new > 0;
    }
    summary.batch_size =
        std::min(profile->settings.session_chunk, summary.due_count + summary.available_new_count);
    summary.estimated_minutes = estimate_minutes(summary.batch_size);
    return Result<HomeSummary>::ok(summary);
}

Result<DictationPlan> Core::build_dictation(const ProfileId& profile_id,
                                            const GroupId& group_id, int count) {
    auto profile = require_active_profile(profile_id);
    if (!profile) {
        return Result<DictationPlan>::fail(profile.error());
    }
    auto group = require_active_group(profile_id, group_id);
    if (!group) {
        return Result<DictationPlan>::fail(group.error());
    }
    auto candidates = cards_->dictation_candidates(profile_id, group_id);
    if (!candidates) {
        return Result<DictationPlan>::fail(candidates.error());
    }
    std::vector<CardView> eligible;
    eligible.reserve(candidates->size());
    for (auto& view : *candidates) {
        auto hydrated = hydrate(std::move(view), profile->settings);
        if (!hydrated) {
            return Result<DictationPlan>::fail(hydrated.error());
        }
        const bool has_recording =
            hydrated->card.audio_path.has_value() && !hydrated->audio_missing;
        const bool has_tts =
            profile->settings.system_tts && !trim(hydrated->card.term).empty();
        if (has_recording || has_tts) {
            eligible.push_back(std::move(*hydrated));
        }
    }

    DictationPlan plan;
    plan.available_count = static_cast<int>(eligible.size());
    if (count <= 0 || eligible.empty()) {
        return Result<DictationPlan>::ok(std::move(plan));
    }
    std::mt19937_64 engine([] {
        std::random_device device;
        std::seed_seq seed{device(), device(), device(), device()};
        return std::mt19937_64(seed);
    }());
    std::shuffle(eligible.begin(), eligible.end(), engine);
    const std::size_t draw =
        std::min<std::size_t>(static_cast<std::size_t>(count), eligible.size());
    eligible.resize(draw);
    plan.cards = std::move(eligible);
    return Result<DictationPlan>::ok(std::move(plan));
}

Result<SessionPlan> Core::build_session(const ProfileId& profile_id, const GroupId& group_id,
                                        bool force) {
    if (auto status = prune_sessions(); !status) {
        return Result<SessionPlan>::fail(status.error());
    }
    auto profile = require_active_profile(profile_id);
    if (!profile) {
        return Result<SessionPlan>::fail(profile.error());
    }
    auto group = require_active_group(profile_id, group_id);
    if (!group) {
        return Result<SessionPlan>::fail(group.error());
    }
    if (auto lease = sync_->active_lease(profile_id, now()); lease) {
        if (!force) {
            return Result<SessionPlan>::fail(
                ErrorCode::kConflict, "电视正在复习这一组，先结束电视复习再开始",
                lease->id);
        }
        if (auto ended = sync_->end_active_leases(profile_id, now()); !ended) {
            return Result<SessionPlan>::fail(ended.error());
        }
    }
    return start_session(profile_id, group_id);
}

Result<SessionPlan> Core::build_card_session(const ProfileId& profile_id,
                                            const GroupId& group_id, const CardId& card_id,
                                            bool force) {
    if (auto status = prune_sessions(); !status) {
        return Result<SessionPlan>::fail(status.error());
    }
    auto profile = require_active_profile(profile_id);
    if (!profile) {
        return Result<SessionPlan>::fail(profile.error());
    }
    auto group = require_active_group(profile_id, group_id);
    if (!group) {
        return Result<SessionPlan>::fail(group.error());
    }
    if (auto lease = sync_->active_lease(profile_id, now()); lease) {
        if (!force) {
            return Result<SessionPlan>::fail(
                ErrorCode::kConflict, "电视正在复习这一组，先结束电视复习再开始",
                lease->id);
        }
        if (auto ended = sync_->end_active_leases(profile_id, now()); !ended) {
            return Result<SessionPlan>::fail(ended.error());
        }
    }
    auto view = require_active_card(profile_id, card_id);
    if (!view) {
        return Result<SessionPlan>::fail(view.error());
    }
    if (view->card.group_id != group_id) {
        return Result<SessionPlan>::fail(ErrorCode::kInvalidArgument, "这张卡不属于当前分组");
    }
    auto hydrated = hydrate(std::move(*view), profile->settings);
    if (!hydrated) {
        return Result<SessionPlan>::fail(hydrated.error());
    }
    if (hydrated->paused) {
        return Result<SessionPlan>::fail(ErrorCode::kPaused, "这条记忆正在休息");
    }
    if (!hydrated->usable) {
        return Result<SessionPlan>::fail(ErrorCode::kInvalidState, "这张卡暂时不能出题");
    }

    for (auto it = sessions_.begin(); it != sessions_.end();) {
        if (it->second.profile_id == profile_id && it->second.group_id == group_id) {
            it = sessions_.erase(it);
        } else {
            ++it;
        }
    }

    const Timestamp at = now();
    SessionState session;
    session.id = new_uuid_v7();
    session.profile_id = profile_id;
    session.group_id = group_id;
    session.created_at = at;
    session.total_start = 1;
    session.due_count = hydrated->state.state == LearningState::kNew ? 0 : 1;
    session.new_count = hydrated->state.state == LearningState::kNew ? 1 : 0;
    SessionItemState item;
    item.item.item_id = new_uuid_v7();
    item.item.card_id = hydrated->card.id;
    item.item.prompt = hydrated->prompt;
    item.item.card = *hydrated;
    item.start = true;
    session.queue.push_back(std::move(item));

    SessionPlan plan;
    plan.session_id = session.id;
    plan.current = session.queue.front().item;
    plan.total_start = 1;
    plan.due_count = session.due_count;
    plan.new_count = session.new_count;
    plan.position = 1;
    sessions_[session.id] = std::move(session);
    return Result<SessionPlan>::ok(std::move(plan));
}

Result<SessionPlan> Core::start_session(const ProfileId& profile_id, const GroupId& group_id) {
    auto profile = profiles_->get(profile_id);
    if (!profile) {
        return Result<SessionPlan>::fail(profile.error());
    }
    const Timestamp at = now();
    // A new batch replaces any in-flight batch for the same group.
    for (auto it = sessions_.begin(); it != sessions_.end();) {
        if (it->second.profile_id == profile_id && it->second.group_id == group_id) {
            it = sessions_.erase(it);
        } else {
            ++it;
        }
    }

    auto batch = review_batch(*profile, group_id, at, profile->settings.session_chunk);
    if (!batch) return Result<SessionPlan>::fail(batch.error());
    auto& queue = *batch;
    if (queue.empty()) {
        return Result<SessionPlan>::fail(ErrorCode::kNotFound, "现在没有可复习的内容");
    }

    SessionState session;
    session.id = new_uuid_v7();
    session.profile_id = profile_id;
    session.group_id = group_id;
    session.created_at = at;
    session.total_start = static_cast<int>(queue.size());
    session.due_count = 0;
    session.new_count = 0;
    for (auto& view : queue) {
        SessionItemState item;
        item.item.item_id = new_uuid_v7();
        item.item.card_id = view.card.id;
        item.item.prompt = view.prompt;
        item.item.card = view;
        item.start = true;
        session.queue.push_back(std::move(item));
        if (view.state.state == LearningState::kNew) {
            ++session.new_count;
        } else {
            ++session.due_count;
        }
    }

    SessionId session_id = session.id;
    SessionItem first = session.queue.front().item;
    SessionPlan plan;
    plan.session_id = session_id;
    plan.current = first;
    plan.total_start = session.total_start;
    plan.due_count = session.due_count;
    plan.new_count = session.new_count;
    plan.position = 1;
    sessions_[session_id] = std::move(session);
    return Result<SessionPlan>::ok(std::move(plan));
}

std::optional<SessionItem> Core::next_valid_item(SessionState& session, Timestamp at) {
    int remaining_start = 0;
    for (const auto& item : session.queue) {
        if (item.start) {
            ++remaining_start;
        }
    }
    if (remaining_start >= 2) {
        for (auto candidate = session.reappear_candidates.begin();
             candidate != session.reappear_candidates.end();) {
            if (candidate->second <= at && !session.reappeared.count(candidate->first)) {
                auto view = cards_->get(session.profile_id, candidate->first);
                if (view && !view->card.archived_at) {
                    auto profile = profiles_->get(session.profile_id);
                    if (profile) {
                        auto hydrated = hydrate(std::move(*view), profile->settings);
                        if (hydrated && hydrated->usable && !hydrated->paused &&
                            hydrated->state.due_at && *hydrated->state.due_at <= at) {
                            SessionItemState item;
                            item.item.item_id = new_uuid_v7();
                            item.item.card_id = hydrated->card.id;
                            item.item.prompt = hydrated->prompt;
                            item.item.card = std::move(*hydrated);
                            item.start = false;
                            session.queue.push_back(std::move(item));
                            session.reappeared.insert(candidate->first);
                            candidate = session.reappear_candidates.erase(candidate);
                            continue;
                        }
                    }
                }
            }
            ++candidate;
        }
    }

    while (!session.queue.empty()) {
        const CardId card_id = session.queue.front().item.card_id;
        auto view = cards_->get(session.profile_id, card_id);
        auto profile = profiles_->get(session.profile_id);
        if (!view || !profile) {
            session.queue.pop_front();
            continue;
        }
        auto hydrated = hydrate(std::move(*view), profile->settings);
        if (!hydrated || hydrated->card.archived_at || hydrated->paused || !hydrated->usable) {
            session.queue.pop_front();
            continue;
        }
        const bool is_reappeared = !session.queue.front().start;
        if (is_reappeared) {
            if (!hydrated->state.due_at || *hydrated->state.due_at > at) {
                session.queue.pop_front();
                continue;
            }
        }
        auto item = session.queue.front().item;
        item.prompt = hydrated->prompt;
        item.card = std::move(*hydrated);
        return item;
    }
    return std::nullopt;
}

Result<SessionItem> Core::reveal(const SessionId& session_id, const SessionItemId& item_id) {
    auto* session = find_session(session_id);
    if (session == nullptr) {
        return Result<SessionItem>::fail(ErrorCode::kNotFound, "这次复习已经结束，请重新开始");
    }
    if (session->queue.empty() || session->queue.front().item.item_id != item_id) {
        return Result<SessionItem>::fail(ErrorCode::kInvalidState,
                                         "当前不是这张卡，请重新开始复习");
    }
    auto profile = profiles_->get(session->profile_id);
    if (!profile) {
        return Result<SessionItem>::fail(profile.error());
    }
    while (!session->queue.empty()) {
        auto& front = session->queue.front();
        auto view = cards_->get(session->profile_id, front.item.card_id);
        if (!view) {
            // The card was permanently deleted after the batch snapshot.
            session->queue.pop_front();
            continue;
        }
        auto hydrated = hydrate(std::move(*view), profile->settings);
        if (!hydrated) {
            return Result<SessionItem>::fail(hydrated.error());
        }
        if (hydrated->card.archived_at || hydrated->paused || !hydrated->usable) {
            // Not reviewable any more: skip it instead of blocking the batch.
            session->queue.pop_front();
            continue;
        }
        front.item.card = *hydrated;
        front.item.prompt = hydrated->prompt;
        front.revealed = true;
        return Result<SessionItem>::ok(front.item);
    }
    return Result<SessionItem>::fail(ErrorCode::kNotFound,
                                     "这一批已经没有可复习的卡了，可以再来一批");
}

Result<ReviewOutcome> Core::make_outcome(SessionState& session, const ReviewLog& log,
                                         const CardView& view, bool duplicate) {
    ReviewOutcome outcome;
    outcome.log = log;
    outcome.duplicate = duplicate;
    outcome.distinct_cards = static_cast<int>(session.graded_set.size());
    outcome.bloomed_cards = session.bloomed_cards;
    outcome.card = view;
    outcome.reviewed_count = static_cast<int>(session.graded_cards.size());
    outcome.remaining = static_cast<int>(session.queue.size());
    auto next = next_valid_item(session, now());
    if (next) {
        outcome.next = *next;
        outcome.completed = false;
    } else {
        outcome.completed = true;
    }
    return Result<ReviewOutcome>::ok(std::move(outcome));
}

Result<ReviewOutcome> Core::submit_review(const SessionId& session_id,
                                          const SessionItemId& item_id,
                                          const ReviewEventId& event_id, Rating rating,
                                          bool explicit_extra,
                                          std::optional<std::int64_t> elapsed_ms,
                                          std::optional<std::int64_t> recall_ms,
                                          std::optional<std::int64_t> answer_ms) {
    if (!looks_like_uuid(event_id)) {
        return Result<ReviewOutcome>::fail(ErrorCode::kInvalidArgument, "评分事件标识无效");
    }
    if (auto existing = study_->find_log(event_id); existing) {
        auto profile = profiles_->get(existing->profile_id);
        if (!profile) {
            return Result<ReviewOutcome>::fail(profile.error());
        }
        auto view = cards_->get(existing->profile_id, existing->card_id);
        if (!view) {
            return Result<ReviewOutcome>::fail(view.error());
        }
        auto hydrated = hydrate(std::move(*view), profile->settings);
        if (!hydrated) {
            return Result<ReviewOutcome>::fail(hydrated.error());
        }
        ReviewOutcome outcome;
        outcome.log = *existing;
        outcome.card = std::move(*hydrated);
        outcome.duplicate = true;
        outcome.completed = true;
        if (auto* session = find_session(session_id); session != nullptr) {
            auto next = next_valid_item(*session, now());
            if (next) {
                outcome.next = *next;
                outcome.completed = false;
            }
            outcome.reviewed_count = static_cast<int>(session->graded_cards.size());
            outcome.distinct_cards = static_cast<int>(session->graded_set.size());
            outcome.remaining = static_cast<int>(session->queue.size());
            outcome.bloomed_cards = session->bloomed_cards;
        }
        return Result<ReviewOutcome>::ok(std::move(outcome));
    }

    auto* session = find_session(session_id);
    if (session == nullptr) {
        return Result<ReviewOutcome>::fail(ErrorCode::kNotFound, "这次复习已经结束，请重新开始");
    }
    if (session->queue.empty() || session->queue.front().item.item_id != item_id) {
        return Result<ReviewOutcome>::fail(ErrorCode::kInvalidState, "当前不是这张卡，请重新开始复习");
    }
    if (!session->queue.front().revealed) {
        return Result<ReviewOutcome>::fail(ErrorCode::kInvalidState, "请先看答案再评分");
    }
    auto profile = profiles_->get(session->profile_id);
    if (!profile) {
        return Result<ReviewOutcome>::fail(profile.error());
    }
    if (profile->mode == ProfileMode::kChild && !profile->settings.extra_grades &&
        (rating == Rating::kHard || rating == Rating::kEasy)) {
        return Result<ReviewOutcome>::fail(ErrorCode::kInvalidArgument,
                                           "儿童模式默认只有两个评分按钮");
    }
    auto group = groups_->get(profile->id, session->group_id);
    if (!group) {
        return Result<ReviewOutcome>::fail(group.error());
    }
    if (group->archived_at) {
        return Result<ReviewOutcome>::fail(ErrorCode::kArchived, "这个分组已经归档");
    }
    auto view = cards_->get(profile->id, session->queue.front().item.card_id);
    if (!view) {
        return Result<ReviewOutcome>::fail(view.error());
    }
    auto hydrated = hydrate(std::move(*view), profile->settings);
    if (!hydrated) {
        return Result<ReviewOutcome>::fail(hydrated.error());
    }
    if (hydrated->card.archived_at) {
        return Result<ReviewOutcome>::fail(ErrorCode::kArchived, "这条记忆已经归档");
    }
    if (hydrated->paused) {
        return Result<ReviewOutcome>::fail(ErrorCode::kPaused, "这条记忆正在休息");
    }
    if (!hydrated->usable) {
        return Result<ReviewOutcome>::fail(ErrorCode::kInvalidState, "这张卡暂时不能复习");
    }

    const Timestamp at = now();
    const std::string day = local_date(at);
    const StudyState before = hydrated->state;
    const bool introduced = before.state == LearningState::kNew;
    if (introduced) {
        auto remaining = remaining_new_slots(*profile, day);
        if (!remaining) {
            return Result<ReviewOutcome>::fail(remaining.error());
        }
        if (!explicit_extra && *remaining == 0) {
            return Result<ReviewOutcome>::fail(
                ErrorCode::kLimitExceeded, "今天的新内容已经学完了，明天继续");
        }
    } else {
        if (!before.due_at || *before.due_at > at) {
            return Result<ReviewOutcome>::fail(ErrorCode::kNotDue, "这张卡还没有到期");
        }
    }

    auto transition =
        apply_review(before, rating, at, profile->settings.max_interval_days, random_jitter());
    if (!transition) {
        return Result<ReviewOutcome>::fail(transition.error());
    }
    const StudyState after = applied_state(before, *transition);

    ReviewLog log;
    log.id = event_id;
    log.session_id = session_id;
    log.session_item_id = item_id;
    log.card_id = before.card_id;
    log.profile_id = profile->id;
    log.group_id = session->group_id;
    log.reviewed_at = at;
    log.local_date = day;
    log.rating = rating;
    log.prompt_kind = session->queue.front().item.prompt;
    log.due_after = transition->due_at;
    log.state_before = before.state;
    log.state_after = after.state;
    log.interval_before = before.interval_seconds;
    log.interval_after = after.interval_seconds;
    log.ease_before = before.ease;
    log.ease_after = after.ease;
    log.elapsed_ms = elapsed_ms;
    log.recall_ms = recall_ms;
    log.answer_ms = answer_ms;
    log.scheduler_version = kSchedulerVersion;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<ReviewOutcome>::fail(tx.error());
    }
    if (auto status = study_->update_state(after); !status) {
        return Result<ReviewOutcome>::fail(status.error());
    }
    if (auto status = study_->insert_log(log); !status) {
        return Result<ReviewOutcome>::fail(status.error());
    }
    if (introduced) {
        if (auto status = study_->increment_daily(profile->id, day, 1); !status) {
            return Result<ReviewOutcome>::fail(status.error());
        }
    }
    if (auto status = tx->commit(); !status) {
        return Result<ReviewOutcome>::fail(status.error());
    }

    const bool was_blooming = is_blooming(before);
    const bool now_blooming = is_blooming(after);
    const bool card_was_new = !session->graded_set.count(before.card_id);

    LastReviewState last;
    last.log = log;
    last.before = before;
    last.item = session->queue.front();
    last.was_first_grade = card_was_new;
    last.bloomed = !was_blooming && now_blooming;
    last.added_reappear_candidate = rating == Rating::kAgain;
    const std::set<CardId> reappeared_before = session->reappeared;

    if (card_was_new) {
        session->graded_cards.push_back(before.card_id);
        session->graded_set.insert(before.card_id);
    }
    if (last.bloomed) {
        ++session->bloomed_cards;
    }
    if (rating == Rating::kAgain) {
        session->reappear_candidates.emplace_back(before.card_id, transition->due_at);
    }
    session->queue.pop_front();

    CardView updated = *hydrated;
    updated.state = after;
    updated.stage = stage_of(after);
    updated.paused = after.paused_at.has_value();
    updated.needs_care = is_needs_care(after);
    auto refreshed = hydrate(std::move(updated), profile->settings);
    if (!refreshed) {
        return Result<ReviewOutcome>::fail(refreshed.error());
    }
    auto outcome = make_outcome(*session, log, *refreshed, false);
    if (!outcome) {
        return outcome;
    }
    for (const auto& card_id : session->reappeared) {
        if (!reappeared_before.count(card_id)) {
            last.reappeared_added.push_back(card_id);
        }
    }
    session->last_review = std::move(last);
    return outcome;
}

Result<ReviewUndoOutcome> Core::undo_last_review(const SessionId& session_id) {
    auto* session = find_session(session_id);
    if (session == nullptr) {
        return Result<ReviewUndoOutcome>::fail(
            ErrorCode::kNotFound, "这次复习已经结束，不能再撤销了");
    }
    if (!session->last_review) {
        return Result<ReviewUndoOutcome>::fail(ErrorCode::kInvalidState,
                                               "没有可以撤销的评分");
    }
    const LastReviewState entry = *session->last_review;
    auto profile = profiles_->get(session->profile_id);
    if (!profile) {
        return Result<ReviewUndoOutcome>::fail(profile.error());
    }
    auto stored = study_->find_log(entry.log.id);
    if (!stored) {
        return Result<ReviewUndoOutcome>::fail(ErrorCode::kInvalidState,
                                               "找不到这次评分的记录");
    }
    if (!stored->applied || stored->reverted_at) {
        return Result<ReviewUndoOutcome>::fail(ErrorCode::kInvalidState,
                                               "这次评分已经撤销过了");
    }
    if (stored->profile_id != session->profile_id ||
        stored->group_id != session->group_id) {
        return Result<ReviewUndoOutcome>::fail(ErrorCode::kInvalidState,
                                               "这次评分不属于当前复习");
    }
    auto current = study_->state_for(profile->id, stored->card_id);
    if (!current) {
        return Result<ReviewUndoOutcome>::fail(current.error());
    }
    const bool matches_after =
        current->state == stored->state_after &&
        current->interval_seconds == stored->interval_after &&
        std::abs(current->ease - stored->ease_after) < 1e-9 &&
        current->due_at.has_value() && *current->due_at == stored->due_after &&
        // A pause after the rating is a deliberate new decision; undo must not
        // silently clear it (architecture 3.11).
        !current->paused_at.has_value();
    if (!matches_after) {
        return Result<ReviewUndoOutcome>::fail(
            ErrorCode::kInvalidState,
            "这张卡在评分后已经变化，不能再撤销了");
    }
    const bool introduced = stored->state_before == LearningState::kNew;

    const Timestamp at = now();
    StudyState restored = entry.before;
    restored.updated_at = at;
    restored.scheduler_version = kSchedulerVersion;

    ReviewUndo undo;
    undo.id = new_uuid_v7();
    undo.log_id = stored->id;
    undo.card_id = stored->card_id;
    undo.profile_id = stored->profile_id;
    undo.group_id = stored->group_id;
    undo.session_id = session->id;
    undo.undone_at = at;

    auto tx = Transaction::begin(*db_);
    if (!tx) {
        return Result<ReviewUndoOutcome>::fail(tx.error());
    }
    if (auto status = study_->update_state(restored); !status) {
        return Result<ReviewUndoOutcome>::fail(status.error());
    }
    if (introduced) {
        if (auto status = study_->restore_daily(profile->id, stored->local_date, 1);
            !status) {
            return Result<ReviewUndoOutcome>::fail(status.error());
        }
    }
    if (auto status = study_->mark_log_reverted(stored->id, at); !status) {
        return Result<ReviewUndoOutcome>::fail(status.error());
    }
    if (auto status = study_->insert_undo(undo); !status) {
        return Result<ReviewUndoOutcome>::fail(status.error());
    }
    if (auto status = tx->commit(); !status) {
        return Result<ReviewUndoOutcome>::fail(status.error());
    }

    // Restore the in-memory batch: give back the graded slot, the bloom count
    // and the appear-again bookkeeping, then put the card back as the current
    // answer-side item.
    if (entry.was_first_grade) {
        auto found = std::find(session->graded_cards.begin(),
                               session->graded_cards.end(), stored->card_id);
        if (found != session->graded_cards.end()) {
            session->graded_cards.erase(found);
        }
        session->graded_set.erase(stored->card_id);
    }
    if (entry.bloomed && session->bloomed_cards > 0) {
        --session->bloomed_cards;
    }
    if (entry.added_reappear_candidate) {
        for (auto candidate = session->reappear_candidates.rbegin();
             candidate != session->reappear_candidates.rend(); ++candidate) {
            if (candidate->first == stored->card_id) {
                session->reappear_candidates.erase(std::next(candidate).base());
                break;
            }
        }
    }
    for (const auto& card_id : entry.reappeared_added) {
        session->reappeared.erase(card_id);
        for (auto queued = session->queue.begin(); queued != session->queue.end();) {
            if (!queued->start && queued->item.card_id == card_id) {
                queued = session->queue.erase(queued);
            } else {
                ++queued;
            }
        }
    }

    auto view = cards_->get(profile->id, stored->card_id);
    if (!view) {
        return Result<ReviewUndoOutcome>::fail(view.error());
    }
    auto hydrated = hydrate(std::move(*view), profile->settings);
    if (!hydrated) {
        return Result<ReviewUndoOutcome>::fail(hydrated.error());
    }
    SessionItemState item = entry.item;
    item.revealed = true;
    item.item.prompt = hydrated->prompt;
    item.item.card = *hydrated;
    session->queue.push_front(item);
    session->last_review.reset();

    ReviewUndoOutcome outcome;
    outcome.log = *stored;
    outcome.log.applied = false;
    outcome.log.reverted_at = at;
    outcome.item = item.item;
    outcome.card = *hydrated;
    outcome.reviewed_count = static_cast<int>(session->graded_cards.size());
    outcome.remaining = static_cast<int>(session->queue.size());
    outcome.distinct_cards = static_cast<int>(session->graded_set.size());
    outcome.bloomed_cards = session->bloomed_cards;
    return Result<ReviewUndoOutcome>::ok(std::move(outcome));
}

Status Core::abandon_session(const SessionId& session_id) {
    sessions_.erase(session_id);
    return Status::ok();
}

}  // namespace ws
