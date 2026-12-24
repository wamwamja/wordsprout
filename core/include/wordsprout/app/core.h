#pragma once

#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

#include "nlohmann/json.hpp"
#include "wordsprout/common/result.h"
#include "wordsprout/domain/dictionary.h"
#include "wordsprout/domain/illustration.h"
#include "wordsprout/domain/model.h"
#include "wordsprout/domain/sync.h"
#include "wordsprout/infra/app_paths.h"
#include "wordsprout/infra/card_repository.h"
#include "wordsprout/infra/database.h"
#include "wordsprout/infra/dictionary.h"
#include "wordsprout/infra/file_lock.h"
#include "wordsprout/infra/group_repository.h"
#include "wordsprout/infra/inbox_repository.h"
#include "wordsprout/infra/media_repository.h"
#include "wordsprout/infra/media_store.h"
#include "wordsprout/infra/meta_repository.h"
#include "wordsprout/infra/profile_repository.h"
#include "wordsprout/infra/study_repository.h"
#include "wordsprout/infra/sync_repository.h"

namespace ws {

/// Display name shown on paired TVs when the user has not renamed this device.
inline constexpr char kDefaultDeviceName[] = "词芽";

struct CoreOptions {
    std::string data_root;
    std::string app_version = "1.0.0";
    bool acquire_lock = true;
    std::string dictionary_path;
    std::shared_ptr<Calendar> calendar;
    std::function<Timestamp()> clock;
    std::function<double()> jitter;  // returns [0.9, 1.1]; tests inject a constant
    /// Offline speech for TV pronunciation. Empty means "use the platform
    /// default", which is only enabled in the shared library used by the app
    /// so tests never invoke system voices.
    SpeechProvider speech;
};

/// Application facade. All mutating operations that touch more than one table
/// run in an IMMEDIATE transaction. A single Core instance is used serially by
/// the Flutter FFI isolate; the C ABI adds a mutex around calls.
class Core {
public:
    static Result<std::unique_ptr<Core>> open(CoreOptions options);
    ~Core();

    Core(const Core&) = delete;
    Core& operator=(const Core&) = delete;

    // ---- app / paths -------------------------------------------------------
    const AppPaths& paths() const { return paths_; }
    const std::string& generation() const { return generation_; }
    std::string app_version() const { return app_version_; }
    std::string device_id();
    /// Stable display name broadcast to TVs ("爸爸的手机", "书房 Mac"). It is
    /// independent from the device id and never leaves the trusted LAN.
    std::string device_name();
    /// Accepts 1-32 visible characters after trimming; control characters and
    /// an empty name are rejected so the TV host list stays readable.
    Status set_device_name(const std::string& name);
    /// Persisted runtime pause for TV sharing. Unlike `sync_enabled`, the
    /// sharing settings stay intact; only the listener/announcer stop.
    bool sync_paused();
    Status set_sync_paused(bool paused);
    Timestamp now() const;
    std::string local_date(Timestamp at) const;
    const std::string& last_warning() const { return last_warning_; }
    /// Dismisses the one-shot warning shown after a restore/migration so it
    /// does not reappear on every app.info call.
    void clear_last_warning() { last_warning_.clear(); }
    /// True when the user database could not be opened, was created by a newer
    /// app or failed to migrate. The handle stays alive so the UI can offer
    /// snapshot/ZIP recovery instead of a dead end (product design 6.8, 7.5).
    bool degraded() const { return degraded_; }
    const std::string& recovery_reason() const { return recovery_reason_; }
    std::string media_absolute_path(const std::string& relative) const;
    bool media_exists(const std::string& relative);
    Result<nlohmann::json> replica_capture();
    Status replica_commit(const nlohmann::json& request);

    // ---- profiles ----------------------------------------------------------
    Result<std::vector<ProfileSummary>> profiles();
    Result<Profile> profile(const ProfileId& id);
    Result<Profile> create_profile(const std::string& name, const std::string& avatar,
                                   ProfileMode mode);
    Result<Profile> update_profile(const Profile& profile);
    Result<Profile> set_active_group(const ProfileId& profile, const std::optional<GroupId>& group);
    Status delete_profile(const ProfileId& profile, const std::string& confirm_name);
    /// Removes every profile, card, media file, snapshot and on-device backup,
    /// then starts from a fresh generation (product design 6.8).
    Status wipe_local_data(const std::string& confirm);

