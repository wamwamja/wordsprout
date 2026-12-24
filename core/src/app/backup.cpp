#include "wordsprout/app/core.h"

#include <sqlite3.h>
#include <sys/stat.h>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <set>
#include <system_error>

#include "nlohmann/json.hpp"
#include "wordsprout/common/strings.h"
#include "wordsprout/infra/crypto.h"
#include "wordsprout/infra/durable_file.h"
#include "wordsprout/infra/schema.h"
#include "wordsprout/infra/zip.h"

namespace fs = std::filesystem;

namespace ws {
namespace {

constexpr char kBackupFormat[] = "wordsprout-backup";

struct DbInspection {
    int schema_version = 0;
    int card_count = 0;
    std::vector<std::string> profile_names;
    std::vector<std::pair<std::string, std::string>> media;  // path, sha256
};

Status write_file_sync(const std::string& path, const std::string& data) {
    std::ofstream stream(path, std::ios::binary | std::ios::trunc);
    if (!stream) {
        return Status::fail(ErrorCode::kIo, "无法写入文件", path);
    }
    stream.write(data.data(), static_cast<std::streamsize>(data.size()));
    stream.flush();
    if (!stream) {
        return Status::fail(ErrorCode::kIo, "写入文件失败", path);
    }
    stream.close();
    return flush_file(path) ? Status::ok() :
        Status::fail(ErrorCode::kIo, "无法同步文件", path);
}

Timestamp file_mtime_ms(const std::string& path) {
#ifdef _WIN32
    struct _stat64 info {};
    const fs::path filename(std::u8string(path.begin(), path.end()));
    if (::_wstat64(filename.c_str(), &info) != 0) return 0;
#else
    struct stat info {};
    if (::stat(path.c_str(), &info) != 0) return 0;
#endif
    return static_cast<Timestamp>(info.st_mtime) * kSecondMs;
}

Result<DbInspection> inspect_database(const std::string& path) {
    auto db = Database::open_read_only(path);
    if (!db) {
        return Result<DbInspection>::fail(db.error());
    }
    auto integrity = db->prepare("PRAGMA integrity_check;");
    if (!integrity) {
        return Result<DbInspection>::fail(integrity.error());
    }
    auto check_row = integrity->step();
    if (!check_row || !*check_row) {
        return Result<DbInspection>::fail(ErrorCode::kBackupInvalid, "数据库完整性无法确认");
    }
    if (integrity->text(0) != "ok") {
        return Result<DbInspection>::fail(ErrorCode::kBackupInvalid, "数据库完整性检查失败",
                                          integrity->text(0));
    }
    auto foreign = db->prepare("PRAGMA foreign_key_check;");
    if (foreign) {
        auto fk_row = foreign->step();
        if (fk_row && *fk_row) {
            return Result<DbInspection>::fail(ErrorCode::kBackupInvalid,
                                              "备份中的关联数据不完整");
        }
    }
    auto version = read_user_version(*db);
    if (!version) {
        return Result<DbInspection>::fail(version.error());
    }
    if (*version < 1) {
        return Result<DbInspection>::fail(ErrorCode::kBackupInvalid, "备份数据库没有版本信息");
    }
    if (*version > kCurrentSchemaVersion) {
        return Result<DbInspection>::fail(
            ErrorCode::kUnsupported, "这个备份由更新版本的词芽创建，请先升级应用");
    }

    DbInspection info;
    info.schema_version = *version;

    auto profiles = db->prepare(
        "SELECT name FROM profiles WHERE archived_at IS NULL ORDER BY created_at ASC");
    if (!profiles) {
        return Result<DbInspection>::fail(profiles.error());
    }
    while (true) {
        auto row = profiles->step();
        if (!row) {
            return Result<DbInspection>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        info.profile_names.push_back(profiles->text(0));
    }

    auto count = db->prepare("SELECT COUNT(*) FROM cards WHERE archived_at IS NULL");
    if (!count) {
        return Result<DbInspection>::fail(count.error());
    }
    auto count_row = count->step();
    if (count_row && *count_row) {
        info.card_count = static_cast<int>(count->int64(0));
    }

    auto media = db->prepare("SELECT relative_path, sha256 FROM media ORDER BY relative_path");
    if (!media) {
        return Result<DbInspection>::fail(media.error());
    }
    while (true) {
        auto row = media->step();
        if (!row) {
            return Result<DbInspection>::fail(row.error());
        }
        if (!*row) {
            break;
        }
        info.media.emplace_back(media->text(0), media->text(1));
    }
    // v1.3 inbox drafts keep their files on the draft row instead of the media
    // table, but they are still part of a complete backup.
    if (*version >= 3) {
        auto drafts = db->prepare(
            "SELECT image_path, image_sha256, audio_path, audio_sha256 FROM inbox_drafts");
        if (!drafts) {
            return Result<DbInspection>::fail(drafts.error());
        }
        while (true) {
            auto row = drafts->step();
            if (!row) {
                return Result<DbInspection>::fail(row.error());
            }
            if (!*row) {
                break;
            }
            if (!drafts->is_null(0)) {
                info.media.emplace_back(drafts->text(0),
                                        drafts->is_null(1) ? std::string()
                                                           : drafts->text(1));
            }
            if (!drafts->is_null(2)) {
                info.media.emplace_back(drafts->text(2),
                                        drafts->is_null(3) ? std::string()
                                                           : drafts->text(3));
            }
        }
    }
    return Result<DbInspection>::ok(std::move(info));
}

Status write_restore_journal(const AppPaths& paths, const std::string& from,
                             const std::string& to) {
    nlohmann::json journal;
    journal["from"] = from;
    journal["to"] = to;
    journal["created_at"] = system_now_ms();
    const std::string temporary = paths.restore_journal_path() + ".tmp";
    if (auto status = write_file_sync(temporary, journal.dump(2)); !status) {
        return status;
    }
    std::error_code error;
    durable_rename(temporary, paths.restore_journal_path(), error);
    if (error) {
        return Status::fail(ErrorCode::kIo, "无法写入恢复日志", error.message());
    }
    return paths.fsync_directory(paths.root());
}

bool is_media_entry(const std::string& name) { return starts_with(name, "media/"); }

/// Migrates a writable copy during preflight so an older backup is proven to
/// upgrade before anything is switched (product design 6.8).
Status migrate_copy(const std::string& path) {
    auto db = Database::open(path);
    if (!db) {
        return Status::fail(db.error());
    }
    if (auto status = db->configure(); !status) {
        return status;
    }
    auto version = read_user_version(*db);
    if (!version) {
        return Status::fail(version.error());
    }
    if (*version > kCurrentSchemaVersion) {
        return Status::fail(ErrorCode::kUnsupported,
                            "这个备份由更新版本的词芽创建，请先升级应用");
    }
    return migrate(*db);
}

/// Card terms whose image or audio is missing, so the confirm dialog can name
/// what will degrade instead of only counting files (6.8).
std::vector<std::string> card_terms_for_media(const std::string& db_path,
                                              const std::vector<std::string>& paths) {
    std::vector<std::string> terms;
    if (paths.empty()) {
        return terms;
    }
    auto db = Database::open_read_only(db_path);
    if (!db) {
        return terms;
    }
    std::set<std::string> seen;
    // Thumbnails live at `{image_path}.thumb.{ext}`, so a missing thumbnail
    // must still name the card it belongs to.
    const char* queries[] = {
        "SELECT term FROM cards WHERE image_path = ?1 OR audio_path = ?1 "
        "OR ?1 LIKE image_path || '.thumb.%'",
        "SELECT term FROM inbox_drafts WHERE image_path = ?1 OR audio_path = ?1",
    };
    for (const char* sql : queries) {
        auto statement = db->prepare(sql);
        if (!statement) {
            continue;  // inbox_drafts only exists from schema v3
        }
        for (const auto& path : paths) {
            if (auto status = statement->bind(1, path); !status) {
                continue;
            }
            while (true) {
                auto row = statement->step();
                if (!row || !*row) {
                    break;
                }
                const std::string term = statement->text(0);
                if (!term.empty() && seen.insert(term).second) {
                    terms.push_back(term);
                }
            }
            statement->reset();
        }
    }
    return terms;
}


}  // namespace

Status Core::snapshot_database_to(const std::string& path) {
    std::error_code error;
    fs::create_directories(fs::path(path).parent_path(), error);
    if (error) {
        return Status::fail(ErrorCode::kIo, "无法创建快照目录", error.message());
    }
    sqlite3* destination = nullptr;
    if (sqlite3_open_v2(path.c_str(), &destination,
                        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) != SQLITE_OK) {
        const std::string message =
            destination != nullptr ? sqlite3_errmsg(destination) : "无法创建快照";
        if (destination != nullptr) {
            sqlite3_close_v2(destination);
        }
        return Status::fail(ErrorCode::kDatabase, "无法创建数据库快照", message);
    }
    sqlite3_busy_timeout(destination, 5000);
    sqlite3_backup* backup = sqlite3_backup_init(destination, "main", db_->raw(), "main");
    if (backup == nullptr) {
        const std::string message = sqlite3_errmsg(destination);
        sqlite3_close_v2(destination);
        fs::remove(path, error);
        return Status::fail(ErrorCode::kDatabase, "无法创建数据库快照", message);
    }
    int rc = sqlite3_backup_step(backup, -1);
    sqlite3_backup_finish(backup);
    if (rc != SQLITE_DONE) {
        const std::string message = sqlite3_errmsg(destination);
        sqlite3_close_v2(destination);
        fs::remove(path, error);
        return Status::fail(ErrorCode::kDatabase, "创建数据库快照失败", message);
    }
    sqlite3_close_v2(destination);
    flush_file(path);
    return Status::ok();
}

Status Core::daily_snapshot_if_needed() {
    std::error_code error;
    fs::create_directories(paths_.snapshots_dir(), error);
    if (error) {
        last_warning_ = "无法创建快照目录：" + error.message();
        return Status::ok();
    }
    const std::string day = local_date(now());
    const std::string target =
        (fs::path(paths_.snapshots_dir()) / ("daily-" + day + ".db")).string();
    if (!fs::exists(target, error)) {
        const std::string temporary = target + ".tmp";
        if (auto status = snapshot_database_to(temporary); !status) {
            last_warning_ = "今天的数据库快照没有创建成功：" + status.error().message;
            return Status::ok();
        }
        durable_rename(temporary, target, error);
        if (error) {
            last_warning_ = "今天的数据库快照没有创建成功：" + error.message();
            fs::remove(temporary, error);
            return Status::ok();
        }
        paths_.fsync_directory(paths_.snapshots_dir());
    }

    std::vector<std::pair<Timestamp, std::string>> dailies;
    for (const auto& entry : fs::directory_iterator(paths_.snapshots_dir(), error)) {
        const std::string name = entry.path().filename().string();
        if (entry.is_regular_file() && starts_with(name, "daily-") && ends_with(name, ".db")) {
            dailies.emplace_back(file_mtime_ms(entry.path().string()), entry.path().string());
        }
    }
    std::sort(dailies.begin(), dailies.end(), [](const auto& a, const auto& b) {
        return a.first > b.first;
    });
    for (std::size_t i = 7; i < dailies.size(); ++i) {
        fs::remove(dailies[i].second, error);
    }

    // Migration snapshots keep the three newest copies (product design 6.8).
    std::error_code migration_error;
    std::vector<std::pair<Timestamp, std::string>> migrations;
    for (const auto& entry :
         fs::directory_iterator(paths_.migration_snapshots_dir(), migration_error)) {
        const std::string name = entry.path().filename().string();
        if (entry.is_regular_file() && starts_with(name, "pre-migration-") &&
            ends_with(name, ".db")) {
            migrations.emplace_back(file_mtime_ms(entry.path().string()),
                                    entry.path().string());
        }
    }
    std::sort(migrations.begin(), migrations.end(), [](const auto& a, const auto& b) {
        return a.first > b.first;
    });
    for (std::size_t i = 3; i < migrations.size(); ++i) {
        fs::remove(migrations[i].second, error);
    }
    return Status::ok();
}

Result<SnapshotInfo> Core::create_snapshot() {
    std::error_code error;
    fs::create_directories(paths_.snapshots_dir(), error);
    if (error) {
        return Result<SnapshotInfo>::fail(ErrorCode::kIo, "无法创建快照目录", error.message());
    }
    std::string stamp = format_utc_iso8601(now());
    for (char& c : stamp) {
        if (c == ':' || c == 'T' || c == 'Z') {
            c = '-';
        }
    }
    const std::string target =
        (fs::path(paths_.snapshots_dir()) / ("manual-" + stamp + ".db")).string();
    if (auto status = snapshot_database_to(target); !status) {
        return Result<SnapshotInfo>::fail(status.error());
    }
    SnapshotInfo info;
    info.path = target;
    info.created_at = now();
    info.bytes = static_cast<std::int64_t>(fs::file_size(target, error));
    return Result<SnapshotInfo>::ok(std::move(info));
}

Result<std::vector<SnapshotInfo>> Core::list_snapshots() {
    std::error_code error;
    std::vector<SnapshotInfo> snapshots;
    // Daily/manual snapshots and pre-migration copies are both restorable and
    // both matter when the live database is the broken one (6.8).
    for (const auto& directory :
         {paths_.snapshots_dir(), paths_.migration_snapshots_dir()}) {
        std::error_code directory_error;
        if (!fs::exists(directory, directory_error)) {
            continue;
        }
        for (const auto& entry : fs::directory_iterator(directory, directory_error)) {
            if (!entry.is_regular_file() || entry.path().extension() != ".db") {
                continue;
            }
            SnapshotInfo info;
            info.path = entry.path().string();
            info.created_at = file_mtime_ms(info.path);
            info.bytes = static_cast<std::int64_t>(fs::file_size(entry.path(), error));
            snapshots.push_back(std::move(info));
        }
    }
    std::sort(snapshots.begin(), snapshots.end(),
              [](const SnapshotInfo& a, const SnapshotInfo& b) {
                  return a.created_at > b.created_at;
              });
    return Result<std::vector<SnapshotInfo>>::ok(std::move(snapshots));
}

Result<BackupPreflight> Core::export_backup(const std::string& destination) {
    if (destination.empty()) {
        return Result<BackupPreflight>::fail(ErrorCode::kInvalidArgument, "请选择备份保存位置");
    }
    std::error_code error;
    const fs::path destination_path(destination);
    if (destination_path.has_parent_path()) {
        fs::create_directories(destination_path.parent_path(), error);
        if (error) {
            return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法创建备份目录",
                                                 error.message());
        }
    }
    const std::string temporary_zip = destination + ".tmp-" + new_uuid_v7();
    const std::string temporary_db =
        (fs::path(paths_.backups_dir()) / (".export-" + new_uuid_v7() + ".db")).string();
    const auto cleanup = [&] {
        std::error_code ignored;
        fs::remove(temporary_zip, ignored);
        fs::remove(temporary_db, ignored);
    };

