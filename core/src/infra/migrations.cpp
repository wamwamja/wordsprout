#include "wordsprout/infra/schema.h"

#include <string>

#include "wordsprout/domain/model.h"

namespace ws {
namespace {

constexpr char kSchemaV1[] = R"sql(
CREATE TABLE profiles (
  id              TEXT PRIMARY KEY,
  name            TEXT NOT NULL,
  avatar          TEXT NOT NULL,
  mode            TEXT NOT NULL CHECK (mode IN ('child', 'adult')),
  active_group_id TEXT,
  settings_json   TEXT NOT NULL DEFAULT '{}',
  created_at      INTEGER NOT NULL,
  updated_at      INTEGER NOT NULL,
  archived_at     INTEGER
);

CREATE TABLE groups (
  id              TEXT PRIMARY KEY,
  profile_id      TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  learning_type   TEXT NOT NULL CHECK (learning_type IN (
                    'en_word', 'zh_character', 'zh_phrase')),
  created_at      INTEGER NOT NULL,
  updated_at      INTEGER NOT NULL,
  archived_at     INTEGER,
  UNIQUE (profile_id, id)
);

CREATE UNIQUE INDEX ux_groups_active_name
  ON groups(profile_id, name)
  WHERE archived_at IS NULL;
CREATE INDEX ix_groups_profile
  ON groups(profile_id, archived_at);

CREATE TABLE cards (
  id               TEXT PRIMARY KEY,
  profile_id       TEXT NOT NULL,
  group_id         TEXT NOT NULL,
  term             TEXT NOT NULL,
  term_normalized  TEXT NOT NULL,
  reading          TEXT NOT NULL DEFAULT '',
  meaning_zh       TEXT NOT NULL DEFAULT '',
  image_path       TEXT,
  image_emoji      TEXT,
  audio_path       TEXT,
  example          TEXT NOT NULL DEFAULT '',
  source           TEXT NOT NULL DEFAULT '',
  note             TEXT NOT NULL DEFAULT '',
  created_at       INTEGER NOT NULL,
  updated_at       INTEGER NOT NULL,
  archived_at      INTEGER,
  UNIQUE (profile_id, group_id, id),
  CHECK (length(trim(term)) > 0),
  CHECK (length(trim(meaning_zh)) > 0
         OR length(trim(coalesce(image_path, ''))) > 0
         OR length(trim(coalesce(image_emoji, ''))) > 0),
  CHECK (image_path IS NULL OR image_emoji IS NULL),
  FOREIGN KEY (profile_id, group_id) REFERENCES groups(profile_id, id) ON DELETE CASCADE
);

CREATE UNIQUE INDEX ux_cards_active_term
  ON cards(group_id, term_normalized)
  WHERE archived_at IS NULL;
CREATE INDEX ix_cards_group_created
  ON cards(group_id, created_at);
CREATE INDEX ix_cards_profile
  ON cards(profile_id, archived_at);

CREATE TABLE learning_states (
  card_id                 TEXT PRIMARY KEY NOT NULL,
  profile_id              TEXT NOT NULL,
  group_id                TEXT NOT NULL,
  state                   TEXT NOT NULL CHECK (state IN (
                            'new', 'learning', 'review', 'relearning')),
  paused_at               INTEGER,
  due_at                  INTEGER,
  interval_seconds        INTEGER NOT NULL DEFAULT 0,
  ease                    REAL NOT NULL DEFAULT 2.5,
  step                    INTEGER NOT NULL DEFAULT 0,
  reps                    INTEGER NOT NULL DEFAULT 0,
  lapses                  INTEGER NOT NULL DEFAULT 0,
  last_reviewed_at        INTEGER,
  scheduler_version       TEXT NOT NULL,
  updated_at              INTEGER NOT NULL,
  CHECK (ease >= 1.3 AND ease <= 3.0),
  CHECK (lapses >= 0 AND reps >= 0),
  FOREIGN KEY (profile_id, group_id, card_id)
    REFERENCES cards(profile_id, group_id, id) ON DELETE CASCADE
);

CREATE INDEX ix_states_due
  ON learning_states(profile_id, group_id, state, due_at)
  WHERE paused_at IS NULL;
CREATE INDEX ix_states_card
  ON learning_states(card_id);

CREATE TABLE daily_new_usage (
  profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  local_date TEXT NOT NULL,
  used_count INTEGER NOT NULL CHECK (used_count >= 0),
  PRIMARY KEY (profile_id, local_date)
);

CREATE TABLE review_logs (
  id                  TEXT PRIMARY KEY,
  card_id             TEXT NOT NULL,
  profile_id          TEXT NOT NULL,
  group_id            TEXT NOT NULL,
  session_id          TEXT NOT NULL,
  session_item_id     TEXT NOT NULL,
  reviewed_at         INTEGER NOT NULL,
  local_date          TEXT NOT NULL,
  rating              TEXT NOT NULL CHECK (rating IN ('again', 'hard', 'good', 'easy')),
  prompt_kind         TEXT NOT NULL CHECK (prompt_kind IN (
                        'image_to_word', 'meaning_to_word', 'word_to_meaning')),
  due_after           INTEGER NOT NULL,
  state_before        TEXT NOT NULL,
  state_after         TEXT NOT NULL,
  interval_before     INTEGER NOT NULL,
  interval_after      INTEGER NOT NULL,
  ease_before         REAL NOT NULL,
  ease_after          REAL NOT NULL,
  elapsed_ms          INTEGER,
  scheduler_version   TEXT NOT NULL,
  FOREIGN KEY (profile_id, group_id, card_id)
    REFERENCES cards(profile_id, group_id, id) ON DELETE CASCADE
);

CREATE INDEX ix_logs_profile_group_date
  ON review_logs(profile_id, group_id, local_date);
CREATE INDEX ix_logs_card_time
  ON review_logs(card_id, reviewed_at);

CREATE TABLE media (
  id              TEXT PRIMARY KEY,
  profile_id      TEXT NOT NULL,
  group_id        TEXT NOT NULL,
  card_id         TEXT NOT NULL,
  relative_path   TEXT NOT NULL,
  sha256          TEXT NOT NULL,
  mime            TEXT NOT NULL,
  bytes           INTEGER NOT NULL,
  created_at      INTEGER NOT NULL,
  UNIQUE (profile_id, relative_path),
  FOREIGN KEY (profile_id, group_id, card_id)
    REFERENCES cards(profile_id, group_id, id) ON DELETE CASCADE
);

CREATE INDEX ix_media_card ON media(profile_id, group_id, card_id);

CREATE TABLE app_meta (
  key    TEXT PRIMARY KEY,
  value  TEXT NOT NULL
);

CREATE TABLE app_settings (
  key    TEXT PRIMARY KEY,
  value  TEXT NOT NULL
);

PRAGMA user_version = 1;
)sql";

constexpr char kSchemaV2[] = R"sql(
ALTER TABLE review_logs ADD COLUMN applied INTEGER NOT NULL DEFAULT 1;
ALTER TABLE review_logs ADD COLUMN source TEXT NOT NULL DEFAULT 'desktop';
ALTER TABLE review_logs ADD COLUMN device_id TEXT;

CREATE TABLE sync_devices (
  id              TEXT PRIMARY KEY,
  name            TEXT NOT NULL,
  token_hash      TEXT NOT NULL UNIQUE,
  paired_at       INTEGER NOT NULL,
  last_seen_at    INTEGER NOT NULL DEFAULT 0,
  revoked_at      INTEGER
);

CREATE TABLE sync_leases (
  id              TEXT PRIMARY KEY,
  profile_id      TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  group_id        TEXT NOT NULL,
  device_id       TEXT NOT NULL,
  created_at      INTEGER NOT NULL,
  expires_at      INTEGER NOT NULL,
  ended_at        INTEGER,
  card_count      INTEGER NOT NULL DEFAULT 0,
  batch_json      TEXT NOT NULL DEFAULT '{}'
);

CREATE INDEX ix_sync_leases_profile
  ON sync_leases(profile_id, ended_at, expires_at);
CREATE INDEX ix_sync_leases_device
  ON sync_leases(device_id);

PRAGMA user_version = 2;
)sql";