    // ---- groups ------------------------------------------------------------
    Result<std::vector<GroupSummary>> groups(const ProfileId& profile,
                                             bool include_archived = false);
    Result<Group> group(const ProfileId& profile, const GroupId& id,
                        bool include_archived = true);
    Result<Group> create_group(const ProfileId& profile, const std::string& name,
                               LearningType type = LearningType::kEnWord);
    Result<Group> rename_group(const ProfileId& profile, const GroupId& id,
                               const std::string& name);
    Status archive_group(const ProfileId& profile, const GroupId& id);
    Status restore_group(const ProfileId& profile, const GroupId& id);
    Status delete_group(const ProfileId& profile, const GroupId& id);

    // ---- cards -------------------------------------------------------------
    Result<CardView> card(const ProfileId& profile, const CardId& id,
                          bool include_archived = true);
    Result<std::vector<CardView>> cards(const ProfileId& profile,
                                        const std::optional<GroupId>& group,
                                        const CardQuery& query);
    /// v1.4.1 garden browser: a filtered page plus total / per-letter counts.
    Result<GardenBrowse> browse_cards(const ProfileId& profile,
                                      const std::optional<GroupId>& group,
                                      const CardQuery& query);
    Result<CardView> add_card(const ProfileId& profile, const CardDraft& draft);
    Result<CardView> update_card(const ProfileId& profile, const CardId& id,
                                 const CardDraft& draft);
    Status archive_card(const ProfileId& profile, const CardId& id);
    Status restore_card(const ProfileId& profile, const CardId& id);
    Status pause_card(const ProfileId& profile, const CardId& id);
    Status resume_card(const ProfileId& profile, const CardId& id);
    Status reset_card(const ProfileId& profile, const CardId& id);
    Status delete_card(const ProfileId& profile, const CardId& id);
    Result<std::vector<ReviewLog>> card_history(const ProfileId& profile, const CardId& id,
                                                int limit = 50);
    /// v1.3: copies a card into another same-type group as an independent new
    /// card. Personal notes, review history and progress stay in the source.
    Result<CardView> copy_card(const ProfileId& profile, const CardId& card,
                               const ProfileId& target_profile,
                               const GroupId& target_group);

    // ---- word inbox (v1.3) -------------------------------------------------
    Result<std::vector<InboxDraft>> inbox(const ProfileId& profile);
    Result<InboxDraft> save_inbox_draft(const ProfileId& profile,
                                        const InboxDraftInput& draft);
    Status delete_inbox_draft(const ProfileId& profile, const std::string& draft);
    /// Turns a draft into a real new card in `group`. The draft is only removed
    /// after the card and its media rows are written.
    Result<CardView> convert_inbox_draft(const ProfileId& profile,
                                         const std::string& draft,
                                         const GroupId& group);

    // ---- study -------------------------------------------------------------
    Result<HomeSummary> home(const ProfileId& profile, const GroupId& group);
    /// Building a desktop batch while a TV lease is active returns kConflict
    /// unless force is true, which ends the TV lease first.
    Result<SessionPlan> build_session(const ProfileId& profile, const GroupId& group,
                                      bool force = false);
    /// "Study this one now" flow used right after adding a card. The caller
    /// submits with explicit_extra=true so the daily allowance can be exceeded.
    Result<SessionPlan> build_card_session(const ProfileId& profile, const GroupId& group,
                                           const CardId& card, bool force = false);
    /// Marks the current item as revealed. If the card was archived, paused,
    /// deleted or lost its prompt material since the batch started, it is
    /// dropped from the batch and the next usable item is returned instead.
    Result<SessionItem> reveal(const SessionId& session, const SessionItemId& item);
    Result<ReviewOutcome> submit_review(const SessionId& session, const SessionItemId& item,
                                        const ReviewEventId& event, Rating rating,
                                        bool explicit_extra = false,
                                        std::optional<std::int64_t> elapsed_ms = std::nullopt,
                                        std::optional<std::int64_t> recall_ms = std::nullopt,
                                        std::optional<std::int64_t> answer_ms = std::nullopt);
    Result<nlohmann::json> study_stats(const ProfileId& profile, const std::optional<GroupId>& group,
                                       bool summary_only = false);
    Result<nlohmann::json> day_records(const ProfileId& profile, const std::optional<GroupId>& group,
                                       const std::string& date, int offset);
    Result<nlohmann::json> sync_study_stats();
    /// v1.3: restores the learning state saved before the latest rating of this
    /// batch and returns to that card's answer side. Available until the next
    /// rating succeeds or the batch is left.
    Result<ReviewUndoOutcome> undo_last_review(const SessionId& session);
    Status abandon_session(const SessionId& session);
    /// Practice-only dictation. `count <= 0` returns the eligible total without
    /// drawing cards; otherwise up to `count` distinct cards are drawn from the
    /// group's unarchived, unpaused cards with usable pronunciation. Card
    /// progress, due times and the daily new-card allowance are untouched.
    Result<DictationPlan> build_dictation(const ProfileId& profile, const GroupId& group,
                                          int count);
    Result<GardenSummary> garden_summary(const ProfileId& profile,
                                         const std::optional<GroupId>& group);
    Result<ParentOverview> parent_overview(const ProfileId& profile,
                                           const std::optional<GroupId>& group);