    if (auto status = snapshot_database_to(temporary_db); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    auto media = media_rows_->list_all();
    if (!media) {
        cleanup();
        return Result<BackupPreflight>::fail(media.error());
    }

    nlohmann::json manifest;
    manifest["format"] = kBackupFormat;
    manifest["format_version"] = kBackupFormatVersion;
    manifest["schema_version"] = kCurrentSchemaVersion;
    manifest["exported_at"] = now();
    manifest["app_version"] = app_version_;
    manifest["device_id"] = device_id();
    manifest["files"] = nlohmann::json::array();

    const auto add_file = [&manifest](const std::string& path, std::int64_t bytes,
                                      const std::string& sha, const std::string& kind) {
        nlohmann::json entry;
        entry["path"] = path;
        entry["bytes"] = bytes;
        entry["sha256"] = sha;
        entry["kind"] = kind;
        manifest["files"].push_back(std::move(entry));
    };

    std::optional<ZipWriter> zip;
    {
        auto created = ZipWriter::create(temporary_zip);
        if (!created) {
            cleanup();
            return Result<BackupPreflight>::fail(created.error());
        }
        zip.emplace(std::move(*created));
    }

    const std::int64_t db_bytes =
        static_cast<std::int64_t>(fs::file_size(temporary_db, error));
    auto db_sha = sha256_file(temporary_db);
    if (!db_sha) {
        cleanup();
        return Result<BackupPreflight>::fail(db_sha.error());
    }
    if (auto status = zip->add_file_from_path("wordsprout.db", temporary_db); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    add_file("wordsprout.db", db_bytes, *db_sha, "database");

    for (const auto& record : *media) {
        const std::string absolute = media_->absolute_path(record.relative_path);
        if (!fs::is_regular_file(absolute, error)) {
            cleanup();
            return Result<BackupPreflight>::fail(
                ErrorCode::kIo, "有媒体文件缺失，备份没有完成",
                record.relative_path);
        }
        auto sha = sha256_file(absolute);
        if (!sha) {
            cleanup();
            return Result<BackupPreflight>::fail(sha.error());
        }
        if (*sha != record.sha256) {
            cleanup();
            return Result<BackupPreflight>::fail(
                ErrorCode::kBackupInvalid, "有媒体文件与数据库记录不一致，备份没有完成",
                record.relative_path);
        }
        const auto bytes = static_cast<std::int64_t>(fs::file_size(absolute, error));
        if (auto status = zip->add_file_from_path(record.relative_path, absolute); !status) {
            cleanup();
            return Result<BackupPreflight>::fail(status.error());
        }
        add_file(record.relative_path, bytes, *sha, "media");
    }
    auto draft_media = inbox_->list_media();
    if (!draft_media) {
        cleanup();
        return Result<BackupPreflight>::fail(draft_media.error());
    }

    // Phones can run out of space while writing pictures and recordings; fail
    // before writing the archive instead of leaving a truncated backup (v1.6).
    std::int64_t estimated = db_bytes;
    for (const auto& record : *media) {
        estimated += static_cast<std::int64_t>(fs::file_size(
            media_->absolute_path(record.relative_path), error));
    }
    for (const auto& record : *draft_media) {
        estimated += static_cast<std::int64_t>(fs::file_size(
            media_->absolute_path(record.relative_path), error));
    }
    const fs::path space_probe = destination_path.has_parent_path()
                                     ? destination_path.parent_path()
                                     : fs::current_path();
    const auto space = fs::space(space_probe, error);
    constexpr std::int64_t kBackupHeadroom = 32 * 1024 * 1024;
    if (!error && space.available > 0 &&
        space.available < static_cast<std::uintmax_t>(estimated + kBackupHeadroom)) {
        cleanup();
        return Result<BackupPreflight>::fail(
            ErrorCode::kIo, "设备剩余空间不足，无法写入完整备份",
            "至少需要 " + std::to_string((estimated + kBackupHeadroom) / (1024 * 1024)) +
                " MB 可用空间");
    }

    for (const auto& record : *draft_media) {
        const std::string absolute = media_->absolute_path(record.relative_path);
        if (!fs::is_regular_file(absolute, error)) {
            cleanup();
            return Result<BackupPreflight>::fail(
                ErrorCode::kIo, "收件箱里草稿的媒体文件缺失，备份没有完成",
                record.relative_path);
        }
        auto sha = sha256_file(absolute);
        if (!sha) {
            cleanup();
            return Result<BackupPreflight>::fail(sha.error());
        }
        if (!record.sha256.empty() && *sha != record.sha256) {
            cleanup();
            return Result<BackupPreflight>::fail(
                ErrorCode::kBackupInvalid,
                "收件箱草稿的媒体文件与数据库记录不一致，备份没有完成",
                record.relative_path);
        }
        const auto bytes = static_cast<std::int64_t>(fs::file_size(absolute, error));
        if (auto status = zip->add_file_from_path(record.relative_path, absolute); !status) {
            cleanup();
            return Result<BackupPreflight>::fail(status.error());
        }
        add_file(record.relative_path, bytes, *sha, "media");
    }
    if (auto status = zip->add_file("manifest.json", manifest.dump(2)); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    if (auto status = zip->finish(); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    zip.reset();

    durable_rename(temporary_zip, destination_path, error);
    if (error) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法保存备份文件", error.message());
    }
    paths_.fsync_directory(destination_path.parent_path().string());
    fs::remove(temporary_db, error);

    BackupPreflight preflight;
    preflight.valid = true;
    preflight.source = "zip";
    preflight.created_at = now();
    preflight.schema_version = kCurrentSchemaVersion;
    preflight.profile_count = 0;
    preflight.card_count = 0;
    preflight.media_count = static_cast<int>(media->size() + draft_media->size());
    if (fs::file_size(destination_path, error) > 200LL * 1024 * 1024) {
        preflight.warnings.push_back(
            "备份超过 200 MB；在手机上恢复可能因内存不足失败，建议在电脑上恢复");
    }
    auto profiles = profiles_->list(true);
    if (profiles) {
        for (const auto& profile : *profiles) {
            if (!profile.archived_at) {
                preflight.profile_names.push_back(profile.name);
                ++preflight.profile_count;
            }
        }
    }
    auto count_statement = db_->prepare("SELECT COUNT(*) FROM cards WHERE archived_at IS NULL");
    if (count_statement) {
        auto row = count_statement->step();
        if (row && *row) {
            preflight.card_count = static_cast<int>(count_statement->int64(0));
        }
    }
    return Result<BackupPreflight>::ok(std::move(preflight));
}

Result<BackupPreflight> Core::preflight_backup(const std::string& zip_path) {
    const std::string scratch =
        (fs::path(paths_.backups_dir()) / (".preflight-" + new_uuid_v7())).string();
    std::error_code error;
    fs::create_directories(scratch, error);
    if (error) {
        return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法创建预检目录", error.message());
    }
    const auto cleanup = [&] {
        std::error_code ignored;
        fs::remove_all(scratch, ignored);
    };

    auto zip = ZipReader::open(zip_path);
    if (!zip) {
        cleanup();
        return Result<BackupPreflight>::fail(zip.error());
    }
    const ZipEntry* manifest_entry = zip->find("manifest.json");
    if (manifest_entry == nullptr) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份缺少 manifest.json");
    }
    auto manifest_bytes = zip->read(*manifest_entry);
    if (!manifest_bytes) {
        cleanup();
        return Result<BackupPreflight>::fail(manifest_bytes.error());
    }
    auto manifest = nlohmann::json::parse(*manifest_bytes, nullptr, false);
    if (manifest.is_discarded() || !manifest.is_object() ||
        manifest.value("format", "") != kBackupFormat) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份清单格式不正确");
    }
    const int format_version = manifest.value("format_version", 0);
    if (format_version < 1 || format_version > kBackupFormatVersion) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kUnsupported,
                                             "备份格式比当前应用新，请先升级应用");
    }
    const int manifest_schema = manifest.value("schema_version", 0);
    if (manifest_schema < 1 || manifest_schema > kCurrentSchemaVersion) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kUnsupported,
                                             "备份数据库版本比当前应用新，请先升级应用");
    }

    BackupPreflight preflight;
    preflight.valid = true;
    preflight.source = "zip";
    preflight.created_at = manifest.value("exported_at", static_cast<Timestamp>(0));
    preflight.schema_version = manifest_schema;
    preflight.profile_count = 0;
    preflight.card_count = 0;

    // The ZIP reader still loads entries into memory. Warn on large archives so
    // the phone UI can suggest restoring on a computer instead of crashing
    // (v1.6, 4.6; streaming is a P1 hardening item).
    std::int64_t archive_bytes = 0;
    if (manifest.contains("files") && manifest["files"].is_array()) {
        for (const auto& item : manifest["files"]) {
            if (item.is_object() && item["bytes"].is_number_integer()) {
                archive_bytes += item["bytes"].get<std::int64_t>();
            }
        }
    }
    if (archive_bytes > 200LL * 1024 * 1024) {
        preflight.warnings.push_back(
            "备份超过 200 MB；在手机上恢复可能因内存不足失败，建议在电脑上恢复");
    }

    bool manifest_ok = true;
    if (manifest.contains("files") && manifest["files"].is_array()) {
        for (const auto& item : manifest["files"]) {
            if (!item.is_object() || !item.contains("path") || !item["path"].is_string()) {
                preflight.valid = false;
                preflight.warnings.push_back("备份清单条目缺失");
                manifest_ok = false;
                continue;
            }
            const std::string name = item["path"].get<std::string>();
            const ZipEntry* entry = zip->find(name);
            if (entry == nullptr) {
                preflight.valid = false;
                preflight.missing_media.push_back(name);
                manifest_ok = false;
                continue;
            }
            auto bytes = zip->read(*entry);
            if (!bytes) {
                preflight.valid = false;
                preflight.warnings.push_back(bytes.error().message);
                manifest_ok = false;
                continue;
            }
            const std::string expected = item.value("sha256", "");
            if (!expected.empty() && sha256_hex(*bytes) != expected) {
                preflight.valid = false;
                preflight.warnings.push_back("文件哈希不匹配：" + name);
                manifest_ok = false;
            }
            if (item.contains("bytes") && item["bytes"].is_number_integer() &&
                item["bytes"].get<std::int64_t>() != static_cast<std::int64_t>(bytes->size())) {
                preflight.valid = false;
                preflight.warnings.push_back("文件大小不匹配：" + name);
                manifest_ok = false;
            }
        }
    } else {
        preflight.valid = false;
        preflight.warnings.push_back("备份清单缺少文件列表");
        manifest_ok = false;
    }

    const ZipEntry* db_entry = zip->find("wordsprout.db");
    if (db_entry == nullptr) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份缺少数据库文件");
    }
    auto db_bytes = zip->read(*db_entry);
    if (!db_bytes) {
        cleanup();
        return Result<BackupPreflight>::fail(db_bytes.error());
    }
    const std::string db_path = (fs::path(scratch) / "wordsprout.db").string();
    if (auto status = write_file_sync(db_path, *db_bytes); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    auto inspection = inspect_database(db_path);
    if (!inspection) {
        cleanup();
        return Result<BackupPreflight>::fail(inspection.error());
    }
    preflight.profile_names = inspection->profile_names;
    preflight.profile_count = static_cast<int>(inspection->profile_names.size());
    preflight.card_count = inspection->card_count;
    preflight.media_count = static_cast<int>(inspection->media.size());
    preflight.schema_version = inspection->schema_version;
    if (inspection->schema_version < kCurrentSchemaVersion) {
        if (auto status = migrate_copy(db_path); !status) {
            cleanup();
            return Result<BackupPreflight>::fail(status.error());
        }
        auto migrated = inspect_database(db_path);
        if (!migrated) {
            cleanup();
            return Result<BackupPreflight>::fail(migrated.error());
        }
        preflight.warnings.push_back("这个备份来自旧版本，恢复时会升级到当前版本");
        inspection = std::move(migrated);
        preflight.schema_version = inspection->schema_version;
    }

    for (const auto& [path, sha] : inspection->media) {
        const ZipEntry* entry = zip->find(path);
        if (entry == nullptr) {
            preflight.valid = false;
            preflight.missing_media.push_back(path);
            continue;
        }
        auto bytes = zip->read(*entry);
        if (!bytes) {
            preflight.valid = false;
            preflight.warnings.push_back(bytes.error().message);
            continue;
        }
        if (!sha.empty() && sha256_hex(*bytes) != sha) {
            preflight.valid = false;
            preflight.warnings.push_back("媒体与数据库记录的哈希不一致：" + path);
        }
    }
    if (preflight.valid && manifest_ok) {
        preflight.valid = true;
    } else {
        preflight.valid = false;
    }
    cleanup();
    return Result<BackupPreflight>::ok(std::move(preflight));
}