constexpr char kSchemaV3[] = R"sql(
CREATE TABLE inbox_drafts (
  id               TEXT PRIMARY KEY,
  profile_id       TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  group_id         TEXT,
  term             TEXT NOT NULL,
  term_normalized  TEXT NOT NULL,
  reading          TEXT NOT NULL DEFAULT '',
  meaning_zh       TEXT NOT NULL DEFAULT '',
  image_path       TEXT,
  image_emoji      TEXT,
  image_sha256     TEXT,
  image_mime       TEXT,
  image_bytes      INTEGER NOT NULL DEFAULT 0,
  audio_path       TEXT,
  audio_sha256     TEXT,
  audio_mime       TEXT,
  audio_bytes      INTEGER NOT NULL DEFAULT 0,
  example          TEXT NOT NULL DEFAULT '',
  source           TEXT NOT NULL DEFAULT '',
  note             TEXT NOT NULL DEFAULT '',
  created_at       INTEGER NOT NULL,
  updated_at       INTEGER NOT NULL,
  CHECK (length(trim(term)) > 0),
  CHECK (image_path IS NULL OR image_emoji IS NULL)
);

CREATE UNIQUE INDEX ux_inbox_profile_term
  ON inbox_drafts(profile_id, term_normalized);
CREATE INDEX ix_inbox_profile
  ON inbox_drafts(profile_id, created_at);