    // ---- offline dictionary (v1.1) ----------------------------------------
    Status open_dictionary(const std::string& path);
    Result<DictionaryLookup> dictionary_lookup(const std::string& word);

    // ---- generated illustrations (v1.4) -----------------------------------
    /// App-wide illustration provider settings. The provider id, model name
    /// and (for a custom endpoint) the URL are stored here; the API key stays
    /// in the macOS Keychain and never reaches the core.
    IllustrationSettings illustration_settings();
    Result<IllustrationSettings> configure_illustration(const std::string& provider,
                                                        const std::string& model,
                                                        const std::string& base_url);

    // ---- LAN TV sync (v1.1) ------------------------------------------------
    SyncSettings sync_settings();
    Status configure_sync(const SyncSettings& settings);
    Result<SyncAdminStatus> sync_admin_status();
    Result<SyncDevice> sync_authenticate(const std::string& token);
    /// Paired TVs store the `device_id` the desktop generated and sent them;
    /// pass it here so both sides agree. Empty generates a fresh id (tests).
    Result<SyncDevice> register_sync_device(const std::string& name,
                                            const std::string& token,
                                            const std::string& device_id = {});
    Result<SyncSessionInfo> sync_session_info();
    Result<SyncLeaseResult> sync_create_lease(const std::string& device_id, bool force);
    /// Draws a random picture-practice round from the shared group without a
    /// lease or any scheduling change (v1.4.1, 12.6).
    Result<SyncPractice> sync_create_practice(int count = 5);
    Result<RemoteReviewOutcome> sync_submit_events(const std::string& device_id,
                                                   const std::string& lease_id,
                                                   const std::vector<RemoteReviewEvent>& events);
    Status sync_release_lease(const std::string& device_id, const std::string& lease_id);
    Status sync_end_lease();
    Status revoke_sync_device(const std::string& device_id);
    struct SyncMedia {
        std::string absolute_path;
        std::string mime;
        std::int64_t bytes = 0;
        std::string sha256;
    };
    Result<SyncMedia> sync_media(const std::string& device_id, const CardId& card_id,
                                 const std::string& kind);
    std::optional<SyncLease> active_sync_lease();

    // ---- backups -----------------------------------------------------------
    Result<SnapshotInfo> create_snapshot();
    Result<std::vector<SnapshotInfo>> list_snapshots();
    Result<BackupPreflight> export_backup(const std::string& destination);
    Result<BackupPreflight> preflight_backup(const std::string& zip_path);
    Result<BackupPreflight> preflight_snapshot(const std::string& snapshot_path);
    Result<BackupPreflight> restore_backup(const std::string& zip_path);
    Result<BackupPreflight> restore_snapshot(const std::string& snapshot_path);
    /// Removes media files that no card and no inbox draft references. Safe to
    /// run repeatedly: an interrupted delete can simply be retried (10.5).
    Result<int> cleanup_orphan_media();

    // Test/introspection helper: clears all in-memory sessions.
    void clear_sessions();

private:
    explicit Core(CoreOptions options);