Result<BackupPreflight> Core::preflight_snapshot(const std::string& snapshot_path) {
    std::error_code error;
    if (!fs::is_regular_file(snapshot_path, error)) {
        return Result<BackupPreflight>::fail(ErrorCode::kNotFound, "找不到这个数据库快照");
    }
    // Work on a copy: the migration below must never touch the snapshot file.
    const std::string scratch =
        (fs::path(paths_.backups_dir()) / (".preflight-" + new_uuid_v7())).string();
    fs::create_directories(scratch, error);
    if (error) {
        return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法创建预检目录", error.message());
    }
    const auto cleanup = [&] {
        std::error_code ignored;
        fs::remove_all(scratch, ignored);
    };
    const std::string staged_db = (fs::path(scratch) / "wordsprout.db").string();
    if (auto status = paths_.copy_file(snapshot_path, staged_db); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    auto inspection = inspect_database(staged_db);
    if (!inspection) {
        cleanup();
        return Result<BackupPreflight>::fail(inspection.error());
    }
    BackupPreflight preflight;
    preflight.valid = true;
    preflight.source = "snapshot";
    preflight.created_at = file_mtime_ms(snapshot_path);
    preflight.schema_version = inspection->schema_version;
    if (inspection->schema_version < kCurrentSchemaVersion) {
        if (auto status = migrate_copy(staged_db); !status) {
            cleanup();
            return Result<BackupPreflight>::fail(status.error());
        }
        auto migrated = inspect_database(staged_db);
        if (!migrated) {
            cleanup();
            return Result<BackupPreflight>::fail(migrated.error());
        }
        preflight.warnings.push_back("这个快照来自旧版本，恢复时会升级到当前版本");
        inspection = std::move(migrated);
        preflight.schema_version = inspection->schema_version;
    }
    preflight.profile_names = inspection->profile_names;
    preflight.profile_count = static_cast<int>(inspection->profile_names.size());
    preflight.card_count = inspection->card_count;
    preflight.media_count = static_cast<int>(inspection->media.size());
    for (const auto& [path, sha] : inspection->media) {
        const std::string absolute = paths_.absolute_path(generation_, path);
        std::error_code file_error;
        if (!fs::is_regular_file(absolute, file_error)) {
            preflight.missing_media.push_back(path);
            continue;
        }
        if (sha.empty()) {
            continue;  // older snapshots may not record hashes
        }
        auto actual = sha256_file(absolute);
        if (!actual || *actual != sha) {
            preflight.missing_media.push_back(path);
        }
    }
    preflight.missing_cards = card_terms_for_media(staged_db, preflight.missing_media);
    if (!preflight.missing_media.empty()) {
        preflight.warnings.push_back("有 " + std::to_string(preflight.missing_media.size()) +
                                     " 个媒体文件缺失或损坏，相关卡片会暂时无法出题");
    }
    cleanup();
    return Result<BackupPreflight>::ok(std::move(preflight));
}

Status Core::activate_staged_generation(const std::string& staged_dir,
                                        const std::string& new_generation,
                                        const std::string& from_generation) {
    const std::string final_dir = paths_.generation_dir(new_generation);
    std::error_code error;
    if (fs::exists(final_dir, error)) {
        return Status::fail(ErrorCode::kIo, "目标数据目录已存在");
    }
    durable_rename(staged_dir, final_dir, error);
    if (error) {
        return Status::fail(ErrorCode::kIo, "无法切换数据目录", error.message());
    }
    if (auto status = write_restore_journal(paths_, from_generation, new_generation); !status) {
        return status;
    }
    if (auto status = paths_.write_current_generation(new_generation); !status) {
        return status;
    }

    sessions_.clear();
    media_cache_.clear();
    media_.reset();
    meta_.reset();
    media_rows_.reset();
    study_.reset();
    cards_.reset();
    groups_.reset();
    profiles_.reset();
    db_.reset();
    generation_ = new_generation;
    if (auto status = open_database(); !status) {
        // Attempt to fall back to the previous generation.
        if (!from_generation.empty()) {
            paths_.write_current_generation(from_generation);
            generation_ = from_generation;
            db_.reset();
            media_.reset();
            auto reopened = open_database();
            (void)reopened;
        }
        return status;
    }
    std::error_code ignored;
    fs::remove(paths_.restore_journal_path(), ignored);
    paths_.fsync_directory(paths_.root());
    degraded_ = false;
    recovery_reason_.clear();
    if (auto status = reset_restored_identity(); !status) {
        return status;
    }
    daily_snapshot_if_needed();
    return Status::ok();
}

Status Core::reset_restored_identity() {
    // Restoring creates an independent copy, never a clone of the source
    // device (v1.6, 4.6). A fresh id keeps future TV pairings unambiguous.
    if (auto status = meta_->set_meta("device_id", new_uuid_v7()); !status) {
        return status;
    }
    if (auto status = meta_->set_meta("device_name", kDefaultDeviceName); !status) {
        return status;
    }
    if (auto status = meta_->set_setting("sync_enabled", "0"); !status) {
        return status;
    }
    if (auto status = meta_->set_setting("sync_paused", "0"); !status) {
        return status;
    }
    if (auto status = sync_->end_all_leases(now()); !status) {
        return status;
    }
    if (auto status = sync_->remove_all(); !status) {
        return status;
    }
    last_warning_ =
        "已从备份恢复副本：设备身份与电视配对已重置，电视需要重新配对一次。"
        "导入是整库替换，之后两端各自独立，不会自动合并。";
    return Status::ok();
}

Result<BackupPreflight> Core::restore_backup(const std::string& zip_path) {
    auto preflight = preflight_backup(zip_path);
    if (!preflight) {
        return preflight;
    }
    if (!preflight->valid) {
        std::string detail;
        for (const auto& warning : preflight->warnings) {
            if (!detail.empty()) {
                detail += "；";
            }
            detail += warning;
        }
        if (detail.empty() && !preflight->missing_media.empty()) {
            detail = "备份中有 " + std::to_string(preflight->missing_media.size()) +
                     " 个媒体文件缺失";
        }
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid,
                                             "备份预检没有通过，原数据没有被修改", detail);
    }

    // Staging duplicates the archive contents inside the data directory, so
    // require roughly twice the ZIP size before touching anything.
    {
        std::error_code space_error;
        const auto zip_bytes = fs::file_size(zip_path, space_error);
        const auto space = fs::space(paths_.data_root(), space_error);
        const std::uintmax_t needed =
            static_cast<std::uintmax_t>(zip_bytes) * 2 + 64 * 1024 * 1024;
        if (!space_error && space.available > 0 && space.available < needed) {
            return Result<BackupPreflight>::fail(
                ErrorCode::kIo, "设备剩余空间不足，无法恢复这个备份",
                "至少需要 " + std::to_string(needed / (1024 * 1024)) + " MB 可用空间");
        }
    }

    const std::string staged = (fs::path(paths_.data_root()) / (".stage-" + new_uuid_v7())).string();
    std::error_code error;
    fs::create_directories(staged, error);
    if (error) {
        return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法创建恢复暂存目录", error.message());
    }
    const auto cleanup = [&] {
        std::error_code ignored;
        fs::remove_all(staged, ignored);
    };

    auto zip = ZipReader::open(zip_path);
    if (!zip) {
        cleanup();
        return Result<BackupPreflight>::fail(zip.error());
    }
    auto manifest_bytes = zip->read("manifest.json");
    if (!manifest_bytes) {
        cleanup();
        return Result<BackupPreflight>::fail(manifest_bytes.error());
    }
    auto manifest = nlohmann::json::parse(*manifest_bytes, nullptr, false);
    if (manifest.is_discarded() || !manifest.contains("files") ||
        !manifest["files"].is_array()) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份清单不完整");
    }
    for (const auto& item : manifest["files"]) {
        if (!item.is_object() || !item.contains("path") || !item["path"].is_string()) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份清单条目损坏");
        }
        const std::string name = item["path"].get<std::string>();
        if (name == "wordsprout.db") {
            continue;  // extracted below
        }
        if (!is_media_entry(name)) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid,
                                                 "备份中包含未知文件类型", name);
        }
    }

    const ZipEntry* db_entry = zip->find("wordsprout.db");
    if (db_entry == nullptr) {
        cleanup();
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份缺少数据库文件");
    }
    auto db_bytes = zip->read(*db_entry);
    if (!db_bytes) {
        cleanup();
        return Result<BackupPreflight>::fail(db_bytes.error());
    }
    const std::string staged_db = (fs::path(staged) / "wordsprout.db").string();
    if (auto status = write_file_sync(staged_db, *db_bytes); !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }

    for (const auto& item : manifest["files"]) {
        const std::string name = item["path"].get<std::string>();
        if (name == "wordsprout.db") {
            continue;
        }
        const ZipEntry* entry = zip->find(name);
        if (entry == nullptr) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid, "备份缺少文件", name);
        }
        auto bytes = zip->read(*entry);
        if (!bytes) {
            cleanup();
            return Result<BackupPreflight>::fail(bytes.error());
        }
        const std::string expected = item.value("sha256", "");
        if (!expected.empty() && sha256_hex(*bytes) != expected) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid,
                                                 "备份文件校验失败", name);
        }
        const std::string target = (fs::path(staged) / name).string();
        fs::create_directories(fs::path(target).parent_path(), error);
        if (error) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法创建媒体目录", error.message());
        }
        if (auto status = write_file_sync(target, *bytes); !status) {
            cleanup();
            return Result<BackupPreflight>::fail(status.error());
        }
    }

    auto inspection = inspect_database(staged_db);
    if (!inspection) {
        cleanup();
        return Result<BackupPreflight>::fail(inspection.error());
    }
    for (const auto& [path, sha] : inspection->media) {
        const std::string target = (fs::path(staged) / path).string();
        if (!fs::is_regular_file(target, error)) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid,
                                                 "备份中的媒体文件不齐全", path);
        }
    }

    const std::string new_generation = new_uuid_v7();
    const std::string from_generation = generation_;
    if (auto status = activate_staged_generation(staged, new_generation, from_generation);
        !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    preflight->valid = true;
    return preflight;
}

