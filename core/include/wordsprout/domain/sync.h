#pragma once

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "wordsprout/common/ids.h"
#include "wordsprout/common/result.h"
#include "wordsprout/common/time.h"
#include "wordsprout/domain/model.h"

namespace ws {

/// Offline speech used when a card has no recording. The desktop implementation
/// shells out to the macOS voice synthesizer; tests inject a fake.
struct SpeechProvider {
    std::function<bool()> available;
    std::function<Result<std::string>(const std::string& text,
                                     const std::string& output_path)>
        synthesize;
    /// Container produced by the platform voice. macOS writes AAC in an M4A
    /// container; Android's TextToSpeech writes WAV. The sync protocol reports
    /// the MIME type, so TVs decode by content instead of assuming M4A.
    std::string extension = ".m4a";
    std::string mime = "audio/mp4";
    /// Identifies the voice/model that produced the audio. It participates in
    /// the speech cache key so switching voices never reuses old clips.
    std::string cache_tag;
};

/// A TV or other LAN device that the desktop has paired with. The plain token is
/// never stored; `token_hash` is SHA-256 over the bearer token.
struct SyncDevice {
    std::string id;
    std::string name;
    std::string token_hash;
    Timestamp paired_at = 0;
    Timestamp last_seen_at = 0;
    std::optional<Timestamp> revoked_at;
};

/// A single batch granted to one TV. Only one lease per profile may be active.
struct SyncLease {
    std::string id;
    ProfileId profile_id;
    GroupId group_id;
    std::string device_id;
    Timestamp created_at = 0;
    Timestamp expires_at = 0;
    std::optional<Timestamp> ended_at;
    int card_count = 0;
};

/// Everything the TV needs to render and later validate a review event. Media
/// metadata comes from the media table so the TV can cache by content hash.
struct SyncBatchCard {
    SessionItemId item_id;
    CardId card_id;
    std::string term;
    std::string reading;
    std::string meaning_zh;
    std::string image_emoji;
    PromptKind prompt = PromptKind::kWordToMeaning;
    Timestamp prompt_version = 0;
    Timestamp state_version = 0;
    std::string scheduler_version = kSchedulerVersion;
    LearningState state = LearningState::kReview;
    std::optional<Timestamp> due_at;
    std::optional<std::string> image_relative_path;
    std::optional<std::string> audio_relative_path;
    std::string image_sha256;
    std::string audio_sha256;
    std::string image_mime;
    std::string audio_mime;
    std::int64_t image_bytes = 0;
    std::int64_t audio_bytes = 0;
    /// Synthesized offline speech for cards without a recording (12.6). Empty
    /// when the card has a recording, the profile disabled local speech or no
    /// English system voice is installed.
    std::string speech_sha256;
    std::string speech_mime;
    std::int64_t speech_bytes = 0;
};

struct SyncBatch {
    std::string batch_id;
    int due_count = 0;
    int new_count = 0;
    std::vector<SyncBatchCard> cards;
};

/// A random picture-practice round. Practice never creates a lease and never
/// changes scheduling; cards are drawn from the shared group only.
struct SyncPractice {
    std::string practice_id;
    Profile profile;
    Group group;
    std::vector<SyncBatchCard> cards;
};

struct SyncLeaseResult {
    SyncLease lease;
    SyncBatch batch;
};

struct SyncSessionInfo {
    Profile profile;
    Group group;
    int due_count = 0;
    int available_new_count = 0;
    int total_count = 0;
    GardenSummary garden;
    std::optional<SyncLease> active_lease;
};

struct RemoteReviewEvent {
    ReviewEventId event_id;
    CardId card_id;
    SessionItemId item_id;
    PromptKind prompt = PromptKind::kWordToMeaning;
    Timestamp prompt_version = 0;
    Timestamp state_version = 0;
    std::string scheduler_version;
    Rating rating = Rating::kGood;
    std::optional<Timestamp> reviewed_at;
    std::optional<std::int64_t> elapsed_ms;
    std::optional<std::int64_t> recall_ms;
    std::optional<std::int64_t> answer_ms;
};

struct RemoteReviewResult {
    ReviewEventId event_id;
    /// applied | history_only | rejected
    std::string status = "rejected";
    bool duplicate = false;
    std::optional<Timestamp> due_at;
    LearningState state = LearningState::kReview;
    std::string message;
};

struct RemoteReviewOutcome {
    std::vector<RemoteReviewResult> results;
};

struct SyncSettings {
    bool enabled = false;
    int port = 47820;
    std::optional<ProfileId> profile_id;
    std::optional<GroupId> group_id;
};

struct SyncDiscoveredTv {
    std::string pairing_id;
    std::string name;
    std::string host;
    int port = 47831;
    Timestamp expires_at = 0;
};

struct SyncAdminStatus {
    SyncSettings settings;
    bool running = false;
    int port = 47820;
    std::string host;  // best-effort LAN IPv4 address for display
    std::vector<std::string> hosts;
    std::vector<SyncDevice> devices;
    std::optional<SyncLease> active_lease;
    std::string profile_name;
    std::string group_name;
    int batch_card_count = 0;
};

}  // namespace ws