    Status initialize();
    Status open_database();
    /// Keeps the core handle open with no database connection so the recovery
    /// commands can still read snapshots and backups.
    Status enter_degraded(const Error& error);
    Status recover_interrupted_restore();
    Status ensure_meta();
    Status daily_snapshot_if_needed();
    Status snapshot_database_to(const std::string& path);
    Status activate_staged_generation(const std::string& staged_dir,
                                      const std::string& new_generation,
                                      const std::string& from_generation);
    /// Every restore is a new independent copy: mint a device id, reset the
    /// display name, close TV sharing and revoke paired TVs copied from the
    /// backup so two devices never share one host identity (v1.6, 4.6).
    Status reset_restored_identity();
    Status prune_sessions();
    void invalidate_media_cache();
    bool cached_media_exists(const std::string& relative);
    Result<CardView> hydrate(CardView view, const ProfileSettings& settings);
    Result<std::vector<CardView>> hydrate_all(std::vector<CardView> views,
                                              const ProfileSettings& settings);
    Result<Profile> require_active_profile(const ProfileId& profile);
    Result<Group> require_active_group(const ProfileId& profile, const GroupId& group);
    Result<CardView> require_active_card(const ProfileId& profile, const CardId& card);
    Result<int> usable_due_count(const ProfileId& profile, const GroupId& group, Timestamp at);
    Result<int> remaining_new_slots(const Profile& profile, const std::string& day);
    Result<std::vector<CardView>> usable_new_cards(const Profile& profile, const GroupId& group,
                                                   int limit);
    Result<std::vector<CardView>> review_batch(const Profile& profile, const GroupId& group,
                                               Timestamp at, int limit);
    Result<SessionPlan> start_session(const ProfileId& profile, const GroupId& group);
    double random_jitter() const;
    Result<std::pair<Profile, Group>> sync_shared_target();
    Result<SyncBatch> build_sync_batch(const Profile& profile, const Group& group,
                                       Timestamp at);
    Result<RemoteReviewResult> apply_remote_event(const SyncDevice& device,
                                                  const SyncLease& lease,
                                                  const std::optional<std::string>& batch_json,
                                                  const RemoteReviewEvent& event, Timestamp at,
                                                  const std::string& local_day);
    /// Cached offline speech for `text`, written under the generation's
    /// speech directory. Returns kNotFound when local speech is unavailable.
    Result<SyncMedia> ensure_speech(const Profile& profile, const std::string& text);
    bool local_speech_enabled(const Profile& profile) const;

    struct SessionItemState {
        SessionItem item;
        bool revealed = false;
        bool start = true;
    };
    struct LastReviewState {
        ReviewLog log;
        StudyState before;
        SessionItemState item;
        bool was_first_grade = false;
        bool bloomed = false;
        bool added_reappear_candidate = false;
        std::vector<CardId> reappeared_added;
    };
    struct SessionState {
        SessionId id;
        ProfileId profile_id;
        GroupId group_id;
        Timestamp created_at = 0;
        int total_start = 0;
        std::deque<SessionItemState> queue;
        std::vector<CardId> graded_cards;
        std::set<CardId> graded_set;
        int bloomed_cards = 0;
        int due_count = 0;
        int new_count = 0;
        std::vector<std::pair<CardId, Timestamp>> reappear_candidates;
        std::set<CardId> reappeared;
        /// The latest applied rating of this batch, kept only until the next
        /// one succeeds so the desktop can undo a mis-tap exactly once.
        std::optional<LastReviewState> last_review;
    };

    SessionState* find_session(const SessionId& id);
    void append_reappear_candidates(SessionState& session, Timestamp at);
    std::optional<SessionItem> next_valid_item(SessionState& session, Timestamp at);
    Result<ReviewOutcome> make_outcome(SessionState& session, const ReviewLog& log,
                                       const CardView& view, bool duplicate);

    CoreOptions options_;
    AppPaths paths_;
    std::string generation_;
    std::string app_version_;
    std::unique_ptr<FileLock> lock_;
    std::unique_ptr<Database> db_;
    std::unique_ptr<ProfileRepository> profiles_;
    std::unique_ptr<GroupRepository> groups_;
    std::unique_ptr<CardRepository> cards_;
    std::unique_ptr<StudyRepository> study_;
    std::unique_ptr<InboxRepository> inbox_;
    std::unique_ptr<SyncRepository> sync_;
    std::unique_ptr<MediaRepository> media_rows_;
    std::unique_ptr<MetaRepository> meta_;
    std::unique_ptr<MediaStore> media_;
    std::unique_ptr<Dictionary> dictionary_;
    std::unordered_map<SessionId, SessionState> sessions_;
    std::unordered_map<std::string, bool> media_cache_;
    std::string last_warning_;
    bool degraded_ = false;
    std::string recovery_reason_;
    std::function<Timestamp()> clock_;
    std::function<double()> jitter_;
    SpeechProvider speech_;
};

}  // namespace ws