Result<BackupPreflight> Core::restore_snapshot(const std::string& snapshot_path) {
    auto preflight = preflight_snapshot(snapshot_path);
    if (!preflight) {
        return preflight;
    }
    if (!preflight->valid) {
        return Result<BackupPreflight>::fail(ErrorCode::kBackupInvalid,
                                             "快照预检没有通过，原数据没有被修改");
    }
    const std::string staged = (fs::path(paths_.data_root()) / (".stage-" + new_uuid_v7())).string();
    std::error_code error;
    fs::create_directories(staged, error);
    if (error) {
        return Result<BackupPreflight>::fail(ErrorCode::kIo, "无法创建恢复暂存目录", error.message());
    }
    const auto cleanup = [&] {
        std::error_code ignored;
        fs::remove_all(staged, ignored);
    };

    const fs::path source_media(paths_.media_root(generation_));
    const fs::path target_media(fs::path(staged) / "media");
    if (fs::exists(source_media, error)) {
        fs::copy(source_media, target_media, fs::copy_options::recursive, error);
        if (error) {
            cleanup();
            return Result<BackupPreflight>::fail(ErrorCode::kIo, "复制媒体文件失败",
                                                 error.message());
        }
    } else {
        fs::create_directories(target_media, error);
    }
    if (auto status = paths_.copy_file(snapshot_path, (fs::path(staged) / "wordsprout.db").string());
        !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    auto inspection = inspect_database((fs::path(staged) / "wordsprout.db").string());
    if (!inspection) {
        cleanup();
        return Result<BackupPreflight>::fail(inspection.error());
    }
    const std::string new_generation = new_uuid_v7();
    const std::string from_generation = generation_;
    if (auto status = activate_staged_generation(staged, new_generation, from_generation);
        !status) {
        cleanup();
        return Result<BackupPreflight>::fail(status.error());
    }
    preflight->valid = true;
    return preflight;
}

Result<int> Core::cleanup_orphan_media() {
    auto rows = media_rows_->list_all();
    if (!rows) {
        return Result<int>::fail(rows.error());
    }
    std::set<std::string> referenced;
    for (const auto& row : *rows) {
        referenced.insert(row.relative_path);
    }
    auto drafts = inbox_->list_media();
    if (!drafts) {
        return Result<int>::fail(drafts.error());
    }
    for (const auto& draft : *drafts) {
        referenced.insert(draft.relative_path);
    }

    const fs::path media_root(paths_.media_root(generation_));
    std::error_code error;
    if (!fs::exists(media_root, error)) {
        return Result<int>::ok(0);
    }
    std::vector<fs::path> orphans;
    for (const auto& entry : fs::recursive_directory_iterator(media_root, error)) {
        if (error) {
            return Result<int>::fail(ErrorCode::kIo, "无法读取媒体目录", error.message());
        }
        if (!entry.is_regular_file()) {
            continue;
        }
        const std::string name = entry.path().filename().string();
        if (ends_with(name, ".tmp")) {
            continue;
        }
        const fs::path tail = entry.path().lexically_relative(media_root);
        if (tail.empty()) {
            continue;
        }
        const std::string key = "media/" + tail.generic_string();
        if (referenced.count(key) == 0) {
            orphans.push_back(entry.path());
        }
    }
    int removed = 0;
    for (const auto& path : orphans) {
        if (fs::remove(path, error)) {
            ++removed;
        }
        error.clear();
    }
    invalidate_media_cache();
    return Result<int>::ok(removed);
}

Status Core::wipe_local_data(const std::string& confirm) {
    if (confirm != "删除") {
        return Status::fail(ErrorCode::kInvalidArgument, "请输入“删除”确认清空本机数据");
    }
    // Close SQLite and every index before removing the directories.
    sessions_.clear();
    media_cache_.clear();
    media_.reset();
    meta_.reset();
    media_rows_.reset();
    study_.reset();
    sync_.reset();
    inbox_.reset();
    cards_.reset();
    groups_.reset();
    profiles_.reset();
    db_.reset();

    std::error_code error;
    fs::remove_all(paths_.data_root(), error);
    error.clear();
    fs::remove_all(paths_.backups_dir(), error);
    error.clear();
    fs::remove(paths_.current_pointer_path(), error);
    error.clear();
    fs::remove(paths_.restore_journal_path(), error);
    error.clear();
    fs::remove_all(paths_.logs_dir(), error);

    degraded_ = false;
    recovery_reason_.clear();
    last_warning_.clear();

    auto generation = paths_.ensure_generation();
    if (!generation) {
        return Status::fail(generation.error());
    }
    generation_ = *generation;
    if (auto status = open_database(); !status) {
        enter_degraded(status.error());
        return status;
    }
    return Status::ok();
}

}  // namespace ws
