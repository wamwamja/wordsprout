#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "wordsprout/common/ids.h"
#include "wordsprout/common/time.h"

namespace ws {

inline constexpr char kSchedulerVersion[] = "sprout-srs-1";
inline constexpr int kCurrentSchemaVersion = 4;
inline constexpr int kBackupFormatVersion = 1;
inline constexpr int kMaxProfiles = 6;
inline constexpr int kBloomIntervalDays = 21;
inline constexpr int kNeedsCareLapses = 4;

enum class LearningType { kEnWord, kZhCharacter, kZhPhrase };
enum class ProfileMode { kChild, kAdult };
enum class LearningState { kNew, kLearning, kReview, kRelearning };
enum class Rating { kAgain, kHard, kGood, kEasy };
enum class PromptKind { kImageToWord, kMeaningToWord, kWordToMeaning };
enum class PromptDirection { kImageToWord, kWordToMeaning };
enum class Stage { kSeed, kSprout, kLeaf, kBloom };

const char* to_string(LearningType value);
const char* to_string(ProfileMode value);
const char* to_string(LearningState value);
const char* to_string(Rating value);
const char* to_string(PromptKind value);
const char* to_string(PromptDirection value);
const char* to_string(Stage value);

std::optional<LearningType> learning_type_from_string(const std::string& value);
std::optional<ProfileMode> profile_mode_from_string(const std::string& value);
std::optional<LearningState> learning_state_from_string(const std::string& value);
std::optional<Rating> rating_from_string(const std::string& value);
std::optional<PromptKind> prompt_kind_from_string(const std::string& value);
std::optional<PromptDirection> prompt_direction_from_string(const std::string& value);

/// Per-profile study preferences. Persisted as JSON in profiles.settings_json.
struct ProfileSettings {
    PromptDirection direction = PromptDirection::kImageToWord;
    int new_per_day = 2;
    int session_chunk = 8;
    bool auto_play_audio = true;
    bool extra_grades = false;
    int max_interval_days = 180;
    bool reduce_motion = false;
    bool system_tts = true;
};

ProfileSettings default_settings(ProfileMode mode);

struct Profile {
    ProfileId id;
    std::string name;
    std::string avatar;
    ProfileMode mode = ProfileMode::kChild;
    std::optional<GroupId> active_group_id;
    ProfileSettings settings;
    Timestamp created_at = 0;
    Timestamp updated_at = 0;
    std::optional<Timestamp> archived_at;
};

struct Group {
    GroupId id;
    ProfileId profile_id;
    std::string name;
    LearningType learning_type = LearningType::kEnWord;
    Timestamp created_at = 0;
    Timestamp updated_at = 0;
    std::optional<Timestamp> archived_at;
};

struct Card {
    CardId id;
    ProfileId profile_id;
    GroupId group_id;
    std::string term;
    std::string term_normalized;
    std::string reading;
    std::string meaning_zh;
    std::optional<std::string> image_path;
    std::optional<std::string> image_emoji;
    std::optional<std::string> audio_path;
    std::string example;
    std::string source;
    std::string note;
    Timestamp created_at = 0;
    Timestamp updated_at = 0;
    std::optional<Timestamp> archived_at;
};

struct StudyState {
    CardId card_id;
    ProfileId profile_id;
    GroupId group_id;
    LearningState state = LearningState::kNew;
    std::optional<Timestamp> paused_at;
    std::optional<Timestamp> due_at;
    std::int64_t interval_seconds = 0;
    double ease = 2.5;
    int step = 0;
    int reps = 0;
    int lapses = 0;
    std::optional<Timestamp> last_reviewed_at;
    std::string scheduler_version = kSchedulerVersion;
    Timestamp updated_at = 0;
};

struct ReviewLog {
    ReviewEventId id;
    SessionId session_id;
    SessionItemId session_item_id;
    CardId card_id;
    ProfileId profile_id;
    GroupId group_id;
    Timestamp reviewed_at = 0;
    std::string local_date;
    Rating rating = Rating::kGood;
    PromptKind prompt_kind = PromptKind::kWordToMeaning;
    Timestamp due_after = 0;
    LearningState state_before = LearningState::kNew;
    LearningState state_after = LearningState::kNew;
    std::int64_t interval_before = 0;
    std::int64_t interval_after = 0;
    double ease_before = 2.5;
    double ease_after = 2.5;
    std::optional<std::int64_t> elapsed_ms;
    std::optional<std::int64_t> recall_ms;
    std::optional<std::int64_t> answer_ms;
    std::string scheduler_version = kSchedulerVersion;
    /// False for a practice-only rating recorded after a TV lease became stale.
    /// The log still keeps history but does not change scheduling or growth data.
    bool applied = true;
    std::string source = "desktop";  // desktop | tv
    std::optional<std::string> device_id;
    /// Set when the desktop user undid this rating. The original log stays in
    /// history with applied=false and is excluded from effective statistics.
    std::optional<Timestamp> reverted_at;
};

/// A card joined with its scheduling state plus the facts the UI needs to
/// decide how to render it.
struct CardView {
    Card card;
    StudyState state;
    Stage stage = Stage::kSeed;
    bool paused = false;
    bool needs_care = false;
    bool usable = true;
    bool image_missing = false;
    bool audio_missing = false;
    /// Relative path of the 320px thumbnail when the Flutter adapter supplied
    /// one. Derived as `{image_path}.thumb.{ext}` (product design 10.5).
    std::optional<std::string> image_thumb_path;
    PromptKind prompt = PromptKind::kWordToMeaning;
};

struct CardDraft {
    GroupId group_id;
    std::string term;
    std::string reading;
    std::string meaning_zh;
    std::string image_emoji;
    std::optional<std::string> image_source_path;
    /// Optional 320px thumbnail generated alongside `image_source_path`.
    std::optional<std::string> image_thumb_source_path;
    std::optional<std::string> audio_source_path;
    bool keep_existing_image = false;
    bool keep_existing_audio = false;
    std::string example;
    std::string source;
    std::string note;
};

/// A word the user saved before it has a group, meaning or picture. Drafts
/// belong to a profile, never enter the garden or a study queue and never touch
/// the daily new-card allowance.
struct InboxDraft {
    std::string id;
    ProfileId profile_id;
    std::optional<GroupId> group_id;  // target group suggestion; may be null
    std::string term;
    std::string term_normalized;
    std::string reading;
    std::string meaning_zh;
    std::optional<std::string> image_path;
    std::optional<std::string> image_emoji;
    std::optional<std::string> image_sha256;
    std::optional<std::string> image_mime;
    std::int64_t image_bytes = 0;
    std::optional<std::string> audio_path;
    std::optional<std::string> audio_sha256;
    std::optional<std::string> audio_mime;
    std::int64_t audio_bytes = 0;
    std::string example;
    std::string source;
    std::string note;
    Timestamp created_at = 0;
    Timestamp updated_at = 0;
};

struct InboxDraftInput {
    std::string draft_id;  // empty creates a new draft
    std::optional<GroupId> group_id;
    std::string term;
    std::string reading;
    std::string meaning_zh;
    std::string image_emoji;
    std::optional<std::string> image_source_path;
    std::optional<std::string> audio_source_path;
    bool keep_existing_image = false;
    bool keep_existing_audio = false;
    std::string example;
    std::string source;
    std::string note;
};

struct CardQuery {
    std::string search;
    std::optional<Stage> stage;
    bool needs_care_only = false;
    bool include_archived = false;
    bool paused_only = false;
    bool archived_only = false;
    /// Optional A-Z first-letter filter, or "#" for anything else. Ignored by
    /// `cards()` and only used by the garden browsing query (12.5).
    std::string letter;
    std::string sort = "recent";  // recent | term | due
    int limit = 100;
    int offset = 0;
};

/// One page of the garden browser plus the counts the toolbar needs. `total`
/// counts every card matching all filters (including the selected letter),
/// `scope_total` ignores search/stage/letter (drives "no cards in this scope"),
/// and `letters` counts A-Z / "#" with the same filters except the letter.
struct GardenBrowse {
    std::vector<CardView> cards;
    int total = 0;
    int scope_total = 0;
    std::array<int, 27> letters{};  // 0..25 = A..Z, 26 = '#'
};

struct ProfileSummary {
    Profile profile;
    int group_count = 0;
    int card_count = 0;
};

struct GroupSummary {
    Group group;
    int card_count = 0;
    int due_count = 0;
};

struct HomeSummary {
    int due_count = 0;
    int available_new_count = 0;  // within today's remaining allowance
    int batch_size = 0;
    int total_cards = 0;
    int estimated_minutes = 0;
    bool backlogged = false;
    bool allowance_exhausted = false;
    bool has_any_cards = false;
};

struct GardenSummary {
    int total_count = 0;
    int sprouting_count = 0;
    int blooming_count = 0;
    int needs_care_count = 0;
};

struct ParentOverview {
    int total_count = 0;
    int due_count = 0;
    /// Cards never introduced yet. The parent area shows this as "待学".
    int pending_count = 0;
    int added_this_week = 0;
    int needs_care_count = 0;
    int backlog_count = 0;
    int suggested_days = 0;
    std::vector<CardView> recent;
    std::vector<CardView> needs_care;
};

struct SessionItem {
    SessionItemId item_id;
    CardId card_id;
    PromptKind prompt = PromptKind::kWordToMeaning;
    CardView card;
};

struct SessionPlan {
    SessionId session_id;
    SessionItem current;
    int total_start = 0;
    int due_count = 0;
    int new_count = 0;
    int position = 1;
};

/// A practice-only dictation round. It mirrors the eligible card set and the
/// randomly selected cards; nothing in it mutates scheduling.
struct DictationPlan {
    int available_count = 0;
    std::vector<CardView> cards;
};

struct ReviewOutcome {
    ReviewLog log;
    CardView card;
    bool duplicate = false;
    std::optional<SessionItem> next;
    int reviewed_count = 0;
    int remaining = 0;
    int distinct_cards = 0;
    int bloomed_cards = 0;
    bool completed = false;
};

/// Audit row appended when the desktop user undoes the most recent rating.
struct ReviewUndo {
    std::string id;
    ReviewEventId log_id;
    CardId card_id;
    ProfileId profile_id;
    GroupId group_id;
    SessionId session_id;
    Timestamp undone_at = 0;
};

/// Result of undoing the latest saved rating: the original log (now marked as
/// reverted), the restored answer-side item and the refreshed session counts.
struct ReviewUndoOutcome {
    ReviewLog log;
    SessionItem item;
    CardView card;
    int reviewed_count = 0;
    int remaining = 0;
    int distinct_cards = 0;
    int bloomed_cards = 0;
};

struct SnapshotInfo {
    std::string path;
    Timestamp created_at = 0;
    std::int64_t bytes = 0;
};

struct BackupFileEntry {
    std::string path;
    std::int64_t bytes = 0;
    std::string sha256;
    std::string kind;
};

struct BackupManifest {
    int format_version = kBackupFormatVersion;
    int schema_version = kCurrentSchemaVersion;
    Timestamp exported_at = 0;
    std::string app_version;
    std::string device_id;
    std::vector<BackupFileEntry> files;
};

struct BackupPreflight {
    bool valid = false;
    std::string source;  // "zip" | "snapshot"
    Timestamp created_at = 0;
    int schema_version = 0;
    int profile_count = 0;
    int card_count = 0;
    int media_count = 0;
    std::vector<std::string> profile_names;
    std::vector<std::string> missing_media;
    /// Terms of cards that will lose their image/audio after a snapshot restore.
    std::vector<std::string> missing_cards;
    std::vector<std::string> warnings;
};

Stage stage_of(const StudyState& state);
bool is_blooming(const StudyState& state);
bool is_needs_care(const StudyState& state);

/// Chooses the prompt actually shown for a card. Returns nullopt when the card
/// has no usable prompt material (for example an image-only card whose file is
/// missing).
std::optional<PromptKind> prompt_for(const ProfileSettings& settings,
                                     const Card& card,
                                     bool image_available);

}  // namespace ws