ALTER TABLE review_logs ADD COLUMN reverted_at INTEGER;

CREATE TABLE review_undos (
  id          TEXT PRIMARY KEY,
  log_id      TEXT NOT NULL UNIQUE REFERENCES review_logs(id) ON DELETE CASCADE,
  card_id     TEXT NOT NULL,
  profile_id  TEXT NOT NULL,
  group_id    TEXT NOT NULL,
  session_id  TEXT NOT NULL,
  undone_at   INTEGER NOT NULL
);

CREATE INDEX ix_review_undos_card
  ON review_undos(card_id, undone_at);

PRAGMA user_version = 3;
)sql";

constexpr char kSchemaV4[] = R"sql(
ALTER TABLE review_logs ADD COLUMN recall_ms INTEGER CHECK (recall_ms >= 0);
ALTER TABLE review_logs ADD COLUMN answer_ms INTEGER CHECK (answer_ms >= 0);
PRAGMA user_version = 4;
)sql";

}  // namespace

const char* schema_v1_sql() { return kSchemaV1; }

Result<int> read_user_version(Database& db) {
    auto statement = db.prepare("PRAGMA user_version;");
    if (!statement) {
        return Result<int>::fail(statement.error());
    }
    auto row = statement->step();
    if (!row) {
        return Result<int>::fail(row.error());
    }
    if (!*row) {
        return Result<int>::fail(ErrorCode::kDatabase, "无法读取数据库版本");
    }
    return Result<int>::ok(static_cast<int>(statement->int64(0)));
}

Status migrate(Database& db) {
    auto version = read_user_version(db);
    if (!version) {
        return Status::fail(version.error());
    }
    if (*version > kCurrentSchemaVersion) {
        return Status::fail(
            ErrorCode::kUnsupported, "这个数据库由更新版本的词芽创建，请先升级应用",
            "database user_version " + std::to_string(*version) + " > app " +
                std::to_string(kCurrentSchemaVersion));
    }
    if (*version == kCurrentSchemaVersion) {
        return Status::ok();
    }

    auto tx = Transaction::begin(db);
    if (!tx) {
        return Status::fail(tx.error());
    }
    if (*version == 0) {
        if (auto status = db.exec(kSchemaV1); !status) {
            return status;
        }
        *version = 1;
    }
    if (*version == 1) {
        if (auto status = db.exec(kSchemaV2); !status) {
            return status;
        }
        *version = 2;
    }
    if (*version == 2) {
        if (auto status = db.exec(kSchemaV3); !status) {
            return status;
        }
        *version = 3;
    }
    if (*version == 3) {
        if (auto status = db.exec(kSchemaV4); !status) {
            return status;
        }
        *version = 4;
    }
    if (*version != kCurrentSchemaVersion) {
        return Status::fail(ErrorCode::kUnsupported, "缺少数据库迁移脚本",
                            "no migration from user_version " + std::to_string(*version));
    }
    return tx->commit();
}

}  // namespace ws
